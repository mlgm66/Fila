import FilaClient
import FilaProtocol
import Foundation

// MARK: - Inverses

@MainActor
extension OperationCenter {
    /// The job identity and canonical origin survive cross-volume copying.
    /// Matching both keeps an old Undo from picking up a later deletion.
    func putBack(_ origins: [String], identity: UUID, operation: UUID) async throws {
        var byVolume: [String: [String]] = [:]
        for origin in origins {
            try Task.checkCancellation()
            let directory = (origin as NSString).deletingLastPathComponent
            let volume = try await session.perform(retryOnDisconnect: true) {
                try await $0.volumeInfo(for: directory)
            }
            byVolume[volume.mountPoint, default: []].append(origin)
        }
        for (mountPoint, group) in byVolume {
            let found = try await locate(group, identity: identity, inTrashOf: mountPoint)
            for origin in group {
                guard let source = found[origin] else { throw FilaFailure(code: .notFound, path: origin) }
                try await restore(source, to: origin, identity: identity, operation: operation)
            }
        }
    }

    func indexTaggedTrash(_ tracked: [(String, [IndexedTagItem])], job: UUID) async {
        var volumes: [String: [String]] = [:]
        for (origin, _) in tracked {
            let parent = (origin as NSString).deletingLastPathComponent
            if let volume = try? await session.perform({ try await $0.volumeInfo(for: parent) }) {
                volumes[volume.mountPoint, default: []].append(origin)
            }
        }
        for (mount, origins) in volumes {
            guard let found = try? await locate(origins, identity: job, inTrashOf: mount) else { continue }
            for (path, items) in tracked {
                if let destination = found[path] {
                    FileTagStore.shared.relocated(from: path, to: destination, items: items)
                }
            }
        }
    }

    private func locate(
        _ origins: [String],
        identity: UUID,
        inTrashOf mountPoint: String,
    ) async throws -> [String: String] {
        guard let backend = session.hello?.backend else { return [:] }
        let directory = LocalFileBackend.trashDirectory(backend: backend, volume: mountPoint)
        let wanted = Set(origins)
        var found: [String: String] = [:]
        for try await page in DirectoryReader.pages(in: directory, session: session) {
            for node in page {
                let path = Self.join(directory, node.name)
                do {
                    let recorded = try await session.perform(retryOnDisconnect: true) {
                        try await $0.extendedAttribute(FilaTrash.jobAttribute, at: path)
                    }
                    guard recorded == Data(identity.uuidString.utf8) else { continue }
                    let data = try await session.perform(retryOnDisconnect: true) {
                        try await $0.extendedAttribute(FilaTrash.originAttribute, at: path)
                    }
                    guard let origin = String(data: data, encoding: .utf8), wanted.contains(origin) else { continue }
                    // Ambiguous records must never pick an arbitrary file.
                    guard found[origin] == nil else { throw FilaFailure(code: .invalidRequest, path: path) }
                    found[origin] = path
                } catch let failure as FilaFailure where failure.systemError == ENOATTR || failure.code == .notFound {
                    continue
                }
            }
        }
        return found
    }

    func putBack(trashed paths: [String], selection: [String: RemovalIdentity]?, operation: UUID) async throws {
        try await RemovalBatch.restore(paths) { path in
            let data = try await session.perform(retryOnDisconnect: true) {
                try await $0.extendedAttribute(FilaTrash.originAttribute, at: path)
            }
            guard let origin = String(data: data, encoding: .utf8), origin.hasPrefix("/"), !origin.utf8.contains(0) else {
                throw FilaFailure(code: .operationFailed, systemError: ENOATTR, path: path)
            }
            try await restore(path, to: origin, selection: selection, operation: operation)
        }
    }

    private func restore(
        _ path: String, to original: String, identity: UUID? = nil,
        selection: [String: RemovalIdentity]? = nil, operation: UUID,
    ) async throws {
        try Task.checkCancellation()
        let details = try await session.perform(retryOnDisconnect: true) { try await $0.details(of: path) }
        if let selection, selection[path]?.matchesSelection(details.node) != true {
            throw FilaFailure(errno: ESTALE, path: path)
        }
        let tags = FileTagStore.shared
        let originals = tags.indexedItems(under: path)
        var request = JobRequest(
            kind: .restore, sources: [details.path], destination: (original as NSString).deletingLastPathComponent,
            trashID: identity,
        )
        request.removal = RemovalSnapshot(items: [RemovalIdentity(details.node)], inTrash: true, origin: original)
        let outcome = try await awaitChildJob(request, operation: operation)
        guard outcome.code == .success else { throw outcome }
        tags.relocated(from: path, to: original, items: originals)
        restored(from: path, to: original, operation: operation)
    }

    private static func join(_ directory: String, _ name: String) -> String {
        directory == "/" ? "/" + name : directory + "/" + name
    }
}
