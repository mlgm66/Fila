@testable import FilaFormats
import Foundation
import SQLite3
import Testing

struct SQLiteDatabaseTests {
    @Test
    func `Read-only snapshots browse quoted names and committed WAL rows without writing`() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let source = scratch.appendingPathComponent("source.sqlite")
        var writer: OpaquePointer?
        try #require(sqlite3_open(source.path, &writer) == SQLITE_OK)
        defer { sqlite3_close(writer) }
        let sql = """
        PRAGMA journal_mode=WAL;
        PRAGMA wal_autocheckpoint=0;
        CREATE TABLE "表""名" (id INTEGER PRIMARY KEY, "文本" TEXT, payload BLOB);
        INSERT INTO "表""名" VALUES (1, '保存在 WAL', X'000102'), (2, '<tag>', NULL), (3, '尾行', X'');
        CREATE VIEW sample_view AS SELECT id FROM "表""名";
        """
        try #require(sqlite3_exec(writer, sql, nil, nil, nil) == SQLITE_OK)

        let snapshot = scratch.appendingPathComponent("snapshot #1.sqlite")
        let wal = URL(fileURLWithPath: snapshot.path + "-wal")
        try FileManager.default.copyItem(at: source, to: snapshot)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: source.path + "-wal"), to: wal)
        let before = try [snapshot, wal].map { try Data(contentsOf: $0) }
        #expect(SQLiteDatabase.usesWriteAheadLogging(before[0]))
        let database = try SQLiteDatabase(snapshot: snapshot, includesWAL: true)
        let table = "表\"名"
        try #require(try await database.tables() == [table])
        let columns = try await database.columns(in: table)
        #expect(columns.map(\.name) == ["id", "文本", "payload"])
        #expect(columns.map(\.declaredType) == ["INTEGER", "TEXT", "BLOB"])
        #expect(try #require(columns.first).primaryKey)

        let first = try await database.page(in: table, columns: columns, offset: 0, limit: 2)
        #expect(first.rows == [
            [.text("1"), .text("保存在 WAL"), .blob(3)],
            [.text("2"), .text("<tag>"), .null],
        ])
        #expect(first.hasNext)
        let last = try await database.page(in: table, columns: columns, offset: 2, limit: 2)
        #expect(last.rows == [[.text("3"), .text("尾行"), .blob(0)]])
        #expect(!last.hasNext)
        #expect(try [snapshot, wal].map { try Data(contentsOf: $0) } == before)
    }

    @Test
    func `A closed WAL-mode database is readable without sidecars`() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let source = scratch.appendingPathComponent("source.sqlite")
        do {
            var writer: OpaquePointer?
            try #require(sqlite3_open(source.path, &writer) == SQLITE_OK)
            defer { sqlite3_close(writer) }
            let sql = """
            PRAGMA journal_mode=WAL;
            PRAGMA wal_autocheckpoint=0;
            CREATE TABLE records (message TEXT);
            INSERT INTO records VALUES ('first commit');
            INSERT INTO records VALUES ('checkpointed before close');
            PRAGMA wal_checkpoint(TRUNCATE);
            """
            try #require(sqlite3_exec(writer, sql, nil, nil, nil) == SQLITE_OK)
        }

        let snapshotDirectory = scratch.appendingPathComponent("preview", isDirectory: true)
        try FileManager.default.createDirectory(at: snapshotDirectory, withIntermediateDirectories: false)
        let snapshot = snapshotDirectory.appendingPathComponent("closed #?.sqlite")
        try FileManager.default.copyItem(at: source, to: snapshot)
        let before = try Data(contentsOf: snapshot)
        let expectedFiles = Set([snapshot.lastPathComponent])
        let filesBefore = Set(try FileManager.default.contentsOfDirectory(atPath: snapshotDirectory.path))
        try #require(SQLiteDatabase.usesWriteAheadLogging(before))
        #expect(filesBefore == expectedFiles)
        let database = try SQLiteDatabase(snapshot: snapshot, includesWAL: false)
        #expect(try await database.tables() == ["records"])
        let columns = try await database.columns(in: "records")
        let page = try await database.page(in: "records", columns: columns, offset: 0, limit: 2)
        #expect(page.rows == [[.text("first commit")], [.text("checkpointed before close")]])
        let after = try Data(contentsOf: snapshot)
        let filesAfter = Set(try FileManager.default.contentsOfDirectory(atPath: snapshotDirectory.path))
        #expect(after == before)
        #expect(filesAfter == expectedFiles)
    }

    @Test
    func `Large SQLite values still allow paging and bounded Unicode previews`() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }

        for encoding in ["UTF-8", "UTF-16le"] {
            let source = scratch.appendingPathComponent(encoding)
            let bigValue = 9 * 1024 * 1024
            let prefix = String(repeating: "a", count: 511)
            do {
                var writer: OpaquePointer?
                try #require(sqlite3_open(source.path, &writer) == SQLITE_OK)
                defer { sqlite3_close(writer) }
                let sql = """
                PRAGMA encoding = '\(encoding)';
                CREATE TABLE data (payload, description, count, embedded);
                INSERT INTO data VALUES (zeroblob(\(bigValue)), '\(prefix)🍎' || hex(zeroblob(\(bigValue))),
                                         42, 'a' || char(0) || 'b');
                INSERT INTO data VALUES (X'', '', 2.5, NULL);
                """
                try #require(sqlite3_exec(writer, sql, nil, nil, nil) == SQLITE_OK)
            }

            let database = try SQLiteDatabase(snapshot: source, includesWAL: false)
            let columns = try await database.columns(in: "data")
            let first = try await database.page(in: "data", columns: columns, offset: 0, limit: 1)
            #expect(first.rows == [[.blob(bigValue), .text(prefix + "…"), .text("42"), .text("a\0b")]])
            #expect(first.hasNext)
            let last = try await database.page(in: "data", columns: columns, offset: 1, limit: 1)
            #expect(last.rows == [[.blob(0), .text(""), .text("2.5"), .null]])
            #expect(!last.hasNext)
        }
    }

}
