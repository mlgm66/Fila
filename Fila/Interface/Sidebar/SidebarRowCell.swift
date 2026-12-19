import SnapKit
import UIKit

final class SidebarRowCell: IconRowCell {
    private let leadingControls = UIStackView()
    private let trailingControls = UIStackView()
    private var leadingPosition: Constraint?
    private var trailingPosition: Constraint?
    private var leadingWidth: CGFloat = 0
    private var trailingWidth: CGFloat = 0
    private(set) var reorderGrip: UIView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.clipsToBounds = true
        for controls in [leadingControls, trailingControls] {
            controls.alignment = .center
            controls.spacing = 8
            contentView.addSubview(controls)
        }
        leadingControls.snp.makeConstraints { make in
            make.centerY.equalToSuperview()
            leadingPosition = make.leading.equalToSuperview().constraint
        }
        trailingControls.snp.makeConstraints { make in
            make.centerY.equalToSuperview()
            trailingPosition = make.trailing.equalToSuperview().constraint
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("not supported")
    }

    func configureEditingControls(leading: UIView?, trailing: [UIView], grip: UIView?, presented: Bool) {
        leadingWidth = install(leading.map { [$0] } ?? [], in: leadingControls)
        trailingWidth = install(trailing, in: trailingControls)
        reorderGrip = grip
        setEditingControlsPresented(presented)
    }

    func setEditingControlsPresented(_ presented: Bool) {
        let edgeInset: CGFloat = 16
        leadingPosition?.update(inset: presented ? edgeInset : -leadingWidth)
        trailingPosition?.update(inset: presented ? edgeInset : -trailingWidth)
        setHorizontalContentInsets(
            leading: presented && leadingWidth > 0 ? leadingWidth + 8 : 0,
            trailing: presented && trailingWidth > 0 ? trailingWidth + 6 : 0,
        )
        for controls in [leadingControls, trailingControls] {
            controls.isUserInteractionEnabled = presented
            controls.accessibilityElementsHidden = !presented
        }
    }

    private func install(_ views: [UIView], in stack: UIStackView) -> CGFloat {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var width: CGFloat = 0
        for view in views {
            let size = view.bounds.isEmpty ? view.intrinsicContentSize : view.bounds.size
            stack.addArrangedSubview(view)
            view.snp.makeConstraints { make in
                make.size.equalTo(size)
            }
            width += size.width
        }
        return width + CGFloat(max(0, views.count - 1)) * stack.spacing
    }
}
