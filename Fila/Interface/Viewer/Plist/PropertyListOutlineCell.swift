import FilaBackendUI
import SnapKit
import Then
import UIKit

final class PropertyListOutlineCell: UITableViewCell {
    private let name = UILabel().then {
        $0.font = .preferredFont(forTextStyle: .body)
        $0.adjustsFontForContentSizeCategory = true
        $0.numberOfLines = 1
        $0.lineBreakMode = .byTruncatingMiddle
    }

    private let context = UILabel().then {
        $0.font = .preferredFont(forTextStyle: .subheadline)
        $0.adjustsFontForContentSizeCategory = true
        $0.textColor = .secondaryLabel
        $0.numberOfLines = 1
        $0.lineBreakMode = .byTruncatingMiddle
    }

    private let disclosure = UIImageView().then {
        $0.tintColor = .secondaryLabel
        $0.contentMode = .center
        $0.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .footnote)
    }

    private let badge = PropertyListTypeBadge()
    private let summary = UILabel().then {
        $0.font = .preferredFont(forTextStyle: .subheadline)
        $0.adjustsFontForContentSizeCategory = true
        $0.textColor = .secondaryLabel
        $0.numberOfLines = 1
        $0.lineBreakMode = .byTruncatingMiddle
        $0.setContentCompressionResistancePriority(UILayoutPriority(751), for: .horizontal)
    }

    private let heading = UIStackView().then {
        $0.axis = .vertical
        $0.spacing = 1
    }

    private lazy var editButton = UIButton(configuration: .plain().with {
        $0.image = UIImage(
            systemName: "chevron.forward",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: FilaUI.Spacing.medium, weight: .semibold),
        )
        $0.baseForegroundColor = .tertiaryLabel
        $0.contentInsets = .zero
    }).then {
        $0.contentHorizontalAlignment = .trailing
        $0.accessibilityLabel = String(localized: "Edit")
        $0.addAction(UIAction { [weak self] _ in self?.onEdit?() }, for: .touchUpInside)
    }

    private var indentation: Constraint?
    private var summaryInset: Constraint?
    private var onEdit: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        [name, context].forEach(heading.addArrangedSubview)
        [heading, badge, summary, disclosure, editButton].forEach(contentView.addSubview)
        heading.snp.makeConstraints { make in
            indentation = make.leading.equalTo(contentView.layoutMarginsGuide).constraint
            make.trailing.lessThanOrEqualTo(summary.snp.leading).offset(-FilaUI.Spacing.small)
            make.top.equalToSuperview().inset(FilaUI.Spacing.compact)
        }
        badge.snp.makeConstraints { make in
            make.leading.equalTo(heading.snp.leading)
            make.trailing.lessThanOrEqualTo(summary.snp.leading).offset(-FilaUI.Spacing.small)
            make.top.equalTo(heading.snp.bottom).offset(1)
            make.bottom.lessThanOrEqualToSuperview().inset(FilaUI.Spacing.compact)
        }
        summary.snp.makeConstraints { make in
            summaryInset = make.trailing.equalTo(contentView.layoutMarginsGuide).constraint
            make.width.lessThanOrEqualTo(contentView.snp.width).multipliedBy(0.36)
            make.centerY.equalToSuperview()
            make.top.greaterThanOrEqualToSuperview().inset(FilaUI.Spacing.compact)
            make.bottom.lessThanOrEqualToSuperview().inset(FilaUI.Spacing.compact)
        }
        disclosure.snp.makeConstraints { make in
            make.trailing.equalTo(heading.snp.leading).offset(-FilaUI.Spacing.compact)
            make.centerY.equalToSuperview()
            make.width.equalTo(FilaUI.Spacing.medium)
        }
        editButton.snp.makeConstraints { make in
            make.trailing.equalTo(contentView.layoutMarginsGuide)
            make.centerY.equalToSuperview()
            make.size.equalTo(FilaUI.minimumTapTarget)
            make.top.greaterThanOrEqualToSuperview()
            make.bottom.lessThanOrEqualToSuperview()
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let isRightToLeft = effectiveUserInterfaceLayoutDirection == .rightToLeft
        summary.textAlignment = isRightToLeft ? .left : .right
        let textFrame = heading.frame
        let insets = isRightToLeft
            ? UIEdgeInsets(top: 0, left: 0, bottom: 0, right: bounds.width - textFrame.maxX)
            : UIEdgeInsets(top: 0, left: textFrame.minX, bottom: 0, right: 0)
        if separatorInset != insets {
            separatorInset = insets
        }
    }

    func configure(for row: PropertyListOutline.Row, expanded: Bool, onEdit: (() -> Void)?) {
        name.text = row.label
        name.accessibilityTraits = row.path.isEmpty ? [.staticText, .header] : .staticText
        context.text = row.context
        context.isHidden = row.context == nil
        let value = row.value.summary
        if let middle = value.index(value.startIndex, offsetBy: 512, limitedBy: value.endIndex), middle != value.endIndex {
            summary.text = "\(value.prefix(256))…\(value.suffix(256))"
        } else {
            summary.text = value
        }
        self.onEdit = onEdit
        editButton.isHidden = onEdit == nil
        editButton.accessibilityIdentifier = "plist.edit." + row.label
        editButton.accessibilityValue = row.label
        summaryInset?.update(inset: onEdit == nil ? 0 : FilaUI.minimumTapTarget / 2 + FilaUI.Spacing.compact)
        badge.configure(for: row.value)
        let depth = CGFloat(min(row.depth, PropertyListOutline.indentLimit))
        let chevronSpace = FilaUI.Spacing.medium + FilaUI.Spacing.compact
        indentation?.update(offset: depth * FilaUI.Spacing.large + chevronSpace)
        configureDisclosure(isContainer: row.value.isContainer, expanded: expanded)
    }

    func configureDisclosure(isContainer: Bool, expanded: Bool) {
        disclosure.isHidden = !isContainer
        disclosure.image = isContainer ? UIImage(systemName: expanded ? "chevron.down" : "chevron.forward") : nil
        accessibilityValue = isContainer ? (expanded ? String(localized: "Expanded") : String(localized: "Collapsed")) : nil
    }
}

