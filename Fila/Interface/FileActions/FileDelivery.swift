import AlertController
import FilaBackendKit
import FilaBackendUI
import FilaClient
import FilaFileOps
import FilaProtocol
import UIKit

extension FileReference {
    /// A clipboard or module location, a local one by its path.
    @MainActor
    init(_ location: FileLocation) {
        let local = FileSession.shared.local
        self = location.backend == local.id ? .local(local.absolutePath(location.path)) : .remote(location)
    }
}

/// Copying or moving into a folder anywhere: the one path Paste, a drop and
/// an import take, so all of them ask the same question about names in the
/// way and report a failure the same way.
///
/// Local to local is the native job — copyfile, clonefile, one rename for a
/// same-volume move. Anything that touches a share is a transfer through the
/// operation centre.
@MainActor
enum FileDelivery {
    static func receive(_ path: String, into directory: String, mode: TransferMode, from root: UIViewController) async throws -> String {
        let request = JobRequest(kind: mode == .move ? .move : .copy, sources: [path], destination: directory)
        let center = FileSession.shared.operations
        let outcome = try await center.awaitDelivery(request) { [weak root] identity in
            try await nativeItem(request, center: center, identity: identity) { conflict in
                var presenter = root
                while let next = presenter?.presentedViewController { presenter = next }
                return await center.waitForConflict(conflict, operation: identity, from: presenter)
            }
        }
        guard let published = outcome.path else { throw FilaFailure(errno: EIO, path: directory) }
        reportBackups(outcome.recoveryPaths)
        return published
    }

    /// Returns whether everything arrived. Items are carried in groups — the
    /// local ones, then each share's — and the first group that fails stops
    /// the rest. A failure is reported here; a cancellation, or a
    /// replacement declined, is not.
    @discardableResult
    static func deliver(_ items: [FileReference], into folder: FileReference, mode: TransferMode, from presenter: UIViewController?) async -> Bool {
        var paths: [String] = []
        var shares: [BackendID: [FileLocation]] = [:]
        for item in items {
            switch item {
            case let .local(path): paths.append(path)
            case let .remote(location): shares[location.backend, default: []].append(location)
            }
        }
        if !paths.isEmpty, await !deliver(localPaths: paths, into: folder, mode: mode, from: presenter) {
            return false
        }
        for locations in shares.values {
            guard await deliver(locations, into: folder, mode: mode, from: presenter) else { return false }
        }
        return true
    }

    private static func deliver(localPaths paths: [String], into folder: FileReference, mode: TransferMode, from presenter: UIViewController?) async -> Bool {
        switch folder {
        case let .local(directory):
            await native(JobRequest(kind: mode == .move ? .move : .copy, sources: paths, destination: directory), from: presenter)
        case let .remote(destination):
            await transfer(mode: mode, from: presenter) { center, policy in
                await center.transfer(localPaths: paths, into: destination, mode: mode, policy: policy)
            }
        }
    }

    private static func deliver(_ sources: [FileLocation], into folder: FileReference, mode: TransferMode, from presenter: UIViewController?) async -> Bool {
        let destination: FileLocation
        switch folder {
        case let .remote(location):
            destination = location
        case let .local(directory):
            let local = FileSession.shared.local
            guard let path = local.servicePath(forAbsolute: directory) else {
                report(FilaFailure(code: .invalidRequest, path: directory), mode: mode, batch: false)
                return false
            }
            destination = FileLocation(backend: local.id, path: path)
        }
        return await transfer(mode: mode, from: presenter) { center, policy in
            await center.transfer(sources, into: destination, mode: mode, policy: policy)
        }
    }

    /// Files another app hands over — a picker's selection, a drop — taken
    /// into a workspace behind the progress card, then delivered like any
    /// copy. One at a time, so identical names in the selection get the same
    /// replacement question as a collision on disk. Each workspace is removed
    /// whatever happened; the first failure stops the rest.
    static func importFiles(
        count: Int,
        into target: FileReference,
        from presenter: UIViewController,
        prepare: @escaping @MainActor (_ index: Int, _ workspace: URL) async throws -> URL,
    ) async {
        do {
            for index in 0 ..< count {
                let workspace = try await FileSession.shared.makeTemporaryDirectory()
                defer { try? FileManager.default.removeItem(at: workspace) }
                let file = try await ProgressCard.run(
                    title: String(localized: "Preparing…"),
                    message: String(localized: "Loading the selected file for import."),
                    cancellable: true,
                    from: presenter,
                ) { _ in try await prepare(index, workspace) }
                guard await deliver([.local(file.path)], into: target, mode: .copy, from: presenter) else { return }
            }
        } catch {
            reportImport(error)
        }
    }

    /// Silent for a cancellation.
    static func reportImport(_ error: Error) {
        if (error as? FilaFailure)?.code == .cancelled || error is CancellationError {
            return
        }
        FeedbackAlert.show(String(localized: "Import Failed"), message: FailureMessage.text(for: error))
    }

    // MARK: - The two carriers

