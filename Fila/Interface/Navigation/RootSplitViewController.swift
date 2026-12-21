import AVKit
import FilaBackendKit
import FilaBackendUI
import FilaClient
import Then
import UIKit

/// The shell: a tab, and — wherever the width is regular — a sidebar beside it.
///
/// Regular is a width, not a device: an iPad, and an iPhone Duo's inner display
/// in either orientation, both get the column; a phone, the Duo's outer display
/// and a narrow window get the sheet. Nothing here asks which device it is on —
/// `isCollapsed` is the whole of the decision, and UIKit makes it.
///
/// The home screen is the tab's content. There is no third column any more:
/// a viewer, an editor or a terminal fills the tab it was opened from rather
/// than living in a panel beside it, which is what makes "a tab" mean the same
/// thing on a phone and on an iPad.
///
/// Two columns, and a third view controller for the collapsed shape. Setting
/// one for `.compact` is what stops UIKit merging the sidebar into the phone's
/// navigation stack: on a phone the sidebar is not a column that happens to be
/// off screen, it is a sheet, and the browser is the root of the app rather
/// than something you reach past a list of places.
final class RootSplitViewController: UISplitViewController {
    /// 宽布局的侧栏列。底栏星标在所有布局打开同一类地点页面。
    let sidebar = SidebarViewController()

    /// This window's tabs. One list per window scene, keyed by the scene
    /// session that made this shell, so two windows on an iPad each keep
    /// their own — see `BrowserTabStore`.
    let tabs: BrowserTabStore

    /// One runtime owner moves intact between the split view's column hosts.
    /// A size-class change never dismantles a tab's navigation subtree.
    let content: TabContainerViewController
    let fileImports = FileImportQueue()
    private let wideContent = UIViewController()
    private let compactContent = UIViewController()
    private var sidebarDismissal: CADisplayLink?

