#if canImport(UIKit)
    import FilaBackendKit
    import Then
    import UIKit

    open class TabContentViewController: UIViewController {
        override open func viewDidLoad() {
            super.viewDidLoad()
            #if canImport(UIKit, _version: 9127.0.85)
                if #available(iOS 27.1, *) {
                    registerForTraitChanges(UITraitCollection.systemTraitsAffectingVerticalBarEdge) { (controller: TabContentViewController, _) in
                        controller.view.setNeedsLayout()
                    }
                }
            #endif
        }

        // MARK: - Navigation bar

        /// The screen's own actions, trailing in the navigation bar: usually
        /// one ellipsis menu, an editor's Save, or nothing. First is outermost,
        /// as `rightBarButtonItems` has it. The leading side stays the shell's;
        /// a mode that needs Cancel there sets `hidesBackButton` and
        /// `leftBarButtonItems` itself, and the shell keeps out of an editing
        /// screen's exit.
        public var trailingNavigationItems: [UIBarButtonItem] = [] {
            didSet {
                guard (navigationItem.rightBarButtonItems ?? []) != trailingNavigationItems else { return }
                navigationItem.rightBarButtonItems = trailingNavigationItems.isEmpty ? nil : trailingNavigationItems
                navigationController?.viewIfLoaded?.setNeedsLayout()
            }
        }

        // MARK: - Toolbar

        public var standardToolbarItems: [UIBarButtonItem] = [] {
            didSet { updateToolbar(animated: false) }
        }

        private var toolbarOverride: [UIBarButtonItem]?

        @discardableResult
        open func search() -> Bool {
            guard let controller = navigationItem.searchController else { return false }
            controller.isActive = true
            controller.searchBar.becomeFirstResponder()
            return true
        }

        override public init(nibName: String?, bundle: Bundle?) {
            super.init(nibName: nibName, bundle: bundle)
            navigationItem.largeTitleDisplayMode = .never
            navigationItem.backButtonDisplayMode = .minimal
        }

        @available(*, unavailable)
        public required init?(coder _: NSCoder) {
            fatalError("not supported")
        }

        // MARK: - Slots

        /// The standard trailing action: an ellipsis over `menu`, labelled More.
        public static func actionsItem(menu: UIMenu?) -> UIBarButtonItem {
            UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: menu).then {
                $0.accessibilityLabel = String(localized: "More", bundle: .module)
                $0.title = String(localized: "More", bundle: .module)
            }
        }

        /// The clipboard on a folder's page, beside the ellipsis while something
        /// is held: what can be done with it here. `paste` copies or moves the
        /// items into the page's folder — chosen now, whatever they were taken
        /// as, with that one first. The page shows the item only while
        /// `BackendShell.clipboard` is not nil.
        public final func makeClipboardItem(paste: @escaping @MainActor (TransferMode) -> Void) -> UIBarButtonItem {
            let menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in
                guard let self, let shell = BackendScreens.shell, let clipboard = shell.clipboard else { return done([]) }
                let busy: UIMenuElement.Attributes = clipboard.isPasting ? .disabled : []
                let copy = UIAction(title: String(localized: "Copy Here", bundle: .module), image: UIImage(systemName: "doc.on.doc"), attributes: busy) { _ in
                    paste(.copy)
                }
                let move = UIAction(title: String(localized: "Move Here", bundle: .module), image: UIImage(systemName: "arrow.right.doc.on.clipboard"), attributes: busy) { _ in
                    paste(.move)
                }
                done([
                    UIMenu(
                        title: String(localized: "\(clipboard.count) items", bundle: .module),
                        options: .displayInline,
                        children: clipboard.isCut ? [move, copy] : [copy, move],
                    ),
                    UIMenu(options: .displayInline, children: [
                        UIAction(title: String(localized: "Show Clipboard", bundle: .module), image: UIImage(systemName: "list.bullet")) { [weak self] _ in
                            guard let self else { return }
                            shell.presentClipboard(from: self)
                        },
                        UIAction(title: String(localized: "Clear Clipboard", bundle: .module), image: UIImage(systemName: "xmark.circle"), attributes: .destructive) { _ in
                            shell.clearClipboard()
                        },
                    ]),
                ])
            }])
            return UIBarButtonItem(image: UIImage(systemName: "doc.on.clipboard"), menu: menu).then {
                $0.accessibilityLabel = String(localized: "Clipboard", bundle: .module)
                $0.title = String(localized: "Clipboard", bundle: .module)
                // Its own capsule, apart from the ellipsis: two glasses fused
                // into one read as a single control. Identified so a push
                // between two folders keeps it standing.
                if #available(iOS 26.0, *) {
                    $0.sharesBackground = false
                    $0.identifier = "clipboard"
                }
            }
        }

        public func installSearch(_ controller: UISearchController) {
            navigationItem.searchController = controller
            navigationItem.hidesSearchBarWhenScrolling = false
            if #available(iOS 16.0, *) {
                navigationItem.preferredSearchBarPlacement = .stacked
            }
        }

        public func setToolbarOverride(_ items: [UIBarButtonItem]?, animated: Bool) {
            toolbarOverride = items
            updateToolbar(animated: animated)
        }

        private func updateToolbar(animated: Bool) {
            let items = toolbarOverride ?? standardToolbarItems
            guard (toolbarItems ?? []) != items else { return }
            setToolbarItems(items, animated: canAnimateToolbar(animated))
            syncToolbarVisibility()
        }

        /// The bar is shown exactly when there is something on it. The tab's
        /// navigation delegate applies the same rule at every push and pop; this
        /// covers a change while the screen is already on top.
        private func syncToolbarVisibility() {
            guard let navigationController, navigationController.topViewController === self,
                  navigationController.transitionCoordinator == nil else { return }
            navigationController.setToolbarHidden(toolbarItems?.isEmpty ?? true, animated: false)
        }

        private func canAnimateToolbar(_ requested: Bool) -> Bool {
            if #available(iOS 26.0, *) {
                return requested && !UIAccessibility.isReduceMotionEnabled
                    && viewIfLoaded?.window != nil
                    && navigationController?.topViewController === self
                    && navigationController?.transitionCoordinator == nil
            }
            return false
        }
    }
#endif
