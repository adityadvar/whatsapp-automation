// Minimal SQLite wrapper. Only ever used on the snapshot copy.

import Foundation
import SQLite3

struct Row {
    let stmt: OpaquePointer

    func text(_ i: Int32) -> String? {
        guard let p = sqlite3_column_text(stmt, i) else { return nil }
        // Length-based decoding keeps text that contains a NUL byte intact.
        let n = Int(sqlite3_column_bytes(stmt, i))
        return String(decoding: UnsafeBufferPointer(start: p, count: n), as: UTF8.self)
    }
    func int(_ i: Int32) -> Int64 { sqlite3_column_int64(stmt, i) }
    func double(_ i: Int32) -> Double { sqlite3_column_double(stmt, i) }
    func isNull(_ i: Int32) -> Bool { sqlite3_column_type(stmt, i) == SQLITE_NULL }
}

final class DB {
    private var handle: OpaquePointer?

    init(path: String) throws {
        // Read-write on the copy so SQLite can replay the copied log; the
        // query_only pragma then blocks any change to the data itself.
        if sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE, nil) != SQLITE_OK {
            throw Failure(code: 1, stage: "open", message: lastError) // deinit closes the handle
        }
        try exec("PRAGMA query_only=ON")
    }

    deinit { sqlite3_close(handle) }

    private var lastError: String { String(cString: sqlite3_errmsg(handle)) }

    func exec(_ sql: String) throws {
        if sqlite3_exec(handle, sql, nil, nil, nil) != SQLITE_OK {
            throw Failure(code: 1, stage: "query", message: lastError)
        }
    }

    func query(_ sql: String, _ binds: [Any] = [], _ body: (Row) -> Void = { _ in }) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw Failure(code: 1, stage: "query", message: lastError)
        }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, value) in binds.enumerated() {
            let n = Int32(i + 1)
            switch value {
            case let v as String: sqlite3_bind_text(stmt, n, v, -1, transient)
            case let v as Double: sqlite3_bind_double(stmt, n, v)
            case let v as Int64: sqlite3_bind_int64(stmt, n, v)
            case let v as Int: sqlite3_bind_int64(stmt, n, Int64(v))
            default: sqlite3_bind_null(stmt, n)
            }
        }
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW { body(Row(stmt: stmt)); continue }
            if rc == SQLITE_DONE { return }
            throw Failure(code: 1, stage: "query", message: lastError)
        }
    }

    func scalarText(_ sql: String) throws -> String? {
        var out: String?
        try query(sql) { if out == nil { out = $0.text(0) } }
        return out
    }

    func columns(_ table: String, schema: String = "main") throws -> Set<String> {
        var out = Set<String>()
        try query("PRAGMA \(schema).table_info(\(table))") { if let c = $0.text(1) { out.insert(c) } }
        return out
    }

    /// Attaches an optional sibling database. Returns false, leaving it
    /// detached, if it cannot be opened or fails its integrity check.
    func attachOptional(_ path: String, as schema: String) -> Bool {
        do {
            try query("ATTACH DATABASE ? AS \(schema)", [path])
        } catch {
            return false
        }
        if (try? scalarText("PRAGMA \(schema).quick_check")) == "ok" { return true }
        try? exec("DETACH DATABASE \(schema)")
        return false
    }

    /// Fails with a message naming exactly what is missing, so a WhatsApp
    /// update that changes the schema stops the export instead of corrupting it.
    func require(_ needed: [String: [String]]) throws {
        var missing: [String] = []
        for (table, cols) in needed.sorted(by: { $0.key < $1.key }) {
            let have = try columns(table)
            if have.isEmpty { missing.append(table); continue }
            missing += cols.filter { !have.contains($0) }.map { "\(table).\($0)" }
        }
        if !missing.isEmpty {
            throw Failure(code: 13, stage: "schema",
                          message: "WhatsApp database changed; missing: " + missing.joined(separator: ", "))
        }
    }
}
