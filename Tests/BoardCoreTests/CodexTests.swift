import Foundation
import SQLite3
import Testing
@testable import BoardCore

struct CodexTests {
    private let now = Date(timeIntervalSince1970: 1_900_000_000)

    /// Fixtures are local to each test. Never point the test writer at the real application data.
    private func fixture(wal: Bool = false, body: (URL, OpaquePointer) throws -> Void) throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("test # " + UUID().uuidString)
        let root = home.appendingPathComponent(".codex")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("sessions"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = root.appendingPathComponent("state_12.sqlite")
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        #expect(sqlite3_open(file.path, &handle) == SQLITE_OK)
        let db = try #require(handle)
        if wal { try sql("PRAGMA journal_mode=WAL", db) }
        try sql("""
          CREATE TABLE threads (
            id TEXT PRIMARY KEY, cwd TEXT DEFAULT '/tmp/fixture', title TEXT DEFAULT 'untitled',
            name TEXT, updated_at INTEGER DEFAULT 1900000000, archived INTEGER DEFAULT 0,
            rollout_path TEXT DEFAULT '', source TEXT DEFAULT 'vscode', thread_source TEXT DEFAULT 'user',
            agent_path TEXT, git_branch TEXT
          )
          """, db)
        try body(home, db)
    }

    private func sql(_ statement: String, _ db: OpaquePointer) throws {
        try #require(sqlite3_exec(db, statement, nil, nil, nil) == SQLITE_OK)
    }

    private func add(_ id: String, _ lines: String, _ home: URL, _ db: OpaquePointer) throws {
        let file = home.appendingPathComponent(".codex/sessions/\(id).jsonl")
        try Data(lines.utf8).write(to: file)
        try sql("INSERT INTO threads(id, rollout_path) VALUES ('\(id)','\(file.path.replacingOccurrences(of: "'", with: "''"))')", db)
    }

    @Test func indexWALAndExclusions() throws {
        try fixture(wal: true) { home, db in
            try sql("""
               INSERT INTO threads(id, archived) VALUES ('archived', 1);
               INSERT INTO threads(id, thread_source) VALUES ('internal','guardian_review'),('robot','automation');
               INSERT INTO threads(id, agent_path) VALUES ('child','/root/helper');
               INSERT INTO threads(id, source) VALUES ('sub','{"subagent":{}}');
               INSERT INTO threads(id, source, git_branch, name, title, updated_at)
                  VALUES ('a','cli','feature','Project A','discarded',1900000001);
               INSERT INTO threads(id, title) VALUES ('b','First line'||char(10)||'Private body');
               """, db)
            let records = CodexReader.read(home: home, limit: 20, now: now)
            #expect(records.map(\.id) == ["codex:a", "codex:b"])
            #expect(records.map(\.title) == ["Project A", "First line"])
            #expect(records.first?.branchHint == "feature")
            #expect(records.first?.status == .unknown)
            #expect(CodexReader.read(home: home, limit: 1, now: now).count == 1)
            #expect(CodexReader.read(home: home, limit: 0, now: now).isEmpty)
            #expect(sqlite3_total_changes(db) == 7)
        }
    }

    @Test func distinguishLatestTurnFromOlderAndIgnorePartialLines() throws {
        try fixture { home, db in
            let started = #"{"type":"event_msg","payload":{"type":"task_started","started_at":1899999990}}"#
            let done = #"{"type":"event_msg","payload":{"type":"task_complete","started_at":1899999985,"completed_at":1899999988}}"#
            try add("active", [done, started, "{partial"].joined(separator: "\n"), home, db)
            try add("done", [done, #"{"type":"event_msg","payload":{"type":"item_completed"}}"#].joined(separator: "\n"), home, db)
            try add("stopped", #"{"type":"event_msg","payload":{"type":"turn_aborted"}}"#, home, db)
            try add("pending", #"{"type":"response_item","payload":{"type":"function_call","name":"request_user_input"}}"#, home, db)
            try add("idle", #"{"timestamp":"2020-01-01T00:00:00.300Z","type":"event_msg","payload":{"type":"token_count"}}"#, home, db)
            let rows = CodexReader.read(home: home, limit: 8, now: now).sorted { $0.id < $1.id }
            try #require(rows.map(\.status) == [.running, .done, .idle, .waiting, .stopped])
            #expect(rows[0].started == now.addingTimeInterval(-10))
            #expect(rows[1].updated == now.addingTimeInterval(-12))
            #expect(rows[1].started == now.addingTimeInterval(-15))
        }
    }

    @Test func tailIsBoundedAndDoesNotFollowExternalSymlinks() throws {
        try fixture { home, db in
            let complete = #"{"type":"event_msg","payload":{"type":"task_complete"}}"#
            try add("large", complete + "\n" + String(repeating: "x", count: 79000), home, db)
            let outside = home.appendingPathComponent("other.jsonl")
            try Data(complete.utf8).write(to: outside)
            let link = home.appendingPathComponent(".codex/sessions/link.jsonl")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
            let path = link.path.replacingOccurrences(of: "'", with: "''")
            try sql("INSERT INTO threads(id,rollout_path) VALUES ('test','\(path)')", db)
            let rows = CodexReader.read(home: home, limit: 5, now: now)
            #expect(rows.map(\.status) == [.unknown, .unknown])
        }
    }

    @Test func missingIndexProducesNoDatabase() {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        #expect(CodexReader.read(home: home, limit: 1, now: now).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: home.path))
    }
}
