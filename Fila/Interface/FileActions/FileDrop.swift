import AlertController
import FilaBackendKit
import FilaBackendUI
import FilaClient
import FilaProtocol
import UIKit
import UniformTypeIdentifiers

/// A drop, onto any screen: the local browser's folders, a share's folders
/// (through `BackendShell.drop`) and the music library (through
/// `BackendShell.receiveFiles`) all end here, and everything they carry goes
/// through `FileDelivery` or the one transfer.
///
/// Both entry points run synchronously as far as asking another app for its
/// files: UIKit wants a drop's item providers asked before `performDrop`
/// returns. What arrives lands in a workspace removed once the drop is done.
@MainActor
enum FileDrop {
    /// Files dragged inside Fila land after one question, Copy or Move; files
    /// from another app are imported, which is always a copy. What is already
    /// in `folder` is left out. Declining the question, or a failed Copy or
    /// Move, drops the whole drop.
    static func receive(_ items: [UIDragItem], into folder: FileReference, from presenter: UIViewController) {
        let dragged = FileReference.dragged(items).filter { !$0.isAlreadyIn(folder) }
        let arrivals = Arrivals(items, conformingTo: [.data, .directory])
        Task {
            defer { arrivals.release() }
            if !dragged.isEmpty {
                guard let mode = await askCopyOrMove(into: folder, from: presenter),
                      await FileDelivery.deliver(dragged, into: folder, mode: mode, from: presenter)
                else { return }
            }
            await FileDelivery.importFiles(count: arrivals.files.count, into: folder, from: presenter) { index, _ in
                try await arrivals.files[index]()
            }
        }
    }

    /// The dropped files that are one of `types`, as local paths, for
    /// `receive`: local files where they are, a share's and another app's
    /// copied into the workspace behind the progress card first. Nothing is
    /// called when no file is one of `types`, or on Cancel; a failure is
    /// reported here.
    static func receiveFiles(
        _ items: [UIDragItem],
        conformingTo types: [UTType],
        from presenter: UIViewController,
        _ receive: @escaping @MainActor ([String]) async -> Void,
    ) {
        var paths: [String] = []
        var shares: [BackendID: [FileLocation]] = [:]
        for file in FileReference.dragged(items) where file.isFile(of: types) {
            switch file {
            case let .local(path): paths.append(path)
            case let .remote(location): shares[location.backend, default: []].append(location)
            }
        }
        let arrivals = Arrivals(items, conformingTo: types)
        guard !paths.isEmpty || !shares.isEmpty || !arrivals.files.isEmpty else { return }
        Task {
            defer { arrivals.release() }
            do {
                let fetched = try await ProgressCard.run(
                    title: String(localized: "Preparing…"),
                    message: String(localized: "Loading the selected file for import."),
                    cancellable: true,
                    from: presenter,
                ) { _ in
                    var fetched: [String] = []
                    for locations in shares.values {
                        let workspace = try arrivals.workspace()
                        try await fetch(locations, into: workspace)
                        let folder = try workspace.directory()
                        fetched += locations.map { folder.appendingPathComponent($0.path.name ?? "").path }
                    }
                    for file in arrivals.files {
                        try await fetched.append(file().path)
                    }
                    return fetched
                }
                await receive(paths + fetched)
            } catch {
                FileDelivery.reportImport(error)
            }
        }
    }

    /// A share's files into a local folder, through the one transfer. Not
    /// through `FileDelivery`: that reports its own failure, and an alert
    /// presented from inside the card's work covers the card.
    private static func fetch(_ locations: [FileLocation], into workspace: DropWorkspace) async throws {
        let outcome = try await FileSession.shared.operations.copyForDrop(locations, into: workspace)
        if let failure = outcome.failure {
            throw outcome.wasCancelled ? CancellationError() : failure
        }
    }

    /// Nil when the card is cancelled or tapped away.
    private static func askCopyOrMove(into folder: FileReference, from presenter: UIViewController) async -> TransferMode? {
        await CardQuestion.ask(whenGone: nil, from: presenter) { reply in
            let alert = FilaAlertViewController(
                title: .init(folder.name),
                message: String.LocalizationValue("Copy keeps the originals. Move takes them out of their current folder."),
            ) { context in
                context.allowSimpleDispose()
                // Three actions stack: the choices first, Cancel last and plain.
                context.addAction(title: String.LocalizationValue("Move Here"), role: .normal) { reply(context, TransferMode.move) }
                context.addAction(title: String.LocalizationValue("Copy Here"), role: .normal) { reply(context, TransferMode.copy) }
                context.addAction(title: String.LocalizationValue("Cancel"), role: .cancel) { reply(context, nil) }
            }
            alert.shouldDismissWhenTappedAround = true
            return alert
        }
    }

    /// Another app's files in a drop, asked for at once, each into a folder of
    /// its own under one workspace, so two of the same name never meet. A file
    /// that could not be asked for fails when it is awaited, on its own.
    @MainActor
    private final class Arrivals {
        private var workspaces: [DropWorkspace] = []
        private(set) var files: [@Sendable () async throws -> URL] = []

        init(_ items: [UIDragItem], conformingTo types: [UTType]) {
            for item in items where item.localObject == nil {
                let provider = item.itemProvider
                guard provider.fileTypeIdentifier(conformingTo: types) != nil else { continue }
                do {
                    files.append(try FileImport.item(provider, conformingTo: types, into: workspace()))
                } catch {
                    files.append { throw error }
                }
            }
        }

        func workspace() throws -> DropWorkspace {
            let workspace = try DropWorkspace { try FileSession.shared.makeTemporaryDirectoryNow() }
            workspaces.append(workspace)
            return workspace
        }

        func release() {
            files = []
            for workspace in workspaces { workspace.discard() }
            workspaces = []
        }
    }
}
