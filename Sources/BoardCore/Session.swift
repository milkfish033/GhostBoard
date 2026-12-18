import Foundation

public enum Activity: String, Sendable, Hashable, CaseIterable {
    case running, waiting, done, stopped, idle, unknown
}

/// A local directory explicitly associated with a session. Strongest evidence first.
public struct SessionPath: Hashable, Sendable {
    public enum Source: Int, Sendable {
        case change, worktree, command, directory

        var label: String {
            switch self {
            case .change: "已应用补丁"
            case .worktree: "关联工作树"
            case .command: "执行命令"
            case .directory: "会话目录"
            }
        }
    }

    public let path: String
    public let source: Source

    public init(path: String, source: Source) {
        self.path = path
        self.source = source
    }
}

public struct Session: Identifiable, Hashable, Sendable {
    public let id: String
    public let tool: String
    public let title: String
    public let cwd: String
    public let updated: Date
    public let status: Activity
    public let started: Date?
    public let branchHint: String?
    public let locations: [SessionPath]

    public init(id: String, tool: String, title: String, cwd: String, updated: Date,
                status: Activity, started: Date? = nil, branchHint: String? = nil,
                locations: [SessionPath] = []) {
        self.id = id
        self.tool = tool
        self.title = title
        self.cwd = cwd
        self.updated = updated
        self.status = status
        self.started = started
        self.branchHint = branchHint
        self.locations = locations
    }
}
