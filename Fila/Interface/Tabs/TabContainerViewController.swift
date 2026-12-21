import FilaBackendUI
import SnapKit
import Then
import UIKit

/// Live navigation belongs to this content container. BrowserTabStore persists only
/// directories; switching tabs never reconstructs an editor or its document.
final class TabContainerViewController: UIViewController {
    private struct Content {
        let navigation: TabNavigationController
        var preview: TabPageSnapshot?
    }

    private enum Appearance {
        case hidden, appearing, visible, disappearing
    }

    /// The shell this container belongs to. Set by the shell when it makes
    /// the container — not read off the window, because the first tab is
    /// installed during the shell's first layout, when a second window's
    /// views are not all in a window yet, and a navigation made then with no
    /// owner has a Tabs button that does nothing.
    weak var owner: RootSplitViewController?

    /// This window's tab list. The shell makes one per window scene and
    /// hands it here; the switcher reads it through the container.
    let store: BrowserTabStore

    private var tabs: [UUID: Content] = [:]
    /// The tab whose navigation is installed, even while the overview covers
    /// it. Usually the store's current tab; not while a tab opened from a
    /// menu is on its way — current in the store, its page not yet installed.
    private(set) var installedTabID: UUID?

    private var displayed: UIViewController?
    private var appearance: Appearance = .hidden
    private lazy var tasksPanel = TasksPanelView().then {
        $0.onTap = { TransfersViewController.presentAsSheet() }
    }
    private var tasksPanelBottomConstraint: Constraint?
    private var tasksPanelCenter: Constraint?
    private var tasksPanelWidth: Constraint?
    private var panelArea: CGRect?

    private var transition: UIViewPropertyAnimator?
    private lazy var switcher = TabSwitcherViewController(content: self)
    private lazy var gridNavigation: UINavigationController = {
        let grid = UINavigationController(rootViewController: switcher)
        grid.view.backgroundColor = .systemGroupedBackground
        grid.setToolbarHidden(true, animated: false)
        return grid
    }()
    private var connectionTask: Task<Void, Never>?
    private var appliesLaunchLocation = true

    init(store: BrowserTabStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("not supported")
    }

    deinit { connectionTask?.cancel() }

    func perform(_ action: TabActionBar.Action) {
        guard let owner else { return }
        if let transition, action == .tabs {
            transition.isReversed.toggle()
            return
        }
        switch action {
        case .search:
            if isShowingOverview {
                showInstalledTab()
            }
            if (visibleTop as? TabContentViewController)?.search() == true { return }
            let location = navigation?.viewControllers.last {
                $0 is FileBrowserViewController || $0 is FileServiceBrowserViewController
            }
            if location is FileServiceBrowserViewController {
                FeedbackAlert.show(
                    String(localized: "Search This Folder"),
                    message: String(localized: "Return to the server folder to search its files."),
                )
                return
            }
            let directory = (location as? FileBrowserViewController)?.directory ?? FileSession.shared.local.rootPath
            owner.push(SearchViewController(root: directory))
        case .recents:
            owner.presentSidebar(.recents)
        case .favorites:
            owner.presentSidebar(.places)
        case .settings:
            guard owner.presentedViewController == nil else { return }
            owner.presentSettings()
        case .tabs:
            if isShowingOverview {
                showInstalledTab()
            } else {
                showTabSwitcher()
            }
        }
    }

    var navigation: TabNavigationController? {
        installedTabID.flatMap { tabs[$0]?.navigation }
    }

    /// Re-installs this window's own tab — the page the user is looking at
    /// — for the callers that need a live navigation and must not switch
    /// tabs: closing the overview without choosing, and a push or replace
    /// on this window. `showCurrentTab` is for the callers that have just
    /// made a tab current on purpose. With nothing installed yet — the
    /// window is still connecting — the current tab is shown instead.
    func showInstalledTab() {
        guard let id = installedTabID, tabs[id] != nil, store.tabs.contains(where: { $0.id == id }) else {
            showCurrentTab()
            return
        }
        showTab(id) { preconditionFailure("the installed tab has a navigation") }
    }

    /// The screen whose navigation item the visible bar reads: a tab's top, or
    /// the overview.
    var visibleTop: UIViewController? {
        (displayed as? UINavigationController)?.topViewController
    }

    func refreshSidebarButton() {
        guard let top = visibleTop else { return }
        owner?.configureSidebarButton(for: top)
    }

