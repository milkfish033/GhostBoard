import Foundation
import SQLite3
import Testing
@testable import BoardCore

struct OtherReaderTests {
    private let id = "12345678-1234-4321-9234-123456789abc"
    private let now = Date(timeIntervalSince1970: 1_900_000_000)

    private func temporaryHome(_ body: (URL) throws -> Void) throws {
        // SQLite NOFOLLOW also rejects the /var -> /private/var symlink on macOS.
        let path = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(path) }
        let home = URL(fileURLWithPath: String(cString: path)).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try body(home)
    }

    private func write(_ text: String, to path: URL) throws {
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: path)
    }

    private func createIndex(at file: URL, key: String, json: String) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        try #require(sqlite3_open(file.path, &db) == SQLITE_OK)
        let sql = """
        CREATE TABLE ItemTable (key TEXT PRIMARY KEY, value BLOB);
        INSERT INTO ItemTable VALUES ('\(key)', '\(json)');
        """
        try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    }

    @Test func claudeUsesMetadataAndSkipsNestedLogs() throws {
        try temporaryHome { home in
            let dir = home.appendingPathComponent(".claude/projects/a")
            let file = dir.appendingPathComponent("\(id).jsonl")
            let input = """
            {"type":"user","cwd":"/work/a","gitBranch":"trunk","message":{"content":"synthetic prompt"}}
            {"type":"custom-title","customTitle":"Review layout\\nextra line"}
            {"type":"assistant","message":{"stop_reason":"end_turn"}}
            {"type":"relocated","relocatedCwd":"/work/b"}
            """
            try write(input, to: file)
            try write(input, to: dir.appendingPathComponent("\(id)/subagents/agent-child.jsonl"))
            try write(input, to: dir.appendingPathComponent("agent-foo.jsonl"))
            try write(#"{"type":"user","isSidechain":true}"#, to: dir.appendingPathComponent("\(UUID()).jsonl"))
            try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("\(UUID()).jsonl"),
                                                      withDestinationURL: file)
            let sessions = OtherReaders.read(home: home, limit: 10, now: now)
            try #require(sessions.count == 1)
            let item = sessions[0]
            #expect(item.id == "claude:" + id)
            #expect(item.title == "Review layout")
            #expect(item.branchHint == nil)
            #expect(item.cwd == "/work/b")
            #expect(item.locations == [SessionPath(path: "/work/a", source: .directory)])
            #expect(item.status == .done)
            #expect(try String(contentsOf: file, encoding: .utf8) == input)
            #expect(OtherReaders.read(home: home, limit: 0, now: now).isEmpty)
        }
    }

    @Test func claudeDirectoriesStayScopedToTheSessionAndBranch() throws {
        try temporaryHome { home in
            let file = home.appendingPathComponent(".claude/projects/a/\(id).jsonl")
            let start = """
            {"type":"user","cwd":"/work/api","gitBranch":"backend"}
            {"type":"assistant","cwd":"/work/web","gitBranch":"frontend"}
            """
            let end = """
            {"type":"relocated","cwd":"/work/stale","relocatedCwd":"/work/lib","gitBranch":"stale"}
            {"type":"user","cwd":"/work/web"}
            {"type":"user","cwd":"/work/child","isSidechain":true}
            {"type":"user","cwd":"/work/unrelated","sessionId":"\(UUID())"}
            {"type":"user","cwd":"relative"}
            {"type":"assistant","cwd":"/work/api","message":{"stop_reason":"end_turn"}}
            """
            try write(start + "\n" + String(repeating: "x", count: 95000) + "\n" + end, to: file)
            let item = try #require(OtherReaders.read(home: home, limit: 1, now: now).first)
            #expect(item.cwd == "/work/api")
            #expect(item.branchHint == "backend")
            #expect(item.locations.map(\.path) == ["/work/web", "/work/lib"])
            #expect(item.status == .done)
        }
    }

    @Test func claudeIncompleteTurnAndBoundedReads() throws {
        try temporaryHome { home in
            let file = home.appendingPathComponent(".claude/projects/a/\(id).jsonl")
            let start = """
            {"type":"user","message":{"content":"synthetic prompt"}}
            {"type":"assistant","message":{"stop_reason":"end_turn"}}
            """
            try write(start + "\n" + String(repeating: "x", count: 95000) + "\n", to: file)
            let item = try #require(OtherReaders.read(home: home, limit: 2, now: now).first)
            #expect(item.status == .unknown)
            #expect(!item.title.contains("synthetic"))
            try write(start + "\n" + #"{"type":"user"}"#, to: file)
            #expect(OtherReaders.read(home: home, limit: 2, now: now).first?.status == .unknown)
            try write(start + "\n" + #"{"type":"assistant","isApiErrorMessage":true}"#, to: file)
            #expect(OtherReaders.read(home: home, limit: 2, now: now).first?.status == .stopped)
        }
    }

    @Test func cursorReadsHeaderAndLastEventOnly() throws {
        try temporaryHome { home in
            let db = home.appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
            let log = home.appendingPathComponent(".cursor/projects/a/agent-transcripts/\(id)/\(id).jsonl")
            let json = """
            {"allComposers":[
            {"composerId":"\(id)","name":"Fix buttons","lastUpdatedAt":1899999999000,
              "workspaceIdentifier":{"uri":{"scheme":"file","fsPath":"/work/a"}}},
            {"composerId":"\(UUID())","name":"draft","isDraft":true,"createdAt":1899999999000},
            {"composerId":"\(UUID())","name":"archived","isArchived":true,"createdAt":1899999999000},
            {"composerId":"\(UUID())","name":"child","subagentInfo":{},"createdAt":1899999999000}
            ]}
            """
            try createIndex(at: db, key: "composer.composerHeaders", json: json)
            let before = try Data(contentsOf: db)
            try write(#"{"type":"turn_ended","status":"success"}"#, to: log)
            let sessions = OtherReaders.read(home: home, limit: 8, now: now)
            try #require(sessions.count == 1)
            let item = sessions[0]
            #expect(item.id == "cursor:" + id)
            #expect(item.status == .done)
            #expect(item.title == "Fix buttons")
            #expect(item.cwd == "/work/a")
            try write(#"{"type":"turn_ended","status":"error"}"#, to: log)
            #expect(OtherReaders.read(home: home, limit: 1, now: now).first?.status == .stopped)
            try write(#"{"role":"user","message":{"content":[]}}"#, to: log)
            #expect(OtherReaders.read(home: home, limit: 1, now: now).first?.status == .unknown)
            #expect(try Data(contentsOf: db) == before)
            #expect(try FileManager.default.contentsOfDirectory(atPath: db.deletingLastPathComponent().path) == ["state.vscdb"])
        }
    }

    @Test func cursorLegacyWorkspaceAndPerToolLimit() throws {
        try temporaryHome { home in
            let folder = home.appendingPathComponent("Library/Application Support/Cursor/User/workspaceStorage/a")
            let json = """
            {"allComposers":[{"composerId":"\(id)","name":"Review","lastUpdatedAt":1899999999000,
              "hasBlockingPendingActions":true}]}
            """
            try createIndex(at: folder.appendingPathComponent("state.vscdb"), key: "composer.composerData", json: json)
            try write(#"{"folder":"file:///work/my%20app"}"#, to: folder.appendingPathComponent("workspace.json"))
            try write(#"{"type":"user","cwd":"/tmp/a"}"#, to: home.appendingPathComponent(".claude/projects/a/\(id).jsonl"))
            let sessions = OtherReaders.read(home: home, limit: 1, now: now)
            #expect(sessions.count == 2)
            let cursor = try #require(sessions.first { $0.tool == "Cursor" })
            #expect(cursor.cwd == "/work/my app")
            #expect(cursor.status == .waiting)
            #expect(OtherReaders.read(home: home, limit: 1, now: now.addingTimeInterval(90000))
                .first { $0.tool == "Cursor" }?.status == .unknown)
        }
    }

    @Test func cursorReadsLiveWALWithoutCreatingMissingSidecars() throws {
        try temporaryHome { home in
            let file = home.appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
            try createIndex(at: file, key: "composer.composerHeaders", json: #"{"allComposers":[]}"#)
            var writer: OpaquePointer?
            defer { sqlite3_close(writer) }
            try #require(sqlite3_open(file.path, &writer) == SQLITE_OK)
            let sql = """
            PRAGMA journal_mode=WAL;
            UPDATE ItemTable SET value='{"allComposers":[{"composerId":"\(id)","name":"Pending",
                "lastUpdatedAt":1899999999000,"hasBlockingPendingActions":true}]}';
            """
            try #require(sqlite3_exec(writer, sql, nil, nil, nil) == SQLITE_OK)
            let entry = try #require(OtherReaders.read(home: home, limit: 5, now: now).first)
            #expect(entry.status == .waiting)
            #expect(entry.cwd.isEmpty)
            try #require(sqlite3_close(writer) == SQLITE_OK)
            writer = nil
            let dir = file.deletingLastPathComponent()
            let before = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
            #expect(OtherReaders.read(home: home, limit: 5, now: now).first?.id == entry.id)
            #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == before)
        }
    }

    @Test func cursorMergesLocalWorkspacesForTheSameComposer() throws {
        try temporaryHome { home in
            let storage = home.appendingPathComponent("Library/Application Support/Cursor/User/workspaceStorage")
            for (index, folder) in ["web", "api", "web", "lib"].enumerated() {
                let dir = storage.appendingPathComponent(String(index))
                let json = """
                {"allComposers":[{"composerId":"\(id)","name":"Review \(folder)",
                 "lastUpdatedAt":\(1_899_999_996_000 + index * 1000)}]}
                """
                try createIndex(at: dir.appendingPathComponent("state.vscdb"), key: "composer.composerData", json: json)
                try write(#"{"folder":"file:///work/\#(folder)"}"#, to: dir.appendingPathComponent("workspace.json"))
            }
            let sessions = OtherReaders.read(home: home, limit: 10, now: now)
            try #require(sessions.count == 1)
            #expect(sessions[0].title == "Review lib")
            #expect(sessions[0].cwd == "/work/lib")
            #expect(sessions[0].locations.map(\.path) == ["/work/web", "/work/api"])
        }
    }
}
