import Darwin
@testable import FilaFileOps
@testable import FilaProtocol
import Foundation
import Testing

private let trashScratchRoot = ProcessInfo.processInfo.environment["FILA_JOB_TEST_VOLUME"] ?? "/private/tmp"
private let trashMount: String? = {
    var volume = statfs()
    guard statfs(trashScratchRoot, &volume) == 0 else { return nil }
    let mount = filaText(volume.f_mntonname)
    return access(mount, W_OK) == 0 ? mount : nil
}()

/// Whether `/` is mounted read-only, as the sealed system volume of a current
/// Mac is: the one read-only folder every test host has without attaching an
/// image.
let filaVolumeRootIsReadOnly: Bool = {
    var volume = statfs()
    return statfs("/", &volume) == 0 && volume.f_flags & UInt32(MNT_RDONLY) != 0
}()

@Suite("Jobs", .serialized)
struct JobTests {
    let scratch = Scratch()
    let operations = FileOperations(bootstrapRoot: "")

    @Test
    func sandboxCopyDirectoryMetadata() throws {
        let source = scratch.directory("folder")
        let target = scratch.directory("out")
        let item = scratch.file("folder/item", contents: "bytes")
        setExtendedAttribute("wiki.qaq.fila.test", to: "kept", at: source)
        var times = [timeval(tv_sec: 1_000_000, tv_usec: 0), timeval(tv_sec: 1_000_000, tv_usec: 0)]
        try #require(lutimes(source, &times) == 0)
        let result = run(JobRequest(kind: .copy, sources: [source], destination: target))
        try #require(result.code == .success)
        let folder = scratch.path("out/folder")
        #expect(extendedAttribute("wiki.qaq.fila.test", at: folder) == "kept")
        #expect(metadata(of: folder)?.st_mtimespec.tv_sec == 1_000_000)
        #expect(permissions(of: folder) == permissions(of: source))
        #expect(try String(contentsOfFile: scratch.path("out/folder/item"), encoding: .utf8) == "bytes")
        #expect(exists(item))
    }

    @Test(.enabled(if: geteuid() != 0))
    func sandboxCopyDenialLeavesBothTreesIntact() throws {
        let source = scratch.directory("folder")
        let target = scratch.directory("out")
        let blocked = scratch.directory("folder/blocked")
        let item = scratch.file("folder/blocked/item", contents: "keep")
        try #require(chmod(blocked, 0) == 0)
        defer { _ = chmod(blocked, 0o755) }
        let result = run(JobRequest(kind: .copy, sources: [source], destination: target))
        #expect(result.code != .success)
        #expect(try FileManager.default.contentsOfDirectory(atPath: target).isEmpty)
        try #require(chmod(blocked, 0o755) == 0)
        #expect(try String(contentsOfFile: item, encoding: .utf8) == "keep")
    }

    @Test
    func sandboxCopyFailureReportsTheRightEnd() throws {
        let source = scratch.file("readable")
        let destination = scratch.path("destination")
        let job = FileJob(request: JobRequest(kind: .copy, sources: [source], destination: destination), operations: operations)
        for code in [EPERM, EACCES, ENOSPC, EROFS] {
            let tally = JobTally(job: job, report: { _ in })
            errno = code
            tally.recordCopyFailure(source: source, destination: destination)
            #expect(tally.failure?.systemError == code)
            #expect(tally.failure?.path == destination)
        }
        let missing = scratch.path("missing")
        let tally = JobTally(job: job, report: { _ in })
        errno = EACCES
        tally.recordCopyFailure(source: missing, destination: destination)
        #expect(tally.failure?.path == missing)
        #expect(tally.failure?.systemError == EACCES)
    }

    private func run(_ request: JobRequest, report: @escaping (JobProgress) -> Void = { _ in }) -> FilaFailure {
        FileJob(request: request, operations: operations).run(report: report)
    }

    // MARK: - Copy

