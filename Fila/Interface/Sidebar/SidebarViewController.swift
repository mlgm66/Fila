import FilaBackendKit
import FilaBackendUI
import FilaClient
import FilaFileOps
import FilaProtocol
import SnapKit
import Then
import UIKit
import UniformTypeIdentifiers

final class SidebarViewController: UIViewController {
    enum Mode {
        case places
        case recents
    }

    private enum Section: String {
        case places
        case connections
        case favorites
        case mounts
        case tags
        case recents

        var title: String {
            switch self {
            case .places: String(localized: "Places")
            case .connections: String(localized: "Servers")
            case .favorites: String(localized: "Favorites")
            case .mounts: String(localized: "Mount Points")
            case .tags: String(localized: "File Tags")
            case .recents: String(localized: "Recents")
            }
        }
    }

    private enum Item: Hashable {
        case header(Section)
        case place(SidebarPlace)
        case favorite(PersonalFavoriteID)
        case recent(String)
        case mount(String)
        case preset(LocalPreset)
        case tag(UUID)
        case emptyTags
        case emptyFavorites
        case addTag
        /// A remote file backend's root: a saved share. Opened from here,
        /// managed in Settings › Servers.
        case connection(BackendID)
    }

    private typealias ShortcutItem = (image: UIImage?, name: String?, isDirectory: Bool)
    private typealias RecentEntry = RecentDirectoryCache.Entry
    private let mode: Mode
    private let session = FileSession.shared
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
    private var shortcutItems: [String: ShortcutItem] = [:]
    private var shortcutsDecoratedWithApplications = SystemCapabilities.showsApplications
    private var shortcutTask: Task<Void, Never>?
    private var recentsPresented = false
    private var recentPaths: [String] = []
    private var awaitingRecentShortcuts = false
    private var recentEntries: [String: RecentEntry] = [:]
    private var pendingRecentShortcuts: [String: RecentEntry] = [:]
    private var recentPublication: Task<Void, Never>?
    private var needsSidebarRebuild = false
    private var isApplyingSnapshot = false
    private var duplicateFavoriteNames = Set<String>()
    private var favoriteRemovalCompletions: [() -> Void] = []
    private var openTask: Task<Void, Never>?
    private var sidebarTask: Task<Void, Never>?
    private var mounts: [MountPoint] = []
    private var presetDestinations: [LocalPreset: SidebarLocation.Destination] = [:]
    private var managing = false
    private var managementTransition: UUID?
    private var flaggedForRemoval: Item?
    private var browseAnchor: (Item, CGFloat)?
    private var restoringBrowsePosition = false
    private var dragging = false
    private var tagFeedbackTask: Task<Void, Never>?
    private var store: FileTagStore { .shared }
    private var mountTask: Task<Void, Never>?
    /// Whether the trash holds anything, so its row can show a full or empty
    /// bin. Asked of the backend rather than the app's own filesystem: the
    /// trash is root-owned 0700 on a daemon. A missing or unreadable trash is
    /// an empty one.
    private var trashHasItems = false
    private var trashProbe: Task<Void, Never>?
    private var columnToggle: UIBarButtonItem?
    private lazy var doneItem: UIBarButtonItem = {
        let item = UIBarButtonItem(image: UIImage(systemName: "checkmark"), primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        item.accessibilityLabel = String(localized: "Close")
        return item
    }()

    private lazy var moreItem: UIBarButtonItem = {
        let picker = UIAction(title: String(localized: "Add Folder to Favorites from Files"), image: UIImage(systemName: "folder.badge.plus")) { [weak self] _ in
            self?.chooseFilesFavorite()
        }
        let manual = UIAction(title: String(localized: "Add Personal Favorite"), image: UIImage(systemName: "star")) { [weak self] _ in
            self?.addPersonalFavorite()
        }
        let edit = UIAction(title: String(localized: "Edit"), image: UIImage(systemName: "pencil")) { [weak self] _ in
            self?.setManaging(true)
        }
        let item = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: UIMenu(children: [edit, picker, manual]))
        item.accessibilityLabel = String(localized: "More")
        item.accessibilityIdentifier = "fila.go.more"
        return item
    }()

