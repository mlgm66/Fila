import FilaBackendUI
import SnapKit
import UIKit

struct HexGridLayout {
    let width: CGFloat
    let font: UIFont
    let headerFont: UIFont
    let bytesPerRow: Int
    let offsetDigits: Int
    let rowHeight: CGFloat
    let headerHeight: CGFloat
    let characterWidth: CGFloat
    let leading: CGFloat
    let hexStart: CGFloat
    let asciiStart: CGFloat
    let hexStep: CGFloat
    let asciiStep: CGFloat
    let groupGap: CGFloat

    init(width: CGFloat, offsetDigits: Int, traits: UITraitCollection) {
        self.width = width
        self.offsetDigits = offsetDigits
        font = Self.byteFont(for: traits)
        headerFont = UIFontMetrics(forTextStyle: .caption2).scaledFont(
            for: .monospacedSystemFont(ofSize: 10, weight: .semibold), compatibleWith: traits,
        )
        rowHeight = max(30, ceil(font.lineHeight) + 12)
        headerHeight = max(32, ceil(headerFont.lineHeight) + 12)
        characterWidth = ("0" as NSString).size(withAttributes: [.font: font]).width
        asciiStep = ceil(characterWidth + 1)

        let inset = FilaUI.Spacing.medium
        let offsetWidth = ceil(CGFloat(offsetDigits) * characterWidth) + 12
        let asciiGap: CGFloat = 12
        let available = width - 2 * inset - offsetWidth - asciiGap
        let minimumStep = ceil(characterWidth * 2) + 4
        let stride = minimumStep + asciiStep
        bytesPerRow = [16, 8, 4, 2].first { count in
            CGFloat(count) * stride + (count >= 8 ? 6 : 0) <= available
        } ?? 1
        groupGap = bytesPerRow >= 8 ? 6 : 0
        let columns = CGFloat(bytesPerRow)
        hexStep = max(minimumStep, min(minimumStep + 12, (available - groupGap) / columns - asciiStep))
        let gridWidth = offsetWidth + columns * (hexStep + asciiStep) + groupGap + asciiGap
        leading = max(inset, (width - gridWidth) / 2)
        hexStart = leading + offsetWidth
        asciiStart = hexStart + columns * hexStep + groupGap + asciiGap
    }

    static func byteFont(for traits: UITraitCollection) -> UIFont {
        UIFontMetrics(forTextStyle: .body).scaledFont(
            for: .monospacedSystemFont(ofSize: 13, weight: .regular), compatibleWith: traits,
        )
    }

    func rect(for column: Int, ascii: Bool, height: CGFloat) -> CGRect {
        let step = ascii ? asciiStep : hexStep
        let gap = !ascii && column >= bytesPerRow / 2 ? groupGap : 0
        let x = (ascii ? asciiStart : hexStart) + CGFloat(column) * step + gap
        return CGRect(x: x, y: 0, width: step, height: height)
    }
}

final class HexGridView: UIView {
    var grid: HexGridLayout? {
        didSet {
            byteElements = nil
            setNeedsDisplay()
        }
    }
    var row: Row? {
        didSet {
            byteElements = nil
            setNeedsDisplay()
        }
    }
    var selectByte: ((Int64) -> Void)?
    private var byteElements: [UIAccessibilityElement]?

    struct Row {
        let offset: Int64
        let bytes: [UInt8]
        let selected: Int?
        let edited: Set<Int>
        let isStriped: Bool
    }

    static func address(_ offset: Int64, digits: Int = 8) -> String {
        String(format: "%0*llX", Int32(digits), offset)
    }

    static func hex(_ byte: UInt8) -> String {
        String(format: "%02X", byte)
    }

