import Foundation
import OSLog
import SQLite3

/// A thin layer over the SQLite that comes with macOS. Statements are prepared once and kept.
/// Trouble is written to the system's log, and a query that fails finds nothing.
package final class Database {
    package struct Failure: Error, CustomStringConvertible { package let description: String }

    /// What can stand in for a `?`.
    package enum Value: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral {
        case text(String)
        case whole(Int)
        case number(Double)
        case bytes([Int8])
        package init(stringLiteral value: String) { self = .text(value) }
        package init(integerLiteral value: Int) { self = .whole(value) }
    }

    /// One line of an answer. Valid only while it is being read.
    package struct Row: ~Copyable {
        fileprivate let statement: OpaquePointer
        package func text(_ n: Int32) -> String { sqlite3_column_text(statement, n).map { String(cString: $0) } ?? "" }
        package func whole(_ n: Int32) -> Int { Int(sqlite3_column_int64(statement, n)) }
        package func number(_ n: Int32) -> Double { sqlite3_column_double(statement, n) }
        package func bytes(_ n: Int32) -> UnsafeRawBufferPointer {
            UnsafeRawBufferPointer(start: sqlite3_column_blob(statement, n), count: Int(sqlite3_column_bytes(statement, n)))
        }
    }

    private static let log = Logger(subsystem: "Tern", category: "database")
    private static let copied = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private let handle: OpaquePointer
    private var statements: [String: OpaquePointer] = [:]

    /// Without a file everything stays in memory.
    package init(file: URL?) throws {
        handle = try Self.open(file?.path ?? ":memory:", SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
    }

    /// Reads a file that another program may have open, without touching it.
    package init(reading file: URL) throws {
        handle = try Self.open(file.absoluteString + "?immutable=1", SQLITE_OPEN_READONLY | SQLITE_OPEN_URI)
    }

    /// Copies a SQLite database (and its `-wal`/`-shm` sidecars when present) into a private temporary folder
    /// so live browser databases (Chrome, Safari, Arc) are read consistently including recent uncheckpointed writes.
    package static func withReadableCopy<T>(of file: URL, _ body: (Database) throws -> T) throws -> T {
        let fm = FileManager.default
        let wal = URL(filePath: file.path + "-wal")
        guard fm.isReadableFile(atPath: wal.path) else {
            return try body(Database(reading: file))
        }
        let dir = fm.temporaryDirectory.appending(path: "tern-db-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let dest = dir.appending(path: file.lastPathComponent)
        try fm.copyItem(at: file, to: dest)
        for suffix in ["-wal", "-shm"] {
            let side = URL(filePath: file.path + suffix)
            if fm.isReadableFile(atPath: side.path) {
                try? fm.copyItem(at: side, to: URL(filePath: dest.path + suffix))
            }
        }
        let db = try Database(file: dest)
        return try body(db)
    }

    deinit {
        for statement in statements.values { sqlite3_finalize(statement) }
        sqlite3_close_v2(handle)
    }

    private static func open(_ place: String, _ flags: Int32) throws -> OpaquePointer {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(place, &handle, flags, nil) == SQLITE_OK, let handle else {
            defer { sqlite3_close(handle) }
            throw Failure(description: handle.map { String(cString: sqlite3_errmsg($0)) } ?? "out of memory")
        }
        return handle
    }

    /// Carries out one or more commands that take no values.
    package func execute(_ commands: String) throws {
        guard sqlite3_exec(handle, commands, nil, nil, nil) == SQLITE_OK else { throw Failure(description: String(cString: sqlite3_errmsg(handle))) }
    }

    package func run(_ command: String, _ values: Value...) {
        step(command, values) { _ in }
    }

    package func rows<T>(_ query: String, _ values: Value..., read: (borrowing Row) -> T) -> [T] {
        rows(query, values, read: read)
    }

    package func rows<T>(_ query: String, _ values: [Value], read: (borrowing Row) -> T) -> [T] {
        var all: [T] = []
        step(query, values) { all.append(read($0)) }
        return all
    }

    package func first<T>(_ query: String, _ values: Value..., read: (borrowing Row) -> T) -> T? {
        var found: T?
        step(query, values) { if found == nil { found = read($0) } }
        return found
    }

    package func each(_ query: String, _ values: Value..., read: (borrowing Row) -> Void) {
        step(query, values, read)
    }

    /// Makes many changes at once, which is far quicker than one by one.
    package func together(_ changes: () -> Void) {
        run("BEGIN")
        changes()
        run("COMMIT")
    }

    private func step(_ command: String, _ values: [Value], _ read: (borrowing Row) -> Void) {
        guard let statement = prepared(command) else { return complain(about: command) }
        defer {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
        }
        for (n, value) in zip(Int32(1)..., values) {
            switch value {
            case .text(let v): sqlite3_bind_text(statement, n, v, -1, Self.copied)
            case .whole(let v): sqlite3_bind_int64(statement, n, Int64(v))
            case .number(let v): sqlite3_bind_double(statement, n, v)
            case .bytes(let v): _ = v.withUnsafeBytes { sqlite3_bind_blob(statement, n, $0.baseAddress, Int32($0.count), Self.copied) }
            }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: read(Row(statement: statement))
            case SQLITE_DONE: return
            default: return complain(about: command)
            }
        }
    }

    private func prepared(_ command: String) -> OpaquePointer? {
        if let known = statements[command] { return known }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v3(handle, command, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &statement, nil) == SQLITE_OK else { return nil }
        statements[command] = statement
        return statement
    }

    private func complain(about command: String) {
        Self.log.error("\(String(cString: sqlite3_errmsg(self.handle)), privacy: .public) in \(command, privacy: .public)")
    }
}
