import Darwin
import Foundation

public struct Workspace: Hashable, Sendable {
    public let root: String
    /// Shared by linked worktrees, distinct even for unrelated repositories with the same name.
    public let repositoryID: String
    public let repo: String?
    public let branch: String?
    public let environment: String?
    public let envSource: String?
    /// Local listeners associated with this directory, NOT proof of session ownership.
    public let ports: [Int]
    public let head: String?
    public let isWorktree: Bool
    public let childCandidate: Bool

    public init(root: String, repo: String? = nil, branch: String? = nil, environment: String? = nil,
                envSource: String? = nil, ports: [Int] = [], head: String? = nil, isWorktree: Bool = false,
                childCandidate: Bool = false, repositoryID: String? = nil) {
        self.root = root
        self.repositoryID = repositoryID ?? root
        self.repo = repo
        self.branch = branch
        self.environment = environment
        self.envSource = envSource
        self.ports = ports
        self.head = head
        self.isWorktree = isWorktree
        self.childCandidate = childCandidate
    }

    func annotated(_ label: String?) -> Workspace {
        guard let label else { return self }
        return Workspace(root: root, repo: repo, branch: branch, environment: label,
                         envSource: "本机标注 · environments.json", ports: ports, head: head,
                         isWorktree: isWorktree, childCandidate: childCandidate, repositoryID: repositoryID)
    }
}

public enum WorkspaceReader {
    /// One snapshot, with at most one Git lookup per root and one process pass for all sessions.
    public static func read(paths: [String]) -> [String: Workspace] {
        read(paths: paths, listeners: LocalTCP.listeners)
    }

    static func read(sessions: [Session]) -> [String: Workspace] {
        let starts = Set(sessions.map(\.cwd).filter { $0.hasPrefix("/") })
        let locations = sessions.flatMap(\.locations)
        let paths = starts.union(locations.map(\.path))
        let changes = Set(locations.filter { $0.source == .change }.map(\.path))
        return read(paths: Array(paths), sessionDirectories: starts, changedDirectories: changes,
                    listeners: LocalTCP.listeners)
    }

    static func read(paths: [String], sessionDirectories: Set<String>? = nil,
                     changedDirectories: Set<String> = [],
                     listeners: (Set<String>) -> [String: Set<Int>]) -> [String: Workspace] {
        var result: [String: Workspace] = [:]
        var directories: [String: URL] = [:]
        var roots: [URL: URL] = [:]
        var candidates: Set<URL> = []
        var git: [URL: GitInfo] = [:]
        for path in Set(paths) {
            var directory: ObjCBool = false
            guard path.hasPrefix("/"), !path.utf8.contains(0) else {
                result[path] = Workspace(root: path)
                continue
            }
            let cwd = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
            if !FileManager.default.fileExists(atPath: path, isDirectory: &directory) || !directory.boolValue {
                // Deleting the last file can also remove its parent directory.
                if changedDirectories.contains(path), let root = workRoot(cwd)?.resolvingSymlinksInPath() {
                    directories[path] = root
                    roots[root] = root
                } else {
                    result[path] = Workspace(root: path)
                }
                continue
            }
            directories[path] = cwd
            if roots[cwd] == nil {
                if let repository = workRoot(cwd) {
                    roots[cwd] = repository
                } else if sessionDirectories?.contains(path) == false {
                    // A command's scratch directory is neither a project nor a reason to scan children.
                    continue
                } else if let child = singleChildRepository(cwd) {
                    candidates.insert(cwd)
                    roots[cwd] = child
                } else {
                    roots[cwd] = cwd
                }
            }
        }
        let monitored = Set(roots.values.map(\.path)).subtracting(["/", NSHomeDirectory()])
        let sockets = monitored.isEmpty ? [:] : listeners(monitored)
        var ports: [URL: Set<Int>] = [:]
        for (path, numbers) in sockets {
            let cwd = URL(fileURLWithPath: path, isDirectory: true)
            // For non-Git folders require an exact cwd match. Never fold a nested repo into its parent.
            let root = workRoot(cwd) ?? cwd
            if monitored.contains(root.path) { ports[root, default: []].formUnion(numbers) }
        }
        for (path, cwd) in directories {
            guard let root = roots[cwd] else { continue }
            let info = git[root] ?? GitInfo(root: root)
            git[root] = info
            let candidate = candidates.contains(cwd)
            let tag = environment(at: candidate ? root : cwd, root: root)
            result[path] = Workspace(root: root.path, repo: info.name, branch: info.branch,
                                     environment: tag?.label, envSource: tag?.source,
                                     ports: ports[root]?.sorted() ?? [], head: info.head,
                                     isWorktree: info.linked, childCandidate: candidate, repositoryID: info.repositoryID)
        }
        return result
    }

