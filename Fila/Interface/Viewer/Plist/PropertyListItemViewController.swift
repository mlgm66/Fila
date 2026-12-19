import AlertController
import FilaBackendUI
import SnapKit
import Then
import UIKit

final class PropertyListItemViewController: UITableViewController, UITextFieldDelegate, UITextViewDelegate {
    private enum Section: Int, CaseIterable {
        case name, type, value, delete

        var heading: String? {
            switch self {
            case .name: String(localized: "Name")
            case .type: String(localized: "Type")
            case .value: String(localized: "Value")
            case .delete: nil
            }
        }
    }

    private weak var document: PropertyListEditorViewController?
    private var path: PropertyListOutline.Path
    private var item: PropertyListValue? { document?.value(at: path) }
    private var name: String { path.last.map(PropertyListOutline.label) ?? PropertyListOutline.rootLabel }

    private lazy var nameField = makeField(for: .name)
    private lazy var numberField = makeField(for: .value).then {
        $0.keyboardType = .numbersAndPunctuation
    }
    private lazy var stringField = UITextView().then {
        $0.font = .preferredFont(forTextStyle: .body)
        $0.adjustsFontForContentSizeCategory = true
        $0.backgroundColor = .clear
        $0.textContainerInset = .zero
        $0.textContainer.lineFragmentPadding = 0
        $0.accessibilityLabel = Section.value.heading
        $0.delegate = self
        $0.autocapitalizationType = .none
        $0.autocorrectionType = .no
        $0.spellCheckingType = .no
        $0.smartQuotesType = .no
        $0.smartDashesType = .no
        $0.smartInsertDeleteType = .no
    }
    private lazy var nameCell = inputCell(nameField)
    private lazy var numberCell = inputCell(numberField)
    private lazy var stringCell = inputCell(stringField, minimumHeight: FilaUI.minimumTapTarget + FilaUI.Spacing.large)
    private lazy var addEntryCell = UITableViewCell().then { cell in
        let icon = UIImageView(image: UIImage(systemName: "plus")).then {
            $0.contentMode = .center
            $0.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .body)
        }
        cell.contentView.addSubview(icon)
        icon.snp.makeConstraints { make in
            make.centerX.equalToSuperview()
            make.top.bottom.equalToSuperview().inset(FilaUI.Spacing.compact)
            make.height.greaterThanOrEqualTo(FilaUI.minimumTapTarget - 2 * FilaUI.Spacing.compact)
        }
        cell.isAccessibilityElement = true
        cell.accessibilityLabel = String(localized: "Add Entry")
        cell.accessibilityTraits = .button
    }
    private let typeCell = UITableViewCell()
    private var typeControl: UIButton?

    init(document: PropertyListEditorViewController, path: PropertyListOutline.Path) {
        self.document = document
        self.path = path
        super.init(style: .insetGrouped)
        title = String(localized: "Edit")
        navigationItem.leftBarButtonItem = NavigationBackButton.makeItem { [weak self] in
            self?.goBack()
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.keyboardDismissMode = .onDrag
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "Row")
        discardInput()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if let item, item.isContainer {
            tableView.reloadSections(IndexSet(integer: Section.value.rawValue), with: .none)
        }
    }

    func discardInput() {
        nameField.text = name
        switch item {
        case let .string(text): stringField.text = text
        case .integer, .real: numberField.text = item?.editableText
        default: break
        }
        setPending(false)
    }

    private func setPending(_ pending: Bool) {
        guard navigationItem.hidesBackButton != pending else { return }
        navigationItem.hidesBackButton = pending
        document?.setPendingInput(pending, from: self)
    }

    private var replacementName: String? {
        guard case let .key(current) = path.last, let candidate = nameField.text,
              candidate != current else { return nil }
        return candidate
    }

    private var replacementText: String? {
        let text: String?
        switch item {
        case .string: text = stringField.text
        case .integer, .real: text = numberField.text
        default: return nil
        }
        return text == item?.editableText ? nil : text
    }

    @objc private func inputChanged() {
        setPending(replacementName != nil || replacementText != nil)
    }

    func textViewDidChange(_: UITextView) {
        inputChanged()
    }

    func textFieldShouldReturn(_: UITextField) -> Bool {
        finishInput()
        return false
    }

    @discardableResult
    private func finishInput(leaving: Bool = false) -> Bool {
        guard let document, let item else { return false }
        let name = replacementName
        if let name {
            if name.isEmpty {
                showInputIssue(String(localized: "Enter a key name."), leaving: leaving)
                return false
            }
            if document.value(at: Array(path.dropLast()) + [.key(name)]) != nil {
                showInputIssue(String(localized: "A key with this name already exists. Choose a different name."), leaving: leaving)
                return false
            }
        }

        var value: PropertyListValue?
        if let text = replacementText {
            switch item {
            case .string: value = .string(text)
            case .integer: value = Int64(text).map(PropertyListValue.integer)
            case .real: value = Double(text).flatMap { $0.isFinite ? .real($0) : nil }
            default: break
            }
            guard value != nil else {
                showInputIssue(String(localized: "Enter a valid number for this value."), leaving: leaving)
                return false
            }
        }

        if name != nil || value != nil {
            guard document.updateItem(at: path, name: name, value: value) else { return false }
            if let name { path[path.count - 1] = .key(name) }
            discardInput()
        }
        view.endEditing(true)
        return true
    }

    private func showInputIssue(_ message: String, leaving: Bool) {
        let alert = FilaAlertViewController(
            title: String.LocalizationValue("Unable to Make This Change"), message: .init(message),
        ) { [weak self] context in
            context.addAction(title: String.LocalizationValue("Cancel"), role: .cancel) { context.dispose() }
            if leaving {
                context.addAction(title: String.LocalizationValue("Discard"), role: .normal) {
                    context.dispose {
                        self?.discardInput()
                        self?.pop()
                    }
                }
            }
        }
        present(alert, animated: true)
    }

    private func goBack() {
        guard navigationController?.transitionCoordinator == nil, finishInput(leaving: true) else { return }
        pop()
    }

    private func pop() {
        guard let navigationController, navigationController.topViewController === self else { return }
        navigationController.popViewController(animated: true)
    }

    override func numberOfSections(in _: UITableView) -> Int { Section.allCases.count }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        Section(rawValue: section)?.heading
    }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard let item, let section = Section(rawValue: section) else { return 0 }
        switch section {
        case .name, .type: return 1
        case .value: return item.childCount + 1
        case .delete: return path.isEmpty ? 0 : 1
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let item, let section = Section(rawValue: indexPath.section) else { return UITableViewCell() }
        switch section {
        case .name:
            if case .key = path.last { return nameCell }
            return row(at: indexPath, text: name)
        case .type:
            let choices = document?.editableKinds(isRoot: path.isEmpty) ?? []
            guard choices.count > 1, let kind = PropertyListEntryKind(value: item) else {
                return row(at: indexPath, text: item.typeName)
            }
            typeCell.selectionStyle = .none
            typeControl?.removeFromSuperview()
            let button = typeButton(kind, choices: choices)
            typeControl = button
            typeCell.contentView.addSubview(button)
            button.snp.makeConstraints { make in
                make.edges.equalToSuperview()
                make.height.greaterThanOrEqualTo(FilaUI.minimumTapTarget)
            }
            return typeCell
        case .value:
            return valueRow(item, at: indexPath)
        case .delete:
            let cell = row(at: indexPath, text: String(localized: "Delete"), tint: .systemRed, isAction: true)
            if var content = cell.contentConfiguration as? UIListContentConfiguration {
                content.textProperties.alignment = .center
                cell.contentConfiguration = content
            }
            return cell
        }
    }

    private func valueRow(_ item: PropertyListValue, at indexPath: IndexPath) -> UITableViewCell {
        switch item {
        case .string:
            return stringCell
        case .integer, .real:
            return numberCell
        case let .boolean(flag):
            let cell = row(at: indexPath, text: Section.value.heading)
            cell.accessoryView = UISwitch().then {
                $0.isOn = flag
                $0.accessibilityLabel = Section.value.heading
                $0.addAction(UIAction { [weak self, weak toggle = $0] _ in
                    guard let self, let toggle else { return }
                    let next = toggle.isOn
                    guard finishInput(), document?.updateItem(at: path, name: nil, value: .boolean(next)) == true else {
                        toggle.setOn(!next, animated: true)
                        return
                    }
                }, for: .valueChanged)
            }
            return cell
        case .dictionary, .array:
            if let step = childStep(in: item, at: indexPath.row), let child = item[step] {
                let cell = row(
                    at: indexPath,
                    text: PropertyListOutline.label(for: step),
                    detail: String(child.summary.prefix(128)),
                    isAction: true,
                )
                cell.accessoryType = .disclosureIndicator
                return cell
            }
            return addEntryCell
        default:
            return row(at: indexPath, text: item.summary)
        }
    }

    private func childStep(in item: PropertyListValue, at index: Int) -> PropertyListStep? {
        guard index < item.childCount else { return nil }
        switch item {
        case let .dictionary(pairs): return .key(pairs[index].key)
        case .array: return .index(index)
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let item, let document, let section = Section(rawValue: indexPath.section) else { return }
        switch section {
        case .value where item.isContainer:
            guard finishInput() else { return }
            if let step = childStep(in: item, at: indexPath.row) {
                document.showItem(at: path + [step], from: self)
            } else {
                document.addEntry(at: path, from: self) { [weak self] in
                    self?.tableView.reloadSections(IndexSet(integer: Section.value.rawValue), with: .none)
                }
            }
        case .delete:
            PermanentDeleteConfirmation.present(
                from: self, title: String(localized: "Delete Item"), message: name, confirmTitle: String(localized: "Delete"),
            ) { [weak self] in
                guard let self, document.removeItem(at: path) else { return }
                setPending(false)
                pop()
            }
        default:
            break
        }
    }

    private func changeType(to choice: PropertyListEntryKind) {
        guard finishInput(), let item, PropertyListEntryKind(value: item) != choice else { return }
        let replace = { [weak self] in
            guard let self,
                  document?.updateItem(at: path, name: nil, value: choice.emptyValue, resetsChildren: true) == true else { return }
            discardInput()
            tableView.reloadSections(IndexSet(integersIn: Section.type.rawValue ... Section.value.rawValue), with: .none)
        }
        if item.isContainer ? item.childCount == 0 : item.editableText == "" {
            replace()
            return
        }
        let alert = FilaAlertViewController(
            title: String.LocalizationValue("Change Type"),
            message: String.LocalizationValue("Changing the type replaces the current value and removes any child entries."),
        ) { context in
            context.addAction(title: String.LocalizationValue("Cancel"), role: .cancel) { context.dispose() }
            context.addAction(title: String.LocalizationValue("Change Type"), role: .normal) {
                context.dispose { replace() }
            }
        }
        present(alert, animated: true)
    }

    private func typeButton(_ kind: PropertyListEntryKind, choices: [PropertyListEntryKind]) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.title = kind.emptyValue.typeName
        configuration.baseForegroundColor = .label
        configuration.image = UIImage(
            systemName: "chevron.up.chevron.down",
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote),
        )?.withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal)
        configuration.imagePlacement = .trailing
        configuration.imagePadding = FilaUI.Spacing.small
        configuration.contentInsets = .init(top: 0, leading: FilaUI.Spacing.large, bottom: 0, trailing: FilaUI.Spacing.large)
        return UIButton(configuration: configuration).then {
            $0.contentHorizontalAlignment = .leading
            $0.menu = UIMenu(options: .singleSelection, children: choices.map { choice in
                UIAction(title: choice.emptyValue.typeName, state: choice == kind ? .on : .off) { [weak self] _ in
                    self?.changeType(to: choice)
                }
            })
            $0.showsMenuAsPrimaryAction = true
            $0.accessibilityLabel = Section.type.heading
            $0.accessibilityValue = kind.emptyValue.typeName
        }
    }

    private func row(
        at indexPath: IndexPath, text: String?, detail: String? = nil, tint: UIColor = .label, isAction: Bool = false,
    ) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "Row", for: indexPath)
        var content = UIListContentConfiguration.valueCell()
        content.text = text
        content.textProperties.color = tint
        content.textProperties.numberOfLines = 0
        content.secondaryText = detail
        cell.contentConfiguration = content
        cell.selectionStyle = isAction ? .default : .none
        cell.accessoryView = nil
        cell.accessoryType = .none
        return cell
    }

    private func inputCell(
        _ input: UIView, minimumHeight: CGFloat = FilaUI.minimumTapTarget - 2 * FilaUI.Spacing.small,
    ) -> UITableViewCell {
        UITableViewCell().then { cell in
            cell.selectionStyle = .none
            cell.contentView.addSubview(input)
            input.snp.makeConstraints { make in
                make.edges.equalTo(cell.contentView.layoutMarginsGuide)
                make.height.greaterThanOrEqualTo(minimumHeight)
            }
        }
    }

    private func makeField(for section: Section) -> UITextField {
        UITextField().then {
            $0.font = .preferredFont(forTextStyle: .body)
            $0.adjustsFontForContentSizeCategory = true
            $0.returnKeyType = .done
            $0.placeholder = section.heading
            $0.accessibilityLabel = section.heading
            $0.delegate = self
            $0.addTarget(self, action: #selector(inputChanged), for: .editingChanged)
            $0.autocapitalizationType = .none
            $0.autocorrectionType = .no
            $0.spellCheckingType = .no
            $0.smartQuotesType = .no
            $0.smartDashesType = .no
            $0.smartInsertDeleteType = .no
        }
    }
}
