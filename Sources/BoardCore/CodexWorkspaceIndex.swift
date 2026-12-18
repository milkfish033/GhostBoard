import Darwin
import Foundation

/// Rollouts use both absolute paths and percent-encoded local file URLs.
func localPath(_ value: String?) -> String? {
    guard let value else { return nil }
    let path: String
    if value.hasPrefix("/") {
        path = value
    } else {
        guard value.hasPrefix("file:"), let url = URL(string: value), url.isFileURL,
              ["", "localhost"].contains(url.host ?? "") else { return nil }
        path = url.path
    }
    guard path.hasPrefix("/"), !path.hasPrefix("//"), !path.utf8.contains(0),
          path.utf8.count < PATH_MAX else { return nil }
    return path
}

/// Owned by Feed. Cache only directory evidence and scan positions, never commands or transcripts.
public struct CodexWorkspaceIndex: Sendable {
    private var scans: [String: Scan] = [:]

    public init() {}

    mutating func retain(_ ids: Set<String>) {
        scans = scans.filter { ids.contains($0.key) }
    }

    mutating func paths(for id: String, cwd: String, handle: FileHandle) -> [SessionPath] {
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0, info.st_size > 0 else {
            scans[id] = nil
            return []
        }
        var scan = scans[id] ?? Scan(info, cwd)
        // An append continues the last complete line. Replacements and truncations start fresh.
        if scan.device != info.st_dev || scan.inode != info.st_ino || scan.launch != cwd ||
            info.st_size < scan.size || (info.st_size == scan.size && scan.modified != info.modification) ||
            (info.st_size > scan.size && scan.checkpoint != Self.checkpoint(handle, at: scan.size)) {
            scan = Scan(info, cwd)
        }
        if scan.size < info.st_size, let partial = scan.read(handle, through: info.st_size) {
            // A valid last record without a newline is visible immediately. A partial JSON record
            // is ignored and will be retried from its line boundary after the next append.
            if !partial.isEmpty { scan.consume(partial) }
            scan.size = info.st_size
            scan.checkpoint = Self.checkpoint(handle, at: scan.size)
            scan.modified = info.modification
            scans[id] = scan
        }
        return scan.hits.sorted {
            $0.value == $1.value ? $0.key.path < $1.key.path : $0.value > $1.value
        }.map(\.key)
    }

    // Detect a truncate-and-rewrite that grew past the previous end between refreshes.
    private static func checkpoint(_ file: FileHandle, at size: off_t) -> Int? {
        let count = min(128, Int(size))
        guard count > 0, (try? file.seek(toOffset: UInt64(size) - UInt64(count))) != nil,
              let data = try? file.read(upToCount: count), data.count == count else { return nil }
        return data.hashValue
    }

    private struct Scan: Sendable {
        let device: dev_t
        let inode: ino_t
        let launch: String
        var size: off_t = 0
        var modified: Int64 = 0
        var offset: off_t = 0
        var checkpoint: Int?
        var hits: [SessionPath: off_t] = [:]

        init(_ info: stat, _ cwd: String) {
            device = info.st_dev
            inode = info.st_ino
            launch = cwd
        }

        // Scan the entire history once, including activity well before the status tail.
        // Bound memory even for very large single-line image and tool-output records.
        mutating func read(_ file: FileHandle, through end: off_t) -> Data? {
            guard (try? file.seek(toOffset: UInt64(offset))) != nil else { return nil }
            let limit = 2 * 1024 * 1024
            var pending = Data()
            var cursor = offset
            while cursor < end,
                  let block = try? file.read(upToCount: min(256 * 1024, Int(end - cursor))), !block.isEmpty {
                block.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                    guard let base = bytes.baseAddress else { return }
                    var start = 0
                    while start < bytes.count {
                        let next = memchr(base + start, 10, bytes.count - start)
                        let stop = next.map { base.distance(to: UnsafeRawPointer($0)) } ?? bytes.count
                        if cursor + off_t(stop) - offset <= limit {
                            if next != nil && pending.isEmpty {
                                consume(block[start..<stop])
                            } else {
                                pending.append(block[start..<stop])
                                if next != nil { consume(pending) }
                            }
                        } else {
                            pending.removeAll()
                        }
                        start = stop + 1
                        if next != nil {
                            offset = cursor + off_t(start)
                            pending.removeAll(keepingCapacity: true)
                        }
                    }
                }
                cursor += off_t(block.count)
            }
            return cursor == end ? pending : nil
        }