    private lazy var finishEditingItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
        self?.setManaging(false)
    })

    private lazy var tasksItem: UIBarButtonItem = {
        let item = UIBarButtonItem(
            image: UIImage(systemName: "tray.and.arrow.down.fill"),
            primaryAction: UIAction { [weak self] _ in
                self?.presentTasks()
            },
        )
        item.accessibilityLabel = String(localized: "Tasks")
        return item
    }()

    init(mode: Mode = .places) {
        self.mode = mode
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("not supported")
    }

    func setColumnToggle(_ item: UIBarButtonItem?, animated: Bool = false) {
        guard columnToggle !== item else { return }
        columnToggle = item
        updateBarButtons(animated: animated)
    }

    private func updateBarButtons(animated: Bool = false) {
        let presented = presentingViewController != nil
        title = switch mode {
        case .places: presented ? String(localized: "Go") : String(localized: "Places")
        case .recents: String(localized: "Recents")
        }
        var items: [UIBarButtonItem] = []
        if mode == .places {
            let leading = columnToggle ?? (presented && !managing ? doneItem : nil)
            if navigationItem.leftBarButtonItem !== leading {
                navigationItem.setLeftBarButton(leading, animated: animated)
            }
            items = [managing ? finishEditingItem : moreItem]
            let running = session.operations.runningCount
            if !managing && running > 0 {
                tasksItem.accessibilityValue = String(localized: "\(running) in progress")
                items.append(tasksItem)
            }
        } else {
            navigationItem.leftBarButtonItem = nil
            items = [columnToggle ?? (presented ? doneItem : nil)].compactMap(\.self)
        }
        if (navigationItem.rightBarButtonItems ?? []) != items {
            navigationItem.setRightBarButtonItems(items, animated: animated)
        }
    }

    deinit {
        shortcutTask?.cancel()
        recentPublication?.cancel()
        openTask?.cancel()
        mountTask?.cancel()
        trashProbe?.cancel()
        sidebarTask?.cancel()
        tagFeedbackTask?.cancel()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // Which of the two this page is — a column or a presented sheet — is
        // only known once it has a presenter.
        updateBarButtons()
        if mode == .recents {
            recentsPresented = false
            shortcutsDecoratedWithApplications = SystemCapabilities.showsApplications
            recentEntries = RecentDirectoryCache.shared.snapshot(decorated: shortcutsDecoratedWithApplications)
            reloadRecents()
            return
        }
        rebuild()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        updateBarButtons()
        view.backgroundColor = mode == .recents ? .systemGroupedBackground : .systemBackground
        navigationItem.backButtonDisplayMode = .minimal

        let layout = UICollectionViewCompositionalLayout { [weak self] section, environment in
            guard let self else { return nil }
            // Inset grouped at every width: the same cards in the iPad
            // column as in the phone's sheet, and UIKit's own grouped-cell
            // background — which follows the card's corners when a row is
            // highlighted, on iOS 18 as on 26 — rather than a hand-painted
            // one that does not.
            let configuration = UICollectionLayoutListConfiguration(appearance: .insetGrouped).with {
                $0.headerMode = self.mode == .places ? .firstItemInSection : .none
                $0.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
                    self?.swipeActions(at: indexPath, leading: false)
                }
                $0.leadingSwipeActionsConfigurationProvider = { [weak self] indexPath in
                    self?.swipeActions(at: indexPath, leading: true)
                }
            }
            let layout = NSCollectionLayoutSection.list(using: configuration, layoutEnvironment: environment)
            if section == 0 {
                layout.contentInsets.top = 0
            }
            return layout
        }
        collectionView = UICollectionView(
            frame: .zero,
            collectionViewLayout: layout,
        )
        if mode == .recents { collectionView.backgroundColor = .systemGroupedBackground }
        collectionView.delegate = self
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        collectionView.dragInteractionEnabled = true
        collectionView.allowsSelectionDuringEditing = true
        view.addSubview(collectionView)
        collectionView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }

        buildDataSource()
        sidebarTask = Task { [weak self] in
            for await _ in BackendComposition.sidebar.updates() {
                guard let self, !Task.isCancelled else { return }
                rebuild()
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(rebuild), name: .filaPreferencesChanged, object: nil)
        if mode == .places {
            observePlaces()
            NotificationCenter.default.addObserver(self, selector: #selector(rebuild), name: .filaFileTagsChanged, object: store)
            store.activate()
        } else {
            NotificationCenter.default.addObserver(
                self, selector: #selector(recentPathsInvalidated(_:)), name: RecentDirectoryCache.didInvalidate, object: nil,
            )
        }
    }

    private func observePlaces() {
        NotificationCenter.default.addObserver(self, selector: #selector(operationsChanged), name: .filaOperationsChanged, object: nil)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(probeTrash),
            name: .filaJobFinished,
            object: nil,
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(loadMounts),
            name: UIApplication.didBecomeActiveNotification,
            object: nil,
        )
        Task { [weak self] in
            await FileSession.shared.ready()
            self?.rebuild()
            self?.probeTrash()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if mode == .recents {
            recentsPresented = true
            reloadRecents(ifChanged: true)
            publishRecentShortcuts()
            return
        }
        loadShortcutItems(refresh: true)
        probeTrash()
        loadMounts()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        recentsPresented = false
        shortcutTask?.cancel()
        recentPublication?.cancel()
        recentPublication = nil
        trashProbe?.cancel()
        mountTask?.cancel()
        openTask?.cancel()
    }

    @objc private func loadMounts() {
        guard viewIfLoaded?.window != nil else { return }
        mountTask?.cancel()
        mountTask = Task { [weak self, session] in
            let hello = await session.ready()
            guard !Task.isCancelled, hello.backend != .local(reach: .container) else { return }
            do {
                let mounts = try await session.perform(retryOnDisconnect: true) { try await $0.mountPoints() }
                guard let self, !Task.isCancelled else { return }
                // One row per mount point. A file system mounted over another
                // is a second record with the same path, and a row's path is
                // its identity: two in one snapshot crash the sidebar. The
                // later record is the one on top, which is what the path
                // reaches.
                var seen: Set<String> = []
                self.mounts = Array(mounts.reversed().filter { seen.insert($0.path).inserted }.reversed())
                rememberMounts()
                rebuild()
            } catch {
                guard let self, !Task.isCancelled else { return }
                mounts = []
                rebuild()
            }
        }
    }

    @objc private func operationsChanged() {
        updateBarButtons()
    }

    /// One page is enough: the question is whether there is anything at all.
    @objc private func probeTrash() {
        guard let path = session.trashDirectory else { return }
        trashProbe?.cancel()
        trashProbe = Task { [weak self, session] in
            let page = try? await session.perform(retryOnDisconnect: true) { link in
                let page = try await link.list(directory: path, cursor: 0)
                // A trash longer than a page leaves the listing open in the
                // daemon, and this probe runs after every job.
                if page.cursor != 0 {
                    try? await link.closeDirectory(cursor: page.cursor)
                }
                return page
            }
            guard let self, !Task.isCancelled else { return }
            let hasItems = page?.entries.isEmpty == false
            guard hasItems != trashHasItems else { return }
            trashHasItems = hasItems
            rebuild()
        }
    }

    // MARK: - Rows

    private func buildDataSource() {
        let row = UICollectionView.CellRegistration<SidebarRowCell, Item> { [weak self] cell, _, item in
            self?.configure(cell, for: item)
            // One look for a pressed row and a selected one: the light tint,
            // not the system's solid fill for a selection. The grouped-cell
            // base keeps the card's corners on iOS 18 as on 26.
            cell.configurationUpdateHandler = { cell, state in
                var background = UIBackgroundConfiguration.listGroupedCell().updated(for: state)
                if state.isSelected || state.isHighlighted {
                    background.backgroundColorTransformer = nil
                    background.backgroundColor = UIColor.tintColor.withAlphaComponent(FilaUI.selectionTintAlpha)
                }
                cell.backgroundConfiguration = background
            }
        }
        let header = UICollectionView.CellRegistration<SidebarHeaderCell, Section> { [weak self] cell, _, section in
            guard let self else { return }
            var content = UIListContentConfiguration.sidebarHeader()
            content.text = section.title
            cell.contentConfiguration = content
            let expanded = !AppPreferences.shared.collapsedSidebarSections.contains(section.rawValue)
            cell.configureDisclosure(title: section.title, expanded: expanded) { [weak self] in
                self?.toggleSection(section)
            }
        }

        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { collection, indexPath, item in
            if case let .header(section) = item {
                return collection.dequeueConfiguredReusableCell(using: header, for: indexPath, item: section)
            }
            return collection.dequeueConfiguredReusableCell(using: row, for: indexPath, item: item)
        }
    }

    /// Every row is one line — a name beside its picture — so the list
    /// reads at one rhythm. A recent's path is in its context menu and on
    /// the screen it opens; the sidebar is not where it is read.
    private func configure(_ cell: SidebarRowCell, for item: Item) {
        var name: String
        var image: UIImage?
        var color: UIColor = .label
        var readOnlyMount = false
        cell.accessibilityValue = nil
        switch item {
        case .header: return
        case let .preset(preset):
            name = SidebarLocation.name(of: preset)
            image = SidebarLocation.image(for: preset)
            if !managing {
                switch presetDestinations[preset] {
                case let .directory(place):
                    name = place.title
                    image = FilePresentation.image(for: preset == .trash && !trashHasItems ? .artwork("trash-empty") : place.icon)
                case let .catalog(root):
                    name = root.displayName
                    image = SidebarLocation.image(for: root)
                case nil:
                    break
                }
            }
        case let .tag(id):
            guard let tag = store.definition(id) else { return }
            name = tag.value.name
            image = tag.value.color.sidebarImage()
        case .addTag:
            name = String(localized: "Add Tag…")
            image = UIImage(systemName: "plus")
            color = .tintColor
        case .emptyTags, .emptyFavorites:
            name = item == .emptyFavorites ? String(localized: "No Personal Favorites") : String(localized: "No Tags")
            image = nil
            color = .secondaryLabel
        case let .place(place):
            name = place.title
            image = FilePresentation.image(for: place.icon)
        case let .favorite(id):
            let path = session.favoritePath(id)
            name = favoriteName(for: id)
            image = shortcutItems[path]?.image ?? FilePresentation.image(kind: .directory, name: name)
            if case .local = id, session.favoriteAlias(path) == nil, shortcutItems[path]?.name != nil {
                color = .systemBrown
            }
        case let .recent(path):
            name = path == "/" ? "/" : URL(fileURLWithPath: path).lastPathComponent
            image = FilePresentation.image(kind: .directory, name: name)
            if case let .directory(row) = recentEntries[path] {
                image = row.image ?? image
                if let displayName = row.name {
                    name = displayName
                    color = .systemBrown
                }
            }
        case let .mount(path):
            guard let mount = mounts.first(where: { $0.path == path }) else { return }
            readOnlyMount = mount.isReadOnly
            name = path == "/" ? String(localized: "Root") : (path as NSString).lastPathComponent
            image = UIImage(named: "FileIcons/drive-internal")?.withRenderingMode(.alwaysOriginal)
        case let .connection(id):
            guard let root = BackendComposition.registry.backend(id)?.root else { return }
            name = root.displayName
            image = SidebarLocation.image(for: root)
        }
        var detail: String?
        if case let .favorite(id) = item, duplicateFavoriteNames.contains(name) {
            detail = (session.favoritePath(id) as NSString).deletingLastPathComponent
        }
        cell.configure(name: name, detail: detail, image: image, nameColor: color, tintColor: .tintColor)
        switch item {
        case let .favorite(id):
            cell.showFavoriteBadge()
            cell.accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: String(localized: "Rename Favorite")) { [weak self] _ in
                    self?.renameFavorite(id)
                    return self != nil
                },
                UIAccessibilityCustomAction(name: String(localized: "Remove")) { [weak self] _ in
                    self?.remove(item)
                    return self != nil
                },
            ]
        case let .tag(id):
            cell.accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: String(localized: "Rename Tag")) { [weak self] _ in
                    guard let self else { return false }
                    editTag(id, allowsColor: managing)
                    return true
                },
                UIAccessibilityCustomAction(name: String(localized: "Delete Tag")) { [weak self] _ in
                    self?.remove(item)
                    return self != nil
                },
            ]
            if !store.unfinished(id).isEmpty {
                cell.accessibilityValue = String(localized: "Tag Changes Pending")
            }
        case .addTag, .emptyTags, .emptyFavorites:
            cell.accessories = []
        default:
            break
        }
        if managementSection(item) != nil {
            configureManagement(cell, item: item, name: name)
        } else {
            cell.configureEditingControls(leading: nil, trailing: [], grip: nil, presented: false)
        }
        // A mount is read-only or not; the row says so with a lock on its
        // picture, and VoiceOver says it in words, because a mark is not read.
        if readOnlyMount {
            cell.showReadOnlyBadge()
            cell.accessibilityLabel = [cell.accessibilityLabel, String(localized: "Read Only")]
                .compactMap(\.self).joined(separator: ", ")
        }
    }

    // MARK: - Snapshot

    private func browsePresets() -> [Item] {
        presetDestinations.removeAll(keepingCapacity: true)
        return SidebarLocation.orderedDestinations.map { destination in
            let preset: LocalPreset
            switch destination {
            case let .directory(place):
                guard let match = LocalPreset.allCases.first(where: { LocalFileBackend.placeID($0) == place.id }) else {
                    return .place(place)
                }
                preset = match
            case let .catalog(root):
                preset = root.location.backend == .applications ? .applications : .music
            }
            presetDestinations[preset] = destination
            return .preset(preset)
        }
    }

    /// Only destinations: adding, editing and removing a server is
    /// Settings › Servers, so the jump list is never a form.
    private var connections: [Item] {
        SidebarLocation.servers.map { Item.connection($0.location.backend) }
    }

    private func currentSections() -> [(Section, [Item])] {
        let showsApplications = SystemCapabilities.showsApplications
        if shortcutsDecoratedWithApplications != showsApplications {
            shortcutsDecoratedWithApplications = showsApplications
            shortcutItems = [:]
        }
        let presets = browsePresets()
        return [
            (.favorites, favoriteRows()),
            (.places, managing ? SidebarLocation.offeredPresets.map(Item.preset) : presets),
            (.tags, tagRows),
            (.connections, connections),
            (.mounts, visibleMounts.map { Item.mount($0.path) }),
        ].filter { !$0.1.isEmpty }
    }

    @objc private func rebuild() {
        if mode == .recents {
            if recentsPresented { reloadRecents(ifChanged: true) }
            return
        }
        applySidebarSnapshot(editingAnimated: nil)
    }

    private func reloadRecents(ifChanged: Bool = false) {
        var seen = Set<String>()
        let paths = session.recentPaths(limit: FileBackendPreferences.recentLimit).filter { seen.insert($0).inserted }
        guard !ifChanged || paths != recentPaths else { return }
        recentPaths = paths
        recentEntries = recentEntries.filter { seen.contains($0.key) }
        loadRecentShortcuts(paths)
        applyRecentSnapshot()
    }

    private func applyRecentSnapshot(refreshPaths: Set<String> = []) {
        let items = recentPaths.compactMap { path -> Item? in
            guard case .directory = recentEntries[path] else { return nil }
            return .recent(path)
        }
        let placeholder: String?
        if !items.isEmpty { placeholder = nil }
        else if awaitingRecentShortcuts && recentPaths.contains(where: { recentEntries[$0] == nil }) {
            placeholder = String(localized: "Loading…")
        } else if recentPaths.contains(where: { recentEntries[$0] == .unavailable }) {
            placeholder = String(localized: "Location Unavailable")
        } else {
            placeholder = String(localized: "No Items")
        }
        updateRecentPlaceholder(placeholder)
        let current = dataSource.snapshot()
        let refresh = items.filter {
            guard case let .recent(path) = $0, refreshPaths.contains(path) else { return false }
            return current.indexOfItem($0) != nil
        }
        guard items != current.itemIdentifiers || !refresh.isEmpty else { return }
        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        if !items.isEmpty {
            snapshot.appendSections([.recents])
            snapshot.appendItems(items, toSection: .recents)
            snapshot.reconfigureItems(refresh)
        }
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    private func publishRecentShortcuts() {
        guard recentsPresented else { return }
        recentPublication?.cancel()
        recentPublication = nil
        let paths = Set(recentPaths)
        let updates = pendingRecentShortcuts.filter { paths.contains($0.key) && recentEntries[$0.key] != $0.value }
        pendingRecentShortcuts.removeAll()
        recentEntries.merge(updates) { _, latest in latest }
        RecentDirectoryCache.shared.update(updates, for: paths, decorated: shortcutsDecoratedWithApplications)
        applyRecentSnapshot(refreshPaths: Set(updates.keys))
    }

    private func scheduleRecentPublication() {
        guard recentsPresented, recentPublication == nil else { return }
        recentPublication = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 16_000_000)
            guard !Task.isCancelled else { return }
            self?.publishRecentShortcuts()
        }
    }

    @objc private func recentPathsInvalidated(_ notification: Notification) {
        guard viewIfLoaded?.window != nil else { return }
        if let roots = notification.object as? [String] {
            guard awaitingRecentShortcuts || recentPaths.contains(where: {
                RecentDirectoryCache.affects($0, entry: recentEntries[$0], roots: roots)
            }) else { return }
            recentEntries = recentEntries.filter {
                !RecentDirectoryCache.affects($0.key, entry: $0.value, roots: roots)
            }
        } else {
            recentEntries.removeAll()
        }
        reloadRecents()
    }

    private func toggleSection(_ section: Section) {
        guard managementTransition == nil, !dragging else { return }
        var collapsed = AppPreferences.shared.collapsedSidebarSections
        if collapsed.remove(section.rawValue) == nil { collapsed.insert(section.rawValue) }
        AppPreferences.shared.collapsedSidebarSections = collapsed
        rebuild()
    }

    private func applySidebarSnapshot(editingAnimated: Bool?) {
        shortcutTask?.cancel()
        guard !isApplyingSnapshot, managementTransition == nil || editingAnimated != nil, !dragging else {
            needsSidebarRebuild = true
            return
        }
        needsSidebarRebuild = false
        isApplyingSnapshot = true
        updateBarButtons()
        let sections = currentSections()
        var snapshot = dataSource.snapshot()
        let order = sections.map { $0.0 }
        let animate = view.window != nil && snapshot.numberOfSections > 0 && !UIAccessibility.isReduceMotionEnabled
        guard order != snapshot.sectionIdentifiers else {
            applyOutlines(sections, animated: animate, editingAnimated: editingAnimated)
            return
        }
        snapshot.deleteSections(snapshot.sectionIdentifiers.filter { !order.contains($0) })
        for (index, section) in order.enumerated() where snapshot.indexOfSection(section) == nil {
            if index < snapshot.numberOfSections {
                snapshot.insertSections([section], beforeSection: snapshot.sectionIdentifiers[index])
            } else {
                snapshot.appendSections([section])
            }
        }
        dataSource.apply(snapshot, animatingDifferences: animate) { [weak self] in
            DispatchQueue.main.async { [weak self] in
                self?.applyOutlines(sections, animated: animate, editingAnimated: editingAnimated)
            }
        }
        if !order.contains(.favorites) { completeFavoriteRemovals() }
    }

    private func applyOutlines(
        _ sections: [(Section, [Item])],
        animated: Bool,
        editingAnimated: Bool?,
    ) {
        guard !needsSidebarRebuild else {
            finishApplyingSnapshot()
            return
        }
        defer { completeFavoriteRemovals() }
        let collapsed = AppPreferences.shared.collapsedSidebarSections
        let changed = sections.compactMap { section, items -> (Section, NSDiffableDataSourceSectionSnapshot<Item>)? in
            let current = dataSource.snapshot(for: section)
            var outline = NSDiffableDataSourceSectionSnapshot<Item>()
            let header = Item.header(section)
            outline.append([header])
            outline.append(items, to: header)
            if !collapsed.contains(section.rawValue) { outline.expand([header]) }
            guard current.items != outline.items || current.visibleItems != outline.visibleItems else { return nil }
            return (section, outline)
        }
        guard !changed.isEmpty else {
            finishApplyingSnapshot()
            return
        }
        let updates = DispatchGroup()
        let animateChanges = editingAnimated ?? (animated && changed.count == 1)
        for (section, outline) in changed {
            let header = Item.header(section)
            if let index = dataSource.indexPath(for: header),
               let cell = collectionView.cellForItem(at: index) as? SidebarHeaderCell {
                cell.setExpanded(outline.isExpanded(header), animated: animateChanges)
            }
            updates.enter()
            dataSource.apply(outline, to: section, animatingDifferences: animateChanges) {
                updates.leave()
            }
        }
        updates.notify(queue: .main) { [weak self] in
            self?.finishApplyingSnapshot()
        }
    }

    private func finishApplyingSnapshot() {
        isApplyingSnapshot = false
        finishUpdates()
    }

    private func finishUpdates() {
        guard !isApplyingSnapshot, managementTransition == nil, !dragging else { return }
        if needsSidebarRebuild {
            rebuild()
            return
        }
        refreshVisibleRows()
        restoreBrowseAnchor()
        loadShortcutItems()
    }

    private func completeFavoriteRemovals() {
        let completions = favoriteRemovalCompletions
        favoriteRemovalCompletions.removeAll()
        for completion in completions { completion() }
    }

    private func refreshVisibleRows() {
        // Re-applying the flat `snapshot()` here would replace the section
        // snapshots with their visible rows only, losing collapsed children and
        // the disclosure state. Rows on screen are refreshed by hand; the rest
        // configure when they are dequeued.
        for indexPath in collectionView.indexPathsForVisibleItems {
            guard let item = dataSource.itemIdentifier(for: indexPath),
                  let cell = collectionView.cellForItem(at: indexPath) as? SidebarRowCell else { continue }
            configure(cell, for: item)
        }
    }

    private func updateRecentPlaceholder(_ text: String?) {
        guard let text else {
            collectionView.backgroundView = nil
            return
        }
        if let label = collectionView.backgroundView as? UILabel {
            label.text = text
            return
        }
        collectionView.backgroundView = UILabel().then {
            $0.text = text
            $0.font = .preferredFont(forTextStyle: .body)
            $0.adjustsFontForContentSizeCategory = true
            $0.textAlignment = .center
            $0.textColor = .secondaryLabel
        }
    }

    private func loadShortcutItems(refresh: Bool = false) {
        guard !isApplyingSnapshot, viewIfLoaded?.window != nil else { return }
        shortcutTask?.cancel()
        let paths = session.favoritePaths.filter { refresh || shortcutItems[$0] == nil }
        guard !paths.isEmpty else { return }
        shortcutTask = Task { [weak self, session] in
            let decoration = await SystemCapabilities.applications?.decorationLookup() ?? { _ in nil }
            var loaded = Set<String>()
            var didLoad = false
            for path in paths where loaded.insert(path).inserted {
                guard !Task.isCancelled else { return }
                let details = try? await session.perform(retryOnDisconnect: true) { try await $0.details(of: path) }
                guard !Task.isCancelled else { return }
                let item: ShortcutItem
                if let node = details?.node {
                    let presentation = decoration(path)
                    var image = FilePresentation.image(for: node)
                    if let identifier = presentation?.applicationIdentifier, let artwork = SystemCapabilities.applicationArtwork {
                        image = await artwork.icon(for: identifier)
                    }
                    item = (image, presentation?.name, node.isNavigable)
                } else {
                    item = (nil, nil, false)
                }
                guard let self, !Task.isCancelled else { return }
                shortcutItems[path] = item
                didLoad = true
            }
            guard didLoad, !Task.isCancelled else { return }
            self?.rebuild()
        }
    }

    private func loadRecentShortcuts(_ paths: [String]) {
        shortcutTask?.cancel()
        recentPublication?.cancel()
        recentPublication = nil
        pendingRecentShortcuts.removeAll()
        awaitingRecentShortcuts = !paths.isEmpty
        guard !paths.isEmpty else { return }
        let decorated = shortcutsDecoratedWithApplications
        shortcutTask = Task { [weak self, session] in
            var verifiedRows: [String: RecentDirectoryCache.Row] = [:]
            await withTaskGroup(of: (String, RecentDirectoryCache.Check).self) { group in
                let limit = 4
                for path in paths.prefix(limit) {
                    group.addTask { (path, await RecentDirectoryCache.check(path, session: session)) }
                }
                var remaining = paths.dropFirst(limit).makeIterator()
                while let (path, result) = await group.next() {
                    guard !Task.isCancelled else { return }
                    if let next = remaining.next() {
                        group.addTask { (next, await RecentDirectoryCache.check(next, session: session)) }
                    }
                    guard let self else { return }
                    switch result {
                    case let .directory(node, entry, target):
                        let plain = RecentDirectoryCache.Row(
                            image: FilePresentation.image(for: node), name: nil, entry: entry, target: target,
                        )
                        verifiedRows[path] = plain
                        if case let .directory(cached) = self.recentEntries[path],
                           cached.name != nil, cached.entry == entry, cached.target == target {
                            self.pendingRecentShortcuts[path] = .directory(cached)
                        } else {
                            self.pendingRecentShortcuts[path] = .directory(plain)
                        }
                    case .missing, .notDirectory:
                        self.pendingRecentShortcuts[path] = .missing
                    case .unavailable:
                        self.pendingRecentShortcuts[path] = .unavailable
                    }
                    self.scheduleRecentPublication()
                }
            }
            guard !Task.isCancelled else { return }
            self?.awaitingRecentShortcuts = false
            self?.publishRecentShortcuts()
            guard decorated, !verifiedRows.isEmpty,
                  let decoration = await SystemCapabilities.applications?.decorationLookup() else { return }
            for (path, row) in verifiedRows {
                guard !Task.isCancelled else { return }
                let presentation = decoration(path)
                var image = row.image
                if let identifier = presentation?.applicationIdentifier, let artwork = SystemCapabilities.applicationArtwork {
                    image = await artwork.icon(for: identifier) ?? image
                }
                guard !Task.isCancelled else { return }
                self?.pendingRecentShortcuts[path] = .directory(.init(
                    image: image, name: presentation?.name, entry: row.entry, target: row.target,
                ))
                self?.scheduleRecentPublication()
            }
        }
    }

    private func openRecent(_ path: String) {
        openTask = Task { [weak self, session] in
            let result = await RecentDirectoryCache.check(path, session: session)
            guard let self, !Task.isCancelled, viewIfLoaded?.window != nil,
                  navigationController?.topViewController === self, recentPaths.contains(path) else { return }
            switch result {
            case .directory:
                shell?.open(path)
            case .notDirectory, .missing:
                session.forgetVisit(path)
                rebuild()
                if case .missing = result { Toast.show(String(localized: "Removed from Recents")) }
            case let .unavailable(failure):
                if let failure { report(failure) }
            }
        }
    }

    private func presentTasks() {
        guard presentedViewController == nil else { return }
        let tasks = TransfersViewController(center: session.operations)
        let navigation = UINavigationController(rootViewController: tasks)
        tasks.navigationItem.leftBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "xmark"), primaryAction: UIAction { [weak navigation] _ in
                navigation?.dismiss(animated: true)
            },
        )
        tasks.navigationItem.leftBarButtonItem?.accessibilityLabel = String(localized: "Close")
        presentAsSheet(navigation)
    }

    private func favoriteRows() -> [Item] {
        let activePaths = Set(session.favoritePaths)
        shortcutItems = shortcutItems.filter { activePaths.contains($0.key) }
        var names = Set<String>()
        duplicateFavoriteNames.removeAll(keepingCapacity: true)
        let rows = session.personalFavorites.compactMap { id -> Item? in
            if case .local = id, !managing, shortcutItems[session.favoritePath(id)]?.isDirectory == false { return nil }
            let name = favoriteName(for: id)
            if !names.insert(name).inserted { duplicateFavoriteNames.insert(name) }
            return .favorite(id)
        }
        return rows.isEmpty && managing ? [.emptyFavorites] : rows
    }

    private func favoriteName(for id: PersonalFavoriteID) -> String {
        session.favoriteName(id, localName: shortcutItems[session.favoritePath(id)]?.name)
    }

    private func renameFavorite(_ id: PersonalFavoriteID) {
        guard session.personalFavorites.contains(id), presentedViewController == nil else { return }
        let alert = FilaAlertViewController.input(
            title: String.LocalizationValue("Edit Favorite Name"), message: .init(session.favoritePath(id)), placeholder: String.LocalizationValue("Name"),
            text: favoriteName(for: id), doneButtonText: String.LocalizationValue("Save Favorite Name"), selectsText: true,
        ) { [weak self] name in
            guard let self, session.setFavoriteAlias(name, for: id) else { return }
            rebuild()
        }
        present(alert, animated: true)
    }

    private func chooseFilesFavorite() {
        Task { [weak self] in
            guard let self else { return }
            if session.local.preferences.hasUnreadableFilesFavorites {
                let reset = await CardQuestion.ask(whenGone: false, from: self) { reply in
                    FilaAlertViewController(
                        title: String.LocalizationValue("Reset Files Favorites?"),
                        message: String.LocalizationValue("Saved Files bookmarks are unreadable. Reset them and add the folders again. The folders and your other favorites will be kept."),
                    ) { context in
                        context.addAction(title: String.LocalizationValue("Cancel"), role: .cancel) { reply(context, false) }
                        context.addAction(title: String.LocalizationValue("Reset"), role: .destructive) { reply(context, true) }
                    }
                }
                guard reset else { return }
                do {
                    try session.local.resetUnreadableFilesFavorites()
                    rebuild()
                } catch {
                    settingsFailure(error)
                    return
                }
            }
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
            picker.delegate = self
            present(picker, animated: true)
        }
    }

    private func addPersonalFavorite() {
        let directory = shell?.currentFavoriteDirectory ?? session.lastDirectoryPath
        let alert = FilaAlertViewController.addFavorite(path: directory, warning: { [session] in
            session.favoritePathWarning($0)
        }) { [weak self] path, name in
            guard let self else { return nil }
            do {
                try await session.addPersonalFavorite(path: path, alias: name)
                rebuild()
                return nil
            } catch {
                return Self.favoriteError(error)
            }
        }
        present(alert, animated: true)
    }

    private static func favoriteError(_ error: Error) -> String {
        switch error {
        case FileSession.FavoriteError.duplicate:
            String(localized: "This folder is already in Favorites.")
        case FileSession.FavoriteError.invalidDirectory:
            String(localized: "Enter the path to an existing folder.")
        default:
            FailureMessage.text(for: error)
        }
    }

    private func swipeActions(at indexPath: IndexPath, leading: Bool) -> UISwipeActionsConfiguration? {
        guard !managing, let item = dataSource.itemIdentifier(for: indexPath) else { return nil }
        let action: UIContextualAction
        switch item {
        case let .favorite(id) where leading:
            action = UIContextualAction(style: .normal, title: String(localized: "Rename Favorite")) { [weak self] _, _, done in
                done(self != nil)
                self?.renameFavorite(id)
            }
        case let .favorite(id):
            action = UIContextualAction(style: .destructive, title: String(localized: "Remove")) { [weak self] _, _, done in
                guard let self, session.removeFavorite(id) else {
                    done(false)
                    return
                }
                favoriteRemovalCompletions.append { done(true) }
                rebuild()
            }
        case let .tag(id):
            action = UIContextualAction(
                style: leading ? .normal : .destructive,
                title: leading ? String(localized: "Rename Tag") : String(localized: "Delete"),
            ) { [weak self] _, _, done in
                done(self != nil)
                if leading { self?.editTag(id, allowsColor: false) }
                else { self?.remove(item) }
            }
        default:
            return nil
        }
        if leading { action.backgroundColor = .systemBlue }
        let configuration = UISwipeActionsConfiguration(actions: [action])
        configuration.performsFirstActionWithFullSwipe = false
        return configuration
    }
}

