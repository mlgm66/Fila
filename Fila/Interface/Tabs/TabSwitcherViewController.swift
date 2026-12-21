import FilaBackendKit
import FilaBackendUI
import SnapKit
import Then
import UIKit

@MainActor
final class TabPageSnapshot {
    let view: UIView
    let previewBounds: CGRect

    init?(navigation: UINavigationController, afterScreenUpdates: Bool = false) {
        let bounds = navigation.view.bounds
        guard !bounds.isEmpty, let snapshot = navigation.view.snapshotView(afterScreenUpdates: afterScreenUpdates) else { return nil }
        let preview = Self.previewBounds(in: navigation).intersection(bounds)
        guard !preview.isEmpty else { return nil }
        previewBounds = preview.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
        view = snapshot
        view.bounds = CGRect(origin: .zero, size: bounds.size)
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
    }

    private static func previewBounds(in navigation: UINavigationController) -> CGRect {
        var frame = navigation.view.safeAreaLayoutGuide.layoutFrame
        if !navigation.isToolbarHidden, let toolbar = navigation.toolbar,
           toolbar.items?.contains(where: { $0.accessibilityIdentifier == "fila.tabs" }) == true {
            let overlap = frame.intersection(toolbar.convert(toolbar.bounds, to: navigation.view))
            if !overlap.isEmpty {
                if overlap.width >= frame.width - 1 {
                    frame.size.height = max(0, overlap.minY - frame.minY)
                } else if overlap.height >= frame.height - 1 {
                    frame = overlap.minX <= frame.minX
                        ? CGRect(x: overlap.maxX, y: frame.minY, width: frame.maxX - overlap.maxX, height: frame.height)
                        : CGRect(x: frame.minX, y: frame.minY, width: overlap.minX - frame.minX, height: frame.height)
                }
            }
        }
        return frame
    }
}

/// The content overview shows the last visible frame of each live tab.
final class TabSwitcherViewController: UIViewController {
    private weak var content: TabContainerViewController?
    /// The window's tab list, the container's own.
    private let store: BrowserTabStore
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Int, UUID>!
    private var reorderGrabOffset: CGPoint?

    /// A tab kept out of the grid until `revealDeferred()`, so that a tab
    /// opened from a menu can be seen arriving rather than already there.
    private var deferred: UUID?
    /// Cards whose first display is an arrival, and get the blur-in.
    private var entering: Set<UUID> = []

    private var currentTabID: UUID {
        guard let id = content?.installedTabID, store.tabs.contains(where: { $0.id == id }) else {
            return store.currentID
        }
        return id
    }

    init(content: TabContainerViewController) {
        self.content = content
        store = content.store
        super.init(nibName: nil, bundle: nil)
        title = String(localized: "Tabs")
        navigationItem.largeTitleDisplayMode = .never
        buildBars()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Tabs")
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = .systemGroupedBackground

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: Self.makeLayout()).then {
            $0.backgroundColor = .clear
            $0.delegate = self
            $0.alwaysBounceVertical = true
            $0.contentInsetAdjustmentBehavior = .always
        }
        view.addSubview(collectionView)
        collectionView.snp.makeConstraints {
            $0.top.bottom.equalToSuperview()
            $0.leading.trailing.equalTo(view.safeAreaLayoutGuide)
        }

