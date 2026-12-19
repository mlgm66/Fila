import AlertController
import FilaBackendUI
import SnapKit
import UIKit

final class FilaCardButtons: UIStackView {
    private var entries: [(button: UIButton, title: String, role: FilaAlertButtonRole)] = []

    init() {
        super.init(frame: .zero)
        axis = .vertical
        spacing = 8
        distribution = .fillEqually
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @discardableResult
    func add(_ title: String, role: FilaAlertButtonRole, perform: @escaping () -> Void) -> UIButton {
        let button = UIButton()
        let colors = role.colors
        var configuration: UIButton.Configuration
        if #available(iOS 26.0, *) {
            configuration = role == .cancel ? .glass() : .prominentGlass()
            if role != .cancel { configuration.baseBackgroundColor = colors.fill }
        } else {
            configuration = .plain()
            configuration.background.backgroundColor = colors.fill
            configuration.background.cornerRadius = 12
            configuration.cornerStyle = .fixed
        }
        configuration.title = title
        configuration.titleAlignment = .center
        configuration.titleLineBreakMode = .byWordWrapping
        configuration.baseForegroundColor = colors.text
        configuration.contentInsets = .init(top: 8, leading: 12, bottom: 8, trailing: 12)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { [weak button] attributes in
            var attributes = attributes
            attributes.font = Self.font(for: button?.traitCollection ?? UITraitCollection.current)
            return attributes
        }
        button.configuration = configuration
        button.configurationUpdateHandler = { $0.alpha = $0.isEnabled ? 1 : 0.45 }
        button.titleLabel?.numberOfLines = 0
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.snp.makeConstraints { $0.height.greaterThanOrEqualTo(44) }
        button.addAction(UIAction { _ in perform() }, for: .touchUpInside)
        entries.append((button, title, role))
        addArrangedSubview(button)
        return button
    }

    override func layoutSubviews() {
        let visible = entries.filter { !$0.button.isHidden }
        let font = Self.font(for: traitCollection)
        let buttonWidth = (bounds.width - spacing) / 2
        let horizontal = visible.count == 2
            && !traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            && visible.allSatisfy { ($0.title as NSString).size(withAttributes: [.font: font]).width + 24 <= buttonWidth }
        let order = entries.filter { horizontal == ($0.role == .cancel) }
            + entries.filter { horizontal != ($0.role == .cancel) }
        if (axis == .horizontal) != horizontal || arrangedSubviews != order.map(\.button) {
            axis = horizontal ? .horizontal : .vertical
            arrangedSubviews.forEach(removeArrangedSubview)
            order.forEach { addArrangedSubview($0.button) }
        }
        super.layoutSubviews()
    }

    private static func font(for traits: UITraitCollection) -> UIFont {
        UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 17, weight: .semibold), compatibleWith: traits)
    }
}

@MainActor
final class FilaAlertActions {
    fileprivate var actions: [(String, FilaAlertButtonRole, () -> Void)] = []
    fileprivate weak var alert: AlertViewController?
    fileprivate var escapes = false
    fileprivate var prepareButton: ((FilaAlertButtonRole, UIButton) -> Void)?
    private var disposed = false

    func addAction(title: String.LocalizationValue, role: FilaAlertButtonRole, _ perform: @escaping () -> Void) {
        actions.append((String(localized: title), role, perform))
    }

    func allowSimpleDispose() { escapes = true }

    func dispose(_ after: (() -> Void)? = nil) {
        guard !disposed, let alert else { return }
        disposed = true
        alert.dismiss(animated: true, completion: after)
    }
}

final class FilaAlertViewController: AlertViewController {
    convenience init(
        title: String.LocalizationValue,
        message: String.LocalizationValue? = nil,
        _ configure: (FilaAlertActions) -> Void,
    ) {
        self.init(title: title, message: message, inputs: [], selectsText: false, configure)
    }

    private convenience init(
        title: String.LocalizationValue,
        message: String.LocalizationValue?,
        inputs: [UIView],
        selectsText: Bool,
        validation: UILabel? = nil,
        _ configure: (FilaAlertActions) -> Void,
    ) {
        let context = FilaAlertActions()
        configure(context)
        self.init(contentViewController: FilaAlertContent(
            title: String(localized: title), message: message.map { String(localized: $0) } ?? "",
            inputs: inputs, selectsText: selectsText, validation: validation, actions: context.actions,
            prepareButton: context.prepareButton,
        ))
        context.actions.removeAll()
        context.prepareButton = nil
        context.alert = self
        shouldDismissWhenEscapeKeyPressed = context.escapes
    }

    static func discardChanges(onDiscard: @escaping () -> Void) -> FilaAlertViewController {
        FilaAlertViewController(
            title: String.LocalizationValue("Unsaved Changes"),
            message: String.LocalizationValue("Leaving now discards your changes. The file on disk is unchanged."),
        ) { context in
            context.addAction(title: String.LocalizationValue("Cancel"), role: .cancel) {
                context.dispose()
            }
            context.addAction(title: String.LocalizationValue("Discard"), role: .normal) {
                context.dispose { onDiscard() }
            }
        }
    }