extension SidebarViewController: UICollectionViewDelegate {
    func collectionView(
        _: UICollectionView, contextMenuConfigurationForItemAt indexPath: IndexPath, point _: CGPoint,
    ) -> UIContextMenuConfiguration? {
        guard !managing, managementTransition == nil, case let .favorite(id)? = dataSource.itemIdentifier(for: indexPath) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self, !managing, session.personalFavorites.contains(id) else { return nil }
            var navigation: [UIMenuElement] = []
            let alias: String?
            switch id {
            case let .local(path):
                alias = session.local.favoriteAlias(path)
                navigation.append(UIAction(title: String(localized: "Open in New Tab"), image: UIImage(systemName: "plus.square.on.square")) { [weak self] _ in
                    guard let self else { return }
                    shell?.openInNewTab(session.favoritePath(id))
                })
            case let .files(key):
                alias = session.local.filesFavorite(key)?.alias
            }
            var editing = [UIAction(title: String(localized: "Rename Favorite"), image: UIImage(systemName: "pencil")) { [weak self] _ in
                self?.renameFavorite(id)
            }]
            if alias != nil {
                editing.append(UIAction(title: String(localized: "Reset Name"), image: UIImage(systemName: "arrow.uturn.backward")) { [weak self] _ in
                    guard let self, session.setFavoriteAlias("", for: id) else { return }
                    rebuild()
                })
            }
            let remove = UIAction(title: String(localized: "Remove"), image: UIImage(systemName: "star.slash"), attributes: .destructive) { [weak self] _ in
                self?.remove(.favorite(id))
            }
            return UIMenu(title: favoriteName(for: id), children: FilaMenu.groups(navigation, editing, [remove]))
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard managementTransition == nil else {
            collectionView.deselectItem(at: indexPath, animated: false)
            return
        }
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
        if case .header = item {
            collectionView.deselectItem(at: indexPath, animated: false)
            return
        }
        openTask?.cancel()
        switch item {
        case .header:
            break
        case let .place(place):
            open(place.path)
        case let .favorite(id):
            if managing { renameFavorite(id); return }
            switch id {
            case .local: open(session.favoritePath(id))
            case let .files(id): shell?.openFilesFavorite(id)
            }
        case let .mount(path):
            if !managing { open(path) }
        case let .tag(id):
            collectionView.deselectItem(at: indexPath, animated: false)
            if managing { editTag(id, allowsColor: true) }
            else { shell?.openTagResults(id) }
        case .addTag:
            collectionView.deselectItem(at: indexPath, animated: false)
            editTag(nil, allowsColor: true)
        case let .preset(preset):
            guard !managing else {
                collectionView.deselectItem(at: indexPath, animated: false)
                return
            }
            switch presetDestinations[preset] {
            case let .directory(place): open(place.path)
            case let .catalog(root):
                if let screen = SidebarLocation.screen(for: root.location) { shell?.replace(screen) }
            case nil: break
            }
        case .emptyTags, .emptyFavorites:
            collectionView.deselectItem(at: indexPath, animated: false)
        case let .recent(path):
            openRecent(path)
        case let .connection(id):
            // Stays selected, like a place: the row is where the content
            // column now is. A deselect here was a second fade right after
            // the press — one blink for the tap, one for letting go.
            guard let screen = SidebarLocation.screen(for: .root(of: id)) else { return }
            shell?.replace(screen)
        }
    }