    private static func native(_ request: JobRequest, from presenter: UIViewController?) async -> Bool {
        let mode: TransferMode = request.kind == .move ? .move : .copy
        let center = FileSession.shared.operations
        do {
            let receipt = try await center.awaitDelivery(request) { [weak presenter] identity in
                let choose: (Conflict) async -> ConflictChoice? = {
                    await center.waitForConflict($0, operation: identity, from: presenter)
                }
                if request.sources.count == 1 {
                    return try await nativeItem(request, center: center, identity: identity, choose: choose)
                }
                let outcome = try await center.awaitDeliveryJob(request, operation: identity)
                guard outcome.code != .success else { return outcome }
                guard isNativeConflict(outcome, kind: request.kind, singleItem: false) else { throw outcome }
                var backups: [String] = []
                for (index, source) in request.sources.enumerated() {
                    var item = request
                    item.sources = [source]
                    do {
                        let result = try await nativeItem(item, center: center, identity: identity, partOfBatch: true, choose: choose)
                        backups += result.recoveryPaths
                    } catch var failure as FilaFailure {
                        failure.recoveryPaths = backups + failure.recoveryPaths
                        if index > 0, failure.code == .cancelled {
                            failure.code = .operationFailed
                            failure.reason = .partialTransfer
                        }
                        throw failure
                    } catch is CancellationError where index > 0 {
                        throw FilaFailure(code: .operationFailed, reason: .partialTransfer, recoveryPaths: backups)
                    }
                }
                return FilaFailure(code: .success, recoveryPaths: backups)
            }
            reportBackups(receipt.recoveryPaths)
            return true
        } catch {
            if (error as? FilaFailure)?.code != .cancelled {
                report(error, mode: mode, batch: request.sources.count > 1)
            }
            return false
        }
    }

    private static func isNativeConflict(_ failure: FilaFailure, kind: FilaJobKind, singleItem: Bool) -> Bool {
        switch failure.reason {
        case .destinationExists, .differentItemKinds: true
        case .sameLocation, .sameItem: kind == .copy
        default: singleItem && failure.systemError == EEXIST
        }
    }

    private static func nativeItem(
        _ request: JobRequest, center: OperationCenter, identity: UUID, partOfBatch: Bool = false, choose: (Conflict) async -> ConflictChoice?,
    ) async throws -> FilaFailure {
        let session = FileSession.shared
        let hello = await session.ready()
        guard hello.protocolVersion >= FilaProtocol.version else { throw FilaFailure(errno: ENOTSUP) }
        let outcome = try await center.awaitDeliveryJob(request, operation: identity, partOfBatch: partOfBatch)
        guard outcome.code != .success else { return outcome }
        guard isNativeConflict(outcome, kind: request.kind, singleItem: true),
              let target = outcome.path, let source = request.sources.first else { throw outcome }

        let incoming = try await session.perform(retryOnDisconnect: true) { try await $0.details(of: source) }
        let existing = try await session.perform(retryOnDisconnect: true) { try await $0.details(of: target) }
        let conflict = Conflict(
            name: incoming.node.name, directory: FilaPath.name(of: FilaPath.directory(of: target)),
            bothFolders: incoming.node.kind == .directory && existing.node.kind == .directory,
            sameItem: outcome.reason == .sameLocation || outcome.reason == .sameItem,
            differentKinds: (incoming.node.kind == .directory) != (existing.node.kind == .directory),
        )
        guard let choice = await choose(conflict) else { throw FilaFailure(code: .cancelled) }
        var resolved = request
        switch choice {
        case .cancel: throw FilaFailure(code: .cancelled)
        case .rename: resolved.keepBoth = true
        case .merge: resolved.folderConflict = .merge
        case .replace:
            if conflict.bothFolders { resolved.folderConflict = .replace }
            else { resolved.overwrite = true }
        }
        let result = try await center.awaitDeliveryJob(resolved, operation: identity, partOfBatch: partOfBatch)
        guard result.code != .success else { return result }
        if choice == .merge, result.reason == .differentItemKinds, let path = result.path {
            let nested = Conflict(name: conflict.name, directory: conflict.directory, nestedMismatch: FilaPath.name(of: path))
            guard await choose(nested) == .rename else { throw FilaFailure(code: .cancelled) }
            resolved.folderConflict = nil
            resolved.keepBoth = true
            let renamed = try await center.awaitDeliveryJob(resolved, operation: identity, partOfBatch: partOfBatch)
            guard renamed.code == .success else { throw renamed }
            return renamed
        }
        throw result
    }

    private static func transfer(
        mode: TransferMode,
        from presenter: UIViewController?,
        _ run: (OperationCenter, PublishPolicy) async -> TransferOutcome,
    ) async -> Bool {
        let center = FileSession.shared.operations
        var outcome = await run(center, .failIfExists)
        if case WriteFailure.alreadyExists? = outcome.failure, await confirmReplacement(
            String.LocalizationValue("Files with the same names will be replaced; this cannot be undone. Folders with the same names are merged, and what they already hold is kept."),
            from: presenter,
        ) {
            outcome = await run(center, .replace)
        }
        guard let failure = outcome.failure else { return true }
        if !outcome.wasCancelled {
            report(failure, mode: mode, batch: outcome.publishedFiles > 0 || failure is TransferShortfall)
        }
        return false
    }

