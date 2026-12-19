import Darwin
@testable import FilaFileOps
import FilaProtocol
import Foundation
import Testing

@Suite("Folder safety")
struct FolderSafetyTests {
    let source = Scratch()
    let target = Scratch()

    private func job(_ kind: FilaJobKind, _ conflict: JobRequest.FolderConflict, into destination: Scratch) -> FileJob {
        let request = JobRequest(kind: kind, sources: [source.path("folder")], destination: destination.root, folderConflict: conflict)
        return FileJob(request: request, operations: FileOperations(bootstrapRoot: ""))
    }

    @Test(arguments: [FilaJobKind.copy, .move], [false, true])
    func swappedMergeRoot(_ kind: FilaJobKind, swapSource: Bool) throws {
        let incoming = source.directory("folder")
        let previous = target.directory("folder")
        source.file("folder/new", contents: "incoming")
        target.file("folder/keep", contents: "original")
        let changed = swapSource ? source : target
        var replaced = false
        let result = job(kind, .merge, into: target).run { _ in
            guard !replaced else { return }
            replaced = true
            guard rename(changed.path("folder"), changed.path("saved")) == 0 else {
                Issue.record("无法保留原目录")
                return
            }
            changed.directory("folder")
            changed.file("folder/new", contents: "replacement")
        }
        #expect(replaced)
        #expect(result.systemError == ESTALE)
        #expect(result.path == changed.path("folder"))
        #expect(try String(contentsOfFile: changed.path("folder/new"), encoding: .utf8) == "replacement")
        let oldSource = swapSource ? source.path("saved") : incoming
        let oldTarget = swapSource ? previous : target.path("saved")
        #expect(try String(contentsOfFile: oldSource + "/new", encoding: .utf8) == "incoming")
        #expect(try String(contentsOfFile: oldTarget + "/keep", encoding: .utf8) == "original")
        #expect(!exists(oldTarget + "/new"))
    }