        buildDataSource()
        apply(animated: false)
        collectionView.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(reorder(_:))))
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(tabsChanged),
            name: .filaTabsChanged,
            object: store,
        )
    }

    private static func makeLayout() -> UICollectionViewLayout {
        TabGridLayout { _, environment in
            let inset = FilaUI.Spacing.large
            let spacing = FilaUI.Spacing.medium
            let area = environment.container.effectiveContentSize
            let width = max(1, area.width - 2 * inset)
            let minimum: CGFloat = environment.traitCollection.preferredContentSizeCategory
                .isAccessibilityCategory ? 280 : 160
            let columns = max(1, Int((width + spacing) / (minimum + spacing)))
            let columnWidth = (width - CGFloat(columns - 1) * spacing) / CGFloat(columns)
            let lineHeight = UIFont.preferredFont(forTextStyle: .headline, compatibleWith: environment.traitCollection).lineHeight
            let height = (columnWidth * thumbnailAspect).rounded() + max(FilaUI.minimumTapTarget, ceil(lineHeight)) + 2 * FilaUI.Spacing.small
            let item = NSCollectionLayoutItem(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .fractionalHeight(1)),
            )
            let group = NSCollectionLayoutGroup.horizontal(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(height)),
                subitem: item,
                count: columns,
            )
            group.interItemSpacing = .fixed(spacing)
            return NSCollectionLayoutSection(group: group).then {
                $0.interGroupSpacing = spacing
                $0.contentInsets = .init(top: inset, leading: inset, bottom: inset, trailing: inset)
            }
        }
    }

    private func buildDataSource() {
        let card = UICollectionView.CellRegistration<TabCardCell, UUID> { [weak self] cell, _, id in
            self?.configure(cell, for: id)
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { collection, indexPath, id in
            collection.dequeueConfiguredReusableCell(using: card, for: indexPath, item: id)
        }
        dataSource.reorderingHandlers.canReorderItem = { _ in true }
        dataSource.reorderingHandlers.didReorder = { [store] transaction in
            store.reorder(to: transaction.finalSnapshot.itemIdentifiers)
        }
    }

    private func configure(_ cell: TabCardCell, for id: UUID) {
        guard let tab = store.tabs.first(where: { $0.id == id }) else { return }
        let preview = content?.preview(for: tab)
        cell.configure(title: preview?.title ?? tab.title, path: tab.path, snapshot: preview?.snapshot, current: id == currentTabID) {
            [weak self] in self?.shell?.closeTab(id)
        }
    }

    /// Two buttons and no bottom bar. A card opens its tab, so the trash is not
    /// a way back but the menu of what closes them all — a second tap, where
    /// a lone button under the thumb used to ask first. It is the one
    /// destructive control on the page, so it is drawn as one: the standard
    /// trash, in red, rather than a blue cross that read as "dismiss".
    ///
    /// The plus opens the default folder in a new tab, which is what a new tab
    /// is; the sidebar's destinations are one long press away for when the
    /// answer is somewhere else. A menu on the tap made the common case — a
    /// tab at the folder the app already opens at — a two-step question.
    private func buildBars() {
        let closeAll = UIAction(title: String(localized: "Close All"), attributes: .destructive) { [weak self] _ in
            self?.shell?.closeAllTabs()
        }
        let closeAllButton = UIBarButtonItem(image: UIImage(systemName: "trash"), menu: UIMenu(children: [closeAll]))
        closeAllButton.tintColor = .systemRed
        closeAllButton.accessibilityLabel = String(localized: "Close All")
        closeAllButton.title = String(localized: "Close All")
        navigationItem.leftBarButtonItem = closeAllButton
        let newTab = UIBarButtonItem(
            image: UIImage(systemName: "plus"),
            primaryAction: UIAction { [weak self] _ in
                self?.shell?.openInNewTab(AppPreferences.shared.launchDirectory)
            },
            menu: UIMenu(children: [
                UIDeferredMenuElement.uncached { [weak self] complete in complete(self?.newTabMenuElements() ?? []) },
            ]),
        )
        newTab.accessibilityLabel = String(localized: "New Tab")
        newTab.title = String(localized: "New Tab")
        navigationItem.rightBarButtonItem = newTab
    }

    private func newTabMenuElements() -> [UIMenuElement] {
        let destinations = FilaMenu.sidebar(attributes: store.isFull ? .disabled : []) { [weak self] path in
            self?.shell?.openInNewTab(path)
        } openLocation: { [weak self] location in
            self?.shell?.openInNewTab(location: location)
        } openFiles: { [weak self] id in
            self?.shell?.openFilesFavorite(id, asNewTab: true)
        }
        let path = UIAction(title: String(localized: "Go to Path…")) { [weak self] _ in
            guard let self else { return }
            promptForPath(initial: AppPreferences.shared.launchDirectory) { path in
                self.shell?.openInNewTab(path)
            }
        }
        return destinations + FilaMenu.groups([path])
    }

    private static let thumbnailAspect: CGFloat = 0.85
    static let cardCornerRadius = FilaUI.Spacing.large

    func zoom(
        id: UUID, navigation: UINavigationController, in container: UIView, opening: Bool,
    ) -> UIViewPropertyAnimator? {
        let page = navigation.view.convert(navigation.view.bounds, to: container)
        guard !page.isEmpty, let index = dataSource.indexPath(for: id),
              let attributes = collectionView.layoutAttributesForItem(at: index) else { return nil }
        if opening, !collectionView.bounds.inset(by: collectionView.adjustedContentInset).contains(attributes.frame) {
            collectionView.scrollToItem(at: index, at: .centeredVertically, animated: false)
            collectionView.layoutIfNeeded()
        }
        guard let cell = collectionView.cellForItem(at: index) as? TabCardCell,
              let snapshot = cell.card.snapshot,
              abs(snapshot.view.bounds.width - page.width) < 1, abs(snapshot.view.bounds.height - page.height) < 1 else { return nil }
        cell.contentView.layoutIfNeeded()
        let card = cell.card
        let thumbnail = card.convert(card.bounds, to: container)
        guard !thumbnail.isEmpty else { return nil }
        if !opening {
            guard let destination = TabPageSnapshot(navigation: navigation, afterScreenUpdates: true) else { return nil }
            card.snapshot = destination
        }

        let corners = UIView()
        corners.backgroundColor = .white
        corners.layer.cornerCurve = .continuous
        corners.layer.cornerRadius = Self.cardCornerRadius
        card.layer.cornerRadius = 0
        card.mask = corners
        card.isZooming = true
        container.addSubview(card)
        card.returningNavigation = opening ? nil : navigation
        card.isUserInteractionEnabled = !opening
        collectionView.isUserInteractionEnabled = false

        func layout(inGrid: Bool) {
            let frame = inGrid ? thumbnail : page
            let scale = frame.width / thumbnail.width
            card.bounds = CGRect(x: 0, y: 0, width: thumbnail.width, height: frame.height / scale)
            card.center = CGPoint(x: frame.midX, y: frame.midY)
            card.transform = CGAffineTransform(scaleX: scale, y: scale)
            card.layoutWindow(expanded: !inGrid)
            corners.bounds = card.bounds
            corners.center = CGPoint(x: card.bounds.midX, y: card.bounds.midY)
            collectionView.transform = inGrid ? .identity : CGAffineTransform(scaleX: 0.88, y: 0.88)
        }

        let fullSize = page.size.applying(CGAffineTransform(scaleX: thumbnail.width / page.width, y: thumbnail.width / page.width))
        let edgeToEdge = CGAffineTransform(scaleX: 1 + 2 * Self.cardCornerRadius / fullSize.width,
                                           y: 1 + 2 * Self.cardCornerRadius / fullSize.height)
        layout(inGrid: !opening)
        corners.transform = opening ? edgeToEdge : .identity
        let animator = UIViewPropertyAnimator(duration: 0.38, dampingRatio: 1)
        animator.addAnimations {
            layout(inGrid: opening)
            UIView.animateKeyframes(withDuration: 0.38, delay: 0) {
                UIView.addKeyframe(withRelativeStartTime: opening ? 0 : 0.78, relativeDuration: 0.22) {
                    corners.transform = opening ? .identity : edgeToEdge
                }
            }
        }
        animator.addCompletion { _ in
            card.mask = nil
            card.returningNavigation = nil
            if !opening { card.snapshot = snapshot }
            self.collectionView.transform = .identity
            self.collectionView.isUserInteractionEnabled = true
            cell.installCard()
        }
        return animator
    }

    func prepare(deferring id: UUID?) {
        loadViewIfNeeded()
        deferred = id
        apply(animated: false)
        for case let cell as TabCardCell in collectionView.visibleCells {
            guard let index = collectionView.indexPath(for: cell), let id = dataSource.itemIdentifier(for: index) else { continue }
            configure(cell, for: id)
        }
    }

    @objc private func tabsChanged() {
        guard content?.isShowingOverview == true else { return }
        apply(animated: true)
    }

    /// Lets the deferred tab into the grid, arriving like any other new card.
    func revealDeferred() {
        deferred = nil
        apply(animated: true)
    }

    /// A card arrives or leaves the way a SwiftUI `.scale(0.95)` combined with
    /// opacity and blur would: the layout scales and fades it, the cell blurs.
    private func apply(animated: Bool) {
        var snapshot = NSDiffableDataSourceSnapshot<Int, UUID>()
        snapshot.appendSections([0])
        snapshot.appendItems(store.tabs.map(\.id).filter { $0 != deferred })
        let existing = Set(dataSource.snapshot().itemIdentifiers)
        let arriving = Set(snapshot.itemIdentifiers)
        // Structural changes leave surviving thumbnails untouched. Only the
        // selection border can change while this overview stays on screen.
        let current = currentTabID
        for cell in collectionView.visibleCells {
            guard let indexPath = collectionView.indexPath(for: cell),
                  let id = dataSource.itemIdentifier(for: indexPath), arriving.contains(id) else { continue }
            (cell as? TabCardCell)?.setCurrent(id == current)
        }
        if animated, !UIAccessibility.isReduceMotionEnabled {
            entering.formUnion(arriving.subtracting(existing))
            for id in existing.subtracting(arriving) {
                guard let indexPath = dataSource.indexPath(for: id) else { continue }
                (collectionView.cellForItem(at: indexPath) as? TabCardCell)?.veil(true)
            }
        }
        if snapshot.itemIdentifiers != dataSource.snapshot().itemIdentifiers || dataSource.snapshot().numberOfSections == 0 {
            dataSource.apply(snapshot, animatingDifferences: animated)
        }
    }

    @objc private func reorder(_ gesture: UILongPressGestureRecognizer) {
        let finger = gesture.location(in: collectionView)
        switch gesture.state {
        case .began:
            guard let indexPath = collectionView.indexPathForItem(at: finger),
                  let center = collectionView.layoutAttributesForItem(at: indexPath)?.center,
                  collectionView.beginInteractiveMovementForItem(at: indexPath) else { return }
            reorderGrabOffset = CGPoint(x: center.x - finger.x, y: center.y - finger.y)
        case .changed:
            guard let offset = reorderGrabOffset else { return }
            collectionView.updateInteractiveMovementTargetPosition(CGPoint(x: finger.x + offset.x, y: finger.y + offset.y))
        case .ended:
            guard reorderGrabOffset != nil else { return }
            reorderGrabOffset = nil
            collectionView.endInteractiveMovement()
        case .cancelled, .failed:
            guard reorderGrabOffset != nil else { return }
            reorderGrabOffset = nil
            collectionView.cancelInteractiveMovement()
        default:
            break
        }
    }
}

