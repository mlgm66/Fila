import FilaBackendUI
import FilaClient
import UIKit

final class FilesFavoriteBrowserViewController: BackendListViewController<FilesFavoriteAccess.Entry>, UICollectionViewDelegate {
    private let id: UUID
    private let folder: FilesFolderFavorite
    private let components: [String]
    private var previewTask: Task<Void, Never>?
    private var verifiedLocalPath: String?

    var directory: String {
        components.reduce(FileSession.shared.local.filesFavorite(id)?.path ?? folder.path) { ($0 as NSString).appendingPathComponent($1) }
    }

    private let registration = UICollectionView.CellRegistration<BackendRowCell, FilesFavoriteAccess.Entry> { cell, _, entry in
        let image = FilePresentation.image(kind: entry.isDirectory ? .directory : .regular, name: entry.name)
        cell.configure(name: FilePresentation.visibleName(entry.name), detail: nil, image: image)
        cell.accessories = entry.isDirectory ? [.disclosureIndicator()] : []
    }

    init(id: UUID, folder: FilesFolderFavorite, components: [String] = []) {
        self.id = id
        self.folder = folder
        self.components = components
        super.init()
        title = components.last ?? folder.name
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit { previewTask?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.delegate = self
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        showVerifiedLocalDirectory()
    }

    private func showVerifiedLocalDirectory() {
        guard let path = verifiedLocalPath, viewIfLoaded?.window != nil, let navigationController,
              navigationController.topViewController === self else { return }
        verifiedLocalPath = nil
        let stack = Array(navigationController.viewControllers.dropLast())
        navigationController.setViewControllers(stack + [FileBrowserViewController(directory: path)], animated: false)
    }

    override func makeCell(
        _ collectionView: UICollectionView, at indexPath: IndexPath, for item: FilesFavoriteAccess.Entry,
    ) -> UICollectionViewCell {
        collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: item)
    }

    override func load() -> AsyncThrowingStream<[FilesFavoriteAccess.Entry], Error> {
        let access = FilesFavoriteAccess(favorite: FileSession.shared.local.filesFavorite(id) ?? folder)
        let path = components
        let id = id
        return AsyncThrowingStream { continuation in
            let task = Task { [weak self] in
                do {
                    let listing = try await Task.detached { try access.browse(path) }.value
                    try Task.checkCancellation()
                    if let refreshed = listing.refreshed {
                        try? FileSession.shared.local.refreshFilesFavorite(id, folder: refreshed)
                    }
                    if let candidate = listing.local, let self,
                       let verified = try? await FileSession.shared.perform(retryOnDisconnect: true, { access in
                           let details = try await access.details(of: candidate.path)
                           let device = try await access.volumeInfo(for: candidate.path).deviceIdentifier
                           return candidate.matches(details.node, device: device)
                       }), verified {
                        try Task.checkCancellation()
                        verifiedLocalPath = candidate.path
                        showVerifiedLocalDirectory()
                    } else {
                        continuation.yield(listing.entries)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    override func arranger() -> (@Sendable ([FilesFavoriteAccess.Entry]) -> [FilesFavoriteAccess.Entry])? {
        let showsHidden = FileSession.shared.showsHidden
        let foldersFirst = AppPreferences.shared.foldersFirst
        return { entries in
            var seen = Set<String>()
            return entries.filter { entry in
                (showsHidden || !entry.name.hasPrefix(".")) && seen.insert(entry.name).inserted
            }.sorted { first, second in
                if foldersFirst, first.isDirectory != second.isDirectory { return first.isDirectory }
                return first.name.localizedStandardCompare(second.name) == .orderedAscending
            }
        }
    }

    override var statusContent: StatusView.Content? {
        guard visible.isEmpty else { return nil }
        if isLoading { return .loading(String(localized: "Loading…")) }
        if let loadFailure {
            return .message(symbol: "exclamationmark.triangle", title: String(localized: "Unable to List Folder"),
                            detail: FailureMessage.text(for: loadFailure), button: String(localized: "Try Again"))
        }
        return .message(symbol: "folder", title: String(localized: "Empty Folder"), detail: nil)
    }

    override func statusAction() { reload() }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let entry = dataSource.itemIdentifier(for: indexPath) else { return }
        let target = components + [entry.name]
        if entry.isDirectory {
            navigationController?.pushViewController(FilesFavoriteBrowserViewController(id: id, folder: folder, components: target), animated: true)
        } else {
            preview(target)
        }
    }

    private func preview(_ path: [String]) {
        previewTask?.cancel()
        let session = FileSession.shared
        let access = FilesFavoriteAccess(favorite: session.local.filesFavorite(id) ?? folder)
        previewTask = Task { [weak self] in
            do {
                let workspace = try await session.makeTemporaryDirectory()
                let file: URL
                do {
                    file = try await Task.detached { try access.snapshot(path, to: workspace) }.value
                } catch {
                    try? FileManager.default.removeItem(at: workspace)
                    throw error
                }
                let snapshot = StagedViewerFile(file: file)
                guard !Task.isCancelled, let self, navigationController?.topViewController === self else { return }
                BackendScreens.shell?.preview(snapshot, from: self)
            } catch {
                guard !Task.isCancelled, let self else { return }
                presentMessage(String(localized: "Could Not Open File"), message: FailureMessage.text(for: error))
            }
        }
    }
}
