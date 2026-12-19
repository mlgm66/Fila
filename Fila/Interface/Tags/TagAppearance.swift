import FilaBackendUI
import FilaProtocol
import SnapKit
import UIKit

extension FileTagColor {
    var title: String {
        switch self {
        case .none: String(localized: "No Color")
        case .gray: String(localized: "Gray")
        case .green: String(localized: "Green")
        case .purple: String(localized: "Purple")
        case .blue: String(localized: "Blue")
        case .yellow: String(localized: "Yellow")
        case .red: String(localized: "Red")
        case .orange: String(localized: "Orange")
        }
    }

    var tint: UIColor {
        switch self {
        case .none: .tertiaryLabel
        case .gray: .systemGray
        case .green: .systemGreen
        case .purple: .systemPurple
        case .blue: .systemBlue
        case .yellow: .systemYellow
        case .red: .systemRed
        case .orange: .systemOrange
        }
    }

    func image(size: CGFloat = 12) -> UIImage? {
        UIImage(systemName: self == .none ? "circle" : "circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: size))?
            .withTintColor(tint, renderingMode: .alwaysOriginal)
    }

    func sidebarImage() -> UIImage {
        let canvas = FilaUI.IconSize.file
        let diameter: CGFloat = 20
        let inset = (canvas - diameter) / 2
        return UIGraphicsImageRenderer(size: .init(width: canvas, height: canvas)).image { _ in
            image(size: diameter)?.draw(in: .init(x: inset, y: inset, width: diameter, height: diameter))
        }
    }
}

final class TagDotsView: UIStackView {
    init(_ values: [FileTagValue]) {
        super.init(frame: .zero)
        alignment = .center
        spacing = 4
        isLayoutMarginsRelativeArrangement = true
        directionalLayoutMargins = .init(top: 0, leading: 8, bottom: 0, trailing: 0)
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        if let image = stackedListTagImage(values.prefix(3)) {
            let dots = UIImageView(image: image)
            addArrangedSubview(dots)
            dots.snp.makeConstraints { $0.size.equalTo(image.size) }
        }
        if values.count > 3 {
            let count = UILabel()
            count.text = "+\(values.count - 3)"
            count.font = .preferredFont(forTextStyle: .caption2)
            count.textColor = .secondaryLabel
            addArrangedSubview(count)
        }
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) { fatalError("not supported") }
}

private func stackedListTagImage(_ tags: ArraySlice<FileTagValue>) -> UIImage? {
    guard !tags.isEmpty else { return nil }
    let diameter: CGFloat = 13
    let step: CGFloat = 8
    let width = diameter + CGFloat(tags.count - 1) * step
    return UIGraphicsImageRenderer(size: .init(width: width, height: diameter)).image { renderer in
        let context = renderer.cgContext
        for (index, tag) in tags.enumerated().reversed() {
            let circle = CGRect(x: CGFloat(index) * step, y: 0, width: diameter, height: diameter)
            if index < tags.count - 1 {
                context.setBlendMode(.clear)
                context.setFillColor(UIColor.black.cgColor)
                context.fillEllipse(in: circle.insetBy(dx: -1.25, dy: -1.25))
                context.setBlendMode(.normal)
            }
            if tag.color == .none {
                context.setStrokeColor(tag.color.tint.cgColor)
                context.setLineWidth(1.5)
                context.strokeEllipse(in: circle.insetBy(dx: 0.75, dy: 0.75))
            } else {
                context.setFillColor(tag.color.tint.cgColor)
                context.fillEllipse(in: circle)
            }
        }
    }.imageFlippedForRightToLeftLayoutDirection()
}

func tagDotsImage(_ values: [FileTagValue]) -> UIImage? {
    guard !values.isEmpty else { return nil }
    let count = min(3, values.count)
    let font = UIFont.preferredFont(forTextStyle: .caption2)
    let overflow = values.count > 3 ? "+\(values.count - 3)" : ""
    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.secondaryLabel]
    let width = CGFloat(count * 7 + 3)
    let height = max(10, font.lineHeight)
    let textWidth = (overflow as NSString).size(withAttributes: attributes).width
    return UIGraphicsImageRenderer(size: .init(width: width + textWidth, height: height)).image { _ in
        for (index, tag) in values.prefix(3).enumerated() {
            tag.color.image(size: 9)?.draw(in: CGRect(x: CGFloat(index * 7), y: (height - 9) / 2, width: 9, height: 9))
        }
        (overflow as NSString).draw(at: CGPoint(x: width, y: 0), withAttributes: attributes)
    }
}
