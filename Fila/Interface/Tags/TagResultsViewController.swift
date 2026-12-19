import FilaBackendKit
import FilaBackendUI
import FilaFileOps
import FilaFormats
import FilaProtocol
import SnapKit
import UIKit

final class TagResultsViewController: TabContentViewController, UICollectionViewDelegate, UISearchResultsUpdating {
    private struct Row: Equatable {
        let item: IndexedTagItem
        let parent: String?
    }

    private enum EmptyState: Equatable {
        case hidden, indexing, incomplete, noItems, noMatches
    }

    private let id: UUID
    private let store = FileTagStore.shared
    private var results: [IndexedTagItem] = []
    private var listed: [IndexedTagItem] = []
    private var rows: [IndexedTagItem.Identity: Row] = [:]
    private var tagOrder: [String] = []
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Int, IndexedTagItem.Identity>!
    private var selected: Set<IndexedTagItem.Identity> = []
    private var presentation = AppPreferences.shared.tagResultsPresentation
    private var opening = false
    private let emptyView = UILabel()
    private var emptyTask: Task<Void, Never>?
    private var emptyState: EmptyState?
    private lazy var moreControl: UIButton = {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: "ellipsis"), for: .normal)
        button.accessibilityLabel = String(localized: "More")
        button.showsMenuAsPrimaryAction = true
        button.menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] done in done(self?.moreMenuElements() ?? []) },
        ])
        button.snp.makeConstraints { $0.size.equalTo(FilaUI.minimumTapTarget) }
        return button
    }()
    private lazy var more = UIBarButtonItem(customView: moreControl)

    init(id: UUID) {
        self.id = id
        super.init(nibName: nil, bundle: nil)
        title = store.definition(id)?.value.name
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        let search = UISearchController(searchResultsController: nil)
        search.obscuresBackgroundDuringPresentation = false
        search.hidesNavigationBarDuringPresentation = false
        navigationItem.searchController = search
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true
        navigationItem.rightBarButtonItem = more
        buildList()
        emptyView.textAlignment = .center
        emptyView.numberOfLines = 0
        emptyView.font = .preferredFont(forTextStyle: .body)
        emptyView.adjustsFontForContentSizeCategory = true
        emptyView.textColor = .secondaryLabel
        NotificationCenter.default.addObserver(self, selector: #selector(rebuild), name: .filaFileTagsChanged, object: store)
        NotificationCenter.default.addObserver(self, selector: #selector(rebuild), name: .filaFoldersFirstChanged, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(presentationChanged), name: .filaTagResultsPresentationChanged, object: nil,
        )
        store.activate()
        let refresh = UIRefreshControl()
        refresh.addAction(UIAction { [weak self] _ in self?.store.refresh() }, for: .valueChanged)
        collectionView.refreshControl = refresh
        rebuild()
        search.searchResultsUpdater = self
    }

    @objc private func rebuild() {
        updateResults(reloadCells: false)
    }

    @objc private func presentationChanged() {
        let updated = AppPreferences.shared.tagResultsPresentation
        let relayout = presentation.layout != updated.layout
        presentation = updated
        if relayout { collectionView.setCollectionViewLayout(makeLayout(), animated: false) }
        updateResults(reloadCells: relayout)
        if relayout {
            moreControl.contextMenuInteraction?.updateVisibleMenu { [weak self] menu in
                guard let self else { return menu }
                return menu.replacingChildren(moreMenuElements())
            }
        }
    }

    private func updateResults(reloadCells: Bool) {
        guard let definition = store.definition(id) else {
            if navigationController?.topViewController === self { navigationController?.popViewController(animated: true) }
            return
        }
        if title != definition.value.name { title = definition.value.name }
        let nextResults = store.results(id)
        let term = navigationItem.searchController?.searchBar.text ?? ""
        let parents = parentLabels(for: nextResults)
        let sort = FileOrdering(key: presentation.sortKey, ascending: presentation.ascending, foldersFirst: AppPreferences.shared.foldersFirst)
        func entry(_ item: IndexedTagItem) -> FileOrdering.Entry {
            .init(name: item.name, folder: item.folder, modified: item.modified, size: item.byteCount)
        }
        let nextListed = nextResults.filter { term.isEmpty || $0.name.localizedStandardContains(term) }.sorted {
            let order = sort.compare(entry($0), entry($1))
            if order == .orderedSame { return $0.path < $1.path }
            return order == .orderedAscending
        }
        let current = dataSource.snapshot()
        let previousSelection = selected
        selected.formIntersection(nextListed.lazy.filter { !$0.unavailable }.map(\.identity))
        for identity in previousSelection.subtracting(selected) {
            if let index = dataSource.indexPath(for: identity) {
                collectionView.deselectItem(at: index, animated: false)
            }
        }
        let selectionChanged = listed != nextListed || selected != previousSelection
        results = nextResults
        listed = nextListed
        let ids = nextListed.map(\.identity)
        let nextRows = Dictionary(uniqueKeysWithValues: nextListed.map { item in
            (item.identity, Row(item: item, parent: parents[item.identity]))
        })
        let nextTagOrder = store.definitions.map(\.value.name)
        let reorderedTags = nextTagOrder != tagOrder
        tagOrder = nextTagOrder
        let changed = ids.filter { id in
            guard let current = rows[id], let next = nextRows[id] else { return false }
            return current != next || (reorderedTags && next.item.values.count > 1)
        }
        if reloadCells || current.sectionIdentifiers.isEmpty || current.itemIdentifiers != ids || !changed.isEmpty {
            rows = nextRows
            var snapshot = NSDiffableDataSourceSnapshot<Int, IndexedTagItem.Identity>()
            snapshot.appendSections([0])
            snapshot.appendItems(ids)
            if reloadCells {
                dataSource.applySnapshotUsingReloadData(snapshot)
            } else {
                snapshot.reconfigureItems(changed)
                dataSource.apply(snapshot, animatingDifferences: false)
            }
            for identity in selected {
                if let index = dataSource.indexPath(for: identity) {
                    collectionView.selectItem(at: index, animated: false, scrollPosition: [])
                }
            }
        }
        if let refresh = collectionView.refreshControl, refresh.isRefreshing { refresh.endRefreshing() }
        updateEmpty()
        if selectionChanged { updateActions() }
    }

    private func parentLabels(for items: [IndexedTagItem]) -> [IndexedTagItem.Identity: String] {
        var labels: [IndexedTagItem.Identity: String] = [:]
        for group in Dictionary(grouping: items, by: \.name).values where group.count > 1 {
            let parents = group.map { item in
                let path = store.path(of: item) as NSString
                return (path.deletingLastPathComponent as NSString).pathComponents
            }
            let common = parents.dropFirst().reduce(parents[0]) { prefix, path in
                zip(prefix, path).prefix { $0.0 == $0.1 }.map(\.0)
            }
            for (item, path) in zip(group, parents) {
                let relative = path.dropFirst(common.count)
                labels[item.identity] = relative.isEmpty ? path.last ?? "/" : relative.joined(separator: "/")
            }
        }
        return labels
    }

    private func updateEmpty() {
        let state: EmptyState = if !listed.isEmpty {
            .hidden
        } else if !results.isEmpty {
            .noMatches
        } else if store.isIndexing {
            .indexing
        } else {
            store.hasCompleteInitialIndex ? .noItems : .incomplete
        }
        guard state != emptyState else { return }
        emptyState = state
        emptyTask?.cancel()
        emptyTask = nil
        switch state {
        case .hidden:
            collectionView.backgroundView = nil
            return
        case .indexing:
            collectionView.backgroundView = nil
            emptyTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 275_000_000)
                guard let self, !Task.isCancelled, emptyState == .indexing else { return }
                emptyView.text = String(localized: "Indexing File Tags…")
                collectionView.backgroundView = emptyView
            }
            return
        case .incomplete:
            emptyView.text = String(localized: "Some Locations Couldn’t Be Checked for Tags")
        case .noItems:
            emptyView.text = String(localized: "No Items With This Tag")
        case .noMatches:
            emptyView.text = String(localized: "No Matching Items")
        }
        collectionView.backgroundView = emptyView
    }

    private func moreMenuElements() -> [UIMenuElement] {
        let select = FilaMenu.selectAction(enabled: listed.contains { !$0.unavailable }) { [weak self] in
            self?.beginSelection()
        }
        let display = FilaMenu.layoutToggle(presentation.layout) { layout in
            AppPreferences.shared.tagResultsPresentation.layout = layout
        }
        let sort = FilaMenu.fileSort(
            key: presentation.sortKey, ascending: presentation.ascending, foldersFirst: FilaMenu.foldersFirstAction(),
        ) { key, ascending in
            let preferences = AppPreferences.shared
            var updated = preferences.tagResultsPresentation
            updated.sortKey = key
            updated.ascending = ascending
            preferences.tagResultsPresentation = updated
        }
        return FilaMenu.groups([select], [display], [sort])
    }

    private func updateActions() {
        guard isEditing else { return }
        let targets = listed.filter { selected.contains($0.identity) && !$0.unavailable }
        let paths = targets.map(store.path(of:))
        let directory = paths.first.map { ($0 as NSString).deletingLastPathComponent } ?? FileSession.shared.local.documentsPath
        let actions = FileActions(presenter: self, directory: directory)
        let copy = FilaMenu.selectionButton(String(localized: "Copy"), "doc.on.doc") { FileClipboard.shared.take(paths, cut: false) }
        let move = FilaMenu.selectionButton(String(localized: "Move"), OperationCenter.Kind.move.symbol) { FileClipboard.shared.take(paths, cut: true) }
        let rename = FilaMenu.selectionButton(String(localized: "Rename"), "pencil") {
            if let path = paths.first { actions.promptRename(path) }
        }
        rename.isEnabled = paths.count == 1
        let delete = FilaMenu.selectionButton(FileActions.deleteTitle, "trash") { actions.delete(paths) }
        delete.tintColor = .systemRed
        let folders = Set(targets.filter(\.folder).map(store.path(of:)))
        let menuElements = actions.selectionMenuElements(paths: paths, folders: folders, canShare: true, canTag: !paths.isEmpty)
        let extra = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: UIMenu(children: menuElements))
        extra.accessibilityLabel = String(localized: "More")
        for item in [copy, move, delete, extra] { item.isEnabled = !paths.isEmpty }
        setToolbarOverride([copy, .flexibleSpace(), move, .flexibleSpace(), rename, .flexibleSpace(), delete, .flexibleSpace(), extra], animated: false)
    }

    private func beginSelection() {
        setEditing(true, animated: true)
        collectionView.isEditing = true
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            setEditing(false, animated: true)
            collectionView.isEditing = false
            for index in collectionView.indexPathsForSelectedItems ?? [] { collectionView.deselectItem(at: index, animated: false) }
            selected.removeAll()
            navigationItem.rightBarButtonItem = more
            setToolbarOverride(nil, animated: true)
        })
        updateActions()
    }

    private func select(_ identity: IndexedTagItem.Identity) {
        guard !isEditing, let index = dataSource.indexPath(for: identity),
              rows[identity]?.item.unavailable == false else { return }
        selected.insert(identity)
        beginSelection()
        collectionView.selectItem(at: index, animated: false, scrollPosition: [])
    }

    func updateSearchResults(for _: UISearchController) {
        rebuild()
    }

    private func makeLayout() -> UICollectionViewLayout {
        if presentation.layout == .grid {
            return UICollectionViewCompositionalLayout { _, environment in BrowserGridCell.layoutSection(for: environment) }
        }
        var configuration = UICollectionLayoutListConfiguration(appearance: .plain)
        configuration.backgroundColor = .clear
        return UICollectionViewCompositionalLayout.list(using: configuration)
    }

    private func buildList() {
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
        collectionView.delegate = self
        collectionView.allowsMultipleSelectionDuringEditing = true
        collectionView.backgroundColor = .systemBackground
        view.addSubview(collectionView)
        collectionView.snp.makeConstraints { $0.edges.equalToSuperview() }
        let list = UICollectionView.CellRegistration<IconRowCell, IndexedTagItem.Identity> { [weak self] cell, _, identity in
            guard let self, let row = rows[identity] else { return }
            let item = row.item
            var details = [FilePresentation.dateLabel(item.modified)]
            if !item.folder { details.append(FilePresentation.byteLabel(item.byteCount)) }
            if let parent = row.parent { details.append(parent) }
            if item.unavailable { details.append(String(localized: "Location Unavailable")) }
            let image = FilePresentation.image(kind: item.folder ? .directory : .regular, name: item.name)
            cell.configure(name: item.name, detail: details.joined(separator: " - "), image: image)
            cell.accessories = [.multiselect(displayed: .whenEditing)]
            if item.folder && !item.unavailable { cell.accessories.append(.disclosureIndicator(displayed: .whenNotEditing)) }
            cell.setFileTags(store.values(at: store.path(of: item)))
        }
        let grid = UICollectionView.CellRegistration<BrowserGridCell, IndexedTagItem.Identity> { [weak self] cell, _, identity in
            guard let self, let row = rows[identity] else { return }
            let item = row.item
            let path = store.path(of: item)
            let details = [row.parent, item.unavailable ? String(localized: "Location Unavailable") : nil].compactMap(\.self)
            cell.configure(name: item.name, kind: item.folder ? .directory : .regular,
                           detail: details.isEmpty ? nil : details.joined(separator: " · "), unavailable: item.unavailable)
            cell.setFileTags(store.values(at: path))
            if !item.folder, !item.unavailable, FileFormat.detect(name: item.name) == .image {
                cell.showThumbnail {
                    let session = FileSession.shared
                    guard let node = try? await session.perform({ try await $0.details(of: path) }).node,
                          !Task.isCancelled, node.kind == .regular, node.inode == item.identity.inode,
                          node.created == item.identity.creation else { return nil }
                    return await FilePresentation.picture(for: path, node: node, session: session)
                }
            }
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { [weak self] view, index, identity in
            guard let self else { return nil }
            switch presentation.layout {
            case .list: return view.dequeueConfiguredReusableCell(using: list, for: index, item: identity)
            case .grid: return view.dequeueConfiguredReusableCell(using: grid, for: index, item: identity)
            }
        }
    }

    func collectionView(_: UICollectionView, shouldSelectItemAt path: IndexPath) -> Bool {
        guard isEditing else { return true }
        guard let id = dataSource.itemIdentifier(for: path) else { return false }
        return rows[id]?.item.unavailable == false
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt path: IndexPath) {
        guard let identity = dataSource.itemIdentifier(for: path), let item = rows[identity]?.item else { return }
        if isEditing {
            selected.insert(identity)
            updateActions()
            return
        }
        collectionView.deselectItem(at: path, animated: false)
        open(item)
    }

    func collectionView(_: UICollectionView, didDeselectItemAt path: IndexPath) {
        guard isEditing, let identity = dataSource.itemIdentifier(for: path) else { return }
        selected.remove(identity)
        updateActions()
    }

    func collectionView(
        _: UICollectionView, contextMenuConfigurationForItemAt item: IndexPath, point _: CGPoint,
    ) -> UIContextMenuConfiguration? {
        guard !isEditing, let identity = dataSource.itemIdentifier(for: item), let result = rows[identity]?.item,
              !result.unavailable else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] complete in
                Task { @MainActor in
                    guard let self else { complete([]); return }
                    complete(await self.contextMenuElements(for: result))
                }
            }])
        }
    }

    private func contextMenuElements(for result: IndexedTagItem) async -> [UIMenuElement] {
        let source = store.path(of: result)
        let directory = FilaPath.directory(of: source)
        let node = try? await FileSession.shared.perform(retryOnDisconnect: true) { access -> FileNode? in
            let details = try await access.details(of: source)
            let volume = try await access.volumeInfo(for: details.path).deviceIdentifier
            guard details.node.kind == (result.folder ? .directory : .regular),
                  IndexedTagItem.Identity(volume: volume, node: details.node) == result.identity else { return nil }
            return details.node
        }
        guard let node else {
            return [UIAction(title: String(localized: "Location Unavailable"), attributes: .disabled) { _ in }]
        }
        let actions = FileActions(presenter: self, directory: directory)
        let navigation = node.isNavigable && !FileActions.isInTrash(source)
            ? FilaMenu.groups([actions.openInNewTabAction(for: source)]) : []
        return actions.menuElements(
            for: source,
            node: node,
            additional: navigation,
            select: { [weak self] in self?.select(result.identity) },
            preview: { [weak self] in self?.open(result) },
        ).combined
    }

    private func open(_ item: IndexedTagItem) {
        if item.unavailable {
            presentMessage(String(localized: "Location Unavailable"), message: store.path(of: item))
            return
        }
        guard !opening else { return }
        opening = true
        let path = store.path(of: item)
        Task { [weak self] in
            guard let self else { return }
            defer { opening = false }
            do {
                let verified = try await store.inspect(path)
                guard verified.identity == item.identity, let tag = store.definition(id), store.contains(verified, tag: tag),
                      navigationController?.topViewController === self else { return }
                navigationItem.searchController?.searchBar.resignFirstResponder()
                if verified.folder {
                    shell?.push(FileBrowserViewController(directory: path))
                } else {
                    await openFile(at: path, session: .shared)
                }
            } catch {
                store.refresh()
                presentMessage(String(localized: "Location Unavailable"), message: FailureMessage.text(for: error))
            }
        }
    }
}
