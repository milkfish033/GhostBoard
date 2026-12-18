import Darwin
import Foundation
import SQLite3

/// Reads Codex's local thread index, including CLI threads. No connection to the app server.
public enum CodexReader {
    private struct ThreadRow {
        let id: String
        let name: String
        let path: String
        let cwd: String
        let branch: String?
        let updated: Date
        let attachments: [SessionPath]
    }

    public static func read(home: URL, limit: Int, now: Date) -> [Session] {
        var index = CodexWorkspaceIndex()
        return read(home: home, limit: limit, now: now, index: &index)
    }

    public static func read(home: URL, limit: Int, now: Date, index: inout CodexWorkspaceIndex) -> [Session] {
        guard limit > 0 else { return [] }
        var root = home.appendingPathComponent(".codex", isDirectory: true)
        if home.standardizedFileURL.path == NSHomeDirectory(),
           let custom = ProcessInfo.processInfo.environment["CODEX_HOME"], custom.hasPrefix("/") {
            root = URL(fileURLWithPath: custom, isDirectory: true)
        }
        // Ignore unrelated databases. Select by numeric schema version, not by string order.
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: root.path),
              let latest = files.compactMap({ file -> Int? in
                  guard file.hasPrefix("state_"), file.hasSuffix(".sqlite") else { return nil }
                  return Int(file.dropFirst(6).dropLast(7))
              }).max() else { return [] }
        let database = root.appendingPathComponent("state_\(latest).sqlite")
        let directory = root.appendingPathComponent("sessions").resolvingSymlinksInPath().path + "/"
        // Release the read transaction before doing filesystem work.
        let threads = rows(in: database, limit: limit)
        index.retain(Set(threads.map(\.id)))
        return threads.map { row in
            var state = State(status: .unknown, updated: row.updated)
            var locations = row.attachments
            if let handle = openLog(row.path, inside: directory) {
                defer { try? handle.close() }
                state = activity(for: row, handle: handle, now: now)
                locations += index.paths(for: row.id, cwd: row.cwd, handle: handle)
            }
            return Session(id: "codex:" + row.id, tool: "Codex", title: row.name, cwd: row.cwd,
                           updated: state.updated, status: state.status, started: state.started,
                           branchHint: row.branch, locations: locations)
        }
    }

    private static func openLog(_ path: String, inside directory: String) -> FileHandle? {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        let file = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard file.path.hasPrefix(directory) else { return nil }
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return handle
    }

    private static func rows(in file: URL, limit: Int) -> [ThreadRow] {
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        // A live WAL must be consulted, but don't let SQLite create missing sidecars.
        let wal = FileManager.default.fileExists(atPath: file.path + "-wal")
        if wal && !FileManager.default.fileExists(atPath: file.path + "-shm") { return [] }
        let location = file.absoluteString + (wal ? "?mode=ro" : "?mode=ro&immutable=1")
        guard sqlite3_open_v2(location, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK,
              let db = handle, sqlite3_db_readonly(db, "main") == 1 else { return [] }
        sqlite3_busy_timeout(db, 60)
        var info: OpaquePointer?
        defer { sqlite3_finalize(info) }
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(threads)", -1, &info, nil) == SQLITE_OK else { return [] }
        var columns = Set<String>()
        while sqlite3_step(info) == SQLITE_ROW {
            if let column = sqlite3_column_text(info, 1) { columns.insert(String(cString: column)) }
        }
        guard columns.isSuperset(of: ["id", "updated_at", "cwd", "archived", "rollout_path"]) else { return [] }
        // Column expressions are developer-controlled constants, not strings from the database.
        let label = columns.contains("name") ? "nullif(trim(name),'')" : "NULL"
        let fallback = columns.contains("title") ? "substr(title,1,80)" : "NULL"
        let branch = columns.contains("git_branch") ? "git_branch" : "NULL"
        var filters = ["archived = 0"]
        if columns.contains("source") { filters.append("coalesce(source,'') NOT LIKE '%subagent%'") }
        if columns.contains("thread_source") {
            filters.append("coalesce(thread_source,'') NOT IN ('subagent','guardian_review','automation')")
        }
        if columns.contains("agent_path") { filters.append("coalesce(agent_path,'') = ''") }
        let sql = """
        SELECT id, substr(coalesce(\(label),\(fallback),''),1,80), cwd, rollout_path, \(branch), updated_at
        FROM threads WHERE \(filters.joined(separator: " AND "))
        ORDER BY updated_at DESC, id DESC LIMIT ?
        """
        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK else { return [] }
        sqlite3_bind_int64(query, 1, Int64(limit))
        // Older Codex schemas have no attachments. A failed prepare leaves the main query usable.
        var attachments: OpaquePointer?
        defer { sqlite3_finalize(attachments) }
        let worktrees = """
        SELECT payload FROM thread_attachments
        WHERE thread_id = ? AND attachment_type = 'worktree' AND length(payload) <= 65536
        ORDER BY created_at DESC
        """
        sqlite3_prepare_v2(db, worktrees, -1, &attachments, nil)
        struct Attachment: Decodable { let hostId, root, workspaceRoot: String? }
        func paths() -> [SessionPath] {
            guard let attachments else { return [] }
            sqlite3_reset(attachments)
            sqlite3_bind_value(attachments, 1, sqlite3_column_value(query, 0))
            var result: [SessionPath] = []
            while sqlite3_step(attachments) == SQLITE_ROW {
                guard let bytes = sqlite3_column_blob(attachments, 0) else { continue }
                let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(attachments, 0)))
                guard let item = try? JSONDecoder().decode(Attachment.self, from: data),
                      item.hostId == nil || item.hostId == "local",
                      let path = localPath(item.root ?? item.workspaceRoot) else { continue }
                result.append(SessionPath(path: path, source: .worktree))
            }
            return result
        }
        func text(_ index: Int32) -> String {
            guard let value = sqlite3_column_text(query, index) else { return "" }
            return String(cString: value)
        }
        var results = [ThreadRow]()
        while sqlite3_step(query) == SQLITE_ROW {
            let title = text(1).trimmingCharacters(in: .whitespacesAndNewlines).prefix { !$0.isNewline }
            let name = title.isEmpty || title.hasPrefix("<") ? "未命名会话"
                : String(title.prefix(48)) + (title.count > 48 ? "…" : "")
            let branchName = text(4)
            results.append(ThreadRow(id: text(0), name: name, path: text(3), cwd: text(2),
                                     branch: branchName.isEmpty ? nil : branchName,
                                     updated: Date(timeIntervalSince1970: sqlite3_column_double(query, 5)),
                                     attachments: paths()))
        }
        return results
    }

    private struct State {
        let status: Activity
        let updated: Date
        var started: Date?
    }

    // Decode structural fields only; no prompt, tool arguments, or tool output.
    private struct Record: Decodable {
        struct Payload: Decodable {
            let type: String
            let started_at: Double?
            let completed_at: Double?
            let name: String?
        }
        let timestamp: String?
        let type: String
        let payload: Payload

        var time: Date? {
            guard let timestamp else { return nil }
            return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(timestamp))
                ?? (try? Date.ISO8601FormatStyle().parse(timestamp))
        }
    }

    private static func activity(for row: ThreadRow, handle: FileHandle, now: Date) -> State {
        let unknown = State(status: .unknown, updated: row.updated)
        let bound = 64 * 1024
        guard let size = try? handle.seekToEnd() else { return unknown }
        let offset = size - min(size, UInt64(bound))
        guard (try? handle.seek(toOffset: offset)) != nil,
              let data = try? handle.read(upToCount: bound) else { return unknown }

        // Read last complete records backwards. Ignore late metadata and background tool
        // completions after task_complete. A fresh task_started is a hard turn boundary.
        let decoder = JSONDecoder()
        let newline = Data([10])
        var end = data.endIndex
        var seen: Date?
        var pending = false
        var started: Date?
        while end > 0 {
            let separator = data.range(of: newline, options: .backwards, in: 0..<end)
            if separator == nil && offset > 0 { break } // possibly partial first line
            let line = (separator?.upperBound ?? 0)..<end
            end = separator?.lowerBound ?? 0
            guard !line.isEmpty, let record = try? decoder.decode(Record.self, from: data[line]) else { continue }
            let payload = record.payload
            if record.type == "response_item" {
                if seen == nil && ["function_call", "custom_tool_call", "function_call_output",
                                   "custom_tool_call_output", "reasoning"].contains(payload.type) {
                    pending = payload.type == "function_call" && payload.name == "request_user_input"
                    seen = record.time ?? row.updated
                }
                continue
            }
            guard record.type == "event_msg" else { continue }
            switch payload.type {
            case "task_complete", "turn_complete", "turn_aborted", "task_aborted":
                let done = payload.type.hasSuffix("_complete")
                return State(status: done ? .done : .stopped,
                             updated: payload.completed_at.map(Date.init(timeIntervalSince1970:)) ?? record.time ?? row.updated,
                             started: payload.started_at.map(Date.init(timeIntervalSince1970:)))
            case "task_started", "turn_started":
                started = payload.started_at.map(Date.init(timeIntervalSince1970:)) ?? record.time
                seen = seen ?? record.time ?? started ?? row.updated
            case "request_user_input", "exec_approval_request", "apply_patch_approval_request":
                if seen == nil {
                    pending = true
                    seen = record.time ?? row.updated
                }
                continue
            case "item_completed", "token_count", "agent_message", "user_message":
                seen = seen ?? record.time ?? row.updated
                continue
            default: continue
            }
            break
        }
        guard let seen else { return unknown }
        // Silence is not evidence of success or failure. An old unfinished turn is idle.
        let active = now.timeIntervalSince(seen) <= 600
        return State(status: active ? (pending ? .waiting : .running) : .idle,
                     updated: seen, started: started)
    }
}
