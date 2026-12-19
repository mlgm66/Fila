import CoreText
import FilaFormats
import UIKit

final class FontGlyphView: UIView {
    private let pointSize: CGFloat
    private let textStyle: UIFont.TextStyle
    private let minimumHeight: CGFloat
    private var text = ""
    private var face: FontPreview.Face?
    private var weight: Double?
    private var font: CTFont?
    private var measuredWidth: CGFloat = 0
    private var lines: [CTLine] = []
    private var lineHeight: CGFloat = 0
    private var ascent: CGFloat = 0
    var onActivate: (() -> Void)?

    init(pointSize: CGFloat, textStyle: UIFont.TextStyle, minimumHeight: CGFloat) {
        self.pointSize = pointSize
        self.textStyle = textStyle
        self.minimumHeight = minimumHeight
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = true
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(activated)))
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not used") }

    @discardableResult
    func update(text: String, face: FontPreview.Face, weight: Double?) -> [String] {
        self.text = text
        self.face = face
        self.weight = weight
        accessibilityLabel = text
        resetFont()
        guard let font else { return [] }
        return FontPreview.missingCharacters(text, font: font)
    }

    @objc private func activated() { onActivate?() }

    override func accessibilityActivate() -> Bool {
        guard let onActivate else { return super.accessibilityActivate() }
        onActivate()
        return true
    }

    override var intrinsicContentSize: CGSize {
        .init(width: UIView.noIntrinsicMetric, height: max(minimumHeight, CGFloat(lines.count) * lineHeight))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.width != measuredWidth { measure() }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            resetFont()
        } else if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            setNeedsDisplay()
        }
    }

    private func resetFont() {
        let size = UIFontMetrics(forTextStyle: textStyle).scaledValue(for: pointSize, compatibleWith: traitCollection)
        font = face?.font(size: size, weight: weight)
        measure()
    }

    private func measure() {
        measuredWidth = bounds.width
        guard let font, !text.isEmpty else { return }
        let width = measuredWidth > 0 ? measuredWidth : 320
        let typesetter = CTTypesetterCreateWithAttributedString(FontPreview.attributed(text, font: font))
        let previousHeight = intrinsicContentSize.height
        let size = CTFontGetSize(font)
        ascent = min(size * 1.5, max(size * 0.65, CTFontGetAscent(font)))
        lineHeight = ceil(max(size * 1.06, ascent + min(size * 0.65, max(0, CTFontGetDescent(font)))))
        lines = []
        let source = text as NSString
        var position = 0
        while position < source.length {
            let suggested = CTTypesetterSuggestClusterBreak(typesetter, position, Double(width))
            let length = suggested > 0 ? suggested : source.rangeOfComposedCharacterSequence(at: position).length
            lines.append(CTTypesetterCreateLine(typesetter, CFRange(location: position, length: length)))
            position += length
        }
        if intrinsicContentSize.height != previousHeight { invalidateIntrinsicContentSize() }
        setNeedsDisplay()
    }

    override func draw(_: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), let font else { return }
        let source = text as NSString
        let ink = UIColor.label.resolvedColor(with: traitCollection).cgColor
        let muted = UIColor.secondaryLabel.resolvedColor(with: traitCollection).cgColor
        let size = CTFontGetSize(font)
        context.textMatrix = .identity
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        let top = max(0, (bounds.height - CGFloat(lines.count) * lineHeight) * 0.5)
        for (index, line) in lines.enumerated() {
            let baseline = bounds.height - top - ascent - CGFloat(index) * lineHeight
            var placeholders = IndexSet()
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                let missing = FontPreview.missingGlyphs(in: run, for: font)
                context.setFillColor(ink)
                if missing.isEmpty {
                    context.textPosition = CGPoint(x: 0, y: baseline)
                    CTRunDraw(run, context, CFRange(location: 0, length: 0))
                    continue
                }
                for index in 0 ..< CTRunGetGlyphCount(run) {
                    if !missing.contains(index) {
                        context.textPosition = CGPoint(x: 0, y: baseline)
                        CTRunDraw(run, context, CFRange(location: index, length: 1))
                        continue
                    }
                    var location: CFIndex = 0
                    CTRunGetStringIndices(run, CFRange(location: index, length: 1), &location)
                    guard location >= 0, location < source.length else { continue }
                    let cluster = source.rangeOfComposedCharacterSequence(at: location).location
                    guard !placeholders.contains(cluster) else { continue }
                    placeholders.insert(cluster)
                    var point = CGPoint.zero
                    var advance = CGSize.zero
                    CTRunGetPositions(run, CFRange(location: index, length: 1), &point)
                    CTRunGetAdvances(run, CFRange(location: index, length: 1), &advance)
                    let width = max(3, min(size * 0.55, advance.width * 0.8))
                    let inset = max(0, (advance.width - width) * 0.5)
                    context.setStrokeColor(muted)
                    context.setLineWidth(max(1, size * 0.024))
                    context.stroke(CGRect(x: point.x + inset, y: baseline + size * 0.08, width: width, height: size * 0.58))
                }
            }
        }
    }
}
