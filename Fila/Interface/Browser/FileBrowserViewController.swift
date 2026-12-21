import FilaBackendKit
import FilaBackendUI
import FilaClient
import FilaLog
import FilaProtocol
import SnapKit
import Then
import UIKit

/// One directory.
///
/// Navigating into a subdirectory pushes another of these onto the same
/// navigation controller, which is what makes the same class work as the
/// supplementary column on iPad and as the push stack on iPhone without a
/// second code path.
///
/// The listing's lifecycle — pages streaming into place, a refresh that
/// keeps its rows until the replacement is complete, one subscription to
/// the directory's changes, a reload held while a menu closes — is
/// `BackendListViewController`'s. What is here is what a directory of files
/// adds to it: the layout preference, the cells, the application
/// decorations, the volume footer, selection and the file actions.
final class FileBrowserViewController: BackendListViewController<FileNode> {
    let directory: String

    let session = FileSession.shared

    /// The trash itself. Its rows are put back or emptied, never opened,
    /// created or pasted into. Computed, not stored: a tab restored at launch
    /// exists before the handshake does.
    var isTrash: Bool {
        FileActions.isTrash(directory)
    }

    /// Application names and artwork for the directories on screen, from
    /// the applications capability; empty without it. Display only: every
    /// operation keeps the entry's real name.
    var appFolders: [String: FolderDecoration] = [:]
    private var volume: VolumeInfo?
    /// The footer's volume fetch, on its own so an abandoned listing does
    /// not wait on it; owned so leaving the screen cancels it.
    private var volumeTask: Task<Void, Never>?

    /// Rows whose delete or Put Back is still running: out of the list from
    /// the tap, whatever a listing says meanwhile. See `RemovalTracking`.
    var removingNames: Set<String> = []
    /// Rows whose job has ended, by how many listings had started by then.
    /// Kept out until a listing that started after the job completes — the
    /// ones before it may have read the folder while the item was there.
    var removedNames: [String: Int] = [:]
    /// Listings started so far; `load()` counts them.
    var listingGeneration = 0
    /// A removal that began while a context menu was closing, put off until
    /// the menu is gone so the row is not pulled out from under it.
    var rearrangesWhenMenuCloses = false

    override var maximumItemCount: Int {
        DirectoryReader.maximumEntryCount
    }

    override var traceName: String {
        directory
    }

    private lazy var clipboardItem = makeClipboardItem { [weak self] mode in self?.paste(mode: mode) }
    /// The list's own footer, once one has been dequeued. Weak because the
    /// collection view owns it and may recycle it; nil simply means there is
    /// nothing on screen to write the volume into yet.
    private weak var footerView: BrowserFooterView?
    /// What the footer says. Held here rather than read out of the footer view,
    /// because the view comes and goes with the layout and the text does not.
    private var footerFacts: [BrowserFooterView.Fact] = []
    /// The folder title remains stable when selection changes. The trash is
    /// named for what it is, not for its dot-directory.
    private var folderTitle: String {
        if directory == "/" {
            return String(localized: "Root")
        }
        if FileActions.isTrash(directory) {
            return String(localized: "Trash")
        }
        return FilePresentation.visibleName((directory as NSString).lastPathComponent)
    }

    private var pendingSelection: String?

    /// Hidden entries a pending selection brought into view, shown on this
    /// page whatever Show Hidden Files says.
    private var revealedNames: Set<String> = []

    private var restoredScrollPosition: BrowserScrollPosition?
    private var canPositionRows = false
    private var isRestoringScrollPosition = false
    private var hasSettledListing = false
    private var scrollsToPendingSelection: Bool

    var scrollPosition: BrowserScrollPosition {
        if let restoredScrollPosition { return restoredScrollPosition }
        guard isViewLoaded else { return BrowserScrollPosition(offset: 0, anchor: nil) }
        let offset = Double(collectionView.contentOffset.y)
        let inset = collectionView.adjustedContentInset
        let top = collectionView.bounds.minY + inset.top
        let bottom = collectionView.bounds.maxY - inset.bottom
        let visibleRows = collectionView.indexPathsForVisibleItems.compactMap { indexPath -> (IndexPath, CGRect)? in
            guard let frame = collectionView.cellForItem(at: indexPath)?.frame,
                  frame.maxY > top, frame.minY < bottom else { return nil }
            return (indexPath, frame)
        }
        let first = visibleRows.min { ($0.1.minY, $0.0.item) < ($1.1.minY, $1.0.item) }
        if let (indexPath, frame) = first, let name = dataSource.itemIdentifier(for: indexPath)?.name {
            return BrowserScrollPosition(
                offset: offset,
                anchor: .init(name: name, distanceFromTop: Double(frame.minY - top)),
            )
        }
        return BrowserScrollPosition(offset: offset, anchor: nil)
    }