    @Test(arguments: [FilaJobKind.copy, .move])
    func replacedTargetAtCommit(_ kind: FilaJobKind) throws {
        source.directory("folder")
        target.directory("folder")
        let incoming = source.file("folder/new", contents: "incoming")
        target.file("folder/keep", contents: "original")
        let work = job(kind, .replace, into: target)
        var replaced = false
        let result = work.run { progress in
            guard progress.isCommitting, !replaced else { return }
            replaced = true
            work.cancel()
            work.cancel()
            guard rename(target.path("folder"), target.path("saved")) == 0 else {
                Issue.record("无法保留原目录")
                return
            }
            target.directory("folder")
            target.file("folder/keep", contents: "replacement")
        }
        #expect(replaced)
        #expect(!work.isCancelled)
        #expect(result.systemError == ESTALE)
        #expect(result.path == target.path("folder"))
        #expect(try String(contentsOfFile: incoming, encoding: .utf8) == "incoming")
        #expect(try String(contentsOfFile: target.path("folder/keep"), encoding: .utf8) == "replacement")
        #expect(try String(contentsOfFile: target.path("saved/keep"), encoding: .utf8) == "original")
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.root).sorted() == ["folder", "saved"])
    }

    @Test(arguments: [FilaJobKind.copy, .move])
    func mergeWithMultipleHardLinkNames(_ kind: FilaJobKind) throws {
        source.directory("folder")
        target.directory("folder")
        let shared = source.file("folder/a", contents: "common")
        let current = target.path("folder/a")
        let alias = target.path("folder/b")
        let outside = source.path("outside")
        for name in [current, alias, outside] { try #require(link(shared, name) == 0) }
        let inode = try #require(metadata(of: shared)?.st_ino)
        setExtendedAttribute("com.fila.test", to: "kept", at: shared)
        source.file("folder/b", contents: "independent")
        let result = job(kind, .merge, into: target).run { _ in }
        #expect(result.code == .success)
        #expect(exists(shared) == (kind == .copy))
        #expect(metadata(of: current)?.st_ino == inode)
        #expect(metadata(of: outside)?.st_ino == inode)
        #expect(metadata(of: current)?.st_nlink == (kind == .copy ? 3 : 2))
        #expect(extendedAttribute("com.fila.test", at: current) == "kept")
        #expect(try String(contentsOfFile: outside, encoding: .utf8) == "common")
        #expect(metadata(of: alias)?.st_ino != inode)
        #expect(try String(contentsOfFile: alias, encoding: .utf8) == "independent")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["FILA_JOB_TEST_VOLUME"] != nil),
          arguments: [FilaJobKind.copy, .move], [false, true])
    func changedItemDuringCrossVolumeMerge(_ kind: FilaJobKind, swapSource: Bool) throws {
        try checkCrossVolumeSwap(kind, merging: true, swapSource: swapSource)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["FILA_JOB_TEST_VOLUME"] != nil),
          arguments: [FilaJobKind.copy, .move], [false, true])
    func changedItemDuringCrossVolumeOverwrite(_ kind: FilaJobKind, swapSource: Bool) throws {
        try checkCrossVolumeSwap(kind, merging: false, swapSource: swapSource)
    }

    private func checkCrossVolumeSwap(_ kind: FilaJobKind, merging: Bool, swapSource: Bool) throws {
        let destination = Scratch(parent: try #require(ProcessInfo.processInfo.environment["FILA_JOB_TEST_VOLUME"]))
        let folder = source.directory("folder")
        let into = destination.directory("folder")
        try #require(metadata(of: folder)?.st_dev != metadata(of: into)?.st_dev)
        let incoming = source.file("folder/new", contents: "incoming")
        let existing = destination.file("folder/new", contents: "previous")
        let changed = swapSource ? source : destination
        var copying = false
        var swapped = false
        func transfer() -> FileJob {
            if merging { return job(kind, .merge, into: destination) }
            let request = JobRequest(kind: kind, sources: [incoming], destination: into, overwrite: true)
            return FileJob(request: request, operations: FileOperations(bootstrapRoot: ""))
        }
        let result = transfer().run { progress in
            if progress.currentPath == folder { usleep(120_000) }
            guard progress.currentPath == incoming, !swapped else { return }
            if !copying {
                copying = true
                usleep(120_000)
                return
            }
            swapped = true
            guard rename(changed.path("folder/new"), changed.path("saved")) == 0 else {
                Issue.record("无法保留原文件")
                return
            }
            changed.file("folder/new", contents: "replacement")
        }
        #expect(swapped)
        #expect(result.systemError == ESTALE)
        #expect(result.path == (swapSource ? incoming : existing))
        #expect(try String(contentsOfFile: incoming, encoding: .utf8) == (swapSource ? "replacement" : "incoming"))
        #expect(try String(contentsOfFile: existing, encoding: .utf8) == (swapSource ? "previous" : "replacement"))
        #expect(try String(contentsOfFile: changed.path("saved"), encoding: .utf8) == (swapSource ? "incoming" : "previous"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: into) == ["new"])

        let retry = transfer().run { _ in }
        #expect(retry.code == .success)
        #expect(exists(incoming) == (kind == .copy))
        #expect(try String(contentsOfFile: existing, encoding: .utf8) == (swapSource ? "replacement" : "incoming"))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["FILA_JOB_TEST_VOLUME"] != nil))
    func crossVolumeSourceChangesDuringCommit() throws {
        let destination = Scratch(parent: try #require(ProcessInfo.processInfo.environment["FILA_JOB_TEST_VOLUME"]))
        let from = source.directory("folder")
        let into = destination.directory("folder")
        try #require(metadata(of: from)?.st_dev != metadata(of: into)?.st_dev)
        source.file("folder/new", contents: "incoming")
        destination.file("folder/old", contents: "previous")
        let job = job(.move, .replace, into: destination)
        var edited = false
        let result = job.run { progress in
            guard progress.isCommitting, !edited else { return }
            edited = true
            source.file("folder/late", contents: "after staging")
            job.cancel()
        }
        #expect(edited)
        #expect(result.code == .operationFailed)
        #expect(result.systemError == ESTALE)
        #expect(result.reason == .partialTransfer)
        #expect(result.path == from)
        #expect(result.recoveryPaths == [destination.path("folder.bak")])
        #expect(try String(contentsOfFile: from + "/late", encoding: .utf8) == "after staging")
        #expect(try String(contentsOfFile: from + "/new", encoding: .utf8) == "incoming")
        #expect(try String(contentsOfFile: into + "/new", encoding: .utf8) == "incoming")
        #expect(try String(contentsOfFile: destination.path("folder.bak/old"), encoding: .utf8) == "previous")
        #expect(!exists(source.path("folder.bak")))
    }

    @Test
    func cancelledAtFirstMergeChild() throws {
        let folder = source.directory("folder")
        target.directory("folder")
        let incoming = source.file("folder/new", contents: "incoming")
        let existing = target.file("folder/new", contents: "previous")
        let work = job(.move, .merge, into: target)
        var stopped = false
        let result = work.run { progress in
            if progress.currentPath == folder { usleep(120_000) }
            guard progress.currentPath == incoming, !stopped else { return }
            stopped = true
            work.cancel()
            work.cancel()
        }
        #expect(stopped)
        #expect(result.code == .cancelled)
        #expect(try String(contentsOfFile: incoming, encoding: .utf8) == "incoming")
        #expect(try String(contentsOfFile: existing, encoding: .utf8) == "previous")
    }

    @Test(arguments: [FilaJobKind.copy, .move])
    func changedMergeTargetAtChildProgress(_ kind: FilaJobKind) throws {
        let folder = source.directory("folder")
        let destination = target.directory("folder")
        let incoming = source.file("folder/new", contents: "incoming")
        target.file("folder/new", contents: "previous")
        var changed = false
        let result = job(kind, .merge, into: target).run { progress in
            if progress.currentPath == folder { usleep(120_000) }
            guard progress.currentPath == incoming, !changed else { return }
            changed = true
            guard rename(destination, target.path("saved")) == 0 else {
                Issue.record("无法保留原目录")
                return
            }
            target.directory("folder")
            target.file("folder/new", contents: "replacement")
        }
        #expect(changed)
        #expect(result.systemError == ESTALE)
        #expect(try String(contentsOfFile: target.path("folder/new"), encoding: .utf8) == "replacement")
        #expect(try String(contentsOfFile: target.path("saved/new"), encoding: .utf8) == "previous")
        #expect(try String(contentsOfFile: incoming, encoding: .utf8) == "incoming")
    }

    @Test(arguments: [FilaJobKind.copy, .move])
    func replacedSourceBeforeStaging(_ kind: FilaJobKind) throws {
        let folder = source.directory("folder")
        target.directory("folder")
        source.file("folder/new", contents: "incoming")
        let prior = target.file("folder/old", contents: "previous")
        var changed = false
        let result = job(kind, .replace, into: target).run { _ in
            guard !changed else { return }
            changed = true
            guard rename(folder, source.path("saved")) == 0 else {
                Issue.record("无法保留原目录")
                return
            }
            source.directory("folder")
            source.file("folder/new", contents: "replacement")
        }
        #expect(changed)
        #expect(result.systemError == ESTALE)
        #expect(result.path == folder)
        #expect(try String(contentsOfFile: source.path("folder/new"), encoding: .utf8) == "replacement")
        #expect(try String(contentsOfFile: source.path("saved/new"), encoding: .utf8) == "incoming")
        #expect(try String(contentsOfFile: prior, encoding: .utf8) == "previous")
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.root) == ["folder"])
    }
}