    private static func ascii(_ byte: UInt8) -> String {
        byte >= 0x20 && byte < 0x7F ? String(UnicodeScalar(byte)) : "·"
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        setNeedsDisplay()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let grid, let context = UIGraphicsGetCurrentContext() else { return }
        let height = bounds.height
        let pixel = 1 / max(1, traitCollection.displayScale)
        let surface = row?.isStriped == true ? UIColor.secondarySystemBackground : UIColor.systemBackground
        (row == nil ? UIColor.secondarySystemBackground : surface).setFill()
        context.fill(bounds)
        UIColor.separator.withAlphaComponent(0.45).setFill()
        context.fill(CGRect(x: grid.hexStart - 6, y: 0, width: pixel, height: height))
        context.fill(CGRect(x: grid.asciiStart - 6, y: 0, width: pixel, height: height))

        let offsetRect = CGRect(x: grid.leading, y: 0, width: grid.hexStart - grid.leading - 8, height: height)
        guard let row else {
            text(String(localized: "Offset"), in: offsetRect, font: grid.headerFont, color: .secondaryLabel, centered: false)
            for column in 0 ..< grid.bytesPerRow {
                text(
                    Self.hex(UInt8(column)), in: grid.rect(for: column, ascii: false, height: height),
                    font: grid.headerFont, color: .secondaryLabel, centered: true,
                )
            }
            let asciiRect = CGRect(x: grid.asciiStart, y: 0, width: grid.asciiStep * CGFloat(grid.bytesPerRow), height: height)
            text("ASCII", in: asciiRect, font: grid.headerFont, color: .secondaryLabel, centered: false)
            UIColor.separator.setFill()
            context.fill(CGRect(x: 0, y: height - pixel, width: bounds.width, height: pixel))
            return
        }

        if row.selected != nil {
            tintColor.withAlphaComponent(0.06).setFill()
            context.fill(bounds)
        }
        text(Self.address(row.offset, digits: grid.offsetDigits), in: offsetRect, font: grid.font,
             color: row.selected == nil ? .secondaryLabel : tintColor, centered: false)
        for (column, byte) in row.bytes.enumerated() {
            let hexRect = grid.rect(for: column, ascii: false, height: height)
            let asciiRect = grid.rect(for: column, ascii: true, height: height)
            let selected = row.selected == column
            let edited = row.edited.contains(column)
            if selected || edited {
                marker(in: hexRect.insetBy(dx: 1, dy: 3), selected: selected, edited: edited, pixel: pixel)
                marker(in: asciiRect.insetBy(dx: 0, dy: 3), selected: selected, edited: edited, pixel: pixel)
            }
            text(Self.hex(byte), in: hexRect, font: grid.font, color: selected ? tintColor : .label, centered: true)
            let asciiColor: UIColor = byte >= 0x20 && byte < 0x7F ? .label : .tertiaryLabel
            text(Self.ascii(byte), in: asciiRect, font: grid.font, color: selected ? tintColor : asciiColor, centered: true)
        }
    }

    private func marker(in rect: CGRect, selected: Bool, edited: Bool, pixel: CGFloat) {
        let path = UIBezierPath(roundedRect: rect, cornerRadius: 4)
        (selected ? tintColor.withAlphaComponent(0.17) : UIColor.systemOrange.withAlphaComponent(0.20)).setFill()
        path.fill()
        if selected {
            tintColor.setStroke()
            path.lineWidth = pixel
            path.stroke()
        }
        if edited {
            UIColor.systemOrange.setFill()
            UIRectFill(CGRect(x: rect.minX + 2, y: rect.maxY - 3, width: rect.width - 4, height: 1))
        }
    }

    private func text(_ value: String, in rect: CGRect, font: UIFont, color: UIColor, centered: Bool) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let value = value as NSString
        let width = value.size(withAttributes: attributes).width
        guard width <= rect.width else { return }
        let x = centered ? rect.midX - width / 2 : rect.minX
        value.draw(at: CGPoint(x: x, y: floor(rect.midY - font.lineHeight / 2)), withAttributes: attributes)
    }

    @objc func selectByte(at gesture: UITapGestureRecognizer) {
        guard let grid, let row else { return }
        let point = gesture.location(in: self)
        for column in row.bytes.indices where grid.rect(for: column, ascii: false, height: bounds.height).contains(point)
            || grid.rect(for: column, ascii: true, height: bounds.height).contains(point)
        {
            selectByte?(row.offset + Int64(column))
            return
        }
    }

    override var accessibilityElements: [Any]? {
        get {
            if let byteElements { return byteElements }
            guard let grid, let row else { return nil }
            let elements = row.bytes.enumerated().map { column, byte in
                let offset = row.offset + Int64(column)
                let element = HexByteAccessibilityElement(accessibilityContainer: self)
                element.accessibilityLabel = "0x\(Self.address(offset, digits: grid.offsetDigits)), \(Self.hex(byte))"
                element.accessibilityValue = byte >= 0x20 && byte < 0x7F ? Self.ascii(byte) : nil
                element.accessibilityTraits = row.selected == column ? [.button, .selected] : .button
                element.accessibilityFrameInContainerSpace = grid.rect(for: column, ascii: false, height: grid.rowHeight)
                element.activate = { [weak self] in self?.selectByte?(offset) }
                return element
            }
            byteElements = elements
            return elements
        }
        set { byteElements = newValue as? [UIAccessibilityElement] }
    }
}

private final class HexByteAccessibilityElement: UIAccessibilityElement {
    var activate: (() -> Void)?

    override func accessibilityActivate() -> Bool {
        guard let activate else { return false }
        activate()
        return true
    }
}

final class HexRowCell: UITableViewCell {
    static let identifier = "HexRow"
    let gridView = HexGridView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        isAccessibilityElement = false
        contentView.addSubview(gridView)
        gridView.snp.makeConstraints { make in make.edges.equalToSuperview() }
        gridView.addGestureRecognizer(UITapGestureRecognizer(target: gridView, action: #selector(HexGridView.selectByte(at:))))
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not used") }
}
