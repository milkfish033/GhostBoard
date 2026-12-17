import Foundation

public enum Activity: String, Sendable, Hashable, CaseIterable {
    case running, waiting, done, stopped, idle, unknown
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

    public init(id: String, tool: String, title: String, cwd: String, updated: Date,
                status: Activity, started: Date? = nil, branchHint: String? = nil) {
        self.id = id
        self.tool = tool
        self.title = title
        self.cwd = cwd
        self.updated = updated
        self.status = status
        self.started = started
        self.branchHint = branchHint
    }
}
