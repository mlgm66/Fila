import Darwin
import FilaFileOps
import FilaProtocol
import Foundation
import Testing
import XPC

@Suite("非阻塞删除与还原")
struct RemovalSafetyTests {
    private func confirmed(_ paths: [String], in operations: FileOperations, trashOnly: Bool = false) throws -> JobRequest {
        var request = JobRequest(kind: .delete, sources: paths)
        let items = try paths.map { RemovalIdentity(try operations.details(of: $0).node) }
        request.removal = RemovalSnapshot(items: items, inTrash: trashOnly)
        return request
    }

    @Test func refusesReplacementBeforeFirstWrite() throws {
        let scratch = Scratch()
        let ops = FileOperations(bootstrapRoot: scratch.root)
        let first = scratch.file("first")
        let second = scratch.file("second")
        let request = try confirmed([first, second], in: ops)
        try FileManager.default.moveItem(atPath: second, toPath: scratch.path("saved"))
        scratch.file("second", contents: "replacement")
        let result = FileJob(request: request, operations: ops).run { _ in }
        #expect(result.systemError == ESTALE)
        #expect(exists(first))
        #expect(try String(contentsOfFile: second, encoding: .utf8) == "replacement")
    }

    @Test(arguments: [true, false])
    func rechecksAfterProgress(_ trash: Bool) throws {
        let scratch = Scratch()
        let ops = FileOperations(bootstrapRoot: scratch.root)
        let file = scratch.file("selected")
        var request = try confirmed([file], in: ops)
        request.useTrash = trash
        var swapped = false
        let result = FileJob(request: request, operations: ops).run { _ in
            guard !swapped else { return }
            swapped = true
            try? FileManager.default.moveItem(atPath: file, toPath: scratch.path("kept"))
            scratch.file("selected", contents: "new")
        }
        #expect(swapped)
        #expect(result.systemError == ESTALE)
        #expect(exists(scratch.path("kept")))
        #expect(try String(contentsOfFile: file, encoding: .utf8) == "new")
    }

    @Test func rejectsRedirectedTrashAndNonTrashPaths() throws {
        let scratch = Scratch()
        let ops = FileOperations(bootstrapRoot: scratch.root)
        let other = scratch.directory("other")
        let file = scratch.file("other/keep")
        let alias = scratch.link(FilaTrash.directoryName, to: other)
        for path in [file, alias + "/keep"] {
            let request = try confirmed([path], in: ops, trashOnly: true)
            #expect(FileJob(request: request, operations: ops).run { _ in }.code != .success)
            #expect(exists(file))
        }
    }

    @Test func emptyTrashOnlyRemovesConfirmedChildren() throws {
        let scratch = Scratch()
        let ops = FileOperations(bootstrapRoot: scratch.root)
        let outside = scratch.file("outside")
        let trash = scratch.directory(FilaTrash.directoryName)
        let child = scratch.file(FilaTrash.directoryName + "/.hidden")
        let link = scratch.link(FilaTrash.directoryName + "/link", to: outside)
        let request = try confirmed([child, link], in: ops, trashOnly: true)
        let new = scratch.file(FilaTrash.directoryName + "/later")
        let wire = xpc_dictionary_create(nil, nil, 0)
        request.encode(into: wire)
        let decoded = try #require(JobRequest(decoding: wire))
        #expect(decoded == request)
        #expect(FileJob(request: decoded, operations: ops).run { _ in }.code == .success)
        #expect(exists(outside) && exists(trash) && exists(new))
        #expect(!exists(child) && metadata(of: link) == nil)
    }

