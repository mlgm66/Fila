import UIKit

final class CenteredNavigationTitleView: UILabel {
    private var titleObservation: NSKeyValueObservation?

    init(item: UINavigationItem, bar: UINavigationBar? = nil) {
        super.init(frame: .zero)

        font = bar.map(Self.font(in:)) ?? .preferredFont(forTextStyle: .headline)
        adjustsFontForContentSizeCategory = true
        textColor = bar?.standardAppearance.titleTextAttributes[.foregroundColor] as? UIColor ?? .label
        textAlignment = .center
        numberOfLines = 1
        lineBreakMode = .byTruncatingMiddle
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        accessibilityTraits = .header

        titleObservation = item.observe(\.title, options: [.initial, .new]) { [weak self] item, _ in
            guard let self else { return }
            text = item.title
            accessibilityLabel = item.title
            isAccessibilityElement = item.title?.isEmpty == false
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not used") }

    static func font(in bar: UINavigationBar) -> UIFont {
        bar.standardAppearance.titleTextAttributes[.font] as? UIFont
            ?? UIFont.preferredFont(forTextStyle: .headline, compatibleWith: bar.traitCollection)
    }
}