extension TabSwitcherViewController: UICollectionViewDelegate {
    func collectionView(_: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        guard let id = dataSource.itemIdentifier(for: indexPath) else { return }
        shell?.selectTab(id)
    }

    func collectionView(_: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        guard let id = dataSource.itemIdentifier(for: indexPath), entering.remove(id) != nil else { return }
        (cell as? TabCardCell)?.veil(false)
    }
}

/// Inserted cards scale up from 0.95 as they fade in; removed ones shrink and
/// fade out. Moves keep the layout's own slide, which is what a reorder wants.
private final class TabGridLayout: UICollectionViewCompositionalLayout {
    private var inserted: Set<IndexPath> = []
    private var deleted: Set<IndexPath> = []

    override func prepare(forCollectionViewUpdates updateItems: [UICollectionViewUpdateItem]) {
        super.prepare(forCollectionViewUpdates: updateItems)
        for update in updateItems {
            switch update.updateAction {
            case .insert: update.indexPathAfterUpdate.map { _ = inserted.insert($0) }
            case .delete: update.indexPathBeforeUpdate.map { _ = deleted.insert($0) }
            default: break
            }
        }
    }

    override func finalizeCollectionViewUpdates() {
        super.finalizeCollectionViewUpdates()
        inserted = []
        deleted = []
    }