    init(directory: String, select: String? = nil, scrollPosition: BrowserScrollPosition? = nil) {
        self.directory = directory
        pendingSelection = select
        restoredScrollPosition = scrollPosition
        scrollsToPendingSelection = scrollPosition == nil
        super.init()
        navigationItem.title = folderTitle
        configureNavigationItem()
        buildRegistrations()
        // From here, not the view's load: a paste that lands while this page
        // is being prepared must already be in the items the push shows.
        NotificationCenter.default.addObserver(self, selector: #selector(clipboardChanged), name: .filaClipboardChanged, object: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("not supported")
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        title = folderTitle
        buildHierarchy()
        NotificationCenter.default.addObserver(self, selector: #selector(refreshTagMarkers), name: .filaFileTagsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshTagsOnActivation(_:)),
                                               name: UIScene.didActivateNotification, object: nil)
        // Made here, outside any provider closure — UIKit refuses a
        // registration created inside one — and only here, because the
        // provider is its one consumer.
        let footer = UICollectionView.SupplementaryRegistration<BrowserFooterView>(
            elementKind: UICollectionView.elementKindSectionFooter,
        ) { [weak self] view, _, _ in
            guard let self else { return }
            footerView = view
            view.usesSectionInsets = session.layout(for: directory) == .grid
            view.facts = footerFacts
        }
        dataSource.supplementaryViewProvider = { collection, _, indexPath in
            collection.dequeueConfiguredReusableSupplementary(using: footer, for: indexPath)
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(preferencesChanged(_:)),
            name: .filaPreferencesChanged,
            object: nil,
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(folderOrderChanged),
            name: .filaFoldersFirstChanged,
            object: nil,
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(refreshTaskIcon),
            name: .filaOperationsChanged,
            object: nil,
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(sceneDidEnterBackground(_:)),
            name: UIScene.didEnterBackgroundNotification,
            object: nil,
        )
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if needsFolderReorder {
            needsFolderReorder = false
            rearrange(animated: false)
        }
        updateChrome()
        // Initialize the shared operation observer when a browser first appears.
        _ = session.operations
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        canPositionRows = true
        if restoredScrollPosition != nil || pendingSelection != nil { view.setNeedsLayout() }
        session.setLastDirectory(directory)
        refreshTagMarkers()
        FileTagStore.shared.scanDirectory(directory)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        restoreScrollPositionIfReady()
        applyPendingSelectionIfReady()
    }

    func scrollViewWillBeginDragging(_: UIScrollView) {
        restoredScrollPosition = nil
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        canPositionRows = false
        volumeTask?.cancel()
        volumeTask = nil
    }

    deinit {
        volumeTask?.cancel()
    }

    override func changes() async throws -> AsyncThrowingStream<Void, Error>? {
        let service = try await session.local.fileService()
        guard let location = session.local.servicePath(forAbsolute: directory) else { return nil }
        return try await service.changes(in: location)
    }

    /// Only explicit use records a directory; appearing or dwelling never does.
    /// Rows already received count even while a large listing is still streaming.
    func recordDirectoryUse() {
        guard viewIfLoaded?.window != nil, navigationController?.topViewController === self,
              loadFailure == nil, !isLoading || !items.isEmpty else { return }
        session.noteVisit(directory: directory)
    }

    @objc private func sceneDidEnterBackground(_ note: Notification) {
        guard let scene = note.object as? UIScene, scene === viewIfLoaded?.window?.windowScene else { return }
        recordDirectoryUse()
    }

    override func setEditing(_ editing: Bool, animated: Bool) {
        let modeChanged = editing != isEditing
        if editing, modeChanged {
            pendingSelection = nil
            recordDirectoryUse()
            // A row selected outside edit mode is a reveal's highlight — a
            // link, Show Original, a restored tab — never a choice. Carried
            // into the selection it would join the next Delete or Move
            // unseen. `select(_:)` and the two-finger pan select after this.
            clearSelection()
        }
        super.setEditing(editing, animated: animated)
        collectionView.isEditing = editing
        view.setNeedsLayout()
        if editing, borrowedLeftItems == nil {
            borrowedLeftItems = navigationItem.leftBarButtonItems ?? []
        }
        if !editing { clearSelection() }
        updateChrome(animated: animated && modeChanged)
    }

    /// A view preference changed here: refresh the way this change wants to be
    /// refreshed, then tell every other browser in the stack. The preferences
    /// are global even when the menu that changed one belonged to this folder,
    /// and a browser further back that keeps its old layout while dequeuing
    /// cells for the new one draws a mix of both.
    func viewPreferenceChanged(relayout: Bool) {
        recordDirectoryUse()
        if relayout {
            applyLayoutPreference()
        } else {
            applySnapshot(animated: true)
        }
        refreshMoreMenu()
        NotificationCenter.default.post(name: .filaPreferencesChanged, object: self)
    }

    private var renderedCompactLayout = AppPreferences.shared.usesCompactLayout

    /// Nil sender means it came from Settings, which has no browser of its own.
    @objc private func preferencesChanged(_ note: Notification) {
        guard note.object as AnyObject? !== self else { return }
        let compact = AppPreferences.shared.usesCompactLayout
        if renderedCompactLayout != compact {
            renderedCompactLayout = compact
            if case .list = session.layout(for: directory) {
                reconfigureVisibleItems()
                collectionView.collectionViewLayout.invalidateLayout()
            }
            return
        }
        applyLayoutPreference()
        // App folders draw LaunchServices names only while Applications is on;
        // rows decorated under the old setting need a re-list, nothing else does.
        if decoratedWithApplications != SystemCapabilities.showsApplications {
            decoratedWithApplications = SystemCapabilities.showsApplications
            reload()
        }
    }

    private var needsFolderReorder = false

    @objc private func folderOrderChanged() {
        guard shell?.content.visibleTop === self, viewIfLoaded?.window != nil else {
            needsFolderReorder = true
            return
        }
        needsFolderReorder = false
        rearrange(animated: true)
    }

    /// The Applications setting the rows on screen were decorated under —
    /// recorded when the decoration is looked up, not when the browser is
    /// made, so the first toggle after listing is seen as a change.
    private var decoratedWithApplications = SystemCapabilities.showsApplications

    // MARK: - Hierarchy

    private func buildHierarchy() {
        collectionView.do {
            $0.delegate = self
            $0.dragDelegate = self
            $0.dropDelegate = self
            $0.dragInteractionEnabled = true
            $0.allowsMultipleSelectionDuringEditing = true
        }
    }

    private func configureNavigationItem() {
        trailingNavigationItems = barItems
        updateFolderTitleMenu()
    }

    func openPathFromTitle() {
        guard !isEditing, navigationController?.topViewController === self,
              viewIfLoaded?.isUserInteractionEnabled == true, presentedViewController == nil else { return }
        promptGoToPath()
    }

    @available(iOS 16.0, *)
    func fitFolderTitle(in bar: UINavigationBar) {
        let item = navigationItem
        guard item.titleMenuProvider != nil, bar.bounds.width > 0 else { return }
        let name = folderTitle
        let font = CenteredNavigationTitleView.font(in: bar)
        let width = bar.layoutMarginsGuide.layoutFrame.width
        let controls = max(item.leftBarButtonItems?.count ?? 0, item.rightBarButtonItems?.count ?? 0)
        let inset = CGFloat(controls) * (FilaUI.minimumTapTarget + FilaUI.Spacing.small) + FilaUI.Spacing.large
        let available = width - 2 * inset - FilaUI.minimumTapTarget
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        func fits(_ text: String) -> Bool { (text as NSString).size(withAttributes: attributes).width <= available }

        var displayed = name
        if !fits(name) {
            var low = 0
            var high = name.count
            while low < high {
                let count = (low + high + 1) / 2
                let candidate = name.prefix((count + 1) / 2) + "…" + name.suffix(count / 2)
                if fits(String(candidate)) { low = count } else { high = count - 1 }
            }
            displayed = name.prefix((low + 1) / 2) + "…" + name.suffix(low / 2)
        }
        if item.accessibilityLabel != name { item.accessibilityLabel = name }
        if item.title != displayed { item.title = displayed }
    }

    private func updateFolderTitleMenu() {
        if isEditing {
            navigationItem.clearFileTitleMenu()
        } else if !navigationItem.hasFileTitleMenu {
            navigationItem.setFolderTitleMenu(onLongPress: { [weak self] in
                self?.openPathFromTitle()
            }) { [weak self] in
                guard let self, !isEditing, viewIfLoaded?.isUserInteractionEnabled == true,
                      presentedViewController == nil else { return [] }
                let parent = (directory as NSString).deletingLastPathComponent
                let canTransfer = directory != "/" && directory != session.local.rootPath
                let actions = FileActions(presenter: self, directory: parent)
                return actions.titleMenuElements(
                    for: directory, isFolder: true, supportsSharing: true, allowsTransfer: canTransfer,
                    allowsMutation: canTransfer && volume?.isReadOnly != true,
                    onRenamed: { [weak self] renamed in
                        guard let self, navigationController?.topViewController === self,
                              shell?.content.visibleTop === self else { return }
                        open(directory: renamed)
                    },
                )
            }
        }
    }

    /// The ellipsis, and the clipboard beside it while something is held —
    /// never in the trash, where nothing is pasted, nor during selection.
    private var barItems: [UIBarButtonItem] {
        let showsClipboard = !isEditing && !isTrash && !FileClipboard.shared.isEmpty
        return [moreItem()] + (showsClipboard ? [clipboardItem] : [])
    }

    /// The bottom bar's Search: the search screen for this folder.
    override func search() -> Bool {
        presentSearch()
        return true
    }

    // MARK: - Layout

    /// The volume line, as a layout item.
    ///
    /// Built here rather than left to `UICollectionLayoutListConfiguration`'s
    /// `footerMode`: a *plain* list pins its supplementary views to the visible
    /// bounds, which is exactly the floating bar this replaced — it would have
    /// hovered over the last row instead of ending the list.
    static func footerItem() -> NSCollectionLayoutBoundarySupplementaryItem {
        NSCollectionLayoutBoundarySupplementaryItem(
            layoutSize: NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1),
                heightDimension: .estimated(44),
            ),
            elementKind: UICollectionView.elementKindSectionFooter,
            alignment: .bottom,
        )
    }

    override func makeLayout() -> UICollectionViewLayout {
        switch session.layout(for: directory) {
        case .list:
            let configuration = UICollectionLayoutListConfiguration(appearance: .plain).with {
                // A list section draws a background decoration *over* the
                // collection view's `backgroundView` — which is where the
                // empty/loading panel lives. Clearing it is what keeps "Reading
                // this folder…" visible; the cells carry their own background.
                $0.backgroundColor = .clear
                // Nothing above the first row: the top of the list is the
                // screen's own edge, and a hairline there reads as a line that
                // belongs to nothing.
                $0.itemSeparatorHandler = { indexPath, section in
                    guard indexPath.item == 0 else { return section }
                    var configuration = section
                    configuration.topSeparatorVisibility = .hidden
                    return configuration
                }
                $0.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
                    guard let self, let node = dataSource.itemIdentifier(for: indexPath) else { return nil }
                    let title = isTrash ? String(localized: "Delete Permanently") : deleteTitle
                    let delete = UIContextualAction(style: .destructive, title: title) { _, _, done in
                        self.delete([self.path(of: node)])
                        done(true)
                    }
                    delete.image = UIImage(systemName: "trash")
                    return UISwipeActionsConfiguration(actions: [delete])
                }
            }
            return UICollectionViewCompositionalLayout { _, environment in
                let section = NSCollectionLayoutSection.list(using: configuration, layoutEnvironment: environment)
                section.boundarySupplementaryItems = [Self.footerItem()]
                return section
            }
        case .grid:
            return UICollectionViewCompositionalLayout { _, environment in
                let section = BrowserGridCell.layoutSection(for: environment)
                section.boundarySupplementaryItems = [Self.footerItem()]
                return section
            }
        }
    }

    private var listCell: UICollectionView.CellRegistration<IconRowCell, FileNode>!
    private var gridCell: UICollectionView.CellRegistration<BrowserGridCell, FileNode>!

    /// Made at construction, long before the first dequeue: UIKit refuses a
    /// registration created inside the cell provider, and a lazy one would
    /// be created exactly there.
    private func buildRegistrations() {
        listCell = UICollectionView.CellRegistration<IconRowCell, FileNode> { [weak self] cell, _, node in
            guard let self else { return }
            cell.configure(node, decoration: appFolders[node.name], compact: AppPreferences.shared.usesCompactLayout)
            cell.setFileTags(FileTagStore.shared.values(at: path(of: node)))
            cell.showThumbnail(for: path(of: node), node: node, session: session)
        }
        gridCell = UICollectionView.CellRegistration<BrowserGridCell, FileNode> { [weak self] cell, _, node in
            guard let self else { return }
            cell.configure(
                node: node,
                path: path(of: node),
                session: session,
                decoration: appFolders[node.name],
            )
            cell.setFileTags(FileTagStore.shared.values(at: path(of: node)))
        }
    }

    @objc private func refreshTagsOnActivation(_ notification: Notification) {
        guard let scene = notification.object as? UIScene, viewIfLoaded?.window?.windowScene === scene,
              navigationController?.topViewController === self else { return }
        FileTagStore.shared.scanDirectory(directory)
    }

    @objc private func refreshTagMarkers() {
        guard viewIfLoaded?.window != nil else { return }
        for indexPath in collectionView.indexPathsForVisibleItems {
            guard let node = dataSource.itemIdentifier(for: indexPath),
                  let cell = collectionView.cellForItem(at: indexPath) else { continue }
            let tags = FileTagStore.shared.values(at: path(of: node))
            (cell as? IconRowCell)?.setFileTags(tags)
            (cell as? BrowserGridCell)?.setFileTags(tags)
        }
    }

    override func makeCell(_ collectionView: UICollectionView, at indexPath: IndexPath, for item: FileNode) -> UICollectionViewCell {
        switch session.layout(for: directory) {
        case .list:
            collectionView.dequeueConfiguredReusableCell(using: listCell, for: indexPath, item: item)
        case .grid:
            collectionView.dequeueConfiguredReusableCell(using: gridCell, for: indexPath, item: item)
        }
    }

    /// Re-reads every view preference and redraws from scratch.
    ///
    /// `applySnapshotUsingReloadData` rather than a plain apply: the item set is
    /// usually identical, and an identical snapshot is an empty diff that never
    /// asks the cell provider for anything. That would leave list cells laid out
    /// in grid geometry after a layout change, and gigabytes still spelled in GB
    /// after the units changed.
    func applyLayoutPreference() {
        collectionView.setCollectionViewLayout(makeLayout(), animated: false)
        redraw()
        updateChrome()
    }

    /// What the list says about itself when it has no rows to show.
    ///
    /// Five endings, one of which is not an ending at all — and before this
    /// they were the same blank rectangle. The order is the order the facts
    /// override each other in: a refusal outranks a wait, a wait outranks
    /// anything about the contents, and "empty" is only true once the listing
    /// has actually finished saying so.
    override var statusContent: StatusView.Content? {
        guard visible.isEmpty else { return nil }
        if let loadFailure {
            let listingFailure = loadFailure as? FilaFailure
            // The trash is made by the first delete, so a missing one is not
            // a broken folder: say what it is for, and offer to make it now.
            if isTrash, let listingFailure, listingFailure.code == .notFound || listingFailure.systemError == ENOENT {
                return .message(
                    symbol: "trash",
                    artwork: "trash-empty-large",
                    title: String(localized: "No Trash Yet"),
                    detail: String(localized: "Deleted items are moved here so they can be put back."),
                    button: String(localized: "Create Trash"),
                )
            }
            return .message(
                symbol: "exclamationmark.triangle",
                title: String(localized: "Unable to Read Folder"),
                detail: directory + "\n\n" + (listingFailure.map(FailureText.summary) ?? loadFailure.localizedDescription),
                button: String(localized: "Try Again"),
            )
        }
        // No detail: the daemon may still be launching, and there is nothing
        // here a user could act on — the same reason the connecting panel
        // offers nothing but the word.
        if isLoading {
            return .loading(String(localized: "Reading Folder…"))
        }
        if !items.isEmpty {
            return .message(
                symbol: "eye.slash",
                title: String(localized: "Only Hidden Items"),
                detail: String(localized: "Turn on Show Hidden Files to see them."),
            )
        }
        if isTrash {
            return .message(
                symbol: "trash",
                artwork: "trash-empty-large",
                title: String(localized: "Trash Is Empty"),
                detail: String(localized: "Deleted items are moved here so they can be put back."),
            )
        }
        return .message(symbol: "folder", title: String(localized: "Folder Is Empty"))
    }

    override func statusAction() {
        if isTrash, let failure = loadFailure as? FilaFailure,
           failure.code == .notFound || failure.systemError == ENOENT {
            createTrash()
        } else {
            reload()
        }
    }

    /// The trash, made on request the way the first delete would make it: a
    /// directory of the backend's own, 0700.
    private func createTrash() {
        Task { [weak self] in
            guard let self else { return }
            do {
                try await session.perform { link in
                    try await link.create(.directory, at: self.directory)
                    try await link.setAttributes(AttributeChange(mode: 0o700), at: self.directory)
                }
                reload()
            } catch let failure as FilaFailure {
                self.report(failure)
            } catch {}
        }
    }

    // MARK: - Loading

    /// The directory's entries in batches. With the daemon they come from
    /// `DirectoryBulkReader`, which runs ahead of the list up to the cap
    /// and stops there; without it, from the daemon's pages, each asked for
    /// when the list wants the next. Dropping the stream — a listing cut
    /// short, a screen gone — ends the read and closes the directory.
    override func load() -> AsyncThrowingStream<[FileNode], Error> {
        listingGeneration += 1
        hasSettledListing = false
        return DirectoryReader.stream(in: directory, session: session)
    }

    override func willStartInitialLoad() {
        appFolders = [:]
    }

    override func keepsRows(after error: Error) -> Bool {
        guard let failure = error as? FilaFailure else { return true }
        return failure.code != .notFound && failure.systemError != ENOTDIR
    }

    override func loadDidFail(_ error: Error, hadRows: Bool) {
        // Everything under `load()` throws a `FilaFailure`; the other arm is
        // there so a new error type is logged rather than swallowed.
        let failure = error as? FilaFailure
        FilaLog.log(
            failure.map { FilaLog.level(for: $0.code) } ?? .error,
            "listing \(directory) \(failure.map(FilaLog.describe) ?? String(describing: error))",
        )
        // With rows already listed it is a refresh that went wrong halfway,
        // which nothing on screen would show; with none the panel says it.
        if hadRows, let failure {
            report(failure)
        }
    }

    override func loadDidComplete(received: Int, elapsed: TimeInterval, failed: Bool) async {
        hasSettledListing = true
        if restoredScrollPosition != nil || pendingSelection != nil { view.setNeedsLayout() }
        // Before anything is awaited: the listing completing is the newest
        // one started, and a later one would have cancelled it.
        if !failed {
            if !isTruncated {
                RecentDirectoryCache.shared.reconcile(directory: directory, children: items)
            }
            listingDidComplete(generation: listingGeneration)
        }
        // What the user is looking at, and how long it took to get there.
        // Verbose, because it is one line per folder opened and browsing is
        // what this app mostly does — but it is also the first thing anyone
        // asks about a listing that came back short or slow, so it carries
        // the count and the milliseconds.
        if !failed {
            FilaLog.verbose(
                "listed \(directory): \(received) entr(ies)"
                    + (isTruncated ? " (truncated)" : "")
                    + " in \(Int(elapsed * 1000))ms",
            )
        }
        decoratedWithApplications = SystemCapabilities.showsApplications
        // The volume behind the footer, on its own task rather than a child
        // of this one: a listing abandoned mid-flight must not wait on that
        // round trip. One at a time; the newest answer is the one shown.
        volumeTask?.cancel()
        volumeTask = Task { [weak self] in await self?.loadVolume() }
        let appFolders = await SystemCapabilities.applications?.decorations(
            in: directory,
            entries: items.map { (name: $0.name, isDirectory: $0.kind == .directory) },
        ) ?? [:]
        guard !Task.isCancelled else { return }
        let refreshAppFolders = !self.appFolders.isEmpty || !appFolders.isEmpty
        self.appFolders = appFolders
        if refreshAppFolders {
            reconfigureVisibleItems()
        }
    }

    private func loadVolume() async {
        let volume = try? await session.perform(retryOnDisconnect: true) { try await $0.volumeInfo(for: directory) }
        guard !Task.isCancelled else { return }
        self.volume = volume
        updateFooter()
    }

    // MARK: - Snapshot

    func reveal(_ name: String) {
        guard !isEditing else { return }
        restoredScrollPosition = nil
        scrollsToPendingSelection = true
        pendingSelection = name
        guard isViewLoaded else { return }
        if !isLoading, !items.contains(where: { $0.name == name }) {
            reload()
        }
        showPendingHiddenSelection()
        view.setNeedsLayout()
    }

    private func showPendingHiddenSelection() {
        guard let name = pendingSelection, !session.showsHidden, !revealedNames.contains(name),
              items.contains(where: { $0.name == name && $0.isHidden }) else { return }
        revealedNames.insert(name)
        applySnapshot(animated: false)
    }

    private func applyPendingSelectionIfReady() {
        guard canPositionRows, hasSettledListing, viewIfLoaded?.window != nil,
              !collectionView.bounds.isEmpty, let name = pendingSelection,
              let node = visible.first(where: { $0.name == name }),
              let path = dataSource.indexPath(for: node) else { return }
        pendingSelection = nil
        if scrollsToPendingSelection {
            collectionView.layoutIfNeeded()
            collectionView.scrollToItem(at: path, at: .centeredVertically, animated: false)
        }
        collectionView.selectItem(at: path, animated: false, scrollPosition: [])
    }

    /// 先让 UIKit 测量锚点行，再按它距可见上缘的距离对齐。
    private func restoreScrollPositionIfReady() {
        guard canPositionRows, !isRestoringScrollPosition,
              viewIfLoaded?.window != nil, !collectionView.bounds.isEmpty,
              let position = restoredScrollPosition, !visible.isEmpty else { return }
        isRestoringScrollPosition = true
        defer { isRestoringScrollPosition = false }
        collectionView.layoutIfNeeded()

        var offset = CGFloat(position.offset)
        if let anchor = position.anchor {
            if let index = visible.firstIndex(where: { $0.name == anchor.name }),
               let indexPath = dataSource.indexPath(for: visible[index]) {
                if collectionView.cellForItem(at: indexPath) == nil {
                    collectionView.scrollToItem(at: indexPath, at: .top, animated: false)
                    collectionView.layoutIfNeeded()
                }
                guard let frame = collectionView.cellForItem(at: indexPath)?.frame else { return }
                offset = frame.minY - CGFloat(anchor.distanceFromTop) - collectionView.adjustedContentInset.top
            } else if !hasSettledListing {
                return
            }
        }

        let inset = collectionView.adjustedContentInset
        let top = -inset.top
        let bottom = max(top, collectionView.contentSize.height + inset.bottom - collectionView.bounds.height)
        guard hasSettledListing || offset <= bottom else { return }
        let target = min(max(offset, top), bottom)
        if abs(collectionView.contentOffset.y - target) > 0.1 {
            collectionView.setContentOffset(CGPoint(x: collectionView.contentOffset.x, y: target), animated: false)
        }
        if hasSettledListing { restoredScrollPosition = nil }
    }

    override func snapshotDidApply() {
        showPendingHiddenSelection()
        if restoredScrollPosition != nil || pendingSelection != nil { view.setNeedsLayout() }
        // Every page of a long listing lands here, so outside edit mode this
        // only refreshes the footer — rebuilding the whole toolbar per page
        // would be work nobody sees.
        updateFooter()
        if isEditing {
            updateChrome()
        }
    }

    override func arrange(_ nodes: [FileNode]) -> [FileNode] {
        arrangement.arrange(nodes)
    }

    /// The same arrangement for the load's applies, which sort off the main
    /// thread: the preferences are read here, once, and travel with it.
    override func arranger() -> (@Sendable ([FileNode]) -> [FileNode])? {
        let arrangement = arrangement
        return { arrangement.arrange($0) }
    }

    private var arrangement: FileArrangement {
        FileArrangement(
            showsHidden: session.showsHidden,
            sortKey: session.sortKey,
            ascending: session.sortAscending,
            foldersFirst: AppPreferences.shared.foldersFirst,
            excluded: removingNames.union(removedNames.keys),
            revealed: revealedNames,
        )
    }

    /// How many items, and what is left on the volume they are on.
    ///
    /// The count moved here when the sort strip lost its second half: it is a
    /// fact about the contents of the list, and the end of the list is where
    /// you are already looking when you want it.
    private func updateFooter() {
        // An empty list already has the status panel explaining itself in the
        // middle of the screen; a line saying "0 items" under the header is the
        // same fact, worse placed.
        guard !visible.isEmpty else {
            setFooter([])
            return
        }
        // Each fact is a way into what it describes: the count into this
        // folder's properties, the volume's numbers into the filesystem's.
        let folder: BrowserFooterView.Fact = BrowserFooterView.Fact(
            text: String(localized: "\(visible.count) items"),
        ) { [weak self] in self?.showFolderProperties() }
        var facts = [folder]
        if isTruncated {
            facts.append(BrowserFooterView.Fact(text: String(localized: "Not all items shown")) {})
        }
        if let volume {
            // The number alone: what is left on the volume, which is the only
            // one of its two numbers anyone acts on. "free of 225.87 GB" said
            // the same thing twice as long.
            facts.append(BrowserFooterView.Fact(
                text: FilePresentation.byteLabel(volume.availableByteCount),
            ) { [weak self] in self?.showFileSystemProperties(volume) })
            // Last, so it is the rightmost of the line: nothing in this folder
            // can be changed, and the daemon's root does not help.
            if volume.isReadOnly {
                facts.append(BrowserFooterView.Fact(text: String(localized: "Read Only")) { [weak self] in
                    self?.showFileSystemProperties(volume)
                })
            }
        }
        setFooter(facts)
    }

    /// This folder's own properties, the page every row already opens.
    func showFolderProperties() {
        FileActions(presenter: self, directory: directory).showProperties(directory)
    }

    private func showFileSystemProperties(_ volume: VolumeInfo) {
        presentAsSheet(UINavigationController(
            rootViewController: FileSystemPropertiesViewController(volume: volume) { [weak self] mountPoint in
                // The sheet is gone by now; the browser under it jumps.
                self?.open(directory: mountPoint)
            },
        ))
    }

    /// Straight onto the view when there is one, rather than through the
    /// snapshot. A listing lands here once per page and reloading a section to
    /// change one label would rebuild every visible row with it.
    private func setFooter(_ facts: [BrowserFooterView.Fact]) {
        guard footerFacts.map(\.text) != facts.map(\.text) else { return }
        footerFacts = facts
        footerView?.facts = facts
        // The footer alone: it is self-sizing, so its text needs a
        // measure, and nothing else moved — invalidating the whole layout
        // for a count that changed by one re-laid every row.
        guard footerView != nil else { return }
        let context = UICollectionViewLayoutInvalidationContext()
        context.invalidateSupplementaryElements(
            ofKind: UICollectionView.elementKindSectionFooter, at: [IndexPath(item: 0, section: 0)],
        )
        collectionView.collectionViewLayout.invalidateLayout(with: context)
    }

    private var selectionState: (count: Int, allSelected: Bool) {
        let count = collectionView.indexPathsForSelectedItems?.count ?? 0
        return (count, count > 0 && count == visible.count)
    }

    /// What was in the navigation item's left slot before edit mode borrowed it.
    private var borrowedLeftItems: [UIBarButtonItem]?

    func updateChrome(animated: Bool = false) {
        guard isViewLoaded, navigationController?.topViewController === self else { return }
        navigationController?.setNavigationBarHidden(false, animated: false)
        navigationItem.setHidesBackButton(isEditing, animated: animated)
        guard isEditing else {
            navigationItem.title = folderTitle
            updateFolderTitleMenu()
            if let borrowed = borrowedLeftItems {
                navigationItem.leftBarButtonItems = borrowed.isEmpty ? nil : borrowed
                borrowedLeftItems = nil
                // The split view may have collapsed or expanded meanwhile.
                shell?.configureSidebarButton(for: self)
            }
            trailingNavigationItems = barItems
            setToolbarOverride(nil, animated: animated)
            updateFooter()
            return
        }

        let (count, allSelected) = selectionState
        updateFolderTitleMenu()
        navigationItem.title = count == 0 ? String(localized: "Select Items") : String(localized: "\(count) Selected")
        let items = selectionItems
        items.selectAll.image = UIImage(systemName: allSelected ? "checkmark.circle.fill" : "checkmark.circle")
        items.selectAll.accessibilityLabel = allSelected
            ? String(localized: "Deselect All")
            : String(localized: "Select All")
        items.selectAll.title = items.selectAll.accessibilityLabel
        items.selectAll.isEnabled = !visible.isEmpty
        if navigationItem.leftBarButtonItem !== items.selectAll {
            navigationItem.setLeftBarButtonItems([items.selectAll], animated: animated)
        }
        trailingNavigationItems = [items.close]
        items.delete.accessibilityLabel = isTrash ? String(localized: "Delete Permanently") : deleteTitle
        items.delete.title = items.delete.accessibilityLabel
        for item in [items.copy, items.move, items.putBack, items.delete, items.more] {
            item.isEnabled = count > 0
        }
        items.rename.isEnabled = count == 1

        // A count update changes the existing controls without replacing the
        // toolbar, including when select(_:) follows entry into selection mode.
        guard toolbarItems?.first !== (isTrash ? items.putBack : items.copy) else { return }
        if isTrash {
            // Two verbs in the trash: back where it came from, or gone for good.
            setToolbarOverride(
                [items.putBack, .flexibleSpace(), items.delete],
                animated: false,
            )
        } else if #available(iOS 26.0, *) {
            setToolbarOverride(
                [
                    items.copy,
                    items.move,
                    items.rename,
                    .flexibleSpace(),
                    items.delete,
                    items.more,
                ],
                animated: animated,
            )
        } else {
            setToolbarOverride(
                [
                    items.copy,
                    .flexibleSpace(),
                    items.move,
                    .flexibleSpace(),
                    items.rename,
                    .flexibleSpace(),
                    items.delete,
                    .flexibleSpace(),
                    items.more,
                ],
                animated: false,
            )
        }
    }

    /// Keep the buttons alive across count changes so UIKit owns the native
    /// glass group transition instead of receiving a new toolbar for every tap.
    private lazy var selectionItems: (
        selectAll: UIBarButtonItem,
        close: UIBarButtonItem,
        copy: UIBarButtonItem,
        move: UIBarButtonItem,
        rename: UIBarButtonItem,
        putBack: UIBarButtonItem,
        delete: UIBarButtonItem,
        more: UIBarButtonItem,
    ) = {
        let selectAll = FilaMenu.selectionButton(String(localized: "Select All"), "checkmark.circle") { [weak self] in
            guard let self else { return }
            setAllSelected(!selectionState.allSelected)
        }
        let close = FilaMenu.selectionButton(String(localized: "Close"), "xmark") { [weak self] in
            self?.setEditing(false, animated: true)
        }
        let copy = FilaMenu.selectionButton(String(localized: "Copy"), "doc.on.doc") { [weak self] in
            self?.takeSelection(cut: false)
        }
        let move = FilaMenu.selectionButton(String(localized: "Move"), OperationCenter.Kind.move.symbol) { [weak self] in
            self?.takeSelection(cut: true)
        }
        let rename = FilaMenu.selectionButton(String(localized: "Rename"), "pencil") { [weak self] in
            guard let self, !isTrash else { return }
            let paths = selectedPaths()
            guard paths.count == 1, let path = paths.first else { return }
            FileActions(presenter: self, directory: directory).promptRename(path)
        }
        let putBack = FilaMenu.selectionButton(String(localized: "Put Back"), "arrow.uturn.backward") { [weak self] in
            guard let self else { return }
            self.putBack(selectedPaths())
        }
        let delete = FilaMenu.selectionButton(deleteTitle, "trash") { [weak self] in
            guard let self else { return }
            self.delete(selectedPaths())
        }
        delete.tintColor = .systemRed
        let more = Self.actionsItem(menu: makeSelectionMenu())
        if #available(iOS 26.0, *) {
            selectAll.sharesBackground = false
            putBack.sharesBackground = false
            delete.sharesBackground = false
            for (item, identifier) in [
                (selectAll, "selectAll"),
                (close, "closeSelection"),
                (copy, "copy"),
                (move, "move"),
                (rename, "rename"),
                (putBack, "putBack"),
                (delete, "delete"),
                (more, "selectionMore"),
            ] {
                item.identifier = identifier
            }
        }
        return (selectAll, close, copy, move, rename, putBack, delete, more)
    }()

    private func makeSelectionMenu() -> UIMenu {
        UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in
            guard let self, isEditing, !isTrash else { return done([]) }
            done(selectionExtras(selectedNodes()))
        }])
    }

    private func selectionExtras(_ nodes: [FileNode]) -> [UIMenuElement] {
        guard !nodes.isEmpty else { return [] }
        let folders = Set(nodes.filter { $0.kind == .directory }.map(path(of:)))
        let canTag = nodes.allSatisfy { FileTagStore.shared.supports(path(of: $0), kind: $0.kind) }
        return FileActions(presenter: self, directory: directory).selectionMenuElements(
            paths: nodes.map(path(of:)), folders: folders, canShare: nodes.allSatisfy(\.isShareable), canTag: canTag,
        )
    }

    func selectionContextMenu() -> UIMenu? {
        let nodes = selectedNodes()
        guard isEditing, !nodes.isEmpty else { return nil }
        let paths = nodes.map(path(of:))
        let title = String(localized: "\(paths.count) items")
        let permanent = isTrash
        let remove = UIAction(
            title: permanent ? String(localized: "Delete Permanently") : deleteTitle,
            image: UIImage(systemName: "trash"), attributes: .destructive,
        ) { [weak self] _ in self?.delete(paths, permanently: permanent) }
        if permanent {
            let restore = UIAction(title: String(localized: "Put Back"), image: UIImage(systemName: "arrow.uturn.backward")) { [weak self] _ in
                self?.putBack(paths)
            }
            return UIMenu(title: title, children: FilaMenu.groups([restore], [remove]))
        }
        let copy = UIAction(title: String(localized: "Copy"), image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
            self?.takeSelection(cut: false)
        }
        let move = UIAction(title: String(localized: "Move"), image: UIImage(systemName: "scissors")) { [weak self] _ in
            self?.takeSelection(cut: true)
        }
        return UIMenu(title: title, children: FilaMenu.groups([copy, move], selectionExtras(nodes), [remove]))
    }

    /// The trailing bar item groups creation, display preferences, and navigation.
    /// While transfers run, the glyph is
    /// their count — the one place the bar says so without another button.
    private lazy var moreMenuControl = UIButton(type: .system).then {
        $0.setImage(UIImage(systemName: "ellipsis"), for: .normal)
        $0.menu = makeMoreMenu()
        $0.showsMenuAsPrimaryAction = true
        $0.accessibilityLabel = String(localized: "More")
        $0.snp.makeConstraints { $0.size.equalTo(FilaUI.minimumTapTarget) }
    }

    private lazy var moreButton = UIBarButtonItem(customView: moreMenuControl)

    func updateVisibleSortMenu(_ sort: UIMenu) {
        func updatingSort(in menu: UIMenu) -> UIMenu {
            if menu.identifier == sort.identifier { return sort }
            return menu.replacingChildren(menu.children.map { element in
                guard let submenu = element as? UIMenu else { return element }
                return updatingSort(in: submenu)
            })
        }
        moreMenuControl.contextMenuInteraction?.updateVisibleMenu(updatingSort(in:))
    }

    /// The ellipsis menu, built for each presentation and again after a switch
    /// inside it: a menu that stays presented — which is what the two display
    /// switches ask for — is not re-read by UIKit, so the mark would otherwise
    /// be the one from before the tap until the menu was opened again.
    private func makeMoreMenu() -> UIMenu {
        UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] done in
                guard let self else { done([]); return }
                recordDirectoryUse()
                let select = FilaMenu.selectAction(enabled: !visible.isEmpty) { [weak self] in
                    self?.setEditing(true, animated: true)
                }
                let running = session.operations.runningCount
                let transfers: [UIMenuElement] = running > 0 ? [UIMenu(options: .displayInline, children: [
                    UIAction(
                        title: String(localized: "Tasks"),
                        subtitle: String(localized: "\(running) in progress"),
                        image: UIImage(systemName: "tray.and.arrow.down.fill"),
                    ) { _ in TransfersViewController.presentAsSheet() },
                ])] : []
                done(browserMenuElements(selectAction: select) + transfers)
            },
        ])
    }

    /// Hands the item a freshly built menu so a switch's mark is drawn again.
    func refreshMoreMenu() {
        moreMenuControl.menu = makeMoreMenu()
    }

    private var displayedTaskCount: Int?

    @objc private func refreshTaskIcon() {
        _ = moreItem()
    }

    private func moreItem() -> UIBarButtonItem {
        let running = session.operations.runningCount
        guard displayedTaskCount != running else { return moreButton }
        if displayedTaskCount.map({ min($0, 50) }) != min(running, 50) {
            let symbol = running > 0 ? "\(min(running, 50)).circle" : "ellipsis"
            moreMenuControl.setImage(UIImage(systemName: symbol), for: .normal)
        }
        displayedTaskCount = running
        moreMenuControl.accessibilityValue = running > 0 ? String(localized: "\(running) in progress") : nil
        return moreButton
    }

    @objc private func clipboardChanged() {
        guard !isEditing else { return }
        trailingNavigationItems = barItems
    }

    func select(_ node: FileNode) {
        guard let indexPath = dataSource.indexPath(for: node) else { return }
        setEditing(true, animated: true)
        collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
        updateChrome()
    }

    private func clearSelection() {
        for index in collectionView.indexPathsForSelectedItems ?? [] {
            collectionView.deselectItem(at: index, animated: false)
        }
    }

    private func setAllSelected(_ selected: Bool) {
        if selected {
            for row in visible.indices {
                collectionView.selectItem(at: IndexPath(item: row, section: 0), animated: false, scrollPosition: [])
            }
        } else {
            clearSelection()
        }
        updateChrome()
    }

    func selectedPaths() -> [String] {
        selectedNodes().map(path(of:))
    }

    private func selectedNodes() -> [FileNode] {
        (collectionView.indexPathsForSelectedItems ?? [])
            .compactMap { dataSource.itemIdentifier(for: $0) }
    }

    // MARK: - Keyboard

    override var keyCommands: [UIKeyCommand]? {
        var commands = [
            UIKeyCommand(
                title: String(localized: "Refresh"),
                action: #selector(commandRefresh),
                input: "r",
                modifierFlags: .command,
            ),
            UIKeyCommand(
                title: String(localized: "Go to Path…"),
                action: #selector(commandGoToPath),
                input: "g",
                modifierFlags: [.command, .shift],
            ),
            UIKeyCommand(
                title: String(localized: "Search Here…"),
                action: #selector(commandSearch),
                input: "f",
                modifierFlags: [.command, .shift],
            ),
            UIKeyCommand(
                title: String(localized: "Show Hidden Files"),
                action: #selector(toggleHiddenFiles),
                input: ".",
                modifierFlags: .command,
            ),
        ]
        // Nothing is created in or pasted into the trash, so the keys are not
        // offered there either.
        if !isTrash {
            commands.append(UIKeyCommand(
                title: String(localized: "New Folder"),
                action: #selector(commandNewFolder),
                input: "n",
                modifierFlags: [.command, .shift],
            ))
            commands.append(UIKeyCommand(
                title: String(localized: "Paste"),
                action: #selector(commandPaste),
                input: "v",
                modifierFlags: .command,
            ))
        }
        return commands
    }

    override func refreshRequested() {
        commandRefresh()
    }

    @objc private func commandRefresh() {
        recordDirectoryUse()
        FileTagStore.shared.scanDirectory(directory)
        reload()
    }

    @objc private func commandNewFolder() {
        promptCreate(.directory)
    }

    @objc private func commandGoToPath() {
        promptGoToPath()
    }

    @objc private func commandSearch() {
        presentSearch()
    }

    /// ⌘V pastes the way the items were taken.
    @objc private func commandPaste() {
        paste(mode: FileClipboard.shared.isCut ? .move : .copy)
    }

    @objc func toggleHiddenFiles() {
        session.setShowsHidden(!session.showsHidden)
        viewPreferenceChanged(relayout: false)
    }
}