    /// Move the whole owner between compact and wide hosts, preserving every
    /// navigation parent and an open overview. There is no second runtime map.
    func move(to host: UIViewController) {
        guard parent !== host else { return }
        finishTransition()
        if parent != nil {
            willMove(toParent: nil)
            view.removeFromSuperview()
            removeFromParent()
        }
        host.addChild(self)
        host.view.addSubview(view)
        view.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        didMove(toParent: host)
    }

    /// Hidden tabs remain children, but only the visible child gets appearance
    /// callbacks. Its navigation stack and first responder state stay separate.
    override var shouldAutomaticallyForwardAppearanceMethods: Bool {
        false
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        if #available(iOS 17.0, *) { view.keyboardLayoutGuide.usesBottomSafeArea = false }
        view.addSubview(tasksPanel)
        tasksPanel.snp.makeConstraints {
            tasksPanelCenter = $0.centerX.equalToSuperview().constraint
            tasksPanelWidth = $0.width.equalTo(420).constraint
            tasksPanelBottomConstraint = $0.bottom.equalTo(view.snp.bottom).offset(-12).priority(.high).constraint
            $0.bottom.lessThanOrEqualTo(view.keyboardLayoutGuide.snp.top).offset(-10)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateTasksPanelLayout()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        updateTasksPanelLayout()
    }

    private func updateTasksPanelLayout() {
        guard isViewLoaded else { return }
        tasksPanel.setSuppressed(isShowingOverview || transition != nil)
        guard let bottomConstraint = tasksPanelBottomConstraint else { return }
        var area = view.safeAreaLayoutGuide.layoutFrame
        if let nav = displayed as? UINavigationController {
            if let page = nav.topViewController?.viewIfLoaded, page.window != nil, nav.transitionCoordinator == nil {
                let content = page.convert(page.safeAreaLayoutGuide.layoutFrame, to: view)
                let visible = area.intersection(content)
                if !visible.isEmpty { area = visible }
            }
            if !nav.isToolbarHidden, nav.toolbar.window != nil {
                let bar = nav.toolbar.convert(nav.toolbar.bounds, to: view)
                if bar.minY >= view.bounds.midY, bar.minY < view.bounds.maxY {
                    let bottom = min(bar.minY, view.bounds.maxY - view.safeAreaInsets.bottom - 64)
                    area.size.height = max(0, min(area.maxY, bottom) - area.minY)
                }
            }
        }
        guard panelArea != area, area.width > 32 else { return }
        panelArea = area
        tasksPanelWidth?.update(offset: min(420, area.width - 32))
        tasksPanelCenter?.update(offset: area.midX - view.bounds.midX)
        bottomConstraint.update(offset: area.maxY - view.bounds.maxY - 10)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        appearance = .appearing
        displayed?.beginAppearanceTransition(true, animated: animated)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if appearance == .appearing {
            displayed?.endAppearanceTransition()
        }
        appearance = .visible
        refreshSidebarButton()
        DispatchQueue.main.async { [weak self] in
            guard let self, appearance == .visible, !isShowingOverview, transition == nil else { return }
            installGridBehindPage()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        appearance = .disappearing
        displayed?.beginAppearanceTransition(false, animated: animated)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if appearance == .disappearing {
            displayed?.endAppearanceTransition()
        }
        appearance = .hidden
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        finishTransition()
    }

    func skipLaunchLocation() {
        appliesLaunchLocation = false
    }

    func showCurrentTab() {
        // Resolve the backend before constructing BrowserTabStore's first tab. A
        // sandboxed launch must start at Home, not persist an inaccessible /.
        guard FileSession.shared.hello != nil else {
            if connectionTask == nil {
                showConnecting()
                connectionTask = Task { [weak self] in
                    await FileSession.shared.ready()
                    guard !Task.isCancelled, let self else { return }
                    connectionTask = nil
                    showCurrentTab()
                }
            }
            return
        }
        if appliesLaunchLocation {
            let preferences = AppPreferences.shared
            let directory = preferences.launchDirectory
            if preferences.launchLocation != .lastVisited {
                store.selectLaunchDirectory(directory)
            } else if !store.hasRestoredTabs, directory != FileSession.shared.local.rootPath {
                if connectionTask == nil {
                    showConnecting()
                    connectionTask = Task { [weak self] in
                        let details = try? await FileSession.shared.perform(retryOnDisconnect: true) {
                            try await $0.details(of: directory)
                        }
                        guard !Task.isCancelled, let self else { return }
                        connectionTask = nil
                        if appliesLaunchLocation, details?.node.isNavigable == true {
                            store.selectLaunchDirectory(directory)
                        }
                        skipLaunchLocation()
                        showCurrentTab()
                    }
                }
                return
            }
            skipLaunchLocation()
        }
        let tab = store.current
        showTab(tab.id) { makeNavigation(Self.browsers(for: tab)) }
        removeClosedTabs()
    }

    /// Installs the current tab with `root` on top and, when there is one, the
    /// page `beneath` it. A catalogue opened from the switcher's plus is a tab
    /// of its own — that is what the plus says — and Back on it needs a page
    /// under it to return to.
    func showCurrentTab(root: UIViewController, beneath: UIViewController? = nil) {
        showTab(store.currentID) {
            makeNavigation(beneath.map { [$0, root] } ?? [root])
        }
        removeClosedTabs()
    }

    private func makeNavigation(_ stack: [UIViewController]) -> TabNavigationController {
        let navigation = TabNavigationController()
        navigation.onToolbarVisibilityChanged = { [weak self] in self?.viewIfLoaded?.setNeedsLayout() }
        navigation.owner = owner
        navigation.setViewControllers(stack, animated: false)
        navigation.setToolbarHidden(navigation.topViewController?.toolbarItems?.isEmpty != false, animated: false)
        return navigation
    }

    /// Removing a background tab does not install, lay out or snapshot a survivor.
    func removeClosedTabs() {
        let remaining = Set(store.tabs.map(\.id))
        for id in tabs.keys.filter({ !remaining.contains($0) }) {
            guard let closed = tabs.removeValue(forKey: id)?.navigation else { continue }
            closed.willMove(toParent: nil)
            closed.viewIfLoaded?.removeFromSuperview()
            closed.removeFromParent()
            if installedTabID == id {
                installedTabID = nil
            }
            if displayed === closed {
                displayed = nil
            }
        }
    }

    func confirmClosingTab(_ id: UUID, confirmed: @escaping () -> Void) {
        guard let navigation = tabs[id]?.navigation else { confirmed(); return }
        navigation.confirmRemoving(navigation.viewControllers, prepareToPresent: { [weak self] in
            self?.shell?.selectTab(id)
        }) { [weak self, weak navigation] in
            guard let self, let navigation, tabs[id]?.navigation === navigation else { return }
            showTabSwitcher()
            confirmed()
        }
    }

    private func showConnecting() {
        // Keep navigation usable while launchd catches up. This temporary
        // screen is not a browser visit and never creates or persists a tab.
        let waiting = UIViewController()
        waiting.view.backgroundColor = .systemBackground
        let label = UILabel().then {
            $0.text = String(localized: "Connecting…")
            $0.font = .preferredFont(forTextStyle: .body)
            $0.adjustsFontForContentSizeCategory = true
            $0.textColor = .secondaryLabel
        }
        waiting.view.addSubview(label)
        label.snp.makeConstraints { make in
            make.center.equalTo(waiting.view.safeAreaLayoutGuide)
        }
        // The shell supplies Places for this screen too, including when the
        // split view changes between compact and wide layouts.
        display(UINavigationController(rootViewController: waiting))
    }

    private static func browsers(for tab: BrowserTab) -> [UIViewController] {
        tab.stack.enumerated().map { index, path in
            FileBrowserViewController(
                directory: path,
                select: index == tab.stack.count - 1 ? tab.selection : nil,
                scrollPosition: tab.scrollPosition(for: path),
            )
        }
    }

    /// One creation boundary, also usable by the Debug identity check without
    /// opening files. Existing tabs never invoke the factory again.
    private func showTab(_ id: UUID, makeNavigation: () -> TabNavigationController) {
        if installedTabID != id {
            finishTransition()
            capturePreview()
            if let old = navigation, old !== displayed { old.viewIfLoaded?.removeFromSuperview() }
        }
        if tabs[id] == nil {
            let navigation = makeNavigation()
            navigation.delegate = self
            tabs[id] = Content(navigation: navigation)
        }
        installedTabID = id
        if let navigation {
            display(navigation)
        }
    }

    /// 按需预读目标目录，再确认并替换本次跳转开始时的导航栈。
    func showRoot(_ path: String, select: String?, fromSidebar: Bool, installed: @escaping () -> Void) {
        guard let id = installedTabID, let navigation, store.tabs.contains(where: { $0.id == id }) else {
            store.record(store.currentID, stack: BrowserTab.chain(to: path), scrollPositions: [:], selection: select)
            showCurrentTab()
            installed()
            return
        }
        store.select(id)
        jumpGeneration += 1
        let generation = jumpGeneration
        let source = navigation.viewControllers
        var tab = BrowserTab(path: path)
        tab.selection = select
        let browsers = Self.browsers(for: tab)
        let isCurrent = { [weak self, weak navigation] in
            guard let self, let navigation else { return false }
            return generation == jumpGeneration && installedTabID == id
                && navigation.viewControllers == source && !navigation.isTransitionPending
        }
        Task { [weak self, weak navigation] in
            if let root = browsers.last as? FileBrowserViewController {
                let budget = fromSidebar ? 1.0 / 30.0 : FilaUI.preparationBudget
                await root.prepare(within: budget, coalescingInitialRows: !fromSidebar)
            }
            guard let self, let navigation, isCurrent() else { return }
            navigation.confirmRemoving(source) {
                guard isCurrent() else { return }
                self.store.record(id, stack: [path], scrollPositions: [:], selection: select)
                self.tabs[id]?.preview = nil
                navigation.setViewControllers(browsers, animated: false)
                installed()
            }
        }
    }

    /// Counts jumps, so one still waiting for its rows yields to a newer one.
    private var jumpGeneration = 0

    /// Writes down the installed tab's stack — the tab this window shows.
    func captureCurrentTab() {
        guard let id = installedTabID, let navigation else { return }
        let browsers = navigation.viewControllers.compactMap { $0 as? FileBrowserViewController }
        guard !browsers.isEmpty else { return }
        var positions: [String: BrowserScrollPosition] = [:]
        for browser in browsers {
            positions[browser.directory] = browser.scrollPosition
        }
        let top = browsers.last
        let selection = (top?.isViewLoaded ?? false) ? top?.selectedPaths().first : nil
        store.record(
            id,
            stack: browsers.map(\.directory),
            scrollPositions: positions,
            selection: selection.map { URL(fileURLWithPath: $0).lastPathComponent },
        )
    }

    /// `deferring` keeps one tab out of the grid until `revealDeferredTab()`.
    func showTabSwitcher(deferring: UUID? = nil) {
        if overview(in: displayed) != nil {
            return
        }
        capturePreview()
        installGridBehindPage()
        switcher.prepare(deferring: deferring)
        display(gridNavigation)
    }

    private func installGridBehindPage() {
        guard installedTabID != nil, gridNavigation.parent == nil, let page = displayed?.viewIfLoaded, page.superview === view else { return }
        addChild(gridNavigation)
        gridNavigation.view.isHidden = true
        view.insertSubview(gridNavigation.view, belowSubview: page)
        gridNavigation.view.snp.makeConstraints { $0.edges.equalToSuperview() }
        gridNavigation.didMove(toParent: self)
        view.layoutIfNeeded()
        gridNavigation.view.layoutIfNeeded()
        switcher.view.layoutIfNeeded()
    }

    /// Whether the overview is what is on screen right now.
    var isShowingOverview: Bool {
        overview(in: displayed) != nil
    }

    func revealDeferredTab() {
        overview(in: displayed)?.revealDeferred()
    }

    func preview(for tab: BrowserTab) -> (title: String, snapshot: TabPageSnapshot?) {
        let content = tabs[tab.id]
        let top = content?.navigation.topViewController
        return (top?.navigationItem.title ?? top?.title ?? tab.title, content?.preview)
    }

    private func capturePreview() {
        guard appearance == .visible, transition == nil, let id = installedTabID, let navigation,
              displayed === navigation, navigation.viewIfLoaded?.window != nil else { return }
        tabs[id]?.preview = TabPageSnapshot(navigation: navigation)
    }

    private func display(_ next: UIViewController) {
        finishTransition()
        guard displayed !== next else { return }
        loadViewIfNeeded()
        let previous = displayed
        previous?.viewIfLoaded?.endEditing(true)
        let added = next.parent == nil
        if added { addChild(next) }
        // A child can be installed during the parent's first layout, between
        // will/didAppear. Finish the old child's transition before replacing it
        // and let didAppear complete the new child's matching begin.
        let appearing = appearance == .appearing
        let visible = appearing || appearance == .visible
        if appearing || appearance == .disappearing {
            previous?.endAppearanceTransition()
            if appearance == .disappearing {
                appearance = .hidden
            }
        }
        if visible {
            previous?.beginAppearanceTransition(false, animated: false)
            next.beginAppearanceTransition(true, animated: false)
        }
        if next.view.superview !== view {
            if let outgoing = previous?.viewIfLoaded, outgoing.superview === view {
                view.insertSubview(next.view, belowSubview: outgoing)
            } else {
                view.insertSubview(next.view, belowSubview: tasksPanel)
            }
            next.view.snp.makeConstraints { $0.edges.equalToSuperview() }
        }
        next.view.isHidden = false
        displayed = next
        tasksPanel.setSuppressed(isShowingOverview || overview(in: previous) != nil)
        view.setNeedsLayout()
        refreshSidebarButton()
        if added {
            next.didMove(toParent: self)
        }
        if visible {
            previous?.endAppearanceTransition()
            if !appearing {
                next.endAppearanceTransition()
            }
        }
        guard let previous else { return }
        animateOverview(from: previous, to: next) { [weak self] reversed in
            guard let self else { return }
            let outgoing = reversed ? next : previous
            if reversed {
                if appearance == .visible {
                    next.beginAppearanceTransition(false, animated: false)
                    previous.beginAppearanceTransition(true, animated: false)
                    next.endAppearanceTransition()
                    previous.endAppearanceTransition()
                }
                displayed = previous
                refreshSidebarButton()
            }
            if overview(in: outgoing) != nil || (isShowingOverview && outgoing === navigation) {
                outgoing.view.isHidden = true
            } else {
                let removeChild = outgoing.parent === self && !tabs.values.contains { $0.navigation === outgoing }
                if removeChild { outgoing.willMove(toParent: nil) }
                outgoing.viewIfLoaded?.removeFromSuperview()
                if removeChild { outgoing.removeFromParent() }
            }
            updateTasksPanelLayout()
            if isShowingOverview { captureCurrentTab() }
        }
    }

    // MARK: - Overview transition

    private func overview(in controller: UIViewController?) -> TabSwitcherViewController? {
        (controller as? UINavigationController)?.viewControllers.first as? TabSwitcherViewController
    }

    private func animateOverview(
        from previous: UIViewController, to next: UIViewController, completion: @escaping (Bool) -> Void,
    ) {
        let opening = overview(in: next) != nil
        guard opening != (overview(in: previous) != nil), appearance == .visible, view.window != nil else {
            completion(false)
            return
        }
        let navigation = (opening ? previous : next) as? UINavigationController
        view.layoutIfNeeded()
        view.bringSubviewToFront(gridNavigation.view)
        let animator: UIViewPropertyAnimator
        if !UIAccessibility.isReduceMotionEnabled, let id = installedTabID, let navigation,
           let zoom = switcher.zoom(id: id, navigation: navigation, in: view, opening: opening) {
            animator = zoom
        } else {
            animator = UIViewPropertyAnimator(duration: 0.18, curve: .easeInOut)
            view.bringSubviewToFront(previous.view)
            animator.addAnimations { previous.view.alpha = 0 }
            animator.addCompletion { _ in previous.view.alpha = 1 }
        }
        animator.addCompletion { [weak self] position in
            self?.transition = nil
            completion(position == .start)
        }
        transition = animator
        animator.startAnimation()
    }

    /// Completes an in-flight transition on the spot — before the next swap,
    /// a host change or a rotation — so no overlay outlives the layout it was
    /// measured in. Completion runs synchronously and clears `transition`.
    private func finishTransition() {
        guard let transition, transition.state == .active else { return }
        transition.stopAnimation(false)
        transition.finishAnimation(at: transition.isReversed ? .start : .end)
    }
}

extension TabContainerViewController: UINavigationControllerDelegate {
    func navigationController(
        _ navigation: UINavigationController,
        willShow viewController: UIViewController,
        animated: Bool,
    ) {
        owner?.configureSidebarButton(for: viewController)
        navigation.setToolbarHidden(viewController.toolbarItems?.isEmpty != false, animated: animated)
    }

    func navigationController(
        _ navigation: UINavigationController,
        didShow viewController: UIViewController,
        animated _: Bool,
    ) {
        navigation.setToolbarHidden(viewController.toolbarItems?.isEmpty != false, animated: false)
        guard navigation === self.navigation else { return }
        // A cancelled interactive pop never reaches willShow for the controller
        // that stays; give it the sidebar toggle back here.
        owner?.configureSidebarButton(for: viewController)
        owner?.setNeedsStatusBarAppearanceUpdate()
        captureCurrentTab()
    }
}
