import Darwin
import Foundation
import SQLite3

/// Metadata only. A recent write (or a Cursor "active" location) does not prove a turn is running.
public enum OtherReaders {
    /// The limit applies separately to each provider, so a busy project cannot hide another tool.
    public static func read(home: URL, limit: Int, now: Date) -> [Session] {
        guard limit > 0 else { return [] }
        let count = min(limit, 128)
        var seen = Set<String>()
        var claude = [Session]()
        let candidates = logs(home.appendingPathComponent(".claude/projects"), cursor: false)
        for log in candidates.prefix(count * 2) where !seen.contains(log.id) {
            guard let session = claudeSession(log) else { continue }
            seen.insert(log.id)
            claude.append(session)
            if claude.count == count { break }
        }
        let cursor = cursorSessions(home, limit: count, now: now)
        return (claude + cursor).sorted {
            $0.updated == $1.updated ? $0.id < $1.id : $0.updated > $1.updated
        }
    }

    private struct Log {
        let url: URL
        let id: String
        let modified: Date
    }

    private static func children(_ dir: URL) -> [URL] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let info = try? dir.resourceValues(forKeys: keys), info.isDirectory == true,
              info.isSymbolicLink != true else { return [] }
        let files = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)) ?? []
        return files.filter { (try? $0.resourceValues(forKeys: keys).isSymbolicLink) == false }
    }

    // Only top-level UUID transcripts. Do not descend into tool artifacts or child agents.
    private static func logs(_ root: URL, cursor: Bool) -> [Log] {
        var result = [Log]()
        for project in children(root).prefix(256) {
            let folder = cursor ? project.appendingPathComponent("agent-transcripts") : project
            for entry in children(folder).prefix(4096) {
                if result.count >= 8192 { break }
                let stem = entry.deletingPathExtension().lastPathComponent
                guard UUID(uuidString: stem) != nil else { continue }
                let file = cursor && entry.pathExtension.isEmpty
                    ? entry.appendingPathComponent(stem + ".jsonl") : entry
                guard file.pathExtension == "jsonl",
                      let attrs = try? file.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]),
                      attrs.isRegularFile == true, attrs.isSymbolicLink == false,
                      let time = attrs.contentModificationDate else { continue }
                result.append(Log(url: file, id: stem.lowercased(), modified: time))
            }
        }
        return result.sorted { $0.modified == $1.modified ? $0.id < $1.id : $0.modified > $1.modified }
    }

    private static func title(_ text: String?, id: String) -> String {
        let first = text?.split(whereSeparator: \.isNewline).first?.trimmingCharacters(in: .whitespaces) ?? ""
        if first.isEmpty || first.hasPrefix("<") { return "未命名会话 · " + id.prefix(8) }
        return String(first.prefix(48)) + (first.count > 48 ? "…" : "")
    }

    private static func directory(_ path: String?) -> String? {
        guard let path, path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        return path
    }

    // The first directory is the current cwd. Keep other explicit locations in recency order.
    private static func additionalDirectories(_ paths: [String]) -> [SessionPath] {
        var seen = Set<String>()
        return paths.filter { seen.insert($0).inserted }.dropFirst().map {
            SessionPath(path: $0, source: .directory)
        }
    }

    // File length can exceed 100 MB. Never open a pipe or follow a symlink.
    private static func windows(_ log: Log, includeHeader: Bool) -> [Data] {
        let fd = open(log.url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return [] }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else { return [] }
        let length = Int(info.st_size)
        let block = includeHeader ? 32768 : 8192
        if length <= (includeHeader ? 2 * block : block) {
            guard let data = try? file.read(upToCount: length) else { return [] }
            return [data]
        }
        var chunks: [Data] = []
        if includeHeader, let head = try? file.read(upToCount: block), let last = head.lastIndex(of: 10) {
            chunks.append(head.prefix(upTo: last))
        }
        guard (try? file.seek(toOffset: UInt64(length - block))) != nil,
              let tail = try? file.read(upToCount: block) else { return [] }
        // Discard the potentially incomplete first line of the tail.
        chunks.append(tail.drop(while: { $0 != 10 }))
        return chunks
    }

    private struct ClaudeEvent: Decodable {
        struct Message: Decodable { let stop_reason: String? }
        let type: String
        let cwd, relocatedCwd, gitBranch, customTitle, aiTitle, subtype, sessionId: String?
        let isSidechain, isApiErrorMessage: Bool?
        let message: Message?
    }

    private static func claudeSession(_ log: Log) -> Session? {
        let decoder = JSONDecoder()
        var paths = [String](), branches = [String: String]()
        var name: String?
        var status = Activity.unknown
        var hasTurn = false
        for chunk in windows(log, includeHeader: true) {
            // When the middle of a transcript was skipped, an earlier "done" is no longer reliable.
            status = .unknown
            for data in chunk.split(separator: 10) {
                guard let event = try? decoder.decode(ClaudeEvent.self, from: data),
                      event.isSidechain != true,
                      (event.sessionId?.lowercased() ?? log.id) == log.id else { continue }
                // A relocation supersedes the old cwd on this event, not earlier events.
                if let path = directory(event.relocatedCwd ?? event.cwd) {
                    paths.append(path)
                    if let ref = event.gitBranch, event.cwd == nil || event.cwd == path {
                        branches[path] = ref.isEmpty ? nil : String(ref.prefix(160))
                    }
                }
                name = event.customTitle ?? name ?? event.aiTitle
                switch event.type {
                case "user":
                    hasTurn = true
                    status = .unknown
                case "assistant":
                    hasTurn = true
                    if event.isApiErrorMessage == true { status = .stopped }
                    else if ["end_turn", "stop_sequence"].contains(event.message?.stop_reason ?? "") { status = .done }
                    else { status = .unknown }
                case "system" where event.subtype == "stop_hook_summary":
                    hasTurn = true
                    if status != .stopped { status = .done }
                case "system" where event.subtype == "api_error":
                    status = .unknown  // Retries are possible.
                default:
                    break
                }
            }
        }
        guard hasTurn else { return nil }
        let cwd = paths.last ?? ""
        return Session(id: "claude:" + log.id, tool: "Claude Code", title: title(name, id: log.id),
                       cwd: cwd, updated: log.modified, status: status, branchHint: branches[cwd],
                       locations: additionalDirectories(paths.reversed()))
    }

    // Read only the header index, never Cursor's individual composer/bubble payloads.
    private static func cursorIndex(_ file: URL, global: Bool) -> [[String: Any]]? {
        guard let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              info.isRegularFile == true, info.isSymbolicLink == false else { return nil }
        var db: OpaquePointer?
        let wal = FileManager.default.fileExists(atPath: file.path + "-wal")
        if wal && !FileManager.default.fileExists(atPath: file.path + "-shm") { return nil }
        let location = file.absoluteString + (wal ? "?mode=ro" : "?mode=ro&immutable=1")
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_NOFOLLOW
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(location, &db, flags, nil) == SQLITE_OK,
              sqlite3_db_readonly(db, "main") == 1 else { return nil }
        let key = global ? "composer.composerHeaders" : "composer.composerData"
        let query = "SELECT value FROM ItemTable WHERE key='\(key)' AND length(value) <= 8388608 LIMIT 1"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) else { return nil }
        let payload = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
        let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any]
        return object?["allComposers"] as? [[String: Any]]
    }

    private static func cursorHeaders(_ root: URL) -> [[String: Any]]? {
        if let index = cursorIndex(root.appendingPathComponent("globalStorage/state.vscdb"), global: true) {
            return index
        }
        // Older versions kept a separate index per workspace.
        var rows: [[String: Any]] = []
        for workspace in children(root.appendingPathComponent("workspaceStorage")).prefix(128) {
            guard let index = cursorIndex(workspace.appendingPathComponent("state.vscdb"), global: false)
            else { continue }
            let folder = workspace.appendingPathComponent("workspace.json")
            var cwd = ""
            if let meta = try? folder.resourceValues(forKeys: [.isSymbolicLinkKey, .fileSizeKey, .isRegularFileKey]),
               meta.isSymbolicLink == false, meta.isRegularFile == true, (meta.fileSize ?? 0) < 65536,
               let data = try? Data(contentsOf: folder),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let raw = json["folder"] as? String, let url = URL(string: raw), url.isFileURL {
                cwd = url.path
            }
            for var row in index { row["localWorkspace"] = cwd; rows.append(row) }
        }
        return rows.isEmpty ? nil : rows
    }

    private static func cursorStatus(_ log: Log?) -> Activity {
        guard let log, let last = windows(log, includeHeader: false).last?.split(separator: 10).last,
              let obj = try? JSONSerialization.jsonObject(with: last) as? [String: Any],
              obj["type"] as? String == "turn_ended" else { return .unknown }
        switch obj["status"] as? String {
        case "success": return .done
        case "error", "aborted", "cancelled", "canceled": return .stopped
        default: return .unknown
        }
    }

    private struct CursorHeader {
        let date: Date
        let name: String?
        let path: String?
        let pending: Bool
    }

    private static func cursorSessions(_ home: URL, limit: Int, now: Date) -> [Session] {
        let files = logs(home.appendingPathComponent(".cursor/projects"), cursor: true)
        let transcripts = Dictionary(files.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let root = home.appendingPathComponent("Library/Application Support/Cursor/User")
        // Without an index retain transcript IDs. Never guess a path by reversing the lossy project slug.
        let headers = cursorHeaders(root) ?? files.map { ["composerId": $0.id] }
        var records: [String: [CursorHeader]] = [:]
        for header in headers {
            guard let id = (header["composerId"] as? String)?.lowercased(), UUID(uuidString: id) != nil,
                  header["isArchived"] as? Bool != true, header["isDraft"] as? Bool != true,
                  header["isBestOfNSubcomposer"] as? Bool != true, header["subagentInfo"] == nil else { continue }
            let file = transcripts[id]
            let name = header["name"] as? String
            let millis = header["lastUpdatedAt"] as? Double ?? header["createdAt"] as? Double
            let recorded = millis.flatMap { ms -> Date? in
                guard ms.isFinite, ms > 0, ms < 253_402_300_800_000 else { return nil }
                return Date(timeIntervalSince1970: ms / 1000)
            }
            guard let date = recorded ?? file?.modified,
                  file != nil || name?.isEmpty == false else { continue }
            let ws = header["workspaceIdentifier"] as? [String: Any]
            let uri = ws?["uri"] as? [String: Any]
            let path = uri?["scheme"] as? String == "file"
                ? uri?["fsPath"] as? String ?? uri?["path"] as? String : header["localWorkspace"] as? String
            records[id, default: []].append(CursorHeader(date: date, name: name, path: directory(path),
                pending: header["hasBlockingPendingActions"] as? Bool == true))
        }
        // A composer may appear in more than one workspace index. Count it only once.
        var result: [(row: Session, log: Log?)] = []
        for (id, group) in records {
            let newestFirst = group.sorted {
                $0.date == $1.date ? ($0.path ?? "") < ($1.path ?? "") : $0.date > $1.date
            }
            guard let latest = newestFirst.first else { continue }
            let file = transcripts[id]
            let paths = newestFirst.compactMap(\.path)
            let updated = max(latest.date, file?.modified ?? latest.date)
            let pending = latest.pending && (0..<86400).contains(now.timeIntervalSince(updated))
            let item = Session(id: "cursor:" + id, tool: "Cursor", title: title(latest.name, id: id),
                               cwd: paths.first ?? "", updated: updated, status: pending ? .waiting : .unknown,
                               locations: additionalDirectories(paths))
            result.append((item, file))
        }
        return result.sorted {
            $0.row.updated == $1.row.updated ? $0.row.id < $1.row.id : $0.row.updated > $1.row.updated
        }.prefix(limit).map { row, log in
            let status = row.status == .waiting ? row.status : cursorStatus(log)
            return Session(id: row.id, tool: row.tool, title: row.title, cwd: row.cwd, updated: row.updated,
                           status: status, locations: row.locations)
        }
    }
}