    /// `shell` rather than `splitViewController`: on a phone this list is a
    /// sheet the shell presented, and a presented screen has no split view
    /// above it to ask.
    private func open(_ path: String) {
        openTask = Task { [weak self] in
            await FileSession.shared.ready()
            guard !Task.isCancelled else { return }
            self?.shell?.open(path)
        }
    }
}


extension SidebarViewController: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        controller.dismiss(animated: true)
        Task { [weak self] in
            guard let self else { return }
            do {
                try await session.addFilesFavorite(url)
                rebuild()
            } catch {
                let message = Self.favoriteError(error)
                TopPresenter.whenReady(from: self) { presenter in
                    presenter.presentMessage(String(localized: "Could Not Save Favorite"), message: message)
                }
            }
        }
    }
}

extension SidebarViewController {
    private var tagRows: [Item] {
        let rows = store.definitions.map { Item.tag($0.id) }
        return rows + (managing ? [.addTag] : rows.isEmpty ? [.emptyTags] : [])
    }

    private var mountScope: String { session.local.id.rawValue }

    private func mountKey(_ path: String) -> String {
        let logical = path.hasPrefix("/private/var/") ? String(path.dropFirst("/private".count)) : path
        guard let install = session.installRoot, install != "/" else { return logical }
        let prefix = install.hasPrefix("/private/var/") ? String(install.dropFirst("/private".count)) : install
        if logical == prefix { return "bootstrap:" }
        if !prefix.isEmpty, FilaGuard.isAncestor(prefix, of: logical) {
            return "bootstrap:" + logical.dropFirst(prefix.count)
        }
        return logical
    }

