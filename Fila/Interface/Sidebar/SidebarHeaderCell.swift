import SnapKit
import UIKit

final class SidebarHeaderCell: UICollectionViewListCell {
    private let disclosure = UIButton(type: .system)
    private let arrow = UIImageView(image: UIImage(
        systemName: "chevron.forward", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold),
    ))
    private var toggle: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        disclosure.frame.size = CGSize(width: 44, height: 44)
        arrow.contentMode = .center
        disclosure.addSubview(arrow)
        arrow.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.size.equalTo(16)
        }
        disclosure.addAction(UIAction { [weak self] _ in self?.toggle?() }, for: .primaryActionTriggered)
        accessories = [.customView(configuration: .init(
            customView: disclosure, placement: .trailing(), reservedLayoutWidth: .custom(16), maintainsFixedSize: true,
        ))]
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("not supported")
    }

    func configureDisclosure(title: String, expanded: Bool, toggle: @escaping () -> Void) {
        self.toggle = toggle
        disclosure.accessibilityLabel = title
        setExpanded(expanded, animated: false)
    }

    func setExpanded(_ expanded: Bool, animated: Bool) {
        disclosure.accessibilityValue = expanded ? String(localized: "Expanded") : String(localized: "Collapsed")
        let direction: CGFloat = effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
        let transform = expanded ? CGAffineTransform(rotationAngle: direction * .pi / 2) : .identity
        guard arrow.transform != transform else { return }
        if animated {
            UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.arrow.transform = transform
            }
        } else {
            arrow.transform = transform
        }
    }
}
