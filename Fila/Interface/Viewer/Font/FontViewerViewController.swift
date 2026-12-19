import FilaBackendUI
import FilaClient
import FilaFormats
import SnapKit
import UIKit

final class FontViewerViewController: TabContentViewController, PreviewPreparing, UITextFieldDelegate {
    let opening = PreviewOpening()
    private let file: DescriptorFile
    private let name: String
    private var loading: Task<Void, Never>?
    private var preview: FontPreview?
    private var faceIndex = 0
    private var weight: Double?
    private var specimenText = ""

    private let scroll = UIScrollView()
    private let family = UILabel()
    private let summary = UILabel()
    private let specimen = FontGlyphView(pointSize: 108, textStyle: .largeTitle, minimumHeight: 122)
    private let missing = UILabel()
    private let editor = UIStackView()
    private let input = UITextField()
    private let edit = UIButton(type: .system)
    private let faceControls = UIStackView()
    private let faceMenu = UIButton(type: .system)
    private let segments = UISegmentedControl()
    private let axis = UIStackView()
    private let slider = UISlider()
    private let weightValue = UILabel()
    private let minimum = UILabel()
    private let maximum = UILabel()
    private let repertoire = UIStackView()
    private var glyphRows: [(view: FontGlyphView, text: String)] = []

    init(file: DescriptorFile, name: String) {
        self.file = file
        self.name = name
        super.init(nibName: nil, bundle: nil)
        title = name
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { loading?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        view.addSubview(opening.indicator)
        opening.indicator.snp.makeConstraints { $0.center.equalTo(view.safeAreaLayoutGuide) }
        loading = Task { [weak self, file, name] in
            defer { file.close() }
            do {
                let descriptor = try file.duplicate()
                let preview = try await DescriptorIO.blocking { cancelled in
                    let source = try DescriptorFile(descriptor: descriptor)
                    guard !cancelled() else { throw CancellationError() }
                    let data = try source.readAll(limit: PreviewLimits.fileByteCount)
                    return try FontPreview(data: data, name: name, isCancelled: cancelled)
                }
                guard let self, !Task.isCancelled else { return }
                self.preview = preview
                buildPage()
                selectFace(0)
                opening.finish()
            } catch {
                guard let self, !Task.isCancelled else { return }
                let message: String
                if let failure = error as? FormatFailure, failure == .notRecognised {
                    message = String(localized: "This file has no readable font outlines. Open it as hex to inspect its contents.")
                } else {
                    message = FailureMessage.text(for: error)
                }
                let status = StatusView(content: .message(
                    symbol: "exclamationmark.triangle",
                    title: String(localized: "Unable to Display This Font"),
                    detail: message,
                ))
                view.addSubview(status)
                status.snp.makeConstraints { $0.edges.equalTo(self.view.safeAreaLayoutGuide) }
                opening.finish()
            }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateFaceControlLayout()
    }

    private func buildPage() {
        view.addSubview(scroll)
        scroll.keyboardDismissMode = .interactive
        scroll.snp.makeConstraints { make in
            make.top.leading.trailing.equalTo(view.safeAreaLayoutGuide)
            make.bottom.equalTo(view.keyboardLayoutGuide.snp.top)
        }
        configure(family, style: .title1, weight: .bold, heading: true)
        configure(summary, style: .subheadline, color: .secondaryLabel)
        let header = column([family, summary], spacing: 4)
        header.isLayoutMarginsRelativeArrangement = true
        header.directionalLayoutMargins = .init(top: 0, leading: 5, bottom: 0, trailing: 5)

        edit.setTitle(String(localized: "Edit"), for: .normal)
        edit.titleLabel?.adjustsFontForContentSizeCategory = true
        edit.snp.makeConstraints { $0.size.greaterThanOrEqualTo(44) }
        edit.addAction(UIAction { [weak self] _ in self?.beginEditing() }, for: .touchUpInside)
        let heading = row([label(String(localized: "Specimen"), heading: true), edit])
        configure(missing, style: .footnote, color: .secondaryLabel)
        missing.isHidden = true

        editor.axis = .vertical
        editor.spacing = 4
        editor.isHidden = true
        input.borderStyle = .roundedRect
        input.font = .preferredFont(forTextStyle: .body)
        input.adjustsFontForContentSizeCategory = true
        input.placeholder = String(localized: "Enter specimen text")
        input.accessibilityLabel = String(localized: "Enter specimen text")
        input.returnKeyType = .done
        input.clearButtonMode = .whileEditing
        input.autocorrectionType = .no
        input.delegate = self
        input.addAction(UIAction { [weak self] _ in self?.renderSpecimen() }, for: .editingChanged)
        let cancel = editButton(String(localized: "Cancel"), commit: false)
        let done = editButton(String(localized: "Done"), commit: true)
        let buttons = row([UIView(), cancel, done], spacing: 16)
        editor.addArrangedSubview(input)
        editor.addArrangedSubview(buttons)
        specimen.accessibilityTraits = .button
        specimen.onActivate = { [weak self] in self?.beginEditing() }

        faceControls.spacing = 8
        faceControls.alignment = .center
        faceControls.addArrangedSubview(label(String(localized: "Font Style")))
        faceControls.addArrangedSubview(UIView())
        faceControls.addArrangedSubview(segments)
        faceControls.addArrangedSubview(faceMenu)
        faceControls.isHidden = true
        faceMenu.showsMenuAsPrimaryAction = true
        faceMenu.titleLabel?.lineBreakMode = .byTruncatingTail
        faceMenu.titleLabel?.adjustsFontForContentSizeCategory = true
        faceMenu.accessibilityLabel = String(localized: "Font Style")
        faceMenu.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        faceMenu.snp.makeConstraints { $0.height.greaterThanOrEqualTo(44) }
        segments.accessibilityLabel = String(localized: "Font Style")
        segments.snp.makeConstraints { $0.height.greaterThanOrEqualTo(44) }
        segments.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            selectFace(segments.selectedSegmentIndex)
        }, for: .valueChanged)

        axis.axis = .vertical
        axis.addArrangedSubview(row([label(String(localized: "Font Weight")), UIView(), weightValue]))
        axis.addArrangedSubview(row([minimum, slider, maximum]))
        axis.isHidden = true
        configure(weightValue, style: .subheadline, color: view.tintColor)
        for endpoint in [minimum, maximum] { configure(endpoint, style: .caption1, color: .secondaryLabel) }
        slider.accessibilityLabel = String(localized: "Font Weight")
        slider.addAction(UIAction { [weak self] _ in self?.updateWeight() }, for: .valueChanged)
        slider.snp.makeConstraints { $0.height.greaterThanOrEqualTo(44) }

        let faceSection = column([divider(), faceControls], spacing: 4)
        let axisSection = column([divider(), axis], spacing: 10)
        let sampleCard = card([heading, specimen, missing, editor, faceSection, axisSection], spacing: 4)
        let samples = column([label(String(localized: "Characters"), heading: true)], spacing: 0)
        samples.isLayoutMarginsRelativeArrangement = true
        samples.directionalLayoutMargins = .init(top: 0, leading: 5, bottom: 0, trailing: 5)
        repertoire.axis = .vertical
        let characterCard = card([repertoire], spacing: 0)
        let characterSection = column([samples, characterCard], spacing: 8)
        let body = column([header, sampleCard, characterSection], spacing: 16)
        scroll.addSubview(body)
        body.snp.makeConstraints { make in
            make.edges.equalTo(scroll.contentLayoutGuide).inset(16)
            make.width.equalTo(scroll.frameLayoutGuide).offset(-32)
        }
    }

