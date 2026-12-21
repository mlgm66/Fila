import FilaBackendUI
import FilaProtocol
import SnapKit
import Then
import UIKit

/// One search entry point: instant filtering of this folder, or a submitted subtree search.
final class SearchViewController: TabContentViewController {
    enum Scope {
        case folder
        case subfolders
    }

    private let root: String
    private let session = FileSession.shared
    private let initialQuery: String?
    private var scope: Scope
    private var folderEntries: [FileNode]?
    private var loadingFolderEntries: [FileNode] = []
    private var searchID = UUID()
    private var renderedQuery: String?
    private var renderedScope: Scope?
    private var renderedCompactLayout = AppPreferences.shared.usesCompactLayout
    private var hits: [FileSearchResult] = []
    private var walk: Task<Void, Never>?
    /// A subtree walk a newer search in this tab stopped; run again when this
    /// page appears.
    private var interruptedQuery: String?
    private var query = ""
    private var filters = SearchFilters()
    private var criteria = FileSearchCriteria(text: "", filters: SearchFilters(), includesHidden: false)
    private var isSearching = false
    private var failure: String?
    private var coverage = FileSearch.Coverage()
    private var currentDirectory = ""
    private var lastProgressDraw = Date.distantPast
    private var lastHitsDraw = Date.distantPast

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Int, FileSearchResult>!
    private let filterBar = UIView()
    private let filterButton = UIButton()
    /// Stands in for the search field's magnifier while a walk is still
    /// running behind rows that are already on screen.
    private let spinner = UIActivityIndicatorView(style: .medium).then {
        $0.isAccessibilityElement = false
    }

    private var magnifier: UIView?
    private lazy var retryControl = UIRefreshControl().then {
        $0.addAction(UIAction { [weak self] _ in self?.retrySearch() }, for: .valueChanged)
    }

    init(root: String, query: String? = nil) {
        self.root = root
        initialQuery = query
        scope = query != nil || AppPreferences.shared.searchesSubfolders ? .subfolders : .folder
        super.init(nibName: nil, bundle: nil)
        title = String(localized: "Search")
        trailingNavigationItems = [Self.actionsItem(menu: nil)]
        updateScopeMenu()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("not supported")
    }

