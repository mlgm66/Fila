import FilaProtocol
import Foundation
import SQLite3

struct IndexedTagItem: Codable, Equatable, Sendable {
    struct Identity: Codable, Hashable, Sendable {
        let volume: UInt64
        let inode: UInt64
        let creation: Double

        init(volume: UInt64, node: FileNode) {
            self.volume = volume
            inode = node.inode
            creation = node.created
        }
    }

    let path: String
    let identity: Identity
    let name: String
    let folder: Bool
    let modified: Double
    let byteCount: Int64
    var values: [FileTagValue]
    var unavailable = false
    var trashed = false
}

final class FileTagIndex {
    private struct StoreError: LocalizedError {
        var errorDescription: String? { String(localized: "Couldn’t Save File Tags") }
    }

    private let database: OpaquePointer
    private static let copyText = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(at url: URL) throws {
        var opened: OpaquePointer?
        if sqlite3_open_v2(url.path, &opened, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) != SQLITE_OK {
            sqlite3_close(opened)
            throw StoreError()
        }
        guard let opened else { throw StoreError() }
        if sqlite3_exec(opened, """
            CREATE TABLE IF NOT EXISTS tag_items (path TEXT PRIMARY KEY, payload BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS tag_state (name TEXT PRIMARY KEY, payload BLOB NOT NULL);
            """, nil, nil, nil) != SQLITE_OK {
            sqlite3_close(opened)
            throw StoreError()
        }
        database = opened
    }

    deinit { sqlite3_close(database) }

    func readItems() throws -> [String: IndexedTagItem] {
        let query = try prepare("SELECT payload FROM tag_items")
        defer { sqlite3_finalize(query) }
        var items: [String: IndexedTagItem] = [:]
        while true {
            switch sqlite3_step(query) {
            case SQLITE_DONE: return items
            case SQLITE_ROW:
                let item = try JSONDecoder().decode(IndexedTagItem.self, from: payload(query))
                items[item.path] = item
            default: throw StoreError()
            }
        }
    }

    func state<T: Decodable>(_ name: String, as _: T.Type) throws -> T? {
        let query = try prepare("SELECT payload FROM tag_state WHERE name = ?")
        defer { sqlite3_finalize(query) }
        guard sqlite3_bind_text(query, 1, name, -1, Self.copyText) == SQLITE_OK else { throw StoreError() }
        switch sqlite3_step(query) {
        case SQLITE_DONE: return nil
        case SQLITE_ROW: return try JSONDecoder().decode(T.self, from: payload(query))
        default: throw StoreError()
        }
    }

    func saveState<T: Encodable>(_ value: T, named name: String) throws {
        try write("INSERT OR REPLACE INTO tag_state (name, payload) VALUES (?, ?)", key: name,
                  data: JSONEncoder().encode(value))
    }

    func save(_ item: IndexedTagItem) throws {
        try write("INSERT OR REPLACE INTO tag_items (path, payload) VALUES (?, ?)", key: item.path,
                  data: JSONEncoder().encode(item))
    }

    func remove(_ path: String) throws {
        try write("DELETE FROM tag_items WHERE path = ?", key: path)
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var result: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &result, nil) == SQLITE_OK,
              let result else { throw StoreError() }
        return result
    }

    private func payload(_ query: OpaquePointer) -> Data {
        guard let bytes = sqlite3_column_blob(query, 0) else { return Data() }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(query, 0)))
    }

    private func write(_ sql: String, key: String, data: Data? = nil) throws {
        let query = try prepare(sql)
        defer { sqlite3_finalize(query) }
        guard sqlite3_bind_text(query, 1, key, -1, Self.copyText) == SQLITE_OK else { throw StoreError() }
        if let data {
            let status = data.withUnsafeBytes {
                sqlite3_bind_blob(query, 2, $0.baseAddress, Int32($0.count), Self.copyText)
            }
            guard status == SQLITE_OK else { throw StoreError() }
        }
        guard sqlite3_step(query) == SQLITE_DONE else { throw StoreError() }
    }
}