    static func input(
        title: String.LocalizationValue,
        message: String.LocalizationValue? = nil,
        placeholder: String.LocalizationValue,
        text: String,
        doneButtonText: String.LocalizationValue,
        selectsText: Bool = false,
        onConfirm: @escaping (String) -> Void,
    ) -> FilaAlertViewController {
        let field = FilaCardTextField()
        field.placeholder = String(localized: placeholder)
        field.text = text
        return FilaAlertViewController(title: title, message: message, inputs: [field], selectsText: selectsText) { context in
            context.allowSimpleDispose()
            let submit = { [weak field] in
                guard let text = field?.text else { return }
                context.dispose { onConfirm(text) }
            }
            field.submit = submit
            context.addAction(title: String.LocalizationValue("Cancel"), role: .cancel) { context.dispose() }
            context.addAction(title: doneButtonText, role: .normal, submit)
        }
    }

    static func addFavorite(
        path initialPath: String,
        warning: @escaping (String) -> String?,
        confirm: @escaping (String, String) async -> String?,
    ) -> FilaAlertViewController {
        let name = FilaCardTextField()
        name.accessibilityLabel = String(localized: "Name")
        name.placeholder = String(localized: "Use the folder name")
        name.text = favoriteDirectoryName(initialPath)
        let path = FilaCardPathField()
        path.accessibilityLabel = String(localized: "Path")
        path.text = initialPath
        let validation = UILabel()
        validation.textColor = .systemRed
        validation.font = .preferredFont(forTextStyle: .footnote)
        validation.adjustsFontForContentSizeCategory = true
        validation.numberOfLines = 0

        var nameEdited = false
        var submission: Task<Void, Never>?
        weak var addButton: UIButton?
        let showWarning = { [weak validation] (error: String?) in
            validation?.text = error
            validation?.isHidden = error == nil
            addButton?.isEnabled = error == nil && submission == nil
        }
        name.addAction(UIAction { _ in nameEdited = true }, for: .editingChanged)
        path.changed = { [weak name] value in
            if !nameEdited { name?.text = favoriteDirectoryName(value) }
            showWarning(warning(value))
        }
        showWarning(warning(initialPath))

        return FilaAlertViewController(
            title: String.LocalizationValue("Add Personal Favorite"),
            message: nil, inputs: [name, path], selectsText: true, validation: validation,
        ) { context in
            context.prepareButton = { [weak validation] role, button in
                guard role == .normal else { return }
                addButton = button
                button.isEnabled = validation?.isHidden == true
            }
            let submit = { [weak name, weak path] in
                guard submission == nil, addButton?.isEnabled == true, let path else { return }
                let enteredPath = path.text ?? ""
                guard warning(enteredPath) == nil else { return }
                let alias = nameEdited ? name?.text ?? "" : ""
                addButton?.isEnabled = false
                path.isUserInteractionEnabled = false
                name?.isUserInteractionEnabled = false
                submission = Task { [weak name, weak path] in
                    let error = await confirm(enteredPath, alias)
                    guard !Task.isCancelled else { return }
                    submission = nil
                    if let error {
                        path?.isUserInteractionEnabled = true
                        name?.isUserInteractionEnabled = true
                        showWarning(error)
                        UIAccessibility.post(notification: .announcement, argument: error)
                    } else {
                        context.dispose()
                    }
                }
            }
            name.returnKeyType = .next
            name.submit = { [weak path] in path?.becomeFirstResponder() }
            path.submit = submit
            context.addAction(title: String.LocalizationValue("Cancel"), role: .cancel) {
                submission?.cancel()
                submission = nil
                context.dispose()
            }
            context.addAction(title: String.LocalizationValue("Add"), role: .normal, submit)
        }
    }

    private static func favoriteDirectoryName(_ path: String) -> String {
        let cleaned = path.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned == "/" ? "/" : (cleaned as NSString).lastPathComponent
    }

}

class FilaCardContentViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AlertControllerConfiguration.backgroundColor.withAlphaComponent(0.5)
        let material = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
        material.isUserInteractionEnabled = false
        view.insertSubview(material, at: 0)
        material.snp.makeConstraints { $0.edges.equalToSuperview() }
    }
}

private final class FilaAlertContent: FilaCardContentViewController {
    private let heading: String
    private let message: String
    private let inputs: [UIView]
    private let validation: UILabel?
    private let selectsText: Bool
    private let buttons = FilaCardButtons()

