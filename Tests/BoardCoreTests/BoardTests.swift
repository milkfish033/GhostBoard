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
}
