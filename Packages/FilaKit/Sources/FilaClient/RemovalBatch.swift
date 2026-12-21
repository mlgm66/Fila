import FilaFileOps
import FilaProtocol
import Foundation

@MainActor
public final class RemovalBatch {
    private var active = Set<String>()

    public init() {}

    public func perform(_ paths: [String], body: () async throws -> Void) async throws {
        let names = Set(paths)
        guard !names.isEmpty, names.count == paths.count else { throw FilaFailure(code: .invalidRequest) }
        if !active.isEmpty, Self.overlaps(names, active) || Self.overlaps(active, names) {
            throw FilaFailure(errno: EBUSY)
        }
        active.formUnion(names)
        defer { active.subtract(names) }
        try await body()
    }

    private static func overlaps(_ paths: Set<String>, _ roots: Set<String>) -> Bool {
        paths.contains { path in
            var ancestor = path
            while !ancestor.isEmpty {
                if roots.contains(ancestor) { return true }
                if ancestor == "/" { break }
                ancestor = (ancestor as NSString).deletingLastPathComponent
            }
            return false
        }
    }

    public static func emptyTrash(in directory: String, nextPage: () async throws -> [FileNode]?) async throws -> JobRequest? {
        guard directory.hasPrefix("/"), (directory as NSString).lastPathComponent == FilaTrash.directoryName else {
            throw FilaFailure(code: .invalidRequest)
        }
        var paths: [String] = []
        var items: [RemovalIdentity] = []
        var names = Set<String>()
        do {
            while let page = try await nextPage() {
                try Task.checkCancellation()
                for node in page {
                    let name = node.name
                    guard !name.isEmpty, name != ".", name != "..", !name.utf8.contains(0), !name.utf8.contains(47),
                          names.insert(name).inserted else { throw FilaFailure(code: .invalidRequest, path: directory) }
                    paths.append(directory + "/" + name)
                    items.append(RemovalIdentity(node))
                }
            }
        } catch let failure as FilaFailure where paths.isEmpty && (failure.code == .notFound || failure.systemError == ENOENT) {
            return nil
        }
        guard !paths.isEmpty else { return nil }
        var request = JobRequest(kind: .delete, sources: paths)
        request.removal = RemovalSnapshot(items: items, inTrash: true)
        return request
    }

    public static func restore(_ paths: [String], item: (String) async throws -> Void) async throws {
        var firstFailure: Error?
        for path in paths {
            do {
                try Task.checkCancellation()
                try await item(path)
            } catch {
                if firstFailure == nil { firstFailure = error }
                let failure = error as? FilaFailure
                if error is CancellationError || failure?.code == .cancelled || failure?.systemError == ECONNRESET {
                    break
                }
            }
        }
        if let firstFailure { throw firstFailure }
    }
}
