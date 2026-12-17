import Foundation
import BoardCore

/// This actor owns all I/O. A refresh never overlaps another one.
actor Feed {
    private let home = FileManager.default.homeDirectoryForCurrentUser
    static let shared = Feed()

    func sample() -> Board {
        let now = Date()
        let sessions = CodexReader.read(home: home, limit: 60, now: now)
            + OtherReaders.read(home: home, limit: 60, now: now)
        let paths = Set(sessions.map(\.cwd).filter { $0.hasPrefix("/") })
        let contexts = WorkspaceReader.read(paths: Array(paths))
        let labels = annotations()
        var seen = Set<String>()
        let rows = sessions.filter { seen.insert($0.id).inserted }.map { item in
            let context = contexts[item.cwd] ?? Workspace(root: item.cwd)
            guard let label = labels[item.id] ?? labels[item.cwd] ?? labels[context.root] else {
                return Entry(session: item, workspace: context)
            }
            let annotated = Workspace(root: context.root, repo: context.repo, branch: context.branch,
                                      environment: label, envSource: "本机标注 · environments.json",
                                      ports: context.ports, head: context.head, isWorktree: context.isWorktree,
                                      childCandidate: context.childCandidate)
            return Entry(session: item, workspace: annotated)
        }
        return Board(entries: rows, timestamp: now)
    }

    private func annotations() -> [String: String] {
        let url = home.appendingPathComponent(".config/ghostboard/environments.json")
        guard let info = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) <= 65536,
              let data = try? Data(contentsOf: url),
              let labels = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return labels.filter { !$0.key.isEmpty && (1...24).contains($0.value.count) && !$0.value.contains(where: \.isNewline) }
    }
}

extension Board {
    static func example() -> Board {
        let now = Date()
        func item(_ i: Int, _ title: String, _ tool: String, _ name: String, _ branch: String, _ env: String?,
                  _ status: Activity, _ age: Double, _ ports: [Int]) -> Entry {
            let path = "/demo/\(name)/\(i)"
            return Entry(session: Session(id: "sample:\(i)", tool: tool, title: title, cwd: path,
                                          updated: now.addingTimeInterval(-age), status: status,
                                          started: now.addingTimeInterval(-age - 1200)),
                         workspace: Workspace(root: path, repo: name, branch: branch, environment: env,
                                              envSource: env == nil ? nil : "示例配置", ports: ports,
                                              head: "b5dc2fe", isWorktree: i == 2))
        }
        return Board(entries: [
            item(1, "修复登录超时", "Codex", "orbit-web", "fix/login", "TEST", .running, 2, [4173]),
            item(2, "优化搜索体验", "Claude Code", "orbit-web", "feat/search", "DEV", .running, 45, [5173]),
            item(3, "调整消息订阅", "Cursor", "orbit-api", "develop", "UAT", .waiting, 480, []),
            item(4, "排查语音问题", "Codex", "wave-kit", "main", nil, .done, 2460, [])
        ], timestamp: now)
    }
}