    override func initialLayoutAttributesForAppearingItem(
        at itemIndexPath: IndexPath,
    ) -> UICollectionViewLayoutAttributes? {
        let attributes = super.initialLayoutAttributesForAppearingItem(at: itemIndexPath)
        if inserted.contains(itemIndexPath) {
            Self.recede(attributes)
        }
        return attributes
    }

    override func finalLayoutAttributesForDisappearingItem(
        at itemIndexPath: IndexPath,
    ) -> UICollectionViewLayoutAttributes? {
        let attributes = super.finalLayoutAttributesForDisappearingItem(at: itemIndexPath)
        if deleted.contains(itemIndexPath) {
            Self.recede(attributes)
        }
        return attributes
    }

    private static func recede(_ attributes: UICollectionViewLayoutAttributes?) {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        attributes?.transform = CGAffineTransform(scaleX: 0.95, y: 0.95)
        attributes?.alpha = 0
    }
}

private final class TabCardView: UIView {
    var isZooming = false
    let closeButton = UIButton(type: .system)
    weak var returningNavigation: UINavigationController?
    private let placeholder = UIStackView()
    private let placeholderTitle = UILabel()
    private let outline = UIView()
    var snapshot: TabPageSnapshot? {
        didSet {
            guard oldValue !== snapshot else { return }
            if oldValue?.view.superview === self { oldValue?.view.removeFromSuperview() }
            if let snapshot { insertSubview(snapshot.view, belowSubview: closeButton) }
            placeholder.isHidden = snapshot != nil
            setNeedsLayout()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        layer.cornerCurve = .continuous
        backgroundColor = .secondarySystemGroupedBackground
        let folder = UIImageView(image: FilePresentation.image(for: .artwork("folder")))
        folder.contentMode = .scaleAspectFit
        folder.snp.makeConstraints { $0.size.equalTo(40) }
        placeholderTitle.font = .preferredFont(forTextStyle: .subheadline)
        placeholderTitle.adjustsFontForContentSizeCategory = true
        placeholderTitle.textColor = .label
        placeholderTitle.textAlignment = .center
        placeholderTitle.lineBreakMode = .byTruncatingTail
        placeholder.axis = .vertical
        placeholder.alignment = .center
        placeholder.spacing = 8
        placeholder.accessibilityElementsHidden = true
        placeholder.isUserInteractionEnabled = false
        placeholder.addArrangedSubview(folder)
        placeholder.addArrangedSubview(placeholderTitle)
        placeholderTitle.snp.makeConstraints { $0.width.equalTo(placeholder) }
        addSubview(placeholder)
        placeholder.snp.makeConstraints {
            $0.centerY.equalToSuperview()
            $0.leading.trailing.equalToSuperview().inset(12)
        }
        addSubview(closeButton)
        let inset = FilaUI.minimumTapTarget - 2 * TabSwitcherViewController.cardCornerRadius
        var close = UIButton.Configuration.plain()
        close.contentInsets = .init(top: 0, leading: inset, bottom: inset, trailing: 0)
        close.image = UIImage(systemName: "xmark.circle.fill")
        close.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 17.5)
            .applying(UIImage.SymbolConfiguration(paletteColors: [.secondaryLabel, .secondarySystemFill]))
        closeButton.configuration = close
        closeButton.accessibilityLabel = String(localized: "Close Tab")
        closeButton.snp.makeConstraints {
            $0.top.trailing.equalToSuperview()
            $0.size.equalTo(FilaUI.minimumTapTarget)
        }
        outline.isUserInteractionEnabled = false
        outline.layer.cornerCurve = .continuous
        addSubview(outline)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if !isZooming { layoutWindow(expanded: false) }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard isZooming else { return super.hitTest(point, with: event) }
        guard let navigation = returningNavigation, !navigation.isToolbarHidden, let toolbar = navigation.toolbar,
              let window, let screen = window.layer.presentation(),
              let preview = snapshot?.view.layer.presentation() else { return nil }
        let visiblePoint = preview.convert(convert(point, to: window), from: screen)
        let target = toolbar.hitTest(convert(point, to: toolbar), with: event)
        guard let target, toolbar.hitTest(toolbar.convert(visiblePoint, from: navigation.view), with: event) === target else { return nil }
        return target
    }