    @Test
    func `A copy keeps extended attributes and leaves a symlink a symlink`() throws {
        scratch.directory("source/nested")
        let file = scratch.file("source/nested/data.bin", contents: "payload")
        setExtendedAttribute("wiki.qaq.fila.test", to: "kept", at: file)
        scratch.link("source/pointer", to: "nested/data.bin")
        scratch.directory("destination")

        #expect(run(JobRequest(
            kind: .copy,
            sources: [scratch.path("source")],
            destination: scratch.path("destination"),
        )).code == .success)

        let copied = scratch.path("destination/source/nested/data.bin")
        #expect(extendedAttribute("wiki.qaq.fila.test", at: copied) == "kept")

        let link = try #require(metadata(of: scratch.path("destination/source/pointer")))
        #expect(FileKind(modeBits: link.st_mode) == .symbolicLink)
    }

    @Test
    func `Overwriting an existing destination preserves copied metadata`() {
        scratch.directory("destination")
        let source = scratch.file("payload.txt", contents: "new contents")
        setExtendedAttribute("wiki.qaq.fila.test", to: "kept", at: source)
        scratch.file("destination/payload.txt", contents: "stale")

        #expect(run(JobRequest(
            kind: .copy,
            sources: [source],
            destination: scratch.path("destination"),
            overwrite: true,
        )).code == .success)

        let target = scratch.path("destination/payload.txt")
        #expect(metadata(of: target)?.st_size == 12)
        #expect(extendedAttribute("wiki.qaq.fila.test", at: target) == "kept")
    }

    @Test
    func `A collision without overwrite fails and changes nothing`() {
        scratch.directory("destination")
        scratch.file("payload.txt", contents: "new")
        scratch.file("destination/payload.txt", contents: "stale")

        let outcome = run(JobRequest(
            kind: .copy,
            sources: [scratch.path("payload.txt")],
            destination: scratch.path("destination"),
        ))
        #expect(outcome.systemError == EEXIST)
        #expect(outcome.reason == .destinationExists)
        #expect(metadata(of: scratch.path("destination/payload.txt"))?.st_size == 5)
    }

    @Test
    func `Incoming moves keep both existing files and same named arrivals`() throws {
        scratch.directory("destination")
        scratch.directory("first")
        scratch.directory("second")
        let destination = scratch.path("destination")
        let existing = scratch.file("destination/q.sh", contents: "original")
        let first = scratch.file("first/q.sh", contents: "incoming 1")
        let second = scratch.file("second/q.sh", contents: "incoming 2")

        for (index, source) in [first, second].enumerated() {
            let result = run(JobRequest(kind: .move, sources: [source], destination: destination, keepBoth: true))
            let published = try #require(result.path)
            #expect(result.code == .success)
            #expect(FilaPath.name(of: published) == "q(\(index + 1)).sh")
            #expect(try String(contentsOfFile: published, encoding: .utf8) == "incoming \(index + 1)")
            #expect(!exists(source))
        }
        #expect(try String(contentsOfFile: existing, encoding: .utf8) == "original")
    }

    @Test
    func `Keep both respects dangling links and keeps external sources intact`() throws {
        scratch.directory("destination")
        let source = scratch.file("q.sh", contents: "incoming")
        let occupied = scratch.link("destination/q.sh", to: "missing")
        let request = JobRequest(kind: .copy, sources: [source], destination: scratch.path("destination"), keepBoth: true)
        let result = run(request)
        let published = try #require(result.path)
        #expect(result.code == .success)
        #expect(FilaPath.name(of: published) == "q(1).sh")
        #expect(try String(contentsOfFile: source, encoding: .utf8) == "incoming")
        #expect(metadata(of: occupied).map { FileKind(modeBits: $0.st_mode) } == .symbolicLink)
        #expect(run(JobRequest(kind: .move, sources: [published], destination: scratch.path("destination"), keepBoth: true)).path == published)
    }

    @Test
    func `Copy within the same directory can publish a numbered copy`() throws {
        let source = scratch.file("file.txt", contents: "original")
        scratch.file("file(1).txt", contents: "previous copy")
        let request = JobRequest(kind: .copy, sources: [source], destination: scratch.path(""))
        #expect(run(request).reason == .sameLocation)
        var renamed = request
        renamed.keepBoth = true
        let outcome = run(renamed)
        #expect(outcome.code == .success)
        #expect(FilaPath.name(of: try #require(outcome.path)) == "file(2).txt")
        #expect(try String(contentsOfFile: source, encoding: .utf8) == "original")
        #expect(try String(contentsOfFile: scratch.path("file(2).txt"), encoding: .utf8) == "original")
    }

    @Test(arguments: [FilaJobKind.copy, .move])
    func `Merge keeps destination-only items and replaces matching files recursively`(_ kind: FilaJobKind) throws {
        scratch.directory("source/project/sub")
        scratch.directory("target/project/sub")
        scratch.file("source/project/sub/report.txt", contents: "new")
        scratch.file("source/project/cover.png", contents: "added")
        scratch.file("target/project/sub/report.txt", contents: "old")
        scratch.file("target/project/sub/notes.txt", contents: "keep")
        let source = scratch.path("source/project")
        let result = run(JobRequest(kind: kind, sources: [source], destination: scratch.path("target"), folderConflict: .merge))
        #expect(result.code == .success)
        #expect(exists(source) == (kind == .copy))
        #expect(try String(contentsOfFile: scratch.path("target/project/sub/report.txt"), encoding: .utf8) == "new")
        #expect(try String(contentsOfFile: scratch.path("target/project/sub/notes.txt"), encoding: .utf8) == "keep")
        #expect(exists(scratch.path("target/project/cover.png")))
    }

    @Test
    func `Merge detects incompatible child kinds before writing`() throws {
        scratch.directory("source/project/sub")
        scratch.directory("target/project/sub")
        scratch.directory("target/project/sub/conflict")
        scratch.file("source/project/sub/conflict", contents: "file")
        scratch.file("source/project/new.txt", contents: "new")
        let source = scratch.path("source/project")
        let result = run(JobRequest(kind: .move, sources: [source], destination: scratch.path("target"), folderConflict: .merge))
        #expect(result.reason == .differentItemKinds)
        #expect(FilaPath.name(of: try #require(result.path)) == "conflict")
        #expect(!exists(scratch.path("target/project/new.txt")))
        #expect(exists(scratch.path("source/project/new.txt")))
    }

    @Test(arguments: [FilaJobKind.copy, .move])
    func `Merging a hard link keeps the destination inode`(_ kind: FilaJobKind) throws {
        scratch.directory("source/project/sub")
        scratch.directory("target/project/sub")
        let shared = scratch.file("source/project/sub/shared.txt", contents: "same inode")
        let destination = scratch.path("target/project/sub/shared.txt")
        try #require(link(shared, destination) == 0)
        scratch.file("source/project/new.txt", contents: "added")
        let original = try #require(metadata(of: shared))
        let source = scratch.path("source/project")
        let result = run(JobRequest(kind: kind, sources: [source], destination: scratch.path("target"), folderConflict: .merge))
        #expect(result.code == .success)
        #expect(exists(source) == (kind == .copy))
        #expect(metadata(of: destination)?.st_ino == original.st_ino)
        #expect(try String(contentsOfFile: destination, encoding: .utf8) == "same inode")
        #expect(exists(scratch.path("target/project/new.txt")))
    }

    @Test(arguments: [FilaJobKind.copy, .move])
    func `Replacing a nonempty folder installs the incoming tree and keeps a backup`(_ kind: FilaJobKind) throws {
        scratch.directory("source/folder")
        scratch.directory("target/folder")
        scratch.file("source/folder/new.txt", contents: "incoming")
        scratch.file("target/folder/old.txt", contents: "previous")
        let occupied = scratch.file("target/folder.bak", contents: "unrelated backup")
        let source = scratch.path("source/folder")
        let originalInode = try #require(metadata(of: source)?.st_ino)
        let displacedInode = try #require(metadata(of: scratch.path("target/folder"))?.st_ino)
        let result = run(JobRequest(kind: kind, sources: [source], destination: scratch.path("target"), folderConflict: .replace))
        #expect(result.code == .success)
        #expect(exists(source) == (kind == .copy))
        if kind == .move {
            #expect(metadata(of: scratch.path("target/folder"))?.st_ino == originalInode)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path("target/folder")) == ["new.txt"])
        #expect(result.recoveryPaths == [scratch.path("target/folder.2.bak")])
        #expect(metadata(of: scratch.path("target/folder.2.bak"))?.st_ino == displacedInode)
        #expect(try String(contentsOfFile: scratch.path("target/folder.2.bak/old.txt"), encoding: .utf8) == "previous")
        #expect(try String(contentsOfFile: occupied, encoding: .utf8) == "unrelated backup")
    }

    @Test
    func `Replacing a folder preserves a destination changed during staging`() throws {
        scratch.directory("source/folder")
        scratch.directory("target/folder")
        scratch.file("source/folder/new.txt", contents: "incoming")
        scratch.file("target/folder/old.txt", contents: "previous")
        let source = scratch.path("source/folder")
        let latePath = scratch.path("target/folder/late.txt")
        let request = JobRequest(kind: .copy, sources: [source], destination: scratch.path("target"), folderConflict: .replace)
        let result = run(request) { _ in
            if !exists(latePath) { scratch.file("target/folder/late.txt", contents: "added during copy") }
        }
        #expect(result.systemError == ESTALE)
        #expect(exists(latePath))
        #expect(exists(scratch.path("target/folder/old.txt")))
        #expect(!exists(scratch.path("target/folder/new.txt")))
    }

    @Test(arguments: [FilaJobKind.copy, .move])
    func `The displaced backup retains nested additions and edits made during replacement`(_ kind: FilaJobKind) throws {
        scratch.directory("source/folder")
        scratch.directory("target/folder/nested")
        scratch.file("source/folder/new.txt", contents: "incoming")
        let prior = scratch.file("target/folder/nested/prior.txt", contents: "previous")
        let target = scratch.path("target/folder")
        let expected = FileVersion(try #require(metadata(of: target)))
        let request = JobRequest(kind: kind, sources: [scratch.path("source/folder")], destination: scratch.path("target"), folderConflict: .replace)
        var edited = false
        let result = run(request) { _ in
            guard !edited else { return }
            edited = true
            scratch.file("target/folder/nested/late.txt", contents: "new data in old folder")
            do {
                try "in-place write".write(toFile: prior, atomically: false, encoding: .utf8)
                #expect(metadata(of: target).map(FileVersion.init) == expected)
            } catch {
                Issue.record("Could not change the isolated nested file: \(error)")
            }
        }
        #expect(result.code == .success)
        let backup = try #require(result.recoveryPaths.first)
        #expect(try String(contentsOfFile: backup + "/nested/late.txt", encoding: .utf8) == "new data in old folder")
        #expect(try String(contentsOfFile: backup + "/nested/prior.txt", encoding: .utf8) == "in-place write")
        #expect(try String(contentsOfFile: target + "/new.txt", encoding: .utf8) == "incoming")
    }

    @Test(arguments: [FilaJobKind.copy, .move])
    func `Folder replacement can only be cancelled before the commit`(_ kind: FilaJobKind) throws {
        scratch.directory("source/folder")
        scratch.directory("target/folder")
        scratch.file("source/folder/new.txt", contents: "incoming")
        let prior = scratch.file("target/folder/old.txt", contents: "previous")
        let source = scratch.path("source/folder")
        let destination = scratch.path("target")
        let request = JobRequest(kind: kind, sources: [source], destination: destination, folderConflict: .replace)
        let early = FileJob(request: request, operations: operations)
        let cancelled = early.run { _ in early.cancel() }
        #expect(cancelled.code == .cancelled)
        #expect(exists(prior))
        #expect(exists(source))
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination) == ["folder"])

        let late = FileJob(request: request, operations: operations)
        var attempted = false
        let completed = late.run { progress in
            guard progress.isCommitting, !attempted else { return }
            attempted = true
            late.cancel()
        }
        #expect(attempted)
        #expect(!late.isCancelled)
        #expect(completed.code == .success)
        #expect(exists(source) == (kind == .copy))
        let backup = try #require(completed.recoveryPaths.first)
        #expect(try String(contentsOfFile: backup + "/old.txt", encoding: .utf8) == "previous")
    }

    @Test
    func `A published copy retains the previous folder if every backup name is occupied`() throws {
        scratch.directory("source/folder")
        scratch.directory("target/folder")
        scratch.file("source/folder/new.txt", contents: "incoming")
        scratch.file("target/folder/old.txt", contents: "previous")
        for index in 1 ... 1000 {
            scratch.file("target/" + filaBackupName("folder", index: index), contents: "occupied")
        }
        let target = scratch.path("target")
        let request = JobRequest(kind: .copy, sources: [scratch.path("source/folder")], destination: target, folderConflict: .replace)
        let result = run(request)
        #expect(result.code == .success)
        let backup = try #require(result.recoveryPaths.first)
        #expect(FilaPath.name(of: backup).hasPrefix(".fila-copy-"))
        #expect(FilaPath.directory(of: backup) == target)
        #expect(try String(contentsOfFile: backup + "/old.txt", encoding: .utf8) == "previous")
        #expect(try String(contentsOfFile: target + "/folder.bak", encoding: .utf8) == "occupied")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["FILA_JOB_TEST_VOLUME"] != nil))
    func `Cross-volume replacement retains both originals at reported recovery paths`() throws {
        let volume = try #require(ProcessInfo.processInfo.environment["FILA_JOB_TEST_VOLUME"])
        let destination = Scratch(parent: volume)
        scratch.directory("source/folder/nested")
        destination.directory("folder/nested")
        scratch.file("source/folder/nested/new.txt", contents: "incoming")
        destination.file("folder/nested/old.txt", contents: "previous")
        let source = scratch.path("source/folder")
        let target = destination.path("folder")
        try #require(metadata(of: source)?.st_dev != metadata(of: target)?.st_dev)
        let request = JobRequest(kind: .move, sources: [source], destination: destination.root, folderConflict: .replace)
        let job = FileJob(request: request, operations: operations)
        var reportedCommit = false
        let result = job.run { progress in
            guard progress.isCommitting, !reportedCommit else { return }
            reportedCommit = true
            scratch.file("source/folder/nested/late.txt", contents: "updated after staging")
            job.cancel()
        }
        #expect(reportedCommit)
        #expect(result.code == .success)
        #expect(!exists(source))
        #expect(try String(contentsOfFile: target + "/nested/new.txt", encoding: .utf8) == "incoming")
        #expect(result.recoveryPaths == [destination.path("folder.bak"), scratch.path("source/folder.bak")])
        #expect(try String(contentsOfFile: destination.path("folder.bak/nested/old.txt"), encoding: .utf8) == "previous")
        #expect(try String(contentsOfFile: scratch.path("source/folder.bak/nested/late.txt"), encoding: .utf8) == "updated after staging")
    }

    @Test
    func `Copy publishes a replacement inode and leaves existing hard links intact`() throws {
        scratch.directory("destination")
        let source = scratch.file("payload.txt", contents: "replacement")
        let target = scratch.file("destination/payload.txt", contents: "original")
        let previous = scratch.path("previous.txt")
        try #require(link(target, previous) == 0)

        #expect(run(JobRequest(kind: .copy, sources: [source], destination: scratch.path("destination"), overwrite: true)).code == .success)
        #expect(try String(contentsOfFile: target, encoding: .utf8) == "replacement")
        #expect(try String(contentsOfFile: previous, encoding: .utf8) == "original")
        #expect(metadata(of: target)?.st_ino != metadata(of: previous)?.st_ino)
    }

    @Test(arguments: [FilaJobKind.copy, .move])
    func `Copy and move reject an occupied target that appears after preflight`(_ kind: FilaJobKind) throws {
        scratch.directory("destination")
        let source = scratch.file("payload.txt", contents: "source")
        let target = scratch.path("destination/payload.txt")
        let outcome = run(JobRequest(kind: kind, sources: [source], destination: scratch.path("destination"))) { _ in
            if !exists(target) {
                scratch.file("destination/payload.txt", contents: "arrived")
            }
        }
        #expect(outcome.systemError == EEXIST)
        #expect(try String(contentsOfFile: source, encoding: .utf8) == "source")
        #expect(try String(contentsOfFile: target, encoding: .utf8) == "arrived")
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path("destination")) == ["payload.txt"])
    }

    @Test(arguments: [FilaJobKind.copy, .move])
    func `Conflicting or overlapping selections fail before changing any item`(_ kind: FilaJobKind) throws {
        scratch.directory("first")
        scratch.directory("second")
        let first = scratch.file("first/payload.txt", contents: "one")
        let second = scratch.file("second/payload.txt", contents: "two")
        let destination = scratch.directory("destination")
        for sources in [[first, second], [first, first], [scratch.path("first"), first]] {
            #expect(run(JobRequest(kind: kind, sources: sources, destination: destination, overwrite: true)).code == .invalidRequest)
            #expect(try String(contentsOfFile: first, encoding: .utf8) == "one")
            #expect(try String(contentsOfFile: second, encoding: .utf8) == "two")
            #expect(try FileManager.default.contentsOfDirectory(atPath: destination).isEmpty)
        }
    }

    @Test(arguments: [FilaJobKind.copy, .move])
    func `Same-directory paste leaves its source intact`(_ kind: FilaJobKind) throws {
        let source = scratch.file("payload.txt", contents: "keep")
        for overwrite in [false, true] {
            let result = run(JobRequest(kind: kind, sources: [source], destination: scratch.root, overwrite: overwrite))
            #expect(result.code == .invalidRequest)
            #expect(result.reason == .sameLocation)
            #expect(try String(contentsOfFile: source, encoding: .utf8) == "keep")
        }
    }

    @Test(arguments: [FilaJobKind.copy, .move])
    func `Same-item and descendant refusals survive aliases`(_ kind: FilaJobKind) throws {
        let source = scratch.file("payload.txt", contents: "keep")
        let alias = scratch.link("alias", to: scratch.root)
        #expect(run(JobRequest(kind: kind, sources: [source], destination: alias)).reason == .sameLocation)
        let destination = scratch.directory("destination")
        let target = scratch.path("destination/payload.txt")
        #expect(Darwin.link(source, target) == 0)
        #expect(run(JobRequest(kind: kind, sources: [source], destination: destination, overwrite: true)).reason == .sameItem)
        let nested = scratch.directory("tree/nested")
        let nestedAlias = scratch.link("nested-alias", to: nested)
        #expect(run(JobRequest(kind: kind, sources: [scratch.path("tree")], destination: nestedAlias)).reason == .insideSource)
        #expect(try String(contentsOfFile: source, encoding: .utf8) == "keep")
        #expect(try String(contentsOfFile: target, encoding: .utf8) == "keep")
        #expect(try FileManager.default.contentsOfDirectory(atPath: nested).isEmpty)
    }

    @Test(arguments: [FilaJobKind.copy, .move])
    func `File-folder conflicts reject the whole batch before writes`(_ kind: FilaJobKind) throws {
        let first = scratch.file("first.txt", contents: "first")
        let source = scratch.file("payload", contents: "keep")
        let destination = scratch.directory("destination")
        scratch.directory("destination/payload")
        for overwrite in [false, true] {
            let result = run(JobRequest(kind: kind, sources: [first, source], destination: destination, overwrite: overwrite))
            #expect(result.reason == .differentItemKinds)
            #expect(!exists(scratch.path("destination/first.txt")))
            #expect(try String(contentsOfFile: first, encoding: .utf8) == "first")
            #expect(try String(contentsOfFile: source, encoding: .utf8) == "keep")
            #expect(metadata(of: scratch.path("destination/payload")).map { $0.st_mode & S_IFMT == S_IFDIR } == true)
        }
    }

    @Test(arguments: [FilaJobKind.copy, .move])
    func `A directory destination may be reached through a symlink`(_ kind: FilaJobKind) throws {
        let destination = scratch.directory("destination")
        let alias = scratch.link("alias", to: destination)
        let source = scratch.file("payload.txt", contents: "content")
        #expect(run(JobRequest(kind: kind, sources: [source], destination: alias)).code == .success)
        #expect(try String(contentsOfFile: scratch.path("destination/payload.txt"), encoding: .utf8) == "content")
        #expect(metadata(of: alias).map { FileKind(modeBits: $0.st_mode) } == .symbolicLink)
    }

    @Test(arguments: [FilaJobKind.copy, .move])
    func `An approved overwrite never merges a nonempty destination directory`(_ kind: FilaJobKind) throws {
        let source = scratch.directory("tree")
        scratch.file("tree/new.txt", contents: "new")
        let destination = scratch.directory("destination")
        scratch.directory("destination/tree")
        scratch.file("destination/tree/old.txt", contents: "old")
        #expect(run(JobRequest(kind: kind, sources: [source], destination: destination, overwrite: true)).systemError == ENOTEMPTY)
        #expect(try FileManager.default.contentsOfDirectory(atPath: source) == ["new.txt"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path("destination/tree")) == ["old.txt"])
    }

    @Test
    func `Cancelling an overwrite preserves the old destination`() throws {
        scratch.directory("destination")
        let source = scratch.file("payload.txt", contents: "new")
        let target = scratch.file("destination/payload.txt", contents: "old")
        let job = FileJob(request: JobRequest(kind: .copy, sources: [source], destination: scratch.path("destination"), overwrite: true), operations: operations)
        #expect(job.run { _ in job.cancel() }.code == .cancelled)
        #expect(try String(contentsOfFile: target, encoding: .utf8) == "old")
        #expect(try String(contentsOfFile: source, encoding: .utf8) == "new")
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path("destination")) == ["payload.txt"])
    }

    @Test
    func `A failed publication cleans the temporary tree including copied immutable items`() throws {
        let source = scratch.directory("tree")
        let file = scratch.file("tree/kept.txt", contents: "source")
        try #require(lchflags(file, UInt32(UF_IMMUTABLE)) == 0)
        defer { lchflags(file, 0) }
        let destination = scratch.directory("destination")
        let target = scratch.path("destination/tree")
        let outcome = run(JobRequest(kind: .copy, sources: [source], destination: destination)) { _ in
            if !exists(target) {
                scratch.file("destination/tree", contents: "arrived")
            }
        }
        #expect(outcome.systemError == EEXIST)
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination) == ["tree"])
        #expect(try String(contentsOfFile: target, encoding: .utf8) == "arrived")
        #expect(hasFlag(UF_IMMUTABLE, at: file))
    }

    @Test
    func `A copy that cannot read part of the tree fails instead of reporting success`() throws {
        scratch.directory("source/readable")
        scratch.file("source/readable/data.bin", contents: "payload")
        scratch.directory("source/locked")
        scratch.file("source/locked/secret.bin", contents: "payload")
        // Unreadable to its owner as well, so the test means the same thing
        // whether or not it is run as root... except as root, which reads it
        // anyway; hence the enablement below.
        #expect(chmod(scratch.path("source/locked"), 0o000) == 0)
        defer { chmod(scratch.path("source/locked"), 0o755) }
        scratch.directory("destination")

        let outcome = run(JobRequest(
            kind: .copy,
            sources: [scratch.path("source")],
            destination: scratch.path("destination"),
        ))
        #expect(outcome.code != .success)
        #expect(outcome.code != .cancelled)
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path("destination")).isEmpty)
    }

    /// The sealed system volume refuses the temporary beside the target, which
    /// is a fact about the destination, so the destination is what the
    /// failure names — not the file the user copied.
    @Test(.enabled(if: filaVolumeRootIsReadOnly, "the host's volume root is writable"))
    func `A copy into a read-only folder names the destination, not the source`() {
        let name = "fila-readonly-\(UUID().uuidString).txt"
        let source = scratch.file(name, contents: "payload")

        let outcome = run(JobRequest(kind: .copy, sources: [source], destination: "/"))
        #expect(outcome.systemError == EROFS)
        #expect(outcome.path == "/" + name)
        #expect(!exists("/" + name))
    }

    @Test
    func `A cross-volume move never removes what it could not copy`() {
        // Same volume here, so this exercises the ordering rather than the
        // cross-volume path: the copy has to come back clean before anything is
        // removed, and a destination inside the source makes the copy fail.
        scratch.directory("tree/inner")
        let payload = scratch.file("tree/payload.txt", contents: "irreplaceable")

        let outcome = run(JobRequest(
            kind: .move,
            sources: [scratch.path("tree")],
            destination: scratch.path("tree/inner"),
        ))
        #expect(outcome.code != .success)
        #expect(exists(payload))
    }

    // MARK: - Move

    @Test
    func `A move on one volume is a rename`() {
        scratch.directory("destination")
        scratch.file("payload.txt", contents: "bytes")

        #expect(run(JobRequest(
            kind: .move,
            sources: [scratch.path("payload.txt")],
            destination: scratch.path("destination"),
        )).code == .success)

        #expect(!exists(scratch.path("payload.txt")))
        #expect(exists(scratch.path("destination/payload.txt")))
    }

    // MARK: - Delete

    @Test
    func `A permanent delete takes the link, not what it points at`() {
        let target = scratch.file("target.txt")
        scratch.link("pointer", to: target)

        #expect(run(JobRequest(kind: .delete, sources: [scratch.path("pointer")])).code == .success)
        #expect(!exists(scratch.path("pointer")))
        #expect(exists(target))
    }

    @Test(.enabled(if: trashMount != nil))
    func `A delete to the trash moves the file there, keeps it, and notes where it came from`() throws {
        let root = Scratch(parent: trashScratchRoot)
        let name = "keepsake-\(UUID().uuidString).txt"
        let doomed = root.file(name, contents: "recoverable")
        let trashed = FilaTrash.directory(under: try #require(trashMount)) + "/" + name
        try #require(!exists(trashed))
        defer { unlink(trashed) }
        #expect(run(JobRequest(kind: .delete, sources: [doomed], useTrash: true)).code == .success)
        #expect(!exists(doomed))
        #expect(metadata(of: trashed)?.st_size == 11)
        #expect(try extendedAttribute(FilaTrash.originAttribute, at: trashed) == FilaPath.canonical(doomed))
    }

    @Test(.enabled(if: trashMount != nil))
    func `Two deletes of one name both survive in the trash`() throws {
        let root = Scratch(parent: trashScratchRoot)
        root.directory("first")
        root.directory("second")
        let name = "same-name-\(UUID().uuidString).txt"
        let one = root.file("first/" + name, contents: "one")
        let two = root.file("second/" + name, contents: "twotwo")
        let trashed = FilaTrash.directory(under: try #require(trashMount)) + "/" + name
        try #require(!exists(trashed))
        try #require(!exists(trashed + "-1"))
        defer {
            unlink(trashed)
            unlink(trashed + "-1")
        }
        #expect(run(JobRequest(kind: .delete, sources: [one], useTrash: true)).code == .success)
        #expect(run(JobRequest(kind: .delete, sources: [two], useTrash: true)).code == .success)
        #expect(metadata(of: trashed)?.st_size == 3)
        #expect(metadata(of: trashed + "-1")?.st_size == 6)
    }

    // MARK: - Cancellation

    @Test
    func `Cancellation at the first progress update is reported before publication`() {
        scratch.directory("source")
        for index in 0 ..< 200 {
            scratch.file("source/entry-\(index)", contents: "some bytes here")
        }
        scratch.directory("destination")
        scratch.directory("destination/source")

        let job = FileJob(
            request: JobRequest(
                kind: .copy,
                sources: [scratch.path("source")],
                destination: scratch.path("destination"),
                overwrite: true,
            ),
            operations: operations,
        )
        let outcome = job.run { _ in job.cancel() }
        #expect(outcome.code == .cancelled)
    }

    @Test
    func `A job cancelled before it starts never touches anything`() {
        let doomed = scratch.file("payload.txt")
        let job = FileJob(request: JobRequest(kind: .delete, sources: [doomed]), operations: operations)
        job.cancel()
        #expect(job.run { _ in }.code == .cancelled)
        #expect(exists(doomed))
    }

    // MARK: - Progress

    @Test
    func `Progress arrives with unknown totals rather than a counting pre-pass`() {
        scratch.directory("source")
        for index in 0 ..< 30 {
            scratch.file("source/entry-\(index)", contents: "bytes")
        }
        scratch.directory("destination")
        scratch.directory("destination/source")

        let seen = Reported()
        #expect(run(
            JobRequest(
                kind: .copy,
                sources: [scratch.path("source")],
                destination: scratch.path("destination"),
                overwrite: true,
            ),
            report: { seen.append($0) },
        ).code == .success)

        #expect(!seen.values.isEmpty)
        #expect(seen.values.allSatisfy { $0.bytesTotal == 0 && $0.fraction == nil })
        #expect((seen.values.last?.itemsDone ?? 0) > 0)
    }
}

/// Progress arrives on the job's own thread; this just holds what it said.
final class Reported: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [JobProgress] = []

    func append(_ progress: JobProgress) {
        lock.lock()
        storage.append(progress)
        lock.unlock()
    }

    var values: [JobProgress] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}
