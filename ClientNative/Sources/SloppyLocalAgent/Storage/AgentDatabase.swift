import Foundation
import CSQLite3

/// Confined to a LocalLibrary actor. A pending operation lives in the same row as its local edit.
final class AgentDatabase {
    private let handle: OpaquePointer

    init(url: URL) throws {
        var connection: OpaquePointer?
        let result = sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard result == SQLITE_OK, let connection else {
            sqlite3_close(connection)
            throw LocalFailure.storage
        }
        handle = connection
        sqlite3_busy_timeout(handle, 3000)
        try execute("""
            CREATE TABLE IF NOT EXISTS items (id TEXT PRIMARY KEY, payload BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS progress (id INTEGER PRIMARY KEY CHECK(id=1), payload BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS drafts (id TEXT PRIMARY KEY, payload BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS imports (id TEXT PRIMARY KEY, payload BLOB NOT NULL);
            PRAGMA secure_delete=ON;
            """)
    }

    deinit { sqlite3_close(handle) }

    func transaction<T>(_ block: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try block()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func records() throws -> [LocalRecord] {
        try rows("SELECT payload FROM items ORDER BY rowid")
    }

    func record(_ id: UUID) throws -> LocalRecord? {
        let matches: [LocalRecord] = try rows("SELECT payload FROM items WHERE id=?", id: id.uuidString)
        return matches.first
    }

    func save(_ record: LocalRecord) throws {
        try store(record, sql: "INSERT OR REPLACE INTO items(payload,id) VALUES (?,?)", id: record.id.uuidString)
    }

    func progress() throws -> LocalProgress {
        let matches: [LocalProgress] = try rows("SELECT payload FROM progress WHERE id=1")
        return matches.first ?? LocalProgress()
    }

    func save(_ progress: LocalProgress) throws {
        try store(progress, sql: "INSERT OR REPLACE INTO progress(payload,id) VALUES (?,1)")
    }

    func draft(id: String) throws -> String {
        let matches: [String] = try rows("SELECT payload FROM drafts WHERE id=?", id: id)
        return matches.first ?? ""
    }

    func setDraft(_ draft: String, id: String) throws {
        if draft.isEmpty {
            let query = try statement("DELETE FROM drafts WHERE id=?")
            defer { sqlite3_finalize(query) }
            try bind(id, to: query, at: 1)
            guard sqlite3_step(query) == SQLITE_DONE else { throw LocalFailure.storage }
        } else {
            try store(draft, sql: "INSERT OR REPLACE INTO drafts(payload,id) VALUES (?,?)", id: id)
        }
    }

    func importID(for source: String) throws -> UUID {
        let matches: [UUID] = try rows("SELECT payload FROM imports WHERE id=?", id: source)
        if let id = matches.first { return id }
        let id = UUID()
        try store(id, sql: "INSERT INTO imports(payload,id) VALUES (?,?)", id: source)
        return id
    }

    func clear() throws {
        try execute("DELETE FROM items; DELETE FROM progress; DELETE FROM drafts; DELETE FROM imports;")
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw LocalFailure.storage }
    }

    private func statement(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw LocalFailure.storage
        }
        return statement
    }

    private func bind(_ id: String, to statement: OpaquePointer, at index: Int32) throws {
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(statement, index, id, -1, copy) == SQLITE_OK else { throw LocalFailure.storage }
    }

    private func rows<T: Decodable>(_ sql: String, id: String? = nil) throws -> [T] {
        let statement = try statement(sql)
        defer { sqlite3_finalize(statement) }
        if let id { try bind(id, to: statement, at: 1) }
        var values: [T] = []
        let decoder = JSONDecoder()
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                guard let bytes = sqlite3_column_blob(statement, 0) else { throw LocalFailure.storage }
                let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
                values.append(try decoder.decode(T.self, from: data))
            case SQLITE_DONE:
                return values
            default:
                throw LocalFailure.storage
            }
        }
    }

    private func store<T: Encodable>(_ value: T, sql: String, id: String? = nil) throws {
        let data = try JSONEncoder().encode(value)
        let statement = try statement(sql)
        defer { sqlite3_finalize(statement) }
        if let id { try bind(id, to: statement, at: 2) }
        try data.withUnsafeBytes { bytes in
            let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            guard bytes.count <= Int(Int32.max),
                  sqlite3_bind_blob(statement, 1, bytes.baseAddress, Int32(bytes.count), copy) == SQLITE_OK,
                  sqlite3_step(statement) == SQLITE_DONE else { throw LocalFailure.storage }
        }
    }
}