    deinit { walk?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        definesPresentationContext = true

        let search = UISearchController(searchResultsController: nil)
        search.delegate = self
        search.searchBar.delegate = self
        search.searchBar.placeholder = String(localized: "Search file names")
        // A name is matched as typed: `it's` must not become `it’s`.
        search.searchBar.searchTextField.do {
            $0.autocapitalizationType = .none
            $0.autocorrectionType = .no
            $0.spellCheckingType = .no
            $0.smartQuotesType = .no
            $0.smartDashesType = .no
            $0.smartInsertDeleteType = .no
        }
        search.obscuresBackgroundDuringPresentation = false
        search.hidesNavigationBarDuringPresentation = false
        installSearch(search)
        magnifier = search.searchBar.searchTextField.leftView

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: makeLayout()).then {
            $0.delegate = self
            $0.alwaysBounceVertical = true
            $0.keyboardDismissMode = .onDrag
        }
        view.addSubview(collectionView)
        collectionView.snp.makeConstraints { make in
            make.top.bottom.equalToSuperview()
            make.leading.trailing.equalTo(view.safeAreaLayoutGuide)
        }
        installFilterBar()
        NotificationCenter.default.addObserver(
            self, selector: #selector(preferencesChanged), name: .filaPreferencesChanged, object: nil,
        )
        if #available(iOS 26.0, *) {
            collectionView.topEdgeEffect.style = .soft
            collectionView.bottomEdgeEffect.style = .soft
        }

        // This Folder finds everything in the folder the user just left, so a
        // parent path under every row would repeat one fact per hit.
        let cell = UICollectionView.CellRegistration<IconRowCell, FileSearchResult> { [weak self] cell, _, hit in
            cell.configure(
                name: hit.node.name,
                detail: self?.scope == .folder ? nil : FilePresentation.visibleName(hit.directory),
                image: FilePresentation.image(for: hit.node),
                highlight: self?.query,
                compact: AppPreferences.shared.usesCompactLayout,
            )
            cell.showThumbnail(for: hit.path, node: hit.node, session: .shared)
            cell.accessories = hit.node.isNavigable ? [.disclosureIndicator()] : []
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { collection, indexPath, hit in
            collection.dequeueConfiguredReusableCell(using: cell, for: indexPath, item: hit)
        }
        // The walk stops at `FileSearch.resultLimit`, and never enters a link;
        // a page that looked complete would be a lie the user cannot detect.
        // The footer exists only while there is something to confess (see
        // `layout(footer:)`).
        let footer = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionFooter,
        ) { [weak self] cell, _, _ in
            var content = UIListContentConfiguration.plainFooter()
            content.text = self?.footerText
            cell.contentConfiguration = content
        }
        dataSource.supplementaryViewProvider = { collection, _, indexPath in
            collection.dequeueConfiguredReusableSupplementary(using: footer, for: indexPath)
        }
        search.searchBar.text = initialQuery
        start(initialQuery ?? "")
    }

    /// An empty search page has one thing to do; put the caret in the field.
    /// Only the first time: coming Back to results keeps the keyboard down.
    private var hasActivatedSearch = false
    private var hasOfferedKeyboard = false
    private var leavingSearch = false
    private var popOnDismiss = false

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        leavingSearch = false
        resumeWalk()
        guard !hasActivatedSearch else { return }
        hasActivatedSearch = true
        if (initialQuery ?? "").isEmpty {
            // Focus is taken in `didPresentSearchController` once the bar is
            // presented; activation is what presents it.
            navigationItem.searchController?.isActive = true
            navigationItem.searchController?.searchBar.becomeFirstResponder()
        }
    }

    /// From did-appear, not will-appear: an interactive swipe back that is
    /// cancelled sends both pages `viewWillAppear`, and each would restart
    /// its walk and stop the other's over a gesture that went nowhere.
    private func resumeWalk() {
        if interruptedQuery != nil || criteria.includesHidden != session.showsHidden {
            start(interruptedQuery ?? query)
        } else if walk != nil, scope == .subfolders {
            interruptOtherWalks()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // Deactivate only when navigation leaves this page, not when the
        // search controller itself is being presented. Keep its query and
        // results attached so Back does not rebuild the search interface.
        if isMovingFromParent
            || navigationController?.topViewController !== self
            || isBeingDismissed
            || navigationController?.isBeingDismissed == true
        {
            leavingSearch = true
            popOnDismiss = false
            navigationItem.searchController?.isActive = false
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if navigationController?.viewControllers.contains(where: { $0 === self }) != true {
            stopSearch()
        } else if walk != nil, navigationController?.topViewController !== self || view.window == nil {
            interruptedQuery = query
            stopSearch()
        }
    }

    private func updateScopeMenu() {
        let options: [(Scope, String)] = [
            (.folder, String(localized: "This Folder")),
            (.subfolders, String(localized: "Subfolders")),
        ]
        let actions = options.map { option, title in
            UIAction(
                title: title,
                image: UIImage(systemName: option == .folder ? "folder" : "square.stack.3d.up"),
                state: scope == option ? .on : .off,
            ) { [weak self] _ in
                self?.selectScope(option)
            }
        }
        navigationItem.rightBarButtonItem?.menu = UIMenu(children: [
            FilaMenu.selection(title: String(localized: "Search In"), actions: actions),
            UIMenu(options: .displayInline, children: [
                UIAction(title: String(localized: "Filters…"), image: UIImage(systemName: "line.3.horizontal.decrease.circle")) { [weak self] _ in
                    self?.presentFilters()
                },
            ]),
        ])
    }

    private func selectScope(_ scope: Scope) {
        AppPreferences.shared.searchesSubfolders = scope == .subfolders
        guard self.scope != scope else { return }
        self.scope = scope
        updateScopeMenu()
        start(query)
    }

    private func installFilterBar() {
        filterBar.backgroundColor = .systemBackground
        view.addSubview(filterBar)
        filterBar.snp.makeConstraints {
            $0.top.leading.trailing.equalTo(view.safeAreaLayoutGuide)
        }
        filterBar.addSubview(filterButton)
        filterButton.snp.makeConstraints {
            $0.leading.equalToSuperview().offset(16)
            $0.top.bottom.equalToSuperview()
            $0.height.greaterThanOrEqualTo(44)
        }
        filterButton.addAction(UIAction { [weak self] _ in self?.presentFilters() }, for: .touchUpInside)
        updateFilterBar()
    }

    private func updateFilterBar() {
        filterBar.isHidden = filters.count == 0
        var config = UIButton.Configuration.tinted()
        config.title = String(localized: "Filters · \(filters.count)")
        config.image = UIImage(systemName: "line.3.horizontal.decrease.circle")
        config.imagePadding = 6
        config.cornerStyle = .capsule
        filterButton.configuration = config
        var insets = collectionView.contentInset
        insets.top = filterBar.isHidden ? 0 : 44
        collectionView.contentInset = insets
        collectionView.verticalScrollIndicatorInsets.top = insets.top
    }

    private func presentFilters() {
        let controller = SearchFiltersViewController(filters: filters) { [weak self] value in
            guard let self else { return }
            filters = value
            updateFilterBar()
            start(query)
        }
        let navigation = UINavigationController(rootViewController: controller)
        if let search = navigationItem.searchController, search.isActive, search.viewIfLoaded?.window != nil {
            search.searchBar.resignFirstResponder()
            search.presentAsSheet(navigation)
        } else {
            presentAsSheet(navigation)
        }
    }

    private func start(_ needle: String, debounced: Bool = false) {
        walk?.cancel()
        walk = nil
        let searchID = UUID()
        self.searchID = searchID
        interruptedQuery = nil
        loadingFolderEntries = []
        hits = []
        query = needle
        criteria = FileSearchCriteria(text: needle, filters: filters, includesHidden: session.showsHidden)
        failure = nil
        coverage = FileSearch.Coverage()
        currentDirectory = root
        isSearching = criteria.isActive
        if scope == .folder, let folderEntries {
            isSearching = false
            filterFolder(folderEntries)
            return
        }
        apply()
        guard isSearching else { return }
        if scope == .subfolders {
            interruptOtherWalks()
        }
        walk = Task { [weak self, scope, criteria] in
            if debounced, scope == .subfolders {
                do { try await Task.sleep(nanoseconds: 350_000_000) }
                catch { return }
            }
            guard let self, !Task.isCancelled, self.searchID == searchID else { return }
            do {
                if scope == .folder {
                    for try await page in DirectoryReader.pages(in: root, session: session) {
                        guard !Task.isCancelled, self.searchID == searchID else { return }
                        guard page.count <= DirectoryReader.maximumEntryCount - loadingFolderEntries.count else {
                            throw FilaFailure(errno: E2BIG, path: root)
                        }
                        loadingFolderEntries.append(contentsOf: page)
                        filterFolder(loadingFolderEntries)
                    }
                    guard !Task.isCancelled, self.searchID == searchID else { return }
                    folderEntries = loadingFolderEntries
                    loadingFolderEntries = []
                } else {
                    let result = try await FileSearch.run(
                        root: root,
                        criteria: criteria,
                        session: session,
                    ) { directory in
                        guard !Task.isCancelled, self.searchID == searchID else { return }
                        self.currentDirectory = directory
                        guard Date().timeIntervalSince(self.lastProgressDraw) > 0.2 else { return }
                        self.lastProgressDraw = Date()
                        self.updateStatus()
                    } onHit: { hit in
                        guard !Task.isCancelled, self.searchID == searchID else { return }
                        self.hits.append(hit)
                        // By time, not by count: an apply costs by the rows already
                        // listed, and thousands of hits a few at a time would spend
                        // the main thread diffing the same list over and over.
                        guard self.hits.count == 1 || Date().timeIntervalSince(self.lastHitsDraw) > 0.25 else { return }
                        self.lastHitsDraw = Date()
                        self.apply()
                    }
                    guard !Task.isCancelled, self.searchID == searchID else { return }
                    coverage = result
                }
            } catch {
                guard !Task.isCancelled, self.searchID == searchID else { return }
                failure = (error as? FilaFailure).map(FailureText.summary(for:)) ?? error.localizedDescription
            }
            guard !Task.isCancelled, self.searchID == searchID else { return }
            walk = nil
            isSearching = false
            apply()
        }
    }

    /// In the order the folder's own page shows: the arrangement dedups by
    /// name, leaves hidden entries out unless they are shown, and sorts by
    /// the browser's key — not in the order the directory was read.
    private func filterFolder(_ entries: [FileNode]) {
        let arrangement = FileArrangement(
            showsHidden: session.showsHidden,
            sortKey: session.sortKey,
            ascending: session.sortAscending,
            foldersFirst: AppPreferences.shared.foldersFirst,
        )
        let matches = entries.filter(criteria.matches)
        hits = arrangement.arrange(matches).map { FileSearchResult(directory: root, node: $0) }
        apply()
    }

    @objc private func preferencesChanged() {
        guard renderedCompactLayout != AppPreferences.shared.usesCompactLayout else { return }
        apply()
        collectionView.collectionViewLayout.invalidateLayout()
    }

    private func apply() {
        var snapshot = NSDiffableDataSourceSnapshot<Int, FileSearchResult>()
        snapshot.appendSections([0])
        snapshot.appendItems(hits)
        // Identity describes the file, not the highlighted query. Retained
        // rows must be configured again even when the result set is unchanged.
        let compact = AppPreferences.shared.usesCompactLayout
        if renderedQuery != query || renderedScope != scope || renderedCompactLayout != compact {
            let existing = Set(dataSource.snapshot().itemIdentifiers)
            snapshot.reconfigureItems(hits.filter { existing.contains($0) })
        }
        renderedQuery = query
        renderedScope = scope
        renderedCompactLayout = compact
        dataSource.apply(snapshot, animatingDifferences: false)
        let showsFooter = footerText != nil
        if showsFooter != hasFooterLayout {
            hasFooterLayout = showsFooter
            collectionView.setCollectionViewLayout(makeLayout(), animated: false)
        } else if showsFooter {
            // Same layout, possibly a new confession: redraw the footer text.
            collectionView.collectionViewLayout.invalidateLayout()
        }
        updateStatus()
    }

    /// What the list does not show: nil when it is complete. Only a subtree
    /// walk can be cut short or pass over a link; This Folder lists everything.
    private var footerText: String? {
        guard !hits.isEmpty else { return nil }
        var lines = coverageNotes
        if scope == .subfolders, hits.count >= FileSearch.resultLimit {
            lines.append(
                String(localized: "Showing the first \(FileSearch.resultLimit) matches. Try a more specific name."),
            )
        }
        if let failure { lines.append(failure) }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private var coverageNotes: [String] {
        var lines: [String] = []
        if coverage.skippedFolders > 0 {
            lines.append(String(localized: "Some folders could not be searched."))
        }
        if coverage.skippedLinks > 0 {
            lines.append(
                String(localized: "Symbolic links were not followed, so items they point to were not searched."),
            )
        }
        return lines
    }

    private var hasFooterLayout = false

    /// Built like the browser's list: `footerMode` on a plain list pins its
    /// footer to the visible bounds, and this one has to end the list, not
    /// hover over the last rows.
    private func makeLayout() -> UICollectionViewLayout {
        var configuration = UICollectionLayoutListConfiguration(appearance: .plain)
        configuration.backgroundColor = .clear
        let footer = hasFooterLayout
        return UICollectionViewCompositionalLayout { _, environment in
            let section = NSCollectionLayoutSection.list(using: configuration, layoutEnvironment: environment)
            if footer {
                section.boundarySupplementaryItems = [FileBrowserViewController.footerItem()]
            }
            return section
        }
    }

    private func updateStatus() {
        // The empty states are read while the keyboard is up; centre them in
        // the band above it instead of behind it.
        collectionView.showStatus(status, action: { [weak self] in self?.retrySearch() }, followsKeyboard: true)
        let canRetry = !isSearching && !hits.isEmpty && (failure != nil || coverage.skippedFolders > 0)
        if canRetry {
            if collectionView.refreshControl == nil { collectionView.refreshControl = retryControl }
        } else if collectionView.refreshControl != nil {
            collectionView.refreshControl = nil
        }
        // Empty results already show their own loading indicator. Once hits
        // arrive, the only remaining question is whether more may come, and
        // the search field's magnifier is the one slot that can say so
        // without adding a row.
        let field = navigationItem.searchController?.searchBar.searchTextField
        if isSearching, !hits.isEmpty {
            spinner.startAnimating()
            field?.leftView = spinner
        } else {
            spinner.stopAnimating()
            field?.leftView = magnifier
        }
    }

    private func retrySearch() {
        retryControl.endRefreshing()
        start(query)
    }

    private func closeSearch() {
        guard !leavingSearch, let navigation = navigationController,
              navigation.topViewController === self, navigation.viewControllers.count > 1,
              navigation.transitionCoordinator == nil, viewIfLoaded?.window != nil else { return }
        leavingSearch = true
        stopSearch()
        navigation.popViewController(animated: true)
    }

    private func stopSearch() {
        walk?.cancel()
        walk = nil
        searchID = UUID()
        loadingFolderEntries = []
        isSearching = false
        updateStatus()
    }

    /// One subtree walk per tab: the newest search's. A search pushed over
    /// another — by hand, or by a `fila://search` link, which anything on
    /// the device can send — stops the walks under it, which start again
    /// when their page comes back. Without this, every link stacked another
    /// whole-filesystem walk.
    private func interruptOtherWalks() {
        for case let other as SearchViewController in navigationController?.viewControllers ?? [] where other !== self {
            other.interruptWalk()
        }
    }

    private func interruptWalk() {
        guard walk != nil, scope == .subfolders else { return }
        stopSearch()
        interruptedQuery = query
    }

    private var status: StatusView.Content? {
        guard hits.isEmpty else { return nil }
        if let failure {
            return .message(
                symbol: "exclamationmark.triangle",
                title: String(localized: "Unable to Read Folder"),
                detail: failure,
                button: String(localized: "Try Again"),
            )
        }
        if isSearching {
            return .loading(String(localized: "Searching…"), detail: currentDirectory)
        }
        let notes = coverageNotes
        if !notes.isEmpty {
            return .message(
                symbol: "exclamationmark.triangle",
                title: String(localized: "Search Incomplete"),
                detail: notes.joined(separator: "\n"),
                button: coverage.skippedFolders > 0 ? String(localized: "Try Again") : nil,
            )
        }
        guard criteria.isActive else {
            return .message(
                symbol: "magnifyingglass",
                title: scope == .folder
                    ? String(localized: "Search This Folder")
                    : String(localized: "Search Subfolders"),
                detail: scope == .subfolders
                    ? String(localized: "Enter a name to search this folder and its subfolders.")
                    : nil,
            )
        }
        let detail = query.isEmpty ? String(localized: "No items match the selected filters.") : scope == .folder
            ? String(localized: "Nothing in this folder matches “\(query)”.")
            : String(localized: "Nothing in this folder or its subfolders matches “\(query)”.")
        return .message(symbol: "magnifyingglass", title: String(localized: "No Matches"), detail: detail)
    }
}

extension SearchViewController: UISearchControllerDelegate {
    func willDismissSearchController(_: UISearchController) {
        popOnDismiss = !leavingSearch
    }

    func didDismissSearchController(_: UISearchController) {
        guard popOnDismiss else { return }
        popOnDismiss = false
        closeSearch()
    }

    func didPresentSearchController(_ searchController: UISearchController) {
        guard !hasOfferedKeyboard else { return }
        hasOfferedKeyboard = true
        DispatchQueue.main.async {
            searchController.searchBar.becomeFirstResponder()
        }
    }
}

extension SearchViewController: UISearchBarDelegate {
    func searchBar(_: UISearchBar, textDidChange searchText: String) {
        let next = FileSearchCriteria(text: searchText, filters: filters, includesHidden: session.showsHidden)
        if scope == .folder, folderEntries == nil, walk != nil, next.isActive {
            query = searchText
            criteria = next
            filterFolder(loadingFolderEntries)
            return
        }
        start(searchText, debounced: true)
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        searchBar.resignFirstResponder()
        start(searchBar.text ?? "")
    }

    func searchBarCancelButtonClicked(_: UISearchBar) {
        if navigationItem.searchController?.isActive != true { closeSearch() }
    }
}

extension SearchViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let hit = dataSource.itemIdentifier(for: indexPath) else { return }
        open(hit, allowsArchiveExtraction: true)
    }

    private func open(_ hit: FileSearchResult, allowsArchiveExtraction: Bool = false) {
        if hit.node.isNavigable {
            navigationController?.pushViewController(FileBrowserViewController(directory: hit.path), animated: true)
        } else {
            Task { await openFile(at: hit.path, session: session, allowsArchiveExtraction: allowsArchiveExtraction) }
        }
    }

    /// The shared file menu also lets a search result reveal its location.
    func collectionView(
        _: UICollectionView,
        contextMenuConfigurationForItemAt indexPath: IndexPath,
        point _: CGPoint,
    ) -> UIContextMenuConfiguration? {
        guard let hit = dataSource.itemIdentifier(for: indexPath) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            let actions = FileActions(presenter: self, directory: hit.directory) { [weak self] in
                guard let self else { return }
                hits.removeAll { $0 == hit }
                folderEntries?.removeAll { $0 == hit.node }
                apply()
            }
            var additional: [UIMenuElement] = [
                UIAction(
                    title: String(localized: "Reveal in Folder"),
                    image: UIImage(systemName: "folder"),
                ) { [weak self] _ in
                    self?.shell?.follow(.reveal(hit.path))
                },
            ]
            if hit.node.isNavigable {
                additional.append(actions.openInNewTabAction(for: hit.path))
            }
            return UIMenu(
                title: hit.node.name,
                children: actions.menuElements(
                    for: hit.path,
                    node: hit.node,
                    additional: additional,
                    preview: { [weak self] in self?.open(hit) },
                ).combined,
            )
        }
    }
}
