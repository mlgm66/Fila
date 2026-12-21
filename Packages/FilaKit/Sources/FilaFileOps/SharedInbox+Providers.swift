import Foundation
import UniformTypeIdentifiers

extension SharedInbox {
    @MainActor
    public static func saveProviders(
        _ providers: [NSItemProvider], in inbox: URL, progress: (Int) -> Void,
    ) async -> (saved: Int, firstError: Error?) {
        var saved = 0
        var failure: Error?
        for (index, provider) in providers.enumerated() {
            if Task.isCancelled { return (saved, CancellationError()) }
            progress(index + 1)
            do {
                try await saveProvider(provider, in: inbox)
                saved += 1
            } catch {
                if failure == nil { failure = error }
            }
        }
        return (saved, failure)
    }

    static func fileURL(from item: NSSecureCoding?) -> URL? {
        let url: URL?
        if let value = item as? URL {
            url = value
        } else if let bytes = item as? Data {
            url = URL(dataRepresentation: bytes, relativeTo: nil)
        } else if let string = item as? String {
            url = string.hasPrefix("/") ? URL(fileURLWithPath: string) : URL(string: string)
        } else {
            return nil
        }
        guard let url, url.isFileURL, url.host?.isEmpty != false || url.host == "localhost",
              url.path.hasPrefix("/"), !url.path.utf8.contains(0) else { return nil }
        return url
    }

    @MainActor
    private static func saveProvider(_ provider: NSItemProvider, in inbox: URL) async throws {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        let files = types.filter { !$0.conforms(to: .url) && ($0.conforms(to: .data) || $0.conforms(to: .directory)) }
        let generic: [UTType] = [.data, .item, .content]
        var formats = files.filter { !generic.contains($0) } + files.filter { generic.contains($0) }
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            formats.append(.fileURL)
        }
        if !types.contains(where: { $0.conforms(to: .url) }), provider.hasItemConformingToTypeIdentifier(UTType.item.identifier) {
            formats.append(.item)
        }
        let suggestion = provider.suggestedName
        var firstError: Error?
        for type in formats {
            let ext = type.preferredFilenameExtension
            do {
                let saved: Bool = try await withCheckedThrowingContinuation { continuation in
                    @Sendable func receive(_ url: URL?, _ error: Error?) {
                        guard let url, url.isFileURL else {
                            if let error { continuation.resume(throwing: error) }
                            else { continuation.resume(returning: false) }
                            return
                        }
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        do {
                            let name = sanitizedName(suggestion, fallback: url.lastPathComponent)
                            try save(url, suggestedName: name, in: inbox, preferredExtension: ext)
                            continuation.resume(returning: true)
                        } catch { continuation.resume(throwing: WriteFailure(error: error)) }
                    }
                    if type == .fileURL {
                        provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, error in
                            receive(fileURL(from: item), error)
                        }
                    } else {
                        provider.loadFileRepresentation(forTypeIdentifier: type.identifier, completionHandler: receive)
                    }
                }
                if saved { return }
            } catch let failure as WriteFailure {
                throw failure.error
            } catch {
                if firstError == nil { firstError = error }
            }
        }

        guard let type = files.first(where: { $0.conforms(to: .data) }) else {
            throw firstError ?? POSIXError(.ENOTSUP)
        }
        let ext = type.preferredFilenameExtension
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, error in
                do {
                    guard let data else { throw error ?? POSIXError(.ENOTSUP) }
                    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    try data.write(to: temporary, options: .withoutOverwriting)
                    defer { try? FileManager.default.removeItem(at: temporary) }
                    let name = sanitizedName(suggestion, fallback: "Untitled")
                    try save(temporary, suggestedName: name, in: inbox, preferredExtension: ext)
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    private struct WriteFailure: Error {
        let error: Error
    }
}
