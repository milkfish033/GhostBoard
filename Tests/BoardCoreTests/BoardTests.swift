import Foundation
import Testing
@testable import BoardCore

struct BoardTests {
    private let now = Date(timeIntervalSince1970: 2_000_000_000)
    private func item(_ id: String, _ age: TimeInterval, _ state: Activity, _ path: String = "/demo") -> Entry {
        Entry(session: Session(id: id, tool: "Test", title: "Preview", cwd: path,
                               updated: now.addingTimeInterval(-age), status: state, branchHint: "old"),
              workspace: Workspace(root: path, repo: "Example", branch: "main", environment: "stage", ports: [8080]))
    }

    @Test func activityAndHistory() {
        let board = Board(entries: [item("old", 100000, .idle), item("new", 1, .done),
                                    item("live", 60, .running)], timestamp: now)
        #expect(board.recent.map(\.id) == ["live", "new"])
        #expect(board.history.map(\.id) == ["new", "live", "old"])
        #expect(board.entries.first?.branchChanged == true)
        #expect(board.entries.first?.matches("exam STAGE 8080") == true)
        #expect(board.entries.first?.matches("main prod") == false)
    }

    @Test func sameNamesDoNotImplySharedDirectories() {
        let a = item("a", 100, .running)
        let board = Board(entries: [a, item("b", 70, .idle), item("c", 80, .running, "/other/demo"),
                                    item("old", 200000, .done)], timestamp: now)
        #expect(board.sharing(a).map(\.id) == ["b"])
        #expect(board.sharing(item("x", 1, .running, "")).isEmpty)
    }

    @Test func oneSessionGroupsLinkedCheckoutsAndSearchesEveryLocation() throws {
        let session = Session(id: "multi", tool: "Codex", title: "Review", cwd: "/app", updated: now,
                              status: .done, branchHint: "earlier", locations: [
            .init(path: "/linked", source: .worktree),
            .init(path: "/app", source: .command),
            .init(path: "/api", source: .command),
            .init(path: "/other/api", source: .command),
            .init(path: "/linked/src", source: .change),
            .init(path: "/scratch", source: .command)
        ])
        let api = Workspace(root: "/linked", repo: "api", branch: "fix", ports: [3000],
                            isWorktree: true, repositoryID: "/api")
        let entry = Entry(session: session, contexts: [
            "/app": Workspace(root: "/app", repo: "app", branch: "next", ports: [9000]),
            "/api": Workspace(root: "/api", repo: "api", branch: "main"),
            "/linked": api, "/linked/src": api, "/other/api": Workspace(root: "/other/api", repo: "api"),
            "/scratch": Workspace(root: "/scratch/maybe", repo: "maybe", childCandidate: true)
        ], labels: ["/app": "UAT", "/linked": "QA"])
        #expect(entry.repositories.map { $0.map(\.id) } == [["/linked", "/api"], ["/app"], ["/other/api"]])
        #expect(entry.branch == "fix")
        #expect(!entry.branchChanged)
        #expect(entry.locations[0].branchHint == nil)
        #expect(entry.locations[1].branchChanged)
        #expect(entry.matches("fix QA app UAT 9000"))
        #expect(!entry.matches("maybe"))
        let shared = item("secondary", 30, .done, "/app")
        let board = Board(entries: [entry, shared], timestamp: now)
        #expect(board.sharing(entry, at: "/app").map(\.id) == [shared.id])
        #expect(board.sharing(entry, at: "/linked").isEmpty)
        let resources = Board.resources(for: board.recent, matching: "")
        #expect(resources.count == 4)
        #expect(resources.first { $0.id == "/app" }?.entries.count == 2)
        #expect(Board.resources(for: board.recent, matching: "UAT 9000").map(\.id) == ["/app"])
        #expect(Board.resources(for: board.recent, matching: "QA 9000").isEmpty)
    }

    @Test func launchAloneDoesNotCompeteWithAnAttachedRepository() {
        let session = Session(id: "a", tool: "Codex", title: "test", cwd: "/web", updated: now,
                              status: .done, branchHint: "dev", locations: [.init(path: "/server", source: .worktree)])
        var contexts = ["/web": Workspace(root: "/web", repo: "web", branch: "main")]
        #expect(Entry(session: session, contexts: contexts).name == "web")
        contexts["/server"] = Workspace(root: "/server", repo: "server")
        let entry = Entry(session: session, contexts: contexts, labels: ["/web": "TEST"])
        #expect(entry.locations.map(\.name) == ["server"])
        #expect(entry.branch == "—")
        #expect(entry.workspace.environment == nil)
        #expect(entry.session.cwd == "/web")
    }
}
