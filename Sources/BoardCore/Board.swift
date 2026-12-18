import Foundation

/// One checkout. The branch, labels and ports all belong to this root.
public struct Location: Identifiable, Hashable, Sendable {
    public let workspace: Workspace
    public let path: String
    public let evidence: String
    public let branchHint: String?
    public var id: String { workspace.root }

    public var name: String {
        if let repo = workspace.repo, !repo.isEmpty { return workspace.childCandidate ? "↳ " + repo : repo }
        guard !path.isEmpty else { return "未识别目录" }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    public var branchChanged: Bool {
        guard let old = branchHint, !old.isEmpty,
              let current = workspace.branch, current != "detached" else { return false }
        return old != current
    }

    public var branch: String {
        if workspace.branch == "detached" { return workspace.head ?? "detached" }
        if let branch = workspace.branch { return branch }
        if let old = branchHint, !old.isEmpty { return "\(old) (记录)" }
        return "—"
    }

    fileprivate var searchText: String {
        [name, path, workspace.root, branch, branchHint ?? "", workspace.environment ?? "",
         workspace.ports.map(String.init).joined(separator: " ")].joined(separator: "\n")
    }
}

public struct Entry: Identifiable, Hashable, Sendable {
    public let session: Session
    public let locations: [Location]
    public var id: String { session.id }
    public var active: Bool { session.status == .running || session.status == .waiting }
    public var repositories: [[Location]] {
        var seen = Set<String>()
        let groups = Dictionary(grouping: locations, by: \.workspace.repositoryID)
        return locations.compactMap { location in
            let key = location.workspace.repositoryID
            return seen.insert(key).inserted ? groups[key] : nil
        }
    }

    // Single-workspace callers use the best-supported checkout.
    public var workspace: Workspace { locations[0].workspace }
    public var name: String { locations[0].name }
    public var branch: String { locations[0].branch }
    public var branchChanged: Bool { locations[0].branchChanged }

    public init(session: Session, workspace: Workspace) {
        self.init(session: session, contexts: [session.cwd: workspace])
    }

    init(session: Session, contexts: [String: Workspace], labels: [String: String] = [:]) {
        self.session = session
        let start = contexts[session.cwd] ?? Workspace(root: session.cwd)
        var commands: [String: String] = [:]
        for item in session.locations where item.source == .command {
            if let root = contexts[item.path]?.root, commands[root] == nil { commands[root] = item.path }
        }
        func location(_ item: SessionPath, _ workspace: Workspace) -> Location {
            let original = start.root == workspace.root && !start.childCandidate
            // The parent of a changed file isn't necessarily where a service runs.
            let cwd = commands[workspace.root] ?? (original ? session.cwd : item.path)
            let context = contexts[cwd] ?? workspace
            let label = labels[session.id] ?? labels[cwd] ?? (original ? labels[session.cwd] : nil)
                ?? labels[workspace.root]
            return Location(workspace: context.annotated(label), path: cwd,
                            evidence: item.source.label, branchHint: original ? session.branchHint : nil)
        }

        let launch = SessionPath(path: session.cwd, source: .directory)
        // Direct evidence takes precedence over a launch directory or a guessed child.
        // Within each evidence tier the readers supply the most recent activity first.
        var roots = Set<String>()
        var found: [Location] = []
        for item in ([launch] + session.locations).sorted(by: { $0.source.rawValue < $1.source.rawValue }) {
            if item == launch && !found.isEmpty { continue }
            guard let context = contexts[item.path], context.repo != nil, !context.childCandidate,
                  roots.insert(context.root).inserted else { continue }
            found.append(location(item, context))
        }
        locations = found.isEmpty ? [location(launch, start)] : found
    }

    public func matches(_ query: String) -> Bool {
        matches(query, in: locations)
    }

    fileprivate func matches(_ query: String, in locations: [Location]) -> Bool {
        if query.isEmpty { return true }
        let s = ([session.title, session.tool] + locations.map(\.searchText)).joined(separator: "\n")
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { s.localizedCaseInsensitiveContains($0) }
    }
}

public struct ResourceGroup: Identifiable, Sendable {
    public var id: String { location.id }
    public let location: Location
    public fileprivate(set) var entries: [Entry]
}

public struct Board: Sendable {
    public let entries: [Entry]
    public let timestamp: Date

    public init(sessions: [Session], labels: [String: String] = [:], timestamp: Date) {
        var seen = Set<String>()
        let items = sessions.filter { seen.insert($0.id).inserted }
        let contexts = WorkspaceReader.read(sessions: items)
        self.init(entries: items.map { Entry(session: $0, contexts: contexts, labels: labels) }, timestamp: timestamp)
    }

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

    public func sharing(_ entry: Entry, at root: String? = nil) -> [Entry] {
        let roots = Set(root.map { [$0] } ?? entry.locations.map(\.id)).subtracting([""])
        return recent.filter { other in
            other.id != entry.id && other.locations.contains { roots.contains($0.id) }
        }
    }

    public static func resources(for entries: [Entry], matching query: String) -> [ResourceGroup] {
        var groups: [String: ResourceGroup] = [:]
        for entry in entries {
            for location in entry.locations where !location.id.isEmpty && entry.matches(query, in: [location]) {
                groups[location.id, default: ResourceGroup(location: location, entries: [])].entries.append(entry)
            }
        }
        return groups.values.sorted {
            let a = $0.entries.map(\.session.updated).max() ?? .distantPast
            let b = $1.entries.map(\.session.updated).max() ?? .distantPast
            return a == b ? $0.id < $1.id : a > b
        }
    }
}
