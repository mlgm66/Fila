import FilaClient
import FilaFileOps
import FilaProtocol
import Foundation
import Testing

@MainActor
struct RemovalBatchTests {
    private func node(_ name: String) -> FileNode {
        FileNode(name: name, kind: .regular, size: 4, allocatedSize: 8, modified: 2, created: 1, accessed: 3,
                 mode: 0o644, ownerID: 501, groupID: 501, systemFlags: 0, linkCount: 1, inode: 42)
    }

    @Test func collectsAllPagesAndHiddenNames() async throws {
        let trash = "/tmp/.fila-trash"
        var pages = [[node("a")], [node(".hidden"), node("b")]].makeIterator()
        let request = try await RemovalBatch.emptyTrash(in: trash) { pages.next() }
        #expect(request?.sources == ["a", ".hidden", "b"].map { trash + "/" + $0 })
        #expect(request?.removal?.items.count == 3)
        #expect(request?.removal?.inTrash == true)
        #expect(request?.kind == .delete && request?.useTrash == false && request?.overrideGuard == false)
    }

    @Test func missingEmptyInterruptedOrUnsafeListings() async throws {
        let trash = "/tmp/.fila-trash"
        let empty = try await RemovalBatch.emptyTrash(in: trash) { nil }
        let missing = try await RemovalBatch.emptyTrash(in: trash) { throw FilaFailure(errno: ENOENT) }
        #expect(empty == nil && missing == nil)
        for code in [ENOENT, ECONNRESET, EIO, EACCES] {
            var first = true
            do {
                _ = try await RemovalBatch.emptyTrash(in: trash) {
                    if first { first = false; return [node("one")] }
                    throw FilaFailure(errno: code)
                }
                Issue.record("不完整列表必须中止")
            } catch let error as FilaFailure { #expect(error.systemError == code) }
        }
        for names in [[".."], ["a/b"], [""], ["a", "a"], ["."], ["a\0b"]] {
            var page: [FileNode]? = names.map(node)
            do {
                _ = try await RemovalBatch.emptyTrash(in: trash) {
                    defer { page = nil }
                    return page
                }
                Issue.record("不安全的名称必须拒绝")
            } catch let error as FilaFailure { #expect(error.code == .invalidRequest) }
        }
    }

    @Test func restoreContinuesAfterConflictButStopsOnDisconnectOrCancellation() async {
        for limit in [ECONNRESET, ECANCELED, 0] {
            var tried: [String] = []
            do {
                try await RemovalBatch.restore(["a", "b", "c"]) { path in
                    tried.append(path)
                    if path == "a" { throw FilaFailure(errno: EEXIST) }
                    if path == "b", limit == ECANCELED { throw CancellationError() }
                    if path == "b", limit != 0 { throw FilaFailure(errno: limit) }
                }
                Issue.record("首个失败不能丢失")
            } catch {
                #expect((error as? FilaFailure)?.systemError == EEXIST)
            }
            #expect(tried == (limit == 0 ? ["a", "b", "c"] : ["a", "b"]))
        }
    }

    @Test func overlappingWorkRefusedUntilRelease() async throws {
        let batch = RemovalBatch()
        do {
            try await batch.perform(["/dir/child", "/another"]) {
                for target in ["/dir", "/dir/child", "/dir/child/item", "/another"] {
                    do {
                        try await batch.perform([target]) { Issue.record("重复提交") }
                    } catch let error as FilaFailure { #expect(error.systemError == EBUSY) }
                }
                try await batch.perform(["/dir/child2"]) {}
                throw CancellationError()
            }
        } catch is CancellationError {}
        try await batch.perform(["/dir"]) {}
    }
}