    // MARK: - Asking and telling

    private static func reportBackups(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        FeedbackAlert.show(String(localized: "Saved with Backup"), message: FailureMessage.backupLocations(paths))
    }

    enum ConflictChoice: Sendable {
        case merge, replace, rename, cancel
    }

    struct Conflict {
        let name: String
        let directory: String
        var bothFolders = false
        var sameItem = false
        var differentKinds = false
        var nestedMismatch: String?

        private var title: String.LocalizationValue {
            if nestedMismatch != nil { return "Folder Merge Conflict" }
            if sameItem { return "Make a Copy in This Folder" }
            if differentKinds { return "A File and Folder Have the Same Name" }
            return bothFolders ? "Folder Already Exists" : "File Already Exists"
        }

        private var message: String.LocalizationValue {
            if let nestedMismatch {
                return "“\(nestedMismatch)” is a file on one side and a folder on the other. Rename “\(name)” to keep both folders."
            }
            if sameItem {
                return "“\(name)” is already in “\(directory)”. Rename to create a copy."
            }
            if differentKinds {
                return "“\(directory)” already contains “\(name)” as a different type of item. Rename to keep both."
            }
            if bothFolders {
                return "“\(directory)” already contains “\(name)”.\n\nMerge adds new files, overwrites matching files, and keeps the other destination items. Replace keeps the previous folder beside the replacement as a backup. When replacing during a move across volumes, the source is also backed up beside its original location."
            }
            return "“\(directory)” already contains “\(name)”. Replacing it cannot be undone."
        }

        @MainActor static func canPresent(from presenter: UIViewController?) -> Bool {
            guard let presenter, let window = presenter.viewIfLoaded?.window,
                  window.windowScene?.activationState == .foregroundActive,
                  presenter.transitionCoordinator == nil else { return false }
            var ancestor: UIViewController? = presenter
            while let controller = ancestor {
                guard controller.presentedViewController == nil, !controller.isBeingDismissed,
                      controller.viewIfLoaded?.isHidden != true else { return false }
                if let navigation = controller.navigationController, navigation.topViewController !== controller,
                   controller.parent === navigation { return false }
                ancestor = controller.parent
            }
            return true
        }

        @MainActor func ask(
            from presenter: UIViewController?, madeAlert: (AlertViewController) -> Void,
        ) async -> ConflictChoice? {
            guard let presenter, Self.canPresent(from: presenter) else { return nil }
            return await CardQuestion.ask(whenGone: nil, from: presenter) { reply in
                let alert = FilaAlertViewController(title: title, message: message) { context in
                    let canReplace = !sameItem && !differentKinds && nestedMismatch == nil
                    if bothFolders && canReplace {
                        context.addAction(title: String.LocalizationValue("Merge"), role: .normal) { reply(context, .merge) }
                        context.addAction(title: String.LocalizationValue("Replace"), role: .normal) { reply(context, .replace) }
                    }
                    context.addAction(title: String.LocalizationValue("Rename Automatically"), role: .normal) { reply(context, .rename) }
                    if !bothFolders && canReplace {
                        context.addAction(title: String.LocalizationValue("Replace"), role: .normal) { reply(context, .replace) }
                    }
                    context.addAction(title: String.LocalizationValue("Cancel"), role: .cancel) { reply(context, .cancel) }
                }
                madeAlert(alert)
                return alert
            }
        }
    }

    /// `batch`: part of the request may already have arrived, and the user
    /// should look before trying again.
    private static func report(_ failure: Error, mode: TransferMode, batch: Bool) {
        var message = FailureMessage.text(for: failure)
        if let path = (failure as? FilaFailure)?.path {
            message += "\n\n" + path
        }
        if batch, (failure as? FilaFailure)?.reason != .partialTransfer {
            message += "\n\n" + String(localized: "Check the source and destination folders before trying again. Some items may already have been transferred.")
        }
        FeedbackAlert.show(
            mode == .move ? String(localized: "Unable to Move Items") : String(localized: "Unable to Copy Items"),
            message: message,
        )
    }

    /// No when nothing can be asked — the screen is gone or busy — and when
    /// the card is torn down with its screen before either action ran.
    private static func confirmReplacement(_ message: String.LocalizationValue, from presenter: UIViewController?) async -> Bool {
        guard let presenter, presenter.viewIfLoaded?.window != nil else { return false }
        var ancestor: UIViewController? = presenter
        while let controller = ancestor {
            guard controller.presentedViewController == nil, !controller.isBeingDismissed else { return false }
            ancestor = controller.parent
        }
        return await CardQuestion.ask(whenGone: false, from: presenter) { reply in
            FilaAlertViewController(title: String.LocalizationValue("Replace Existing Items?"), message: message) { context in
                context.addAction(title: String.LocalizationValue("Cancel"), role: .cancel) { reply(context, false) }
                context.addAction(title: String.LocalizationValue("Replace"), role: .normal) { reply(context, true) }
            }
        }
    }
}