    // Some tools open a project folder one level above the checkout. Report this as
    // a candidate only. Never choose between multiple repos or recursively scan the home folder.
    private static func singleChildRepository(_ cwd: URL) -> URL? {
        let home = NSHomeDirectory()
        guard cwd.pathComponents.count > 3, cwd.path != home,
              cwd.deletingLastPathComponent().path != home,
              let contents = try? FileManager.default.contentsOfDirectory(
                at: cwd, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]), contents.count <= 64 else { return nil }
        var found: URL?
        for child in contents {
            guard let info = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  info.isDirectory == true, info.isSymbolicLink == false,
                  FileManager.default.fileExists(atPath: child.appendingPathComponent(".git/HEAD").path)
                  || metadata(child.appendingPathComponent(".git"))?.hasPrefix("gitdir: ") == true else { continue }
            if found != nil { return nil }
            found = child
        }
        return found
    }

    private static func workRoot(_ cwd: URL) -> URL? {
        var dir = cwd
        while dir.path != "/" {
            if FileManager.default.fileExists(atPath: dir.appendingPathComponent(".git").path) { return dir }
            dir.deleteLastPathComponent()
        }
        return nil
    }

    // Config labels only. Neither a branch name nor a directory name proves deployment or routing.
    private static func environment(at cwd: URL, root: URL) -> (label: String, source: String)? {
        let folders = cwd == root ? [cwd] : [cwd, root]
        let files = folders.filter { $0.path != "/" && $0.path != NSHomeDirectory() }.flatMap { folder in
            [".env.local", ".env"].map { folder.appendingPathComponent($0) }
        }
        let keys = ["APP_ENV", "VITE_APP_ENV", "NEXT_PUBLIC_APP_ENV", "ENVIRONMENT", "NODE_ENV", "RAILS_ENV"]
        let known = #"^(?:local|dev|development|test|testing|qa|sit|uat|stage|staging|preview|demo|sandbox|preprod|prod|production)(?:[-_]?\d{1,3})?$"#
        for file in files {
            guard let text = metadata(file) else { continue }
            var labels = [String: String]()
            for record in text.split(whereSeparator: \.isNewline) {
                let parts = record.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2 else { continue }
                var key = parts[0].trimmingCharacters(in: .whitespaces)
                if key.hasPrefix("export ") { key = String(key.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
                guard keys.contains(key) else { continue }
                var value = parts[1].prefix(while: { $0 != "#" }).trimmingCharacters(in: .whitespaces)
                if value.count >= 2, value.first == value.last, value.first == "'" || value.first == "\"" {
                    value = String(value.dropFirst().dropLast())
                }
                labels[key] = value
            }
            for key in keys {
                guard let value = labels[key] else { continue }
                guard value.utf8.count <= 20, value.lowercased().range(of: known, options: .regularExpression) != nil
                else { return nil }
                let source = file.deletingLastPathComponent() == cwd ? "" : "仓库根目录/"
                return (value, "\(source)\(file.lastPathComponent) · \(key)")
            }
        }
        return nil
    }
}

/// Read plain metadata files only. Skip symlinks, pipes, devices, and oversized inputs.
private func metadata(_ file: URL, maxBytes: Int = 65_536) -> String? {
    let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= maxBytes,
          let data = try? handle.read(upToCount: maxBytes + 1), data.count <= maxBytes else { return nil }
    return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
}

/// Inspect the files backend directly, without reading remote URLs, running Git or invoking hooks.
private struct GitInfo {
    var repositoryID: String?
    var name: String?
    var head: String?
    var branch: String?
    var linked = false

    init(root: URL) {
        let marker = root.appendingPathComponent(".git")
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: marker.path, isDirectory: &directory) else { return }
        name = root.lastPathComponent
        var git = marker
        if !directory.boolValue {
            guard let pointer = metadata(marker), pointer.hasPrefix("gitdir: ") else { return }
            git = URL(fileURLWithPath: String(pointer.dropFirst(8)), isDirectory: true, relativeTo: root)
                .standardizedFileURL
        }
        var common = git
        if let path = metadata(git.appendingPathComponent("commondir")) {
            common = URL(fileURLWithPath: path, isDirectory: true, relativeTo: git).standardizedFileURL
            linked = true
            if common.lastPathComponent == ".git" { name = common.deletingLastPathComponent().lastPathComponent }
        }
        repositoryID = common.resolvingSymlinksInPath().path
        guard let text = metadata(git.appendingPathComponent("HEAD")) else { return }
        guard text.hasPrefix("ref: refs/heads/") else {
            head = Self.shortHash(text)
            if head != nil { branch = "detached" }
            return
        }
        let ref = String(text.dropFirst(5))
        guard !ref.contains(".."), !ref.contains("//"), !ref.hasSuffix("/"),
              ref.rangeOfCharacter(from: .controlCharacters) == nil else { return }
        branch = String(ref.dropFirst("refs/heads/".count))
        if let hash = metadata(common.appendingPathComponent(ref)) {
            head = Self.shortHash(hash)
        } else if let packed = metadata(common.appendingPathComponent("packed-refs"), maxBytes: 2_097_152) {
            for line in packed.split(whereSeparator: \.isNewline) where line.hasSuffix(" " + ref) {
                head = Self.shortHash(String(line.prefix(while: { $0 != " " })))
                break
            }
        }
    }

    private static func shortHash(_ text: String) -> String? {
        guard [40, 64].contains(text.utf8.count), text.allSatisfy(\.isHexDigit) else { return nil }
        return String(text.prefix(8))
    }
}

