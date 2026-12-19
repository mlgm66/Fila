import Darwin
import FilaClient
import FilaLog
import FilaProtocol
import Foundation

@MainActor
enum HexFileSave {
    private static var savingPaths: Set<String> = []

    struct PreservedFile: Error {
        let path: String
        let cause: Error
    }

    struct Result {
        let file: DescriptorFile
        let backupPath: String
    }

    static func save(
        _ edits: [Int64: UInt8],
        source: DescriptorFile,
        at path: String,
        link: any LocalFileAccess,
    ) async throws -> Result {
        let target = try await AtomicSave.target(of: path, link: link)
        guard target.node.kind == .regular, FileIdentity(target.node) == source.identity else {
            throw FilaFailure(errno: ESTALE, path: path)
        }
        guard savingPaths.insert(target.path).inserted else { throw FilaFailure(errno: EBUSY, path: target.path) }
        defer { savingPaths.remove(target.path) }
        return try await AtomicSave.withTemporaryFile(beside: target.path, link: link, discardOnFailure: {
            !($0 is PreservedFile)
        }) { stagedPath, stagedFile in
            try await copy(source, into: stagedFile, applying: edits)
            let current = try await AtomicSave.target(of: path, link: link)
            guard current.path == target.path else { throw FilaFailure(errno: ESTALE, path: path) }
            let result: FileReplacement
            do {
                result = try await link.replaceItemWithBackup(
                    at: target.path, withTemporary: stagedPath, expecting: source.version,
                )
            } catch let failure as FilaFailure where failure.systemError == ECONNRESET {
                throw PreservedFile(path: stagedPath, cause: failure)
            }
            guard result.systemError == 0 else {
                throw PreservedFile(path: result.preservedPath, cause: FilaFailure(errno: result.systemError, path: path))
            }
            FilaLog.info("saved \(edits.count) byte edits to \(target.path)")
            do {
                return Result(file: try DescriptorFile(descriptor: stagedFile.duplicate()), backupPath: result.preservedPath)
            } catch {
                throw PreservedFile(path: result.preservedPath, cause: error)
            }
        }
    }

    private static func copy(_ source: DescriptorFile, into staged: DescriptorFile, applying edits: [Int64: UInt8]) async throws {
        let expected = source.version
        let input = try source.duplicate()
        let output: Int32
        do {
            output = try staged.duplicate()
        } catch {
            close(input)
            throw error
        }
        try await DescriptorIO.blocking { _ in
            defer {
                close(input)
                close(output)
            }
            var before = stat()
            guard fstat(input, &before) == 0 else { throw FilaFailure(errno: errno) }
            guard FileVersion(before) == expected else { throw FilaFailure(errno: ESTALE) }
            guard lseek(input, 0, SEEK_SET) == 0,
                  fcopyfile(input, output, nil, copyfile_flags_t(COPYFILE_DATA | COPYFILE_DATA_SPARSE)) == 0 else {
                throw FilaFailure(errno: errno)
            }
            var after = stat()
            var written = stat()
            guard fstat(input, &after) == 0, fstat(output, &written) == 0 else { throw FilaFailure(errno: errno) }
            guard FileVersion(after) == expected, written.st_size == before.st_size else {
                throw FilaFailure(errno: ESTALE)
            }
            for (offset, value) in edits {
                guard offset >= 0, offset < written.st_size else { throw FilaFailure(errno: EINVAL) }
                var byte = value
                var count: Int
                repeat {
                    count = pwrite(output, &byte, 1, offset)
                } while count < 0 && errno == EINTR
                guard count == 1 else { throw FilaFailure(errno: count < 0 ? errno : EIO) }
            }
            while fsync(output) != 0 {
                if errno != EINTR { throw FilaFailure(errno: errno) }
            }
        }
    }
}