    private func selectFace(_ index: Int) {
        guard let preview, preview.faces.indices.contains(index) else { return }
        faceIndex = index
        let face = preview.faces[index]
        family.text = face.family
        summary.text = preview.kind.rawValue + " · " + face.style
        weight = face.weight?.initial
        axis.isHidden = face.weight == nil
        (axis.superview as? UIStackView)?.isHidden = axis.isHidden
        if let weight = face.weight {
            slider.minimumValue = Float(weight.minimum)
            slider.maximumValue = Float(weight.maximum)
            slider.value = Float(weight.initial)
            minimum.text = number(weight.minimum)
            maximum.text = number(weight.maximum)
            updateWeightLabel(weight.initial)
        }
        faceControls.isHidden = preview.faces.count <= 1
        (faceControls.superview as? UIStackView)?.isHidden = faceControls.isHidden
        if preview.faces.count > 1 {
            let mixedFamilies = Set(preview.faces.map(\.family)).count > 1
            let titles = preview.faces.map { option in mixedFamilies ? option.family + " · " + option.style : option.style }
            if segments.numberOfSegments == 0, preview.faces.count <= 4 {
                for (index, title) in titles.enumerated() {
                    segments.insertSegment(withTitle: title, at: index, animated: false)
                }
            }
            segments.selectedSegmentIndex = preview.faces.count <= 4 ? index : UISegmentedControl.noSegment
            faceMenu.setTitle(titles[index], for: .normal)
            faceMenu.accessibilityValue = titles[index]
            faceMenu.menu = UIMenu(children: titles.enumerated().map { index, title in
                return UIAction(title: title, state: index == faceIndex ? .on : .off) { [weak self] _ in
                    self?.selectFace(index)
                }
            })
        }

        for row in repertoire.arrangedSubviews { row.removeFromSuperview() }
        glyphRows = []
        let groups = [
            (String(localized: "Uppercase Letters"), alphabetLines(face.uppercase)),
            (String(localized: "Lowercase Letters"), alphabetLines(face.lowercase)),
            (String(localized: "Digits"), face.digits),
            (String(localized: "Chinese Characters"), face.chinese),
            (String(localized: "Other Characters"), face.otherCharacters),
        ]
        for (title, text) in groups where !text.isEmpty {
            if !glyphRows.isEmpty { repertoire.addArrangedSubview(divider()) }
            let caption = label(title, style: .footnote, color: .secondaryLabel)
            let glyphs = FontGlyphView(pointSize: 27, textStyle: .body, minimumHeight: 30)
            let group = column([caption, glyphs], spacing: 4)
            group.isLayoutMarginsRelativeArrangement = true
            group.directionalLayoutMargins = .init(top: 8, leading: 0, bottom: 8, trailing: 0)
            repertoire.addArrangedSubview(group)
            glyphRows.append((glyphs, text))
        }
        renderFace()
        updateFaceControlLayout()
    }