    @Test func listedTreeAndMixedLinksKeepIndependentRecords() throws {
        let scratch = Scratch()
        let ops = FileOperations(bootstrapRoot: scratch.root)
        let regular = scratch.file("regular")
        let linked = scratch.file("linked")
        let sibling = scratch.path("sibling")
        try FileManager.default.linkItem(atPath: linked, toPath: sibling)
        let folder = scratch.directory("folder")
        scratch.file("folder/file")
        let id = UUID()
        var move = try confirmed([regular, linked, folder], in: ops)
        move.useTrash = true
        move.trashID = id
        #expect(FileJob(request: move, operations: ops).run { _ in }.code == .success)
        let trash = scratch.path(FilaTrash.directoryName)
        #expect(try ops.extendedAttribute(FilaTrash.jobAttribute, at: trash + "/regular") == Data(id.uuidString.utf8))
        #expect(throws: FilaFailure.self) { try ops.extendedAttribute(FilaTrash.jobAttribute, at: sibling) }
        let listed = try DirectoryListing(path: trash).nextPage().entries
        #expect(listed.count == 3)
        var empty = JobRequest(kind: .delete, sources: listed.map { trash + "/" + $0.name })
        empty.removal = RemovalSnapshot(items: listed.map(RemovalIdentity.init), inTrash: true)
        #expect(FileJob(request: empty, operations: ops).run { _ in }.code == .success)
        #expect(try DirectoryListing(path: trash).nextPage().entries.isEmpty)
        #expect(exists(sibling))
    }

    @Test func selectionRejectsReusedNames() throws {
        let scratch = Scratch()
        let ops = FileOperations(bootstrapRoot: scratch.root)
        let item = scratch.file("name")
        let selection = RemovalIdentity(try ops.details(of: item).node)
        #expect(try selection.matchesSelection(ops.details(of: item).node))
        try FileManager.default.moveItem(atPath: item, toPath: scratch.path("old"))
        scratch.file("name")
        #expect(try !selection.matchesSelection(ops.details(of: item).node))
    }

    @Test func cancellationKeepsRemainingEntries() throws {
        let scratch = Scratch()
        let ops = FileOperations(bootstrapRoot: scratch.root)
        let paths = [scratch.file("one"), scratch.file("two")]
        let job = FileJob(request: try confirmed(paths, in: ops), operations: ops)
        let result = job.run { _ in job.cancel() }
        #expect(result.code == .cancelled)
        #expect(paths.allSatisfy { exists($0) })
    }

    @Test func invalidSnapshotCannotBecomeUncheckedDeletion() throws {
        let scratch = Scratch()
        let ops = FileOperations(bootstrapRoot: scratch.root)
        let file = scratch.file("safe")
        var request = try confirmed([file], in: ops)
        request.sources.append(scratch.file("another"))
        let wire = xpc_dictionary_create(nil, nil, 0)
        request.encode(into: wire)
        #expect(JobRequest(decoding: wire) == nil)
        #expect(FileJob(request: request, operations: ops).run { _ in }.code == .invalidRequest)
        xpc_dictionary_set_bool(wire, FilaWireKey.removal, true)
        #expect(JobRequest(decoding: wire) == nil)
        #expect(exists(file))
    }

    @Test func restoreRejectsChangedOrigin() throws {
        let scratch = Scratch()
        let ops = FileOperations(bootstrapRoot: scratch.root)
        let original = scratch.file("old")
        let trashed = FilaTrash.directory(under: scratch.root) + "/old"
        let moved = JobRequest(kind: .delete, sources: [original], useTrash: true)
        #expect(FileJob(request: moved, operations: ops).run { _ in }.code == .success)
        var restore = JobRequest(kind: .restore, sources: [trashed])
        let entry = RemovalIdentity(try ops.details(of: trashed).node)
        restore.removal = RemovalSnapshot(items: [entry], inTrash: true, origin: original)
        let wire = xpc_dictionary_create(nil, nil, 0)
        restore.encode(into: wire)
        #expect(JobRequest(decoding: wire) == restore)
        let other = scratch.path("other")
        setExtendedAttribute(FilaTrash.originAttribute, to: other, at: trashed)
        let result = FileJob(request: restore, operations: ops).run { _ in }
        #expect(result.systemError == ESTALE)
        #expect(exists(trashed) && !exists(other) && !exists(original))
    }
}
