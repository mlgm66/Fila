import Foundation
import SQLite3

public actor SQLiteDatabase {
    public struct Column: Hashable, Sendable {
        public let name: String
        public let declaredType: String
        public let primaryKey: Bool
    }

    public enum Value: Equatable, Sendable {
        case null
        case text(String)
        case blob(Int)
    }

    public struct Page: Sendable {
        public let rows: [[Value]]
        public let hasNext: Bool
    }

    private let handle: OpaquePointer
    private static let maximumValueBytes = 512

    /// 仅在私有快照已验证没有 WAL 内容时，跳过 SQLite 的日志查找。
    public init(snapshot: URL, includesWAL: Bool) throws {
        var opened: OpaquePointer?
        let location = includesWAL ? snapshot.path : snapshot.absoluteString + "?immutable=1"
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_PRIVATECACHE | (includesWAL ? 0 : SQLITE_OPEN_URI)
        let status = sqlite3_open_v2(location, &opened, flags, nil)
        guard let opened else { throw FormatFailure.system(errno: ENOMEM) }
        guard status == SQLITE_OK else {
            let error = Self.failure(opened)
            sqlite3_close(opened)
            throw error
        }
        sqlite3_limit(opened, SQLITE_LIMIT_LENGTH, Int32(PreviewLimits.fileByteCount))
        let configured = sqlite3_exec(opened, "PRAGMA trusted_schema=OFF; PRAGMA query_only=ON;", nil, nil, nil)
        guard configured == SQLITE_OK, sqlite3_db_readonly(opened, "main") == 1 else {
            let error = Self.failure(opened)
            sqlite3_close(opened)
            throw error
        }
        handle = opened
    }

    public static func usesWriteAheadLogging(_ header: Data) -> Bool {
        header.count >= 20 && header.starts(with: "SQLite format 3\0".utf8) && header.dropFirst(18).prefix(2).contains(2)
    }

    deinit { sqlite3_close(handle) }

    public func tables() throws -> [String] {
        try read("""
            SELECT name FROM main.sqlite_master
            WHERE type = 'table' AND substr(name, 1, 7) != 'sqlite_'
              AND sql NOT LIKE 'CREATE VIRTUAL TABLE %'
            ORDER BY name COLLATE NOCASE, name
            """) { Self.string($0, 0) }
    }

    public func columns(in table: String) throws -> [Column] {
        try read("PRAGMA main.table_xinfo(\(Self.quote(table)))") { statement in
            Column(
                name: Self.string(statement, 1),
                declaredType: Self.string(statement, 2),
                primaryKey: sqlite3_column_int(statement, 5) > 0,
            )
        }
    }

    public func page(in table: String, columns: [Column], offset: Int, limit: Int) throws -> Page {
        guard offset >= 0, (1 ... 100).contains(limit), !columns.isEmpty else {
            throw FormatFailure.system(errno: EINVAL)
        }
        let projections = columns.map { Self.previewExpression(for: $0.name) }.joined(separator: ", ")
        let sql = "SELECT \(projections) FROM main.\(Self.quote(table)) NOT INDEXED LIMIT ? OFFSET ?"
        let rows = try read(sql, arguments: [Int64(limit + 1), Int64(offset)]) { statement in
            columns.indices.map { Self.value(statement, Int32($0)) }
        }
        return Page(rows: Array(rows.prefix(limit)), hasNext: rows.count > limit)
    }

    private func read<T>(
        _ sql: String, arguments: [Int64] = [], row: (OpaquePointer) -> T,
    ) throws -> [T] {
        try Task.checkCancellation()
        sqlite3_progress_handler(handle, 4096, { _ in Task.isCancelled ? 1 : 0 }, nil)
        defer { sqlite3_progress_handler(handle, 0, nil, nil) }
        var prepared: OpaquePointer?
        let result = sqlite3_prepare_v3(handle, sql, -1, UInt32(SQLITE_PREPARE_NO_VTAB), &prepared, nil)
        guard result == SQLITE_OK, let statement = prepared else {
            try Task.checkCancellation()
            throw Self.failure(handle)
        }
        defer { sqlite3_finalize(statement) }
        for (index, value) in arguments.enumerated() {
            guard sqlite3_bind_int64(statement, Int32(index + 1), value) == SQLITE_OK else { throw Self.failure(handle) }
        }
        var rows: [T] = []
        while true {
            try Task.checkCancellation()
            switch sqlite3_step(statement) {
            case SQLITE_ROW: rows.append(row(statement))
            case SQLITE_DONE: return rows
            default:
                try Task.checkCancellation()
                throw Self.failure(handle)
            }
        }
    }

    private static func quote(_ identifier: String) -> String {
        "\"" + identifier.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private static func previewExpression(for name: String) -> String {
        let column = quote(name)
        // 每列保留一个结果，BLOB 返回长度，文本最多读取预览所需的字节。
        let prefixBytes = (maximumValueBytes + 1) * 4
        return """
            CASE typeof(\(column))
                WHEN 'blob' THEN length(\(column))
                WHEN 'text' THEN coalesce(CAST(substr(CAST(\(column) AS BLOB), 1, \(prefixBytes)) AS TEXT), '')
                ELSE CAST(\(column) AS TEXT)
            END
            """
    }

    private static func string(_ row: OpaquePointer, _ column: Int32) -> String {
        guard let text = sqlite3_column_text(row, column) else { return "" }
        return String(decoding: UnsafeBufferPointer(start: text, count: Int(sqlite3_column_bytes(row, column))), as: UTF8.self)
    }

    private static func value(_ row: OpaquePointer, _ column: Int32) -> Value {
        switch sqlite3_column_type(row, column) {
        case SQLITE_NULL: return .null
        case SQLITE_INTEGER: return .blob(Int(sqlite3_column_int64(row, column)))
        default:
            guard let text = sqlite3_column_text(row, column) else { return .text("") }
            let length = Int(sqlite3_column_bytes(row, column))
            var count = min(length, maximumValueBytes)
            if count < length {
                while count > 0, text[count] & 0xC0 == 0x80 { count -= 1 }
            }
            let prefix = String(decoding: UnsafeBufferPointer(start: text, count: count), as: UTF8.self)
            return .text(count < length ? prefix + "…" : prefix)
        }
    }

    private static func failure(_ handle: OpaquePointer) -> FormatFailure {
        .damaged(.diagnostic(String(cString: sqlite3_errmsg(handle))))
    }
}
