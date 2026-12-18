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

    @Test func attachmentAndExecutionEvidenceAreScopedToTheThread() throws {
        try fixture(wal: true) { home, db in
            try sql("""
                CREATE TABLE thread_attachments(thread_id TEXT, attachment_type TEXT, payload TEXT, created_at INT);
                INSERT INTO thread_attachments VALUES
                ('a','worktree','{"hostId":"local","root":"/linked/api"}', 1),
                ('a','worktree','{"hostId":"remote","root":"/wrong/remote"}', 2),
                ('a','browser_preview','{"root":"/wrong/browser"}', 3),
                ('b','worktree','{"workspaceRoot":"/different"}', 4);
                INSERT INTO threads(id) VALUES ('b');
                """, db)
            let events = [
                #"{"type":"event_msg","payload":{"type":"item_completed","item":{"type":"CommandExecution","cwd":"file:///work/web%20app","status":"completed","exit_code":0}}}"#,
                #"{"type":"event_msg","payload":{"type":"item_completed","item":{"type":"CommandExecution","cwd":"/api","status":"failed","exit_code":1}}}"#,
                #"{"type":"event_msg","payload":{"type":"item_completed","item":{"type":"CommandExecution","cwd":"/wrong/cancelled","status":"declined"}}}"#,
                #"{"type":"event_msg","payload":{"type":"item_completed","item":{"type":"CommandExecution","cwd":"file://foreign/work","status":"completed"}}}"#,
                #"{"type":"event_msg","payload":{"type":"item_completed","item":{"type":"FileChange","status":"failed","changes":{"/wrong/failure/file":{}}}}}"#,
                #"{"type":"event_msg","payload":{"type":"item_completed","item":{"type":"FileChange","status":"completed","changes":{"/api/src/file":{"type":"update","move_path":"/lib/file"}}}}}"#,
                #"{"type":"response_item","payload":{"type":"item_completed","item":{"type":"CommandExecution","cwd":"/wrong/echo","status":"completed"}}}"#,
                String(repeating: "x", count: 2_200_000),
                #"{"type":"event_msg","payload":{"type":"task_complete"}}"#
            ]
            try add("a", events.joined(separator: "\n"), home, db)
            let items = CodexReader.read(home: home, limit: 10, now: now)
            let a = try #require(items.first { $0.id == "codex:a" })
            #expect(a.status == .done)
            #expect(a.locations == [
                SessionPath(path: "/linked/api", source: .worktree),
                SessionPath(path: "/api/src", source: .change), SessionPath(path: "/lib", source: .change),
                SessionPath(path: "/api", source: .command), SessionPath(path: "/work/web app", source: .command)
            ])
            #expect(items.first { $0.id == "codex:b" }?.locations == [SessionPath(path: "/different", source: .worktree)])
        }
    }

    @Test func literalCommandTargetsAreNotInferredFromOutputOrArbitraryText() throws {
        try fixture { home, db in
            let lines = [
                #"{"type":"event_msg","payload":{"type":"exec_command_end","cwd":"/start","command":["/bin/zsh","-lc","git -C '/work/web app' status"],"exit_code":0}}"#,
                #"{"type":"event_msg","payload":{"type":"exec_command_end","cwd":"/start","command":["git","-C","/api","diff"],"exit_code":0}}"#,
                #"{"type":"event_msg","payload":{"type":"exec_command_end","cwd":"/start","command":["/bin/bash","-c","cd rules && pwd"],"exit_code":0}}"#,
                #"{"type":"event_msg","payload":{"type":"exec_command_end","cwd":"/start","command":["/bin/zsh","-lc","echo 'cd /wrong'"],"aggregated_output":"git -C /wrong status","exit_code":0}}"#,
                #"{"type":"event_msg","payload":{"type":"exec_command_end","cwd":"/start","command":["/bin/zsh","-lc","cd $TARGET && pwd"],"exit_code":0}}"#,
                #"{"type":"event_msg","payload":{"type":"patch_apply_end","success":true,"changes":{"tests/test.swift":{"type":"add"}}}}"#
            ]
            try add("a", lines.joined(separator: "\n"), home, db)
            let entry = try #require(CodexReader.read(home: home, limit: 1, now: now).first)
            #expect(entry.locations.map(\.path) == ["/tmp/fixture/tests", "/start", "/start/rules", "/api", "/work/web app"])
        }
    }

    @Test func incrementalReadHandlesSplitEventsTruncationAndReplacement() throws {
        try fixture { home, db in
            let line = #"{"type":"event_msg","payload":{"type":"exec_command_end","cwd":"/one","exit_code":0}}"#
            let two = line.replacingOccurrences(of: "/one", with: "/two")
            let prefix = String(repeating: " ", count: 256 * 1024 - 30) + "\n"
            try add("a", prefix + line + "\n" + two.dropLast(5), home, db)
            let file = home.appendingPathComponent(".codex/sessions/a.jsonl")
            var index = CodexWorkspaceIndex()
            func paths() -> [String] {
                CodexReader.read(home: home, limit: 1, now: now, index: &index).first?.locations.map(\.path) ?? []
            }
            #expect(paths() == ["/one"])
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(two.suffix(5).utf8))
            #expect(paths() == ["/two", "/one"])
            #expect(paths() == ["/two", "/one"])
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: Data(line.utf8))
            #expect(paths() == ["/one"])
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: Data((two + "\n" + two).utf8))
            #expect(paths() == ["/two"])
            try Data(line.utf8).write(to: file, options: .atomic)
            #expect(paths() == ["/one"])
        }
    }
}