private final class PropertyListTypeBadge: UILabel {
    private let padding = UIEdgeInsets(top: 1, left: 5, bottom: 1, right: 5)

    override init(frame: CGRect) {
        super.init(frame: frame)
        font = UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: 12, weight: .semibold))
        adjustsFontForContentSizeCategory = true
        numberOfLines = 1
        lineBreakMode = .byTruncatingMiddle
        setContentHuggingPriority(.defaultHigh, for: .horizontal)
        clipsToBounds = true
        layer.cornerRadius = 5
        layer.cornerCurve = .continuous
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not used") }

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + padding.left + padding.right, height: size.height + padding.top + padding.bottom)
    }

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: padding))
    }

    func configure(for value: PropertyListValue) {
        text = value.typeName
        let palette: (light: UInt32, dark: UInt32)
        switch value {
        case .dictionary: palette = (0x284AA6, 0xA6B9FF)
        case .array: palette = (0x135F6E, 0x8BD5E3)
        case .string: palette = (0x743D9D, 0xD8B7F8)
        case .integer, .real: palette = (0x874918, 0xF2BB8C)
        case .boolean: palette = (0x266643, 0x94D9AD)
        case .date: palette = (0x8C3E63, 0xF3ADC8)
        case .data, .readOnly: palette = (0x515A67, 0xC2CBD8)
        }
        let ink = UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? palette.dark : palette.light
            return UIColor(
                red: CGFloat((rgb >> 16) & 255) / 255,
                green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255,
                alpha: 1,
            )
        }
        textColor = ink
        backgroundColor = UIColor { traits in
            ink.resolvedColor(with: traits).withAlphaComponent(traits.userInterfaceStyle == .dark ? 0.18 : 0.12)
        }
    }
}