    private var visibleMounts: [MountPoint] {
        let visibility = AppPreferences.shared.mountVisibility(for: mountScope)
        let mountsByKey = Dictionary(mounts.map { (mountKey($0.path), $0) }, uniquingKeysWith: { _, newest in newest })
        var seen = Set<String>()
        return (visibility.order + mounts.map { mountKey($0.path) }).compactMap { key in
            guard seen.insert(key).inserted, managing || !visibility.hidden.contains(key) else { return nil }
            return mountsByKey[key]
        }
    }

    private func rememberMounts() {
        var visibility = AppPreferences.shared.mountVisibility(for: mountScope)
        var seen = Set(visibility.order)
        let added = mounts.map { mountKey($0.path) }.filter { seen.insert($0).inserted }
        guard !added.isEmpty else { return }
        visibility.order.append(contentsOf: added)
        do { try AppPreferences.shared.saveMountVisibility(visibility, for: mountScope) }
        catch { settingsFailure(error) }
    }

    private func setManaging(_ value: Bool) {
        guard managing != value, managementTransition == nil else { return }
        flaggedForRemoval = nil
        if value {
            restoringBrowsePosition = false
            let first = collectionView.indexPathsForVisibleItems.sorted().first
            if let first, let item = dataSource.itemIdentifier(for: first),
               let frame = collectionView.layoutAttributesForItem(at: first)?.frame {
                browseAnchor = (item, collectionView.contentOffset.y - frame.minY)
            }
        } else {
            restoringBrowsePosition = true
        }
        managing = value
        let animated = view.window != nil && !UIAccessibility.isReduceMotionEnabled
        updateBarButtons(animated: animated)
        collectionView.layoutIfNeeded()
        let updateRows = {
            self.collectionView.isEditing = value
            for case let cell as SidebarRowCell in self.collectionView.visibleCells {
                cell.setEditingControlsPresented(value)
            }
            self.collectionView.layoutIfNeeded()
        }
        guard animated else {
            managementTransition = nil
            UIView.performWithoutAnimation(updateRows)
            applySidebarSnapshot(editingAnimated: false)
            return
        }
        let identity = UUID()
        managementTransition = identity
        UIView.animate(
            withDuration: 0.30, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction],
            animations: updateRows,
        ) { [weak self] _ in
            guard let self, managementTransition == identity else { return }
            managementTransition = nil
            finishUpdates()
        }
        applySidebarSnapshot(editingAnimated: true)
    }

    private func restoreBrowseAnchor() {
        guard restoringBrowsePosition else { return }
        restoringBrowsePosition = false
        guard let (item, inset) = browseAnchor else { return }
        browseAnchor = nil
        collectionView.layoutIfNeeded()
        guard let index = dataSource.indexPath(for: item),
              let frame = collectionView.layoutAttributesForItem(at: index)?.frame else { return }
        let top = -collectionView.adjustedContentInset.top
        let bottom = collectionView.contentSize.height - collectionView.bounds.height + collectionView.adjustedContentInset.bottom
        collectionView.setContentOffset(CGPoint(x: collectionView.contentOffset.x, y: max(top, min(bottom, frame.minY + inset))), animated: false)
    }

    private func managementSection(_ item: Item) -> Section? {
        switch item {
        case .favorite: .favorites
        case .preset: .places
        case .tag: .tags
        case .mount: .mounts
        default: nil
        }
    }

    private func configureManagement(_ cell: SidebarRowCell, item: Item, name: String) {
        cell.accessories = [.disclosureIndicator(displayed: .whenNotEditing)]
        var actions = cell.accessibilityCustomActions ?? []
        var leading: UIView?
        var trailing: [UIView] = []
        var enabled: Bool?
        switch item {
        case let .preset(preset):
            enabled = session.local.isPresetEnabled(preset)
        case let .mount(path):
            enabled = !AppPreferences.shared.mountVisibility(for: mountScope).hidden.contains(mountKey(path))
        default:
            break
        }
        if let enabled {
            let toggle = UISwitch()
            toggle.isOn = enabled
            toggle.accessibilityLabel = name
            toggle.addAction(UIAction { [weak self, weak toggle] _ in
                guard let self, let toggle else { return }
                if !setVisible(toggle.isOn, for: item) { toggle.setOn(!toggle.isOn, animated: true) }
            }, for: .valueChanged)
            trailing.append(toggle)
            if managing {
                cell.accessibilityValue = enabled ? String(localized: "On") : String(localized: "Off")
                actions.append(UIAccessibilityCustomAction(name: enabled ? String(localized: "Hide") : String(localized: "Show")) { [weak self] _ in
                    self?.setVisible(!enabled, for: item) ?? false
                })
            }
        } else {
            let flagged = managing && flaggedForRemoval == item
            let minus = UIButton(type: .system)
            minus.frame.size = CGSize(width: 30, height: 44)
            minus.setImage(UIImage(systemName: "minus.circle.fill"), for: .normal)
            minus.tintColor = .systemRed
            minus.accessibilityLabel = String(localized: "Remove")
            minus.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                flaggedForRemoval = flagged ? nil : item
                refreshVisibleRows()
            }, for: .touchUpInside)
            leading = minus
            if flagged {
                let remove = UIButton(type: .system)
                var style = UIButton.Configuration.filled()
                style.title = if case .tag = item { String(localized: "Delete") } else { String(localized: "Remove") }
                style.baseBackgroundColor = .systemRed
                style.baseForegroundColor = .white
                remove.configuration = style
                remove.sizeToFit()
                remove.addAction(UIAction { [weak self] _ in self?.remove(item) }, for: .touchUpInside)
                trailing.append(remove)
            }
        }
        let grip = UIImageView(image: UIImage(systemName: "line.3.horizontal"))
        grip.frame.size = CGSize(width: 44, height: 44)
        grip.contentMode = .center
        grip.tintColor = .tertiaryLabel
        grip.accessibilityIdentifier = "fila.reorder"
        grip.accessibilityLabel = String(localized: "Reorder")
        grip.accessibilityValue = name
        let visibleGrip = flaggedForRemoval == item ? nil : grip
        if let visibleGrip { trailing.append(visibleGrip) }
        cell.configureEditingControls(leading: leading, trailing: trailing, grip: visibleGrip, presented: managing)
        guard managing else { return }
        if let section = managementSection(item), dataSource.snapshot().sectionIdentifiers.contains(section) {
            let ordered = dataSource.snapshot(for: section).items.filter { managementSection($0) == section }
            guard let index = ordered.firstIndex(of: item) else { return }
            for (offset, title) in [(-1, String(localized: "Move Up")), (1, String(localized: "Move Down"))] {
                let target = index + offset
                guard ordered.indices.contains(target) else { continue }
                let neighbor = ordered[target]
                actions.append(UIAccessibilityCustomAction(name: title) { [weak self] _ in
                    self?.move(item, to: neighbor) ?? false
                })
            }
        }
        cell.accessibilityCustomActions = actions
    }

    private func setVisible(_ enabled: Bool, for item: Item) -> Bool {
        do {
            switch item {
            case let .preset(preset):
                try session.local.setPreset(preset, enabled: enabled)
            case let .mount(path):
                guard mounts.contains(where: { $0.path == path }) else { return false }
                var visibility = AppPreferences.shared.mountVisibility(for: mountScope)
                if enabled { visibility.hidden.remove(mountKey(path)) }
                else { visibility.hidden.insert(mountKey(path)) }
                try AppPreferences.shared.saveMountVisibility(visibility, for: mountScope)
            default: return false
            }
            rebuild()
            return true
        } catch {
            settingsFailure(error)
            return false
        }
    }

    private func move(_ item: Item, to target: Item) -> Bool {
        guard let group = managementSection(item), group == managementSection(target), item != target else { return false }
        do {
            switch (item, target) {
            case let (.favorite(id), .favorite(neighbor)):
                let current = session.personalFavorites
                guard let next = orderMoving(id, to: neighbor, in: current),
                      session.reorderFavorites(next, replacing: current) else {
                    throw FileTagStore.Failure(path: "", reason: String(localized: "Favorites Changed. Try Again."))
                }
            case let (.preset(preset), .preset(neighbor)):
                guard SidebarLocation.offeredPresets.contains(preset), SidebarLocation.offeredPresets.contains(neighbor),
                      let next = orderMoving(preset, to: neighbor, in: session.local.orderedPresets) else { return false }
                try session.local.setPresetOrder(next)
            case let (.tag(id), .tag(neighbor)):
                try store.move(id, relativeTo: neighbor)
            case let (.mount(path), .mount(neighbor)):
                guard mounts.contains(where: { $0.path == path }), mounts.contains(where: { $0.path == neighbor }) else { return false }
                var visibility = AppPreferences.shared.mountVisibility(for: mountScope)
                guard let next = orderMoving(mountKey(path), to: mountKey(neighbor), in: visibility.order) else { return false }
                visibility.order = next
                try AppPreferences.shared.saveMountVisibility(visibility, for: mountScope)
            default:
                return false
            }
            rebuild()
            return true
        } catch {
            settingsFailure(error)
            return false
        }
    }

    private func orderMoving<Value: Equatable>(_ value: Value, to target: Value, in order: [Value]) -> [Value]? {
        guard let from = order.firstIndex(of: value), let to = order.firstIndex(of: target) else { return nil }
        var next = order
        next.insert(next.remove(at: from), at: to)
        return next
    }

    private func settingsFailure(_ error: Error) {
        presentMessage(String(localized: "Couldn’t Save Changes"), message: FailureMessage.text(for: error))
        rebuild()
    }

    private func remove(_ item: Item) {
        flaggedForRemoval = nil
        switch item {
        case let .favorite(id):
            if session.removeFavorite(id) {
                rebuild()
            } else {
                settingsFailure(FileTagStore.Failure(path: "", reason: String(localized: "Favorites Changed. Try Again.")))
            }
        case let .tag(id):
            deleteTag(id)
        default:
            break
        }
    }

    private func editableTag(_ id: UUID) -> FileTagDefinition? {
        guard !store.isUpdating(id) else { return nil }
        guard store.unfinished(id).isEmpty else {
            showPending(id)
            return nil
        }
        return store.definition(id)
    }

    private func editTag(_ id: UUID?, allowsColor: Bool) {
        let tag = id.flatMap(editableTag)
        guard id == nil || tag != nil else { return }
        let form = TagNameViewController(value: tag?.value, allowsColor: allowsColor, validate: { [weak self] name in
            self?.store.validate(name, editing: id)
        }) { [weak self] value in
            guard let self else { return }
            if let id {
                guard let current = editableTag(id), current.value == tag?.value else { return }
                runTagOperation(id, replacement: value, impact: nil)
            } else {
                addTag(value)
            }
        }
        present(UINavigationController(rootViewController: form), animated: true)
    }

    private func addTag(_ value: FileTagValue) {
        tagFeedbackTask = Task { [weak self] in
            guard let self else { return }
            let known = store.knownItemCount(for: value.name)
            if known > 0 {
                let accepted = await CardQuestion.ask(whenGone: false, from: self) { reply in
                    FilaAlertViewController(title: String.LocalizationValue("Add Tag"), message: String.LocalizationValue("This tag is already on \(known) known items.")) { context in
                        context.addAction(title: String.LocalizationValue("Cancel"), role: .cancel) { reply(context, false) }
                        context.addAction(title: String.LocalizationValue("Add"), role: .normal) { reply(context, true) }
                    }
                }
                guard accepted else { return }
            }
            do { try store.create([FileTagDefinition(value: value)]) }
            catch { settingsFailure(error) }
        }
    }

    private func deleteTag(_ id: UUID) {
        guard let tag = editableTag(id) else { return }
        let name = tag.value.name
        tagFeedbackTask = Task { [weak self] in
            guard let self else { return }
            do {
                let impact = try await store.impact(id)
                guard !Task.isCancelled, editableTag(id)?.value == tag.value else { return }
                if impact.itemCount > 0 {
                    let count = impact.itemCount
                    let pending = impact.unavailableCount
                    var description = String(localized: "Remove this tag from \(count) known items? The files and folders will be kept.")
                    if pending > 0 { description += "\n" + String(localized: "\(pending) items are currently unavailable.") }
                    let confirmed = await CardQuestion.ask(whenGone: false, from: self) { reply in
                        FilaAlertViewController(title: String.LocalizationValue("Delete “\(name)”?"), message: .init(description)) { context in
                            context.addAction(title: String.LocalizationValue("Cancel"), role: .cancel) { reply(context, false) }
                            context.addAction(title: String.LocalizationValue("Delete Tag"), role: .destructive) { reply(context, true) }
                        }
                    }
                    guard confirmed, !Task.isCancelled, editableTag(id)?.value == tag.value else { return }
                }
                runTagOperation(id, replacement: nil, impact: impact)
            } catch {
                settingsFailure(error)
            }
        }
    }

    private func runTagOperation(_ id: UUID, replacement: FileTagValue?, impact: FileTagStore.Impact?) {
        guard let tag = store.definition(id), !store.isUpdating(id) else { return }
        let store = store
        let center = session.operations
        let operationID = store.pendingOperationID(for: id) ?? UUID()
        guard !center.operations.contains(where: { $0.id == operationID && $0.isRunning }) else { return }
        center.run(identity: operationID, kind: .tags, title: OperationCenter.Kind.tags.runningTitle,
                   subtitle: tag.value.name, affected: [], feedback: .silent) { [weak self] progress in
            do {
                let pending = try await store.perform(id, operationID: operationID, replacement: replacement,
                                                      confirmed: impact, progress: progress)
                if Task.isCancelled { throw CancellationError() }
                if !pending.isEmpty {
                    self?.showPending(id)
                    throw FilaFailure(code: .operationFailed)
                }
            } catch {
                if !Task.isCancelled && store.unfinished(id).isEmpty { self?.settingsFailure(error) }
                throw error
            }
        }
        OperationCoverViewController.present(.operation(operationID, in: center), from: self, dismissed: { [weak self] in
            guard !center.operations.contains(where: { $0.id == operationID && $0.isRunning }) else { return }
            self?.showPending(id)
        })
    }

    private func showPending(_ id: UUID) {
        let pending = store.unfinished(id)
        guard !pending.isEmpty, presentedViewController == nil, viewIfLoaded?.window != nil else { return }
        var seen = Set<IndexedTagItem.Identity>()
        let unique = pending.filter { seen.insert($0.identity).inserted }
        let count = unique.count
        let list = unique.map(store.path(of:)).joined(separator: "\n")
        let operationID = store.pendingOperationID(for: id)
        let retry = { [weak self] in
            guard let self, let operationID, store.pendingOperationID(for: id) == operationID else { return }
            runTagOperation(id, replacement: nil, impact: nil)
        }
        let alert = FilaAlertViewController(title: String.LocalizationValue("\(count) tagged items still need attention"), message: .init(list)) { context in
            context.addAction(title: String.LocalizationValue("Close"), role: .cancel) { context.dispose() }
            context.addAction(title: String.LocalizationValue("Try Again"), role: .normal) {
                context.dispose { retry() }
            }
        }
        present(alert, animated: true)
    }
}

