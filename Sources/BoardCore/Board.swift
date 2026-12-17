import Foundation

public struct Entry: Identifiable, Hashable, Sendable {
    public let session: Session
    public let workspace: Workspace
    public var id: String { session.id }
    public var name: String {
        if let repo = workspace.repo, !repo.isEmpty { return workspace.childCandidate ? "↳ " + repo : repo }
        guard !session.cwd.isEmpty else { return "未识别目录" }
        return URL(fileURLWithPath: session.cwd).lastPathComponent
    }
    public var active: Bool { session.status == .running || session.status == .waiting }
    public var branchChanged: Bool {
        guard let old = session.branchHint, !old.isEmpty,
              let current = workspace.branch, current != "detached" else { return false }
        return old != current
    }
    public var branch: String {
        if workspace.branch == "detached" { return workspace.head ?? "detached" }
        if let branch = workspace.branch { return branch }
        if let old = session.branchHint, !old.isEmpty { return "\(old) (记录)" }
        return "—"
    }

    public init(session: Session, workspace: Workspace) {
        self.session = session
        self.workspace = workspace
    }

    public func matches(_ query: String) -> Bool {
        let s = [session.title, session.tool, name, session.cwd, branch, session.branchHint ?? "",
                 workspace.environment ?? "", workspace.ports.map(String.init).joined(separator: " ")]
            .joined(separator: "\n")
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { s.localizedCaseInsensitiveContains($0) }
    }
}

public struct Board: Sendable {
    public let entries: [Entry]
    public let timestamp: Date

    public init(entries: [Entry], timestamp: Date) {
        self.timestamp = timestamp
        self.entries = entries.sorted {
            if $0.active != $1.active { return $0.active }
            if $0.session.updated != $1.session.updated { return $0.session.updated > $1.session.updated }
            return $0.id < $1.id
        }
    }

    public var recent: [Entry] {
        entries.filter { $0.active || timestamp.timeIntervalSince($0.session.updated) <= 86400 }
    }

    public var history: [Entry] {
        entries.sorted { $0.session.updated > $1.session.updated }
    }

    public func sharing(_ entry: Entry) -> [Entry] {
        let root = entry.workspace.root
        guard !root.isEmpty else { return [] }
        return recent.filter { $0.workspace.root == root && $0.id != entry.id }
    }
}