    private func updateFaceControlLayout() {
        guard let preview, preview.faces.count > 1 else { return }
        let titleWidth = faceControls.arrangedSubviews.first?.intrinsicContentSize.width ?? 0
        let fits = !traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            && segments.numberOfSegments > 0
            && segments.intrinsicContentSize.width + titleWidth + 24 <= faceControls.bounds.width
        segments.isHidden = !fits
        faceMenu.isHidden = fits
    }

    private func updateWeight() {
        guard let face = preview?.faces[faceIndex], let limits = face.weight else { return }
        let value = min(limits.maximum, max(limits.minimum, Double(slider.value).rounded()))
        weight = value
        updateWeightLabel(value)
        renderFace()
    }

    private func updateWeightLabel(_ value: Double) {
        weightValue.text = number(value)
        slider.accessibilityValue = weightValue.text
    }

    private func number(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0 ... 2)))
    }

    private func alphabetLines(_ text: String) -> String {
        guard text.count > 13 else { return text }
        return String(text.prefix(13)) + "\n" + text.dropFirst(13)
    }

    private func renderFace() {
        guard let face = preview?.faces[faceIndex] else { return }
        renderSpecimen()
        for (view, text) in glyphRows { view.update(text: text, face: face, weight: weight) }
    }

    private func renderSpecimen() {
        guard let face = preview?.faces[faceIndex] else { return }
        let raw = editor.isHidden ? specimenText : (input.text ?? "")
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? face.specimen : raw
        let absent = specimen.update(text: text, face: face, weight: weight)
        missing.text = absent.isEmpty ? nil : String(
            format: String(localized: "Missing characters: %@"), absent.joined(separator: " "),
        )
        missing.isHidden = absent.isEmpty
    }

    private func beginEditing() {
        guard editor.isHidden else { return }
        input.text = specimenText
        editor.isHidden = false
        edit.isEnabled = false
        input.becomeFirstResponder()
    }

    private func endEditing(commit: Bool) {
        if commit { specimenText = input.text ?? "" }
        input.resignFirstResponder()
        editor.isHidden = true
        edit.isEnabled = true
        renderSpecimen()
        if UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .layoutChanged, argument: specimen)
        }
    }

    func textFieldShouldReturn(_: UITextField) -> Bool {
        endEditing(commit: true)
        return false
    }

    func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
        let proposed = (textField.text as NSString? ?? "").replacingCharacters(in: range, with: string)
        return proposed.utf16.count <= 256 && proposed.count <= 80
    }

    private func editButton(_ title: String, commit: Bool) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(title, for: .normal)
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.snp.makeConstraints { $0.height.greaterThanOrEqualTo(44) }
        button.addAction(UIAction { [weak self] _ in self?.endEditing(commit: commit) }, for: .touchUpInside)
        return button
    }

    private func card(_ views: [UIView], spacing: CGFloat) -> UIStackView {
        let view = column(views, spacing: spacing)
        view.backgroundColor = .secondarySystemGroupedBackground
        view.layer.cornerRadius = 14
        view.layer.cornerCurve = .continuous
        view.isLayoutMarginsRelativeArrangement = true
        view.directionalLayoutMargins = .init(top: 4, leading: 17, bottom: 8, trailing: 17)
        return view
    }

    private func row(_ views: [UIView], spacing: CGFloat = 8) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: views)
        stack.alignment = .center
        stack.spacing = spacing
        return stack
    }

    private func column(_ views: [UIView], spacing: CGFloat) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: views)
        stack.axis = .vertical
        stack.spacing = spacing
        return stack
    }

    private func divider() -> UIView {
        let line = UIView()
        line.backgroundColor = .separator
        line.snp.makeConstraints { $0.height.equalTo(1 / traitCollection.displayScale) }
        return line
    }

    private func label(_ text: String, style: UIFont.TextStyle = .body, color: UIColor = .label, heading: Bool = false) -> UILabel {
        let label = UILabel()
        configure(label, style: style, color: color, weight: heading ? .semibold : .regular, heading: heading)
        label.text = text
        return label
    }

    private func configure(
        _ label: UILabel, style: UIFont.TextStyle, color: UIColor = .label, weight: UIFont.Weight = .regular, heading: Bool = false,
    ) {
        let size = UIFont.preferredFont(forTextStyle: style, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)).pointSize
        label.font = UIFontMetrics(forTextStyle: style).scaledFont(for: .systemFont(ofSize: size, weight: weight))
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.textColor = color
        if heading { label.accessibilityTraits.insert(.header) }
    }
}