    init(
        title: String, message: String, inputs: [UIView], selectsText: Bool, validation: UILabel?,
        actions: [(String, FilaAlertButtonRole, () -> Void)],
        prepareButton: ((FilaAlertButtonRole, UIButton) -> Void)?,
    ) {
        heading = title
        self.message = message
        self.inputs = inputs
        self.validation = validation
        self.selectsText = selectsText
        super.init(nibName: nil, bundle: nil)
        for (title, role, action) in actions {
            let button = buttons.add(title, role: role, perform: action)
            prepareButton?(role, button)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        let artwork = UIImageView(image: AlertControllerConfiguration.alertImage)
        artwork.contentMode = .scaleAspectFill
        artwork.layer.cornerRadius = 12
        artwork.layer.cornerCurve = .continuous
        artwork.clipsToBounds = true
        artwork.isAccessibilityElement = false
        artwork.snp.makeConstraints { $0.size.equalTo(64) }

        let stack = UIStackView(arrangedSubviews: [artwork])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 16
        if !heading.isEmpty {
            let title = label(heading, style: .body, weight: .semibold)
            title.accessibilityTraits.insert(.header)
            stack.addArrangedSubview(title)
        }
        if !message.isEmpty { stack.addArrangedSubview(label(message, style: .footnote, weight: .regular)) }
        if inputs.count > 1 {
            let fields = UIStackView()
            fields.axis = .vertical
            fields.spacing = 12
            for input in inputs {
                let title = label(input.accessibilityLabel ?? "", style: .footnote, weight: .semibold)
                title.textAlignment = .natural
                title.isAccessibilityElement = false
                let row = UIStackView(arrangedSubviews: [title, input])
                row.axis = .vertical
                row.spacing = 6
                fields.addArrangedSubview(row)
            }
            stack.addArrangedSubview(fields)
        } else if let input = inputs.first {
            stack.addArrangedSubview(input)
        }
        if let validation { stack.addArrangedSubview(validation) }
        stack.addArrangedSubview(buttons)
        for child in stack.arrangedSubviews where child !== artwork {
            child.snp.makeConstraints { $0.width.equalTo(stack) }
        }

        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .none
        view.addSubview(scroll)
        scroll.snp.makeConstraints { $0.edges.equalToSuperview() }
        scroll.addSubview(stack)
        stack.snp.makeConstraints {
            $0.edges.equalTo(scroll.contentLayoutGuide).inset(16)
            $0.width.equalTo(scroll.frameLayoutGuide).offset(-32)
        }
        view.snp.makeConstraints { $0.height.equalTo(stack).offset(32).priority(.high) }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard let input = inputs.first as? FilaCardTextField else { return }
        input.becomeFirstResponder()
        if selectsText {
            input.selectedTextRange = input.textRange(from: input.beginningOfDocument, to: input.endOfDocument)
        }
    }

    private func label(_ text: String, style: UIFont.TextStyle, weight: UIFont.Weight) -> UILabel {
        let label = UILabel()
        label.text = text
        label.textColor = .label
        label.textAlignment = .center
        label.font = UIFontMetrics(forTextStyle: style).scaledFont(for: .systemFont(ofSize: style == .body ? 17 : 13, weight: weight))
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        return label
    }
}

private final class FilaCardTextField: UITextField, UITextFieldDelegate {
    var submit: (() -> Void)?

    init() {
        super.init(frame: .zero)
        delegate = self
        returnKeyType = .done
        font = .preferredFont(forTextStyle: .footnote)
        adjustsFontForContentSizeCategory = true
        backgroundColor = AlertControllerConfiguration.accentColor.withAlphaComponent(0.10)
        layer.cornerRadius = 8
        layer.cornerCurve = .continuous
        snp.makeConstraints { $0.height.greaterThanOrEqualTo(36) }
        leftView = UIView(frame: CGRect(x: 0, y: 0, width: 8, height: 1))
        leftViewMode = .always
        clearButtonMode = .whileEditing
        autocapitalizationType = .none
        autocorrectionType = .no
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        spellCheckingType = .no
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        submit?()
        return false
    }

    override var keyCommands: [UIKeyCommand]? {
        (super.keyCommands ?? []) + [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(cancel))]
    }

    @objc private func cancel() {
        var responder = next
        while let current = responder {
            if let alert = current as? AlertViewController {
                alert.escapePressed()
                return
            }
            responder = current.next
        }
    }
}


private final class FilaCardPathField: UITextView, UITextViewDelegate {
    var changed: ((String) -> Void)?
    var submit: (() -> Void)?

    init() {
        super.init(frame: .zero, textContainer: nil)
        delegate = self
        returnKeyType = .done
        font = .preferredFont(forTextStyle: .footnote)
        adjustsFontForContentSizeCategory = true
        backgroundColor = AlertControllerConfiguration.accentColor.withAlphaComponent(0.10)
        layer.cornerRadius = 8
        layer.cornerCurve = .continuous
        textContainer.lineBreakMode = .byCharWrapping
        textContainerInset = .init(top: 8, left: 4, bottom: 8, right: 4)
        autocapitalizationType = .none
        autocorrectionType = .no
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        spellCheckingType = .no
        snp.makeConstraints { $0.height.equalTo(58) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func textViewDidChange(_ textView: UITextView) { changed?(textView.text) }

    func textView(_: UITextView, shouldChangeTextIn _: NSRange, replacementText text: String) -> Bool {
        if text == "\n" {
            submit?()
            return false
        }
        return true
    }
}