    func layoutWindow(expanded: Bool) {
        guard !bounds.isEmpty else { return }
        if let snapshot {
            let full = snapshot.view.bounds
            let preview = snapshot.previewBounds
            let scale = expanded ? bounds.width / full.width : max(bounds.width / min(440, preview.width), bounds.height / preview.height)
            let x = effectiveUserInterfaceLayoutDirection == .rightToLeft ? preview.maxX - bounds.width / scale : preview.minX
            let origin = expanded ? CGPoint.zero : CGPoint(x: x, y: preview.minY)
            snapshot.view.transform = CGAffineTransform(scaleX: scale, y: scale)
            snapshot.view.center = CGPoint(x: (full.midX - origin.x) * scale, y: (full.midY - origin.y) * scale)
        }
        closeButton.alpha = expanded ? 0 : 1
        outline.layer.cornerRadius = TabSwitcherViewController.cardCornerRadius
        outline.frame = bounds
        outline.alpha = expanded ? 0 : 1
    }

    func setPlaceholderTitle(_ title: String) {
        placeholderTitle.text = FilePresentation.visibleName(title)
    }

    func setBorder(current: Bool) {
        outline.layer.borderWidth = current ? 2 : 1
        outline.layer.borderColor = (current ? tintColor : UIColor.separator).resolvedColor(with: traitCollection).cgColor
    }
}