/// No shell, command lines, process environments, connection attempts or port probes.
private enum LocalTCP {
    static func listeners(roots: Set<String>) -> [String: Set<Int>] {
        let kind = UInt32(PROC_UID_ONLY)
        let uid = geteuid()
        let capacity = Int(proc_listpids(kind, uid, nil, 0)) / MemoryLayout<pid_t>.stride + 64
        guard capacity > 0 else { return [:] }
        var pids = [pid_t](repeating: 0, count: capacity)
        let bytes = pids.withUnsafeMutableBytes { proc_listpids(kind, uid, $0.baseAddress, Int32($0.count)) }
        guard bytes > 0 else { return [:] }
        var result: [String: Set<Int>] = [:]
        let prefixes = roots.map { $0 + "/" }
        for pid in pids.prefix(Int(bytes) / MemoryLayout<pid_t>.stride) where pid > 0 {
            var paths = proc_vnodepathinfo()
            let size = Int32(MemoryLayout.size(ofValue: paths))
            guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &paths, size) == size else { continue }
            let path = withUnsafeBytes(of: &paths.pvi_cdir.vip_path) {
                String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            guard !path.isEmpty, path != "/", roots.contains(path) || prefixes.contains(where: path.hasPrefix)
            else { continue }
            let ports = listeningPorts(pid)
            if !ports.isEmpty { result[path, default: []].formUnion(ports) }
        }
        return result
    }

    private static func listeningPorts(_ pid: pid_t) -> Set<Int> {
        let size = MemoryLayout<proc_fdinfo>.stride
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return [] }
        var descriptors = [proc_fdinfo](repeating: .init(), count: min(Int(bytes) / size + 16, 65_536))
        let count = descriptors.withUnsafeMutableBytes {
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
        }
        guard count > 0 else { return [] }
        var result = Set<Int>()
        for fd in descriptors.prefix(Int(count) / size) where fd.proc_fdtype == PROX_FDTYPE_SOCKET {
            var socket = socket_fdinfo()
            let length = Int32(MemoryLayout.size(ofValue: socket))
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &socket, length) == length,
                  socket.psi.soi_kind == SOCKINFO_TCP else { continue }
            let tcp = socket.psi.soi_proto.pri_tcp
            guard tcp.tcpsi_state == TSI_S_LISTEN else { continue }
            let port = UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport))
            if port > 0 { result.insert(Int(port)) }
        }
        return result
    }
}
