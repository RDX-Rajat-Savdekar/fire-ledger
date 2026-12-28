import Foundation
import SQLite3

public struct DatabaseError: Error, LocalizedError {
    public var message: String
    public var errorDescription: String? { "Phone storage: \(message)" }
}

/// A thin layer over the SQLite that ships with iOS. Used only inside `Store`, which keeps it to one thread at a time.
final class Database {
    enum Value { case int(Int), double(Double), text(String), blob(Data), null }

    struct Row {
        fileprivate var values: [String: Value]
        func int(_ name: String) -> Int? { if case .int(let v)? = values[name] { v } else { nil } }
        func text(_ name: String) -> String? { if case .text(let v)? = values[name] { v } else { nil } }
        func blob(_ name: String) -> Data? { if case .blob(let v)? = values[name] { v } else { nil } }
        func double(_ name: String) -> Double? {
            switch values[name] { case .double(let v)?: v; case .int(let v)?: Double(v); default: nil }
        }
    }

    private var handle: OpaquePointer?

    init(path: String) throws {
        guard sqlite3_open(path, &handle) == SQLITE_OK else { throw failure() }
        try run("PRAGMA journal_mode = WAL")
        try run("PRAGMA synchronous = FULL")  // a saved report must survive a dead battery
    }

    deinit { sqlite3_close(handle) }

    private func failure() -> DatabaseError { DatabaseError(message: String(cString: sqlite3_errmsg(handle))) }

    func script(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
    }

    @discardableResult
    func run(_ sql: String, _ arguments: Value...) throws -> [Row] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { throw failure() }
        defer { sqlite3_finalize(statement) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)  // SQLite makes its own copy of the bytes
        for (i, value) in arguments.enumerated() {
            let n = Int32(i + 1)
            let code = switch value {
            case .int(let v): sqlite3_bind_int64(statement, n, Int64(v))
            case .double(let v): sqlite3_bind_double(statement, n, v)
            case .text(let v): sqlite3_bind_text(statement, n, v, -1, copy)
            case .blob(let v): v.withUnsafeBytes { sqlite3_bind_blob64(statement, n, $0.baseAddress, UInt64($0.count), copy) }
            case .null: sqlite3_bind_null(statement, n)
            }
            guard code == SQLITE_OK else { throw failure() }
        }
        var rows: [Row] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return rows
            case SQLITE_ROW: rows.append(row(statement))
            default: throw failure()
            }
        }
    }

    private func row(_ statement: OpaquePointer?) -> Row {
        var values: [String: Value] = [:]
        for i in 0..<sqlite3_column_count(statement) {
            let value: Value = switch sqlite3_column_type(statement, i) {
            case SQLITE_INTEGER: .int(Int(sqlite3_column_int64(statement, i)))
            case SQLITE_FLOAT: .double(sqlite3_column_double(statement, i))
            case SQLITE_TEXT: .text(String(cString: sqlite3_column_text(statement, i)))
            case SQLITE_BLOB: .blob(Data(bytes: sqlite3_column_blob(statement, i), count: Int(sqlite3_column_bytes(statement, i))))
            default: .null
            }
            values[String(cString: sqlite3_column_name(statement, i))] = value
        }
        return Row(values: values)
    }

    /// All of `body` is saved, or none of it.
    func transaction<T>(_ body: () throws -> T) throws -> T {
        try run("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try run("COMMIT")
            return result
        } catch {
            _ = try? run("ROLLBACK")
            throw error
        }
    }
}