private final class TabCardCell: UICollectionViewCell {
    let card = TabCardView()
    private var onClose: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        installCard()
        card.closeButton.addTarget(self, action: #selector(close), for: .touchUpInside)
        isAccessibilityElement = true
        accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: String(localized: "Close Tab")) { [weak self] _ in
                self?.onClose?()
                return true
            },
        ]
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard card.superview === contentView, !card.isZooming, card.transform.isIdentity else { return }
        card.frame = contentView.bounds
    }

    func installCard() {
        contentView.addSubview(card)
        card.isZooming = false
        card.transform = .identity
        card.layer.cornerRadius = TabSwitcherViewController.cardCornerRadius
        card.frame = contentView.bounds
        card.isUserInteractionEnabled = true
        card.setNeedsLayout()
        card.layoutIfNeeded()
    }

    func configure(title: String, path: String, snapshot: TabPageSnapshot?, current: Bool, onClose: @escaping () -> Void) {
        card.snapshot = snapshot
        card.setPlaceholderTitle(title)
        self.onClose = onClose
        accessibilityLabel = title + ", " + path
        setCurrent(current)
    }

    func setCurrent(_ current: Bool) {
        accessibilityValue = current ? String(localized: "Current Tab") : nil
        accessibilityTraits = current ? [.button, .selected] : [.button]
        card.setBorder(current: current)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        card.setBorder(current: accessibilityTraits.contains(.selected))
    }

    @objc private func close() {
        onClose?()
    }

    // MARK: - Arrival and departure

    /// The blur half of the card's transition; the layout does scale and fade.
    /// Hidden between transitions so the card costs nothing to draw.
    private lazy var veilView = UIVisualEffectView(effect: nil).then {
        $0.isUserInteractionEnabled = false
        $0.isHidden = true
        contentView.addSubview($0)
        $0.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
    }

    /// `true` blurs a card that is leaving; `false` clears one that has arrived.
    func veil(_ leaving: Bool) {
        let blur = UIBlurEffect(style: .systemThinMaterial)
        veilView.layer.removeAllAnimations()
        veilView.isHidden = false
        veilView.effect = leaving ? nil : blur
        UIView.animate(withDuration: 0.35, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) {
            self.veilView.effect = leaving ? blur : nil
        } completion: { _ in
            if !leaving {
                self.veilView.isHidden = true
            }
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        veilView.layer.removeAllAnimations()
        veilView.effect = nil
        veilView.isHidden = true
    }
}