extension SidebarViewController: UICollectionViewDragDelegate, UICollectionViewDropDelegate {
    func collectionView(_ collectionView: UICollectionView, itemsForBeginning drag: any UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        guard managing, managementTransition == nil,
              let item = dataSource.itemIdentifier(for: indexPath), managementSection(item) != nil,
              let cell = collectionView.cellForItem(at: indexPath) as? SidebarRowCell,
              let grip = cell.reorderGrip else { return [] }
        let point = drag.location(in: collectionView)
        guard grip.convert(grip.bounds, to: collectionView).contains(point) else { return [] }
        let entry = UIDragItem(itemProvider: NSItemProvider())
        entry.localObject = item
        dragging = true
        return [entry]
    }

    func collectionView(_: UICollectionView, dragSessionIsRestrictedToDraggingApplication _: any UIDragSession) -> Bool { true }

    func collectionView(
        _: UICollectionView, dropSessionDidUpdate session: any UIDropSession, withDestinationIndexPath index: IndexPath?,
    ) -> UICollectionViewDropProposal {
        guard managing, session.localDragSession != nil, let source = session.items.first?.localObject as? Item,
              let index, let target = dataSource.itemIdentifier(for: index),
              let section = managementSection(source), section == managementSection(target) else {
            return UICollectionViewDropProposal(operation: .forbidden)
        }
        return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
    }

    func collectionView(_: UICollectionView, performDropWith coordinator: any UICollectionViewDropCoordinator) {
        guard let item = coordinator.items.first, let source = item.dragItem.localObject as? Item,
              let index = coordinator.destinationIndexPath, let target = dataSource.itemIdentifier(for: index),
              move(source, to: target) else { return }
        coordinator.drop(item.dragItem, toItemAt: index)
    }

    func collectionView(_: UICollectionView, dragSessionDidEnd _: any UIDragSession) {
        dragging = false
        rebuild()
    }
}
