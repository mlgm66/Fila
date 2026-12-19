import FilaBackendUI
import FilaClient
import FilaFormats
import FilaProtocol
import Foundation

struct SQLiteSnapshot: Sendable {
    let database: SQLiteDatabase
    private let staged: StagedViewerFile
    private let isSourceCopy: Bool

    var copyNotice: String? {
        guard isSourceCopy else { return nil }
        return String(localized: "This preview contains only the copied database file. Recent changes may require its journal files.")
    }

    static func open(file: DescriptorFile, path: String, link: any LocalFileAccess, isSourceCopy: Bool) async throws -> Self {
        if isSourceCopy, try SQLiteDatabase.usesWriteAheadLogging(file.read(at: 0, count: 20)) {
            throw ViewerFailure.unsupportedContent(String(
                localized: "This copy does not include the database’s write-ahead log (WAL). Save a complete copy or open the database at its original location.",
            ))
        }
        let target = try await AtomicSave.target(of: path, link: link)
        guard target.node.kind == .regular, FileIdentity(target.node) == file.identity else {
            throw ViewerFailure.readFailed(EBUSY)
        }
        let walPath = target.path + "-wal"
        let journalPath = target.path + "-journal"
        let walIdentity = try await identity(at: walPath, link: link)
        let journalIdentity = try await identity(at: journalPath, link: link)
        if let journalIdentity, journalIdentity.size > 0 {
            let journal = try await openSibling(journalPath, expecting: journalIdentity, link: link)
            guard try journal.read(at: 0, count: 8).allSatisfy({ $0 == 0 }) else {
                throw ViewerFailure.readFailed(EBUSY)
            }
        }

        let limit = PreviewLimits.fileByteCount
        let total = file.byteCount.addingReportingOverflow(walIdentity?.size ?? 0)
        guard !total.overflow, total.partialValue <= limit else {
            throw ViewerFailure.tooLarge(byteCount: total.overflow ? .max : total.partialValue, limit: limit)
        }
        let directory = try await FileSession.shared.makeTemporaryDirectory()
        let staged = StagedViewerFile(file: directory.appendingPathComponent("database.sqlite"))
        try await copy(file, to: staged.file, limit: limit)
        let includesWAL = (walIdentity?.size ?? 0) > 0
        if let walIdentity, includesWAL {
            let wal = try await openSibling(walPath, expecting: walIdentity, link: link)
            let copyURL = directory.appendingPathComponent("database.sqlite-wal")
            try await copy(wal, to: copyURL, limit: limit - file.byteCount)
        }

        try Task.checkCancellation()
        let current = try await AtomicSave.target(of: path, link: link)
        guard current.path == target.path, FileIdentity(current.node) == file.identity,
              try await identity(at: walPath, link: link) == walIdentity,
              try await identity(at: journalPath, link: link) == journalIdentity
        else { throw ViewerFailure.readFailed(EBUSY) }

        let database = try await DescriptorIO.blocking { _ in
            try SQLiteDatabase(snapshot: staged.file, includesWAL: includesWAL)
        }
        return Self(database: database, staged: staged, isSourceCopy: isSourceCopy)
    }

    private static func identity(at path: String, link: any LocalFileAccess) async throws -> FileIdentity? {
        do {
            let details = try await link.details(of: path)
            guard details.node.kind == .regular else { throw ViewerFailure.readFailed(EINVAL) }
            return FileIdentity(details.node)
        } catch let failure as FilaFailure where failure.code == .notFound || failure.systemError == ENOENT {
            return nil
        }
    }

    private static func openSibling(
        _ path: String, expecting identity: FileIdentity, link: any LocalFileAccess,
    ) async throws -> DescriptorFile {
        let file = try await DescriptorFile.open(path, flags: O_RDONLY | O_NONBLOCK | O_NOFOLLOW, link: link)
        guard file.identity == identity else { throw ViewerFailure.readFailed(EBUSY) }
        return file
    }

    private static func copy(_ file: DescriptorFile, to target: URL, limit: Int64) async throws {
        try Task.checkCancellation()
        let descriptor = try file.duplicate()
        try await DescriptorIO.blocking { cancelled in
            try DescriptorIO.copyAndClose(descriptor, to: target, limit: limit, isCancelled: cancelled)
        }
    }
}
