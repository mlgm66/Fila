import FilaBackendUI
import Then
import UIKit

final class PropertyListEntryViewController: UITableViewController {
    private enum Row {
        case key, kind, value
    }

    private let destination: String
    private let keys: Set<String>?
    private let appendIndex: Int
    private let choices: [PropertyListEntryKind]
    private let onAdd: (String, PropertyListValue) -> Void
    private var key = ""
    private var kind = PropertyListEntryKind.string
    private var text = ""
    private var flag = false
    private var issue: String?
    private lazy var addItem = UIBarButtonItem(
        title: String(localized: "Add"),
        style: .done,
        target: self,
        action: #selector(add),
    )

    init(
        destination: String, container: PropertyListValue, choices: [PropertyListEntryKind],
        onAdd: @escaping (String, PropertyListValue) -> Void,
    ) {
        self.destination = destination
        self.choices = choices
        self.onAdd = onAdd
        if case let .dictionary(pairs) = container {
            keys = Set(pairs.map(\.key))
        } else {
            keys = nil
        }
        appendIndex = container.childCount
        super.init(style: .insetGrouped)
        title = String(localized: "Add Entry")
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) },
        )
        navigationItem.rightBarButtonItem = addItem
        updateValidation()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.keyboardDismissMode = .onDrag
        tableView.register(FormFieldCell.self, forCellReuseIdentifier: "Field")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "Row")
        tableView.register(UITableViewHeaderFooterView.self, forHeaderFooterViewReuseIdentifier: "Issue")
    }

    private var rows: [Row] {
        kind.emptyValue.isContainer ? [.key, .kind] : [.key, .kind, .value]
    }

    private var value: PropertyListValue? {
        switch kind {
        case .string: .string(text)
        case .number: Int64(text).map(PropertyListValue.integer)
        case .boolean: .boolean(flag)
        case .array, .dictionary: kind.emptyValue
        }
    }

    private func updateValidation() {
        let message: String?
        if keys?.contains(key) == true {
            message = String(localized: "A key with this name already exists. Choose a different name.")
        } else if value == nil {
            message = String(localized: "Enter a valid number for this value.")
        } else {
            message = nil
        }
        addItem.isEnabled = message == nil && (keys == nil || !key.isEmpty)
        guard message != issue else { return }
        issue = message
        if let footer = tableViewIfLoaded?.footerView(forSection: 0) {
            configureIssue(footer)
            tableView.performBatchUpdates(nil)
        }
    }

    private var tableViewIfLoaded: UITableView? { viewIfLoaded as? UITableView }

    @objc private func add() {
        guard addItem.isEnabled, let value else { return }
        let key = key
        let completion = onAdd
        dismiss(animated: true) { completion(key, value) }
    }

    override func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int { rows.count }

    override func tableView(_: UITableView, titleForHeaderInSection _: Int) -> String? { destination }

    override func tableView(_ tableView: UITableView, viewForFooterInSection _: Int) -> UIView? {
        let footer = tableView.dequeueReusableHeaderFooterView(withIdentifier: "Issue")
        if let footer { configureIssue(footer) }
        return footer
    }

    private func configureIssue(_ footer: UITableViewHeaderFooterView) {
        var content = UIListContentConfiguration.groupedFooter()
        content.text = issue
        content.textProperties.color = .systemRed
        footer.contentConfiguration = content
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch rows[indexPath.row] {
        case .key where keys != nil:
            return field(tableView, at: indexPath, title: String(localized: "Key"), text: key) { [weak self] in
                self?.key = $0
                self?.updateValidation()
            }
        case .value where kind != .boolean:
            return field(
                tableView, at: indexPath, title: String(localized: "Value"), text: text,
                keyboard: kind == .number ? .numbersAndPunctuation : .default,
            ) { [weak self] in
                self?.text = $0
                self?.updateValidation()
            }
        case .key, .kind, .value:
            let cell = tableView.dequeueReusableCell(withIdentifier: "Row", for: indexPath)
            var content = UIListContentConfiguration.valueCell()
            cell.selectionStyle = .none
            cell.accessoryView = nil
            switch rows[indexPath.row] {
            case .key:
                content.text = PropertyListOutline.label(for: .index(appendIndex))
            case .kind:
                let label = String(localized: "Type")
                content.text = label
                if choices.count > 1 {
                    cell.accessoryView = typeButton(label: label)
                } else {
                    content.secondaryText = kind.emptyValue.typeName
                }
            case .value:
                let label = String(localized: "Value")
                content.text = label
                cell.accessoryView = UISwitch().then {
                    $0.isOn = flag
                    $0.accessibilityLabel = label
                    $0.addAction(UIAction { [weak self, weak toggle = $0] _ in
                        self?.flag = toggle?.isOn == true
                    }, for: .valueChanged)
                }
            }
            cell.contentConfiguration = content
            return cell
        }
    }

    private func field(
        _ tableView: UITableView,
        at indexPath: IndexPath,
        title: String,
        text: String,
        keyboard: UIKeyboardType = .default,
        onChange: @escaping (String) -> Void,
    ) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "Field", for: indexPath) as! FormFieldCell
        cell.configure(.init(title: title, placeholder: title, text: text, keyboard: keyboard), onChange: onChange)
        return cell
    }

    private func typeButton(label: String) -> UIButton {
        UIButton(configuration: .plain()).then {
            $0.menu = UIMenu(options: .singleSelection, children: choices.map { choice in
                UIAction(title: choice.emptyValue.typeName, state: choice == kind ? .on : .off) { [weak self] _ in
                    guard let self, kind != choice else { return }
                    tableView.endEditing(true)
                    kind = choice
                    text = choice == .number ? "0" : ""
                    flag = false
                    issue = nil
                    tableView.reloadData()
                    updateValidation()
                }
            })
            $0.showsMenuAsPrimaryAction = true
            $0.changesSelectionAsPrimaryAction = true
            $0.accessibilityLabel = label
            $0.accessibilityValue = kind.emptyValue.typeName
            $0.sizeToFit()
        }
    }
}
