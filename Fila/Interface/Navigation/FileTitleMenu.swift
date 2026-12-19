import FilaBackendUI
import SnapKit
import UIKit

extension UINavigationItem {
    var hasFileTitleMenu: Bool {
        if #available(iOS 16.0, *), titleMenuProvider != nil { return true }
        return titleView is FileTitleMenuView || titleView is FolderTitleMenuView
    }

    func setFileTitleMenu(actions: @escaping () -> [UIMenuElement]) {
        if let fileTitle = titleView as? FileTitleMenuView {
            fileTitle.update(title: title ?? "", actions: actions)
            return
        }
        titleView = FileTitleMenuView(title: title ?? "", actions: actions)
    }

    func setFolderTitleMenu(onLongPress: @escaping () -> Void, actions: @escaping () -> [UIMenuElement]) {
        if #available(iOS 16.0, *) {
            titleView = nil
            accessibilityLabel = title
            titleMenuProvider = { _ in
                let children = actions()
                return children.isEmpty ? nil : UIMenu(children: children)
            }
            accessibilityCustomActions = [folderPathAction(onLongPress)]
        } else {
            titleView = FolderTitleMenuView(item: self, onLongPress: onLongPress, actions: actions)
        }
    }

    func clearFileTitleMenu() {
        guard hasFileTitleMenu else { return }
        if #available(iOS 16.0, *), titleMenuProvider != nil {
            titleMenuProvider = nil
            accessibilityLabel = nil
            accessibilityCustomActions = nil
        }
        titleView = nil
    }
}

private func folderPathAction(_ open: @escaping () -> Void) -> UIAccessibilityCustomAction {
    UIAccessibilityCustomAction(name: String(localized: "Go to Path…")) { _ in
        open()
        return true
    }
}

@available(iOS 16.0, *)
final class FolderTitlePathPress: UILongPressGestureRecognizer, UIGestureRecognizerDelegate {
    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        delaysTouchesBegan = true
        delegate = self
    }

    func gestureRecognizer(_: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let bar = view as? UINavigationBar, bar.topItem?.titleMenuProvider != nil else { return false }
        let middle = CGPoint(x: bar.bounds.midX, y: bar.bounds.midY)
        guard let title = control(containing: bar.hitTest(middle, with: nil)) else { return false }
        return control(containing: touch.view) === title
    }

    func gestureRecognizer(_: UIGestureRecognizer, shouldBeRequiredToFailBy _: UIGestureRecognizer) -> Bool { true }

    private func control(containing view: UIView?) -> UIControl? {
        guard let view, !(view is UINavigationBar) else { return nil }
        return view as? UIControl ?? control(containing: view.superview)
    }
}

private final class FolderTitleMenuView: UIStackView {
    private let onLongPress: () -> Void

    init(item: UINavigationItem, onLongPress: @escaping () -> Void, actions: @escaping () -> [UIMenuElement]) {
        self.onLongPress = onLongPress
        let title = CenteredNavigationTitleView(item: item)
        let button = UIButton(type: .system)
        super.init(frame: .zero)

        alignment = .center
        spacing = 2
        addArrangedSubview(title)
        addArrangedSubview(button)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        title.isUserInteractionEnabled = true
        title.accessibilityIdentifier = "fila.folderTitle"
        title.accessibilityCustomActions = [folderPathAction(onLongPress)]
        title.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(pressTitle(_:))))

        var configuration = UIButton.Configuration.plain()
        configuration.image = fileTitleIndicator(color: .label)
        configuration.contentInsets = .init(top: 10, leading: 3, bottom: 10, trailing: 3)
        button.configuration = configuration
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.accessibilityLabel = String(localized: "Options")
        button.accessibilityIdentifier = "fila.titleMenu"
        button.menu = UIMenu(children: [UIDeferredMenuElement.uncached { done in done(actions()) }])
        button.showsMenuAsPrimaryAction = true
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) { fatalError("not supported") }

    @objc private func pressTitle(_ press: UILongPressGestureRecognizer) {
        guard press.state == .began else { return }
        onLongPress()
    }
}

private final class FileTitleMenuView: UIView {
    private let button = UIButton(type: .system)
    private var title: String
    private var actions: () -> [UIMenuElement]
    private var horizontalCenter: Constraint?
    private var centerOffset: CGFloat = 0

    init(title: String, actions: @escaping () -> [UIMenuElement]) {
        self.title = title
        self.actions = actions
        super.init(frame: .zero)

        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.accessibilityTraits = [.header, .button]
        button.accessibilityIdentifier = "fila.fileTitleMenu"
        button.showsMenuAsPrimaryAction = true
        button.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in
            done(self?.actions() ?? [])
        }])
        configureButton()
        addSubview(button)
        button.snp.makeConstraints { make in
            make.top.bottom.equalToSuperview()
            make.leading.greaterThanOrEqualToSuperview()
            make.trailing.lessThanOrEqualToSuperview()
            horizontalCenter = make.centerX.equalToSuperview().constraint
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not used") }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.layoutFittingExpandedSize.width, height: FilaUI.minimumTapTarget)
    }

    override var center: CGPoint {
        didSet {
            if center.x != oldValue.x { setNeedsLayout() }
        }
    }

    override func layoutSubviews() {
        if let bar = sequence(first: self as UIView, next: \.superview)
            .compactMap({ $0 as? UINavigationBar }).first
        {
            // 以导航栏中线为基准，两边约束把长标题缩到能居中的宽度。
            let barCenter = convert(CGPoint(x: bar.bounds.midX, y: bar.bounds.midY), from: bar).x
            let offset = bounds.minX < barCenter && barCenter < bounds.maxX ? barCenter - bounds.midX : 0
            if offset != centerOffset {
                centerOffset = offset
                horizontalCenter?.update(offset: offset)
            }
        }
        super.layoutSubviews()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            configureButton()
        }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        button.point(inside: convert(point, to: button), with: event)
    }

    func update(title: String, actions: @escaping () -> [UIMenuElement]) {
        self.actions = actions
        guard title != self.title else { return }
        self.title = title
        configureButton()
    }

    private func configureButton() {
        var configuration = UIButton.Configuration.plain()
        var attributes = AttributeContainer()
        attributes.font = UIFont.preferredFont(forTextStyle: .headline, compatibleWith: traitCollection)
        configuration.attributedTitle = AttributedString(title, attributes: attributes)
        configuration.titleLineBreakMode = .byTruncatingMiddle
        configuration.image = fileTitleIndicator(color: .label)
        configuration.imagePlacement = .trailing
        configuration.imagePadding = 5
        configuration.contentInsets = .zero
        configuration.baseForegroundColor = .label
        button.configuration = configuration
        button.accessibilityLabel = title
    }
}

private func fileTitleIndicator(color: UIColor) -> UIImage? {
    UIImage(
        systemName: "chevron.down.circle.fill",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
            .applying(UIImage.SymbolConfiguration(hierarchicalColor: color.withAlphaComponent(0.55))),
    )
}
