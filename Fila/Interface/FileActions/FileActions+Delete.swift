import FilaClient
import FilaFileOps
import FilaLog
import FilaProtocol
import UIKit

extension FileActions {
    func delete(_ paths: [String], permanently: Bool = false) {
        guard !paths.isEmpty else { return }
        let parents = Set(paths.map { ($0 as NSString).deletingLastPathComponent })
        let inTrash = parents.allSatisfy(Self.isTrash)
        let selection = removals?.removalSelection(paths)
        if Self.movesToTrash, !permanently, !inTrash {
            startRemoval(JobRequest(kind: .delete, sources: paths, useTrash: true), selection: selection)
            return
        }
        Task {
            do {
                let (request, _) = try await session.operations.prepareDelete(
                    paths, useTrash: false, inTrash: inTrash, selection: selection,
                )
                confirmDelete(request)
            } catch { report(error) }
        }
    }

    func putBack(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        startRemoval(JobRequest(kind: .restore, sources: paths), selection: removals?.removalSelection(paths))
    }

    func emptyTrash() {
        guard Self.backendHasTrash, let path = session.trashDirectory else { return }
        Task {
            do {
                let pages = DirectoryReader.pages(in: path, session: session).makeAsyncIterator()
                let request = try await RemovalBatch.emptyTrash(in: path) { try await pages.next() }
                guard session.trashDirectory == path, Self.backendHasTrash, activePresenter != nil else { return }
                guard let request else {
                    session.refreshTrashState()
                    Toast.show(String(localized: "Trash Is Empty"))
                    return
                }
                confirmDelete(request)
            } catch { report(error) }
        }
    }

    private func confirmDelete(_ request: JobRequest) {
        guard let presenter = activePresenter else { return }
        PermanentDeleteConfirmation.present(
            from: presenter,
            title: String(localized: "Delete Permanently?"),
            message: String(localized: "\(request.sources.count) items will be deleted and cannot be recovered."),
        ) { self.startRemoval(request) }
    }

    private func startRemoval(_ request: JobRequest, selection: [String: RemovalIdentity]? = nil) {
        let paths = request.sources
        presenter?.setEditing(false, animated: true)
        Task {
            let center = session.operations
            var prepared: JobRequest?
            do {
                try await center.removals.perform(paths) {
                    if request.kind == .delete, !request.useTrash {
                        FilaLog.info("permanent delete of \(paths.count) item(s)")
                    }
                    removals?.removalWillStart(paths)
                    defer { removals?.removalDidEnd(paths) }
                    let work = {
                        try await center.awaitRemoval(request, selection: selection) { prepared = $0 }
                    }
                    if presenter is ViewerContainerViewController {
                        try await withSourceLocked { try await work() }
                    } else {
                        try await work()
                    }
                }
                didRemove()
            } catch let failure as FilaFailure {
                if request.kind == .restore, failure.systemError == ENOATTR {
                    let name = failure.path.map { ($0 as NSString).lastPathComponent } ?? ""
                    let title = String(localized: "Cannot Put Back")
                    let message = String(localized: "The original location of “\(name)” is unknown. It can only be deleted permanently.")
                    if let activePresenter { activePresenter.presentMessage(title, message: message) }
                    else { FeedbackAlert.show(title, message: message) }
                } else if let prepared, failure.code != .cancelled, Self.trashIsUnwritable(failure), let presenter = activePresenter {
                    PermanentDeleteConfirmation.present(
                        from: presenter,
                        title: String(localized: "Cannot Move to Trash"),
                        message: String(localized: "The trash cannot be written to. Permanently delete the selected items still at their original paths? Items already in the trash will stay there. This cannot be undone."),
                    ) { self.deleteRemainingItems(prepared) }
                } else {
                    report(failure)
                }
            } catch { report(error) }
        }
    }

    private static func trashIsUnwritable(_ failure: FilaFailure) -> Bool {
        switch failure.systemError {
        case EROFS: true
        case EACCES, EPERM: failure.path.map { ($0 as NSString).lastPathComponent } == FilaTrash.directoryName
        default: false
        }
    }

    private func deleteRemainingItems(_ request: JobRequest) {
        guard let snapshot = request.removal else { return }
        Task {
            do {
                var remaining: [String] = []
                var items: [RemovalIdentity] = []
                for (path, item) in zip(request.sources, snapshot.items) {
                    do {
                        let details = try await session.perform { try await $0.details(of: path) }
                        guard RemovalIdentity(details.node) == item else { throw FilaFailure(errno: ESTALE, path: path) }
                        remaining.append(path)
                        items.append(item)
                    } catch let failure as FilaFailure where failure.code == .notFound || failure.systemError == ENOENT {
                        continue
                    }
                }
                guard !remaining.isEmpty else { didRemove(); return }
                var checked = JobRequest(kind: .delete, sources: remaining)
                checked.removal = RemovalSnapshot(items: items, inTrash: false)
                startRemoval(checked)
            } catch { report(error) }
        }
    }
}