    static func orientationMask(for window: UIWindow?) -> UIInterfaceOrientationMask {
        if let root = window?.rootViewController as? RootSplitViewController {
            return root.supportedInterfaceOrientations
        }
        return UIDevice.current.userInterfaceIdiom == .pad ? .all : .portrait
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        if traitCollection.userInterfaceIdiom == .pad { return .all }
        if #available(iOS 16.0, *), let video = presentedViewController as? VideoRotationViewController {
            return video.supportedInterfaceOrientations
        }
        if presentedViewController is AVPlayerViewController { return .allButUpsideDown }
        return .portrait
    }

    /// `sessionIdentifier` is the scene session's `persistentIdentifier`:
    /// what the window's tabs are stored under.
    init(sessionIdentifier: String) {
        tabs = BrowserTabStore(sessionIdentifier: sessionIdentifier)
        content = TabContainerViewController(store: tabs)
        super.init(style: .doubleColumn)
        content.owner = self
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // 提前加载地点列表，让标签页的新建菜单能同步读取。
        _ = BackendComposition.sidebar
        delegate = self
        displayModeButtonVisibility = .never
        preferredDisplayMode = .oneBesideSecondary
        preferredSplitBehavior = .tile
        setViewController(UINavigationController(rootViewController: sidebar), for: .primary)
        // Split view wraps a plain secondary controller in a navigation
        // controller. Supply both column wrappers with their bars hidden;
        // the live tab is the only owner of visible navigation chrome.
        let wideNavigation = UINavigationController(rootViewController: wideContent)
        wideNavigation.setNavigationBarHidden(true, animated: false)
        setViewController(wideNavigation, for: .secondary)
        let compactNavigation = UINavigationController(rootViewController: compactContent)
        compactNavigation.setNavigationBarHidden(true, animated: false)
        setViewController(compactNavigation, for: .compact)

        // The handshake is started here rather than lazily by the first
        // request: `filad` is on-demand, and asking early means the daemon is
        // usually up by the time the first directory is asked for.
        Task { await FileSession.shared.ready() }
    }

    /// `isCollapsed` is only true once UIKit has laid the split view out, so
    /// the tab is installed here rather than in `viewDidLoad` — where it would
    /// go into the wrong column on a phone and have to be moved a moment later,
    /// listing the same directory twice.
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        syncContentColumn()
    }

    // MARK: - The tab

    /// Moves the content owner, including an open overview and every retained
    /// tab, into the visible column. The navigation controllers stay parented.
    private func syncContentColumn() {
        content.move(to: isCollapsed ? compactContent : wideContent)
        if content.navigation == nil, !content.isShowingOverview {
            content.showCurrentTab()
        }
        content.refreshSidebarButton()
    }

    /// Our own items rather than `displayModeButtonItem`: UIKit already shows
    /// that one in the primary column. One item per bar, because a bar button
    /// item has one view and UIKit's animated item swap fades that view — an
    /// item shared between two bars would have nothing left to fade out of the
    /// first while it fades into the second.
    ///
    /// The same rule applies along the navigation stack: a push or pop renders
    /// the departing and arriving bars together, so an item taken off the
    /// departing screen in `willShow` left a blank capsule behind and faded
    /// in late on the arriving one. Every screen keeps its own pair, ready
    /// before the transition starts.
    private let sidebarToggles = NSMapTable<UIViewController, UIBarButtonItem>.weakToStrongObjects()
    private let navigationBacks = NSMapTable<UIViewController, UIBarButtonItem>.weakToStrongObjects()
    private lazy var columnToggle = makeSidebarToggle()

    private func item(
        in table: NSMapTable<UIViewController, UIBarButtonItem>,
        for controller: UIViewController,
        make: () -> UIBarButtonItem,
    ) -> UIBarButtonItem {
        if let item = table.object(forKey: controller) {
            return item
        }
        let item = make()
        table.setObject(item, forKey: controller)
        return item
    }

    private func makeSidebarToggle() -> UIBarButtonItem {
        UIBarButtonItem(
            image: UIImage(systemName: "sidebar.leading"),
            primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                if displayMode == .secondaryOnly {
                    show(.primary)
                } else {
                    hide(.primary)
                }
            },
        ).then {
            $0.accessibilityLabel = String(localized: "Places")
            $0.title = String(localized: "Places")
            if #available(iOS 26.0, *) {
                $0.identifier = "sidebar"
                $0.sharesBackground = false
            }
        }
    }

    private func makeNavigationBack() -> UIBarButtonItem {
        NavigationBackButton.makeItem { [weak self] in self?.navigateBack() }
    }

    private var announcedDisplayMode: UISplitViewController.DisplayMode?
    private var animateToggleTransfer = false

    func configureSidebarButton(for controller: UIViewController, leadingItems: [UIBarButtonItem]? = nil) {
        guard controller === content.visibleTop, let navigation = controller.navigationController,
              let index = navigation.viewControllers.firstIndex(of: controller) else { return }
        prepareNavigationItems(
            for: controller,
            in: navigation,
            ancestors: Array(navigation.viewControllers.prefix(index)),
            leadingItems: leadingItems,
        )
    }

    /// The destination need not be in the stack yet. The tab supplies its future
    /// ancestors before UIKit starts rendering the push or pop transition.
    func prepareNavigationItems(
        for controller: UIViewController,
        in navigation: UINavigationController,
        ancestors: [UIViewController],
        leadingItems: [UIBarButtonItem]? = nil,
    ) {
        let item = controller.navigationItem
        let bar = navigation.navigationBar
        if item.titleView == nil, !item.hasFileTitleMenu {
            item.titleView = CenteredNavigationTitleView(item: item, bar: bar)
        }
        let toggle = self.item(in: sidebarToggles, for: controller, make: makeSidebarToggle)
        let back = self.item(in: navigationBacks, for: controller, make: makeNavigationBack)
        let inSidebar = !isCollapsed && (announcedDisplayMode ?? displayMode) != .secondaryOnly
        let showsToggle = !isCollapsed && !inSidebar && controller is FileBrowserViewController
        var buttons = (leadingItems ?? item.leftBarButtonItems ?? [])
            .filter { $0 !== toggle && $0 !== back }
        // An editor or selection mode owns its Cancel/guarded Back. Keep that
        // exit intact, rather than creating another route around its save guard.
        if !controller.isEditing, !item.hidesBackButton {
            if !ancestors.isEmpty, buttons.isEmpty {
                back.menu = UIMenu(children: ancestors.reversed().map { destination in
                    UIAction(
                        title: (destination as? FileBrowserViewController)?.title
                            ?? destination.navigationItem.title ?? destination.title ?? String(localized: "Back"),
                    ) { [weak self, weak destination] _ in
                        guard let destination else { return }
                        self?.navigateBack(to: destination)
                    }
                })
                buttons.insert(back, at: 0)
            } else if ancestors.isEmpty, buttons.isEmpty,
                      let browser = controller as? FileBrowserViewController,
                      parentDirectory(of: browser.directory) != nil
            {
                back.menu = nil
                buttons.insert(back, at: 0)
            }
            // Custom leading items suppress UIKit's default Back control.
            // Keep its native edge transition, subject to editor guards.
            navigation.interactivePopGestureRecognizer?.delegate = self
            if showsToggle {
                buttons.append(toggle)
            }
        }
        item.leftItemsSupplementBackButton = false
        // UIKit's animated item swap fades the arriving and departing buttons
        // alongside the column slide it was announced with.
        let animated = animateToggleTransfer && !UIAccessibility.isReduceMotionEnabled
        if (item.leftBarButtonItems ?? []) != buttons {
            item.setLeftBarButtonItems(buttons.isEmpty ? nil : buttons, animated: animated)
        }
        sidebar.setColumnToggle(inSidebar ? columnToggle : nil, animated: animated)
    }

    private func parentDirectory(of directory: String) -> String? {
        let root = FileSession.shared.local.rootPath
        let resolvedRoot = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
        guard directory != "/", directory != root, directory != resolvedRoot else { return nil }
        return (directory as NSString).deletingLastPathComponent
    }

    private func navigateBack(to requested: UIViewController? = nil) {
        guard let source = content.visibleTop,
              !source.isEditing, !source.navigationItem.hidesBackButton,
              let navigation = source.navigationController,
              navigation.transitionCoordinator == nil else { return }
        if navigation.viewControllers.count == 1 {
            guard requested == nil, let browser = source as? FileBrowserViewController,
                  let directory = parentDirectory(of: browser.directory) else { return }
            let parent = FileBrowserViewController(directory: directory)
            navigation.setViewControllers([parent, source], animated: false)
            navigation.popViewController(animated: true)
            return
        }
        let destination = requested ?? navigation.viewControllers[navigation.viewControllers.count - 2]
        let perform = { [weak self, weak source, weak navigation, weak destination] in
            guard let self, let source, let navigation, let destination,
                  content.visibleTop === source,
                  navigation.topViewController === source,
                  navigation.viewControllers.contains(where: { $0 === destination }),
                  destination !== source else { return }
            navigation.popToViewController(destination, animated: true)
        }
        if let confirm = (source as? ViewerContainerViewController)?.confirmReplacement {
            confirm({}, perform)
        } else {
            perform()
        }
    }

    /// Re-roots the current tab at `path`, without retaining the old location.
    ///
    /// A jump and not a descent: this is what the sidebar's places, favorites
    /// and recents do, and going to `/etc` from `/var/mobile/Documents` is not
    /// something Back should walk out of through somebody's Documents. Back out
    /// of the jump climbs `/etc`'s own chain instead. Each parent is created
    /// only when Back opens it, so an unseen ancestor is never a recent visit.
    /// The compact column already hosts content. show(.secondary) while
    /// collapsed asks UIKit to push its navigation wrapper and crashes on iOS 18.
    func open(_ path: String, select: String? = nil) {
        content.showInstalledTab()
        let sheet = presentedViewController as? UINavigationController
        let fromSidebar = sheet?.viewControllers.first is SidebarViewController
        content.showRoot(path, select: select, fromSidebar: fromSidebar) { [weak self, weak sheet] in
            guard let self else { return }
            if fromSidebar {
                if let sheet, presentedViewController === sheet {
                    dismissSidebarAfterFrame(sheet)
                }
            } else {
                dismissSidebarSheet()
            }
            if !isCollapsed {
                show(.secondary)
            }
        }
    }

    /// Pushes a screen into the current tab — a viewer, an editor, a search, a
    /// terminal. This is the only way anything gets in front of a tab, which is
    /// what makes "a tab can be covered by a preview" true without a second
    /// mechanism for each kind of cover.
    func push(_ viewController: UIViewController, animated: Bool = true) {
        content.showInstalledTab()
        dismissSidebarSheet()
        content.navigation?.pushViewController(viewController, animated: animated)
    }

    func openTagResults(_ id: UUID) {
        let results = TagResultsViewController(id: id)
        guard let sheet = presentedViewController as? UINavigationController,
              sheet.viewControllers.first is SidebarViewController else {
            push(results)
            return
        }
        guard !sheet.isBeingDismissed else { return }
        content.showInstalledTab()
        guard let navigation = content.navigation else { return }
        results.loadViewIfNeeded()
        navigation.setViewControllers(navigation.viewControllers + [results], animated: false)
        guard navigation.topViewController === results else { return }
        dismissSidebarAfterFrame(sheet)
    }

    /// A catalogue or a server replaces the tab's page, with no transition.
    ///
    /// In a regular layout that is the whole story: the sidebar column stays on
    /// screen, so another row is one tap away and the page needs no history of
    /// its own. In a collapsed one the sidebar is a sheet that leaves with the
    /// tap, and a catalogue root has no folder and no parent — a stack holding
    /// nothing but itself had no way back. There the page lands *on top of* the
    /// one it was made from instead.
    func replace(_ viewController: UIViewController) {
        content.showInstalledTab()
        guard let navigation = content.navigation else { return }
        let compact = isCollapsed
        var retained = compact ? navigation.viewControllers : []
        if let top = retained.last, type(of: top) == type(of: viewController) {
            retained.removeLast()
        }
        let destination = retained + [viewController]
        let outgoing = navigation.viewControllers.dropFirst(retained.count)
        navigation.confirmRemoving(Array(outgoing)) { [weak self, weak navigation] in
            guard let self, let navigation, content.navigation === navigation, isCollapsed == compact else { return }
            dismissSidebarSheet()
            navigation.setViewControllers(destination, animated: false)
            if !compact { show(.secondary) }
        }
    }

    /// Opens `path` in a new tab and shows it.
    ///
    /// At the cap it opens in *this* tab instead — the request was to see the
    /// folder, and refusing to navigate at all would read as the menu item
    /// being broken. Saying so is the toast's job. It goes through the browser
    /// that is on screen rather than pushing directly, so the folder arrives by
    /// the same rule as every other way of naming one: a child descends,
    /// anything else jumps. See `FileBrowserViewController.open(directory:)`.
    func openInNewTab(_ path: String) {
        dismissSidebarSheet()
        content.captureCurrentTab()
        guard let tab = tabs.open(path) else {
            openInCurrentTabAtCap(path)
            return
        }
        // A tour rather than a cut, so that opening in a new tab feels like
        // something happened: the page shrinks to its card, the new card
        // arrives beside it, and the new tab zooms out of that card. Reduce
        // Motion, or the overview already open, goes straight to the tab.
        guard !UIAccessibility.isReduceMotionEnabled, !content.isShowingOverview, view.window != nil else {
            content.showCurrentTab()
            return
        }
        content.showTabSwitcher(deferring: tab.id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            self?.content.revealDeferredTab()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self?.content.showCurrentTab() }
        }
    }

    /// A catalogue or a server in a tab of its own, as the switcher's plus
    /// says. In a collapsed layout the default folder — where a new tab opens
    /// anyway — sits beneath it, so Back and the edge swipe have a page to
    /// return to, and the tab records that folder, which is what it restores
    /// to. In a regular one the page stands alone, as it always has: the
    /// sidebar column is the way out.
    func openInNewTab(location: BackendLocation) {
        guard let screen = SidebarLocation.screen(for: location) else { return }
        openInNewTab(screen: screen)
    }

    var currentFavoriteDirectory: String {
        for controller in (content.navigation?.viewControllers ?? []).reversed() {
            if let browser = controller as? FileBrowserViewController { return browser.directory }
            if let browser = controller as? FilesFavoriteBrowserViewController { return browser.directory }
        }
        return FileSession.shared.lastDirectoryPath
    }

    func openFilesFavorite(_ id: UUID, asNewTab: Bool = false) {
        guard let folder = FileSession.shared.local.filesFavorite(id) else { return }
        let screen = FilesFavoriteBrowserViewController(id: id, folder: folder)
        if asNewTab {
            openInNewTab(screen: screen)
        } else {
            replace(screen)
        }
    }

    private func openInNewTab(screen: UIViewController) {
        guard !tabs.isFull else { return }
        content.captureCurrentTab()
        let directory = AppPreferences.shared.launchDirectory
        guard tabs.open(directory) != nil else { return }
        content.showCurrentTab(
            root: screen,
            beneath: isCollapsed ? FileBrowserViewController(directory: directory) : nil,
        )
    }

    /// A new tab asked for at the cap: the folder opens in the current tab
    /// instead, and the card says so.
    private func openInCurrentTabAtCap(_ path: String, select: String? = nil) {
        FeedbackAlert.show(
            String(localized: "Too Many Tabs"),
            message: String(localized: "This folder opened in the current tab. Close a tab to open a new one."),
        )
        content.showInstalledTab()
        if select == nil, let browser = content.navigation?.topViewController as? FileBrowserViewController {
            browser.open(directory: path)
        } else {
            open(path, select: select)
        }
    }

    /// The `fila://open?path=…&tab=new` destination. `BrowserTabStore.openFromLink`
    /// decides *whether* a tab is made — it is capped and it deduplicates,
    /// because a link is an unauthenticated entry point. At the cap the link
    /// opens in the current tab, as Open in New Tab does, so it navigates
    /// either way. `select` names the file the link pointed at, in `path`.
    func openFromLink(_ path: String, select: String? = nil) {
        content.captureCurrentTab()
        guard tabs.openFromLink(path, selection: select) else {
            openInCurrentTabAtCap(path, select: select)
            if !isCollapsed {
                show(.secondary)
            }
            return
        }
        content.showCurrentTab()
        // A tab already open at `path` keeps its built page, made before this
        // link; a new one has the name already, and asking twice is harmless.
        // A viewer or editor over the folder stays where it is: a link does
        // not close the person's document to show a row under it.
        if let select, let browser = content.navigation?.topViewController as? FileBrowserViewController,
           browser.directory == path
        {
            browser.reveal(select)
        }
        if !isCollapsed {
            show(.secondary)
        }
    }

    func selectTab(_ id: UUID) {
        content.captureCurrentTab()
        tabs.select(id)
        content.showCurrentTab()
    }

    func closeTab(_ id: UUID) {
        closeTabs([id][...])
    }

    func closeAllTabs() {
        closeTabs(tabs.tabs.map(\.id)[...]) { [weak self] in
            guard let self else { return }
            tabs.closeAll()
            content.removeClosedTabs()
            content.showCurrentTab()
        }
    }

    /// Keep the overview and surviving previews installed while removing cards.
    /// Only an editor that actually needs a save/discard prompt becomes visible.
    private func closeTabs(_ ids: ArraySlice<UUID>, completion: (() -> Void)? = nil) {
        guard let id = ids.first else {
            if let completion {
                completion()
            } else {
                content.showTabSwitcher()
            }
            return
        }
        guard tabs.tabs.contains(where: { $0.id == id }) else {
            closeTabs(ids.dropFirst(), completion: completion)
            return
        }
        content.confirmClosingTab(id) { [weak self] in
            guard let self else { return }
            tabs.close(id)
            content.removeClosedTabs()
            closeTabs(ids.dropFirst(), completion: completion)
        }
    }

    /// Called when the app goes away. The stack is already written down on
    /// every push and pop; this catches the scroll position, which moves
    /// continuously and is not worth a notification per pixel.
    func rememberState() {
        content.captureCurrentTab()
    }

    // MARK: - The sidebar

    func presentSidebar(_ mode: SidebarViewController.Mode) {
        guard presentedViewController == nil else { return }
        presentAsSheet(UINavigationController(rootViewController: SidebarViewController(mode: mode)))
    }

    private func dismissSidebarAfterFrame(_ sheet: UIViewController) {
        sidebarDismissal?.invalidate()
        content.viewIfLoaded?.layoutIfNeeded()
        let dismissal = SidebarDismissal { [weak self, weak sheet] in
            guard let self else { return }
            sidebarDismissal = nil
            guard let sheet, presentedViewController === sheet, !sheet.isBeingDismissed else { return }
            dismiss(animated: true)
        }
        let link = CADisplayLink(target: dismissal, selector: #selector(SidebarDismissal.tick(_:)))
        sidebarDismissal = link
        link.add(to: .main, forMode: .common)
    }

    @MainActor
    private final class SidebarDismissal: NSObject {
        private let dismiss: () -> Void
        private let installedAt = CACurrentMediaTime()

        init(_ dismiss: @escaping () -> Void) {
            self.dismiss = dismiss
        }

        @objc func tick(_ link: CADisplayLink) {
            guard link.timestamp >= installedAt else { return }
            link.invalidate()
            dismiss()
        }
    }

    /// 从地点、最近使用或设置打开内容时，关闭覆盖在标签页上的面板。
    private func dismissSidebarSheet() {
        let root = (presentedViewController as? UINavigationController)?.viewControllers.first
        guard root is SidebarViewController || root is SettingsViewController else { return }
        dismiss(animated: true)
    }
}