        private static let markers = ["item_completed", "exec_command_end", "patch_apply_end"].map { Data($0.utf8) }

        mutating func consume(_ line: Data) {
            // A cheap prefilter only. The decoder below must validate the outer and inner event types.
            let prefix = line.prefix(256)
            guard Self.markers.contains(where: { prefix.range(of: $0) != nil }),
                  let event = try? JSONDecoder().decode(Event.self, from: line),
                  event.type == "event_msg" else { return }
            let payload = event.payload
            switch payload.type {
            case "item_completed":
                guard let item = payload.item else { return }
                switch item.type {
                case "CommandExecution", "commandExecution":
                    guard item.status == "completed" || (item.status == "failed" && (item.exit_code ?? -1) >= 0)
                    else { return }
                    command(item.command, cwd: item.cwd, success: item.status == "completed")
                case "FileChange", "fileChange":
                    if item.status == "completed" { changes(item.changes, cwd: item.cwd) }
                default: break
                }
            case "exec_command_end" where (payload.exit_code ?? -1) >= 0:
                command(payload.command, cwd: payload.cwd, success: payload.exit_code == 0)
            case "patch_apply_end" where payload.success == true:
                changes(payload.changes, cwd: payload.cwd)
            default: break
            }
        }

        mutating func command(_ invocation: Invocation?, cwd: String?, success: Bool) {
            let base = localPath(cwd)
            if success, let target = invocation?.target {
                if target.hasPrefix("/") {
                    record(localPath(target), .command)
                    return
                }
                if let base, !target.hasPrefix("~"), !target.hasPrefix("-") {
                    record(localPath(base + "/" + target), .command)
                    return
                }
            }
            record(base, .command)
        }

        mutating func changes(_ changes: [String: Change]?, cwd: String?) {
            guard let changes else { return }
            for (key, change) in changes {
                for filename in [key, change.move_path].compactMap({ $0 }) {
                    let path: String?
                    if !filename.isEmpty, !filename.hasPrefix("/"), !filename.contains("://"),
                       let base = localPath(cwd ?? launch) {
                        path = localPath(base + "/" + filename)
                    } else {
                        path = localPath(filename)
                    }
                    if let path {
                        record(URL(fileURLWithPath: path, isDirectory: false).deletingLastPathComponent().path, .change)
                    }
                }
            }
        }

        mutating func record(_ path: String?, _ source: SessionPath.Source) {
            guard let path else { return }
            hits[SessionPath(path: path, source: source)] = offset
        }
    }

    // Only a literal leading directory operand may override the shell's starting directory.
    // Never interpret a script, expand variables, or search messages, diffs or command output.
    private struct Invocation: Decodable {
        let target: String?
        private static let operand = try? NSRegularExpression(
            pattern: #"^\s*(?:cd(?:\s+--)?|(?:/usr/bin/)?git\s+-C)\s+(?:'([^'\n]+)'|"([^"\n$\\\x60]+)"|([^\s'"\\$;&|<>()*?\[\]{}\x60]+))(?=\s|[;&]|$)"#
        )

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let argv = (try? container.decode([String].self)) ?? []
            if argv.count >= 3, ["git", "/usr/bin/git"].contains(argv[0]), argv[1] == "-C" {
                target = argv[2]
                return
            }
            let script: String?
            if argv.count == 3, ["sh", "bash", "zsh"].contains(argv[0].split(separator: "/").last),
               ["-lc", "-c"].contains(argv[1]) {
                script = argv[2]
            } else {
                script = try? container.decode(String.self)
            }
            guard let script, let match = Self.operand?.firstMatch(in: script, options: .anchored,
                range: NSRange(location: 0, length: script.utf16.count)) else {
                target = nil
                return
            }
            target = (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: script) }
                .first.map { String(script[$0]) }
        }
    }

    private struct Change: Decodable { let move_path: String? }
    private struct Item: Decodable {
        let type: String
        let status, cwd: String?
        let command: Invocation?
        let exit_code: Int?
        let changes: [String: Change]?
    }
    private struct Payload: Decodable {
        let type: String
        let item: Item?
        let command: Invocation?
        let cwd: String?
        let exit_code: Int?
        let success: Bool?
        let changes: [String: Change]?
    }
    private struct Event: Decodable {
        let type: String
        let payload: Payload
    }
}

private extension stat {
    var modification: Int64 {
        Int64(st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(st_mtimespec.tv_nsec)
    }
}