enum NavigationBackButton {
    static func makeItem(isCancel: Bool = false, action: @escaping () -> Void) -> UIBarButtonItem {
        let title = isCancel ? String(localized: "Cancel") : String(localized: "Back")
        return UIBarButtonItem(image: image(isCancel: isCancel), primaryAction: UIAction { _ in action() }).then {
            $0.title = title
            $0.accessibilityLabel = title
            if #available(iOS 26.0, *) {
                $0.identifier = "back"
                $0.sharesBackground = false
            }
        }
    }

    /// 将系统符号放进同尺寸的图像，切换时保持相邻原生按钮的位置。
    private static func image(isCancel: Bool) -> UIImage? {
        let configuration = UIImage.SymbolConfiguration(pointSize: 20)
        guard let symbol = UIImage(systemName: isCancel ? "xmark" : "chevron.left", withConfiguration: configuration) else { return nil }
        let side = FilaUI.IconSize.inline
        let origin = CGPoint(x: (side - symbol.size.width) / 2, y: (side - symbol.size.height) / 2)
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            symbol.draw(at: origin)
        }.withRenderingMode(.alwaysTemplate)
        return isCancel ? image : image.imageFlippedForRightToLeftLayoutDirection()
    }
}

extension RootSplitViewController: UISplitViewControllerDelegate {
    func splitViewController(
        _: UISplitViewController,
        willChangeTo displayMode: UISplitViewController.DisplayMode,
    ) {
        announcedDisplayMode = displayMode
        animateToggleTransfer = true
        content.refreshSidebarButton()
        animateToggleTransfer = false
    }

    func splitViewControllerDidCollapse(_: UISplitViewController) {
        syncContentColumn()
    }

    func splitViewControllerDidExpand(_: UISplitViewController) {
        syncContentColumn()
    }
}

extension RootSplitViewController: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let top = content.visibleTop, let navigation = top.navigationController,
              gestureRecognizer === navigation.interactivePopGestureRecognizer,
              navigation.viewControllers.count > 1, navigation.transitionCoordinator == nil,
              (navigation as? TabNavigationController)?.isTransitionPending != true,
              !top.isEditing, !top.navigationItem.hidesBackButton,
              !top.isModalInPresentation else { return false }
        return true
    }
}
