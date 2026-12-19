import FilaProtocol
import SnapKit
import UIKit

final class TagNameViewController: UITableViewController {
    private let original: FileTagValue?
    private let allowsColor: Bool
    private let validate: (String) -> String?
    private let completed: (FileTagValue) -> Void
    private let field = UITextField()
    private var color: FileTagColor
    private var colorColumns = 8
    private let palette: [FileTagColor] = [.none, .red, .orange, .yellow, .green, .blue, .purple, .gray]
    private lazy var done = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.commit() })

    init(
        value: FileTagValue? = nil, allowsColor: Bool = true,
        validate: @escaping (String) -> String?, completed: @escaping (FileTagValue) -> Void,
    ) {
        original = value
        self.allowsColor = allowsColor
        self.validate = validate
        self.completed = completed
        color = value?.color ?? .none
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        if original == nil { title = String(localized: "Add Tag") }
        else { title = allowsColor ? String(localized: "Edit Tag") : String(localized: "Rename Tag") }
        navigationItem.rightBarButtonItem = done
        if navigationController?.viewControllers.first === self {
            navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        }
        field.text = original?.name
        field.placeholder = String(localized: "Tag Name")
        field.accessibilityLabel = field.placeholder
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.clearButtonMode = .whileEditing
        field.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            done.isEnabled = validate(field.text ?? "") != nil
        }, for: .editingChanged)
        done.isEnabled = validate(field.text ?? "") != nil
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        field.becomeFirstResponder()
        if original != nil { field.selectAll(nil) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard allowsColor else { return }
        let columns = view.bounds.width >= 360 && !traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 8 : 4
        guard colorColumns != columns else { return }
        colorColumns = columns
        tableView.reloadSections(IndexSet(integer: 1), with: .none)
    }

    override func numberOfSections(in _: UITableView) -> Int { allowsColor ? 2 : 1 }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 1 : palette.count / colorColumns
    }

    override func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell()
        if indexPath.section == 0 {
            cell.selectionStyle = .none
            cell.contentView.addSubview(field)
            field.snp.makeConstraints { $0.edges.equalTo(cell.contentView.layoutMarginsGuide) }
        } else {
            cell.selectionStyle = .none
            let row = UIStackView()
            row.distribution = .fillEqually
            row.alignment = .center
            cell.contentView.addSubview(row)
            row.snp.makeConstraints {
                $0.leading.trailing.equalToSuperview().inset(3)
                $0.top.bottom.equalToSuperview()
                $0.height.greaterThanOrEqualTo(48)
            }
            let start = indexPath.row * colorColumns
            for choice in palette[start ..< start + colorColumns] {
                let button = UIButton(type: .system)
                button.setImage(choice.image(size: 22), for: .normal)
                button.accessibilityLabel = choice.title
                button.accessibilityTraits = choice == color ? [.button, .selected] : .button
                if choice == color {
                    let border = UIImageView(image: UIImage(systemName: "circle")?.withTintColor(.label, renderingMode: .alwaysOriginal))
                    border.isUserInteractionEnabled = false
                    border.isAccessibilityElement = false
                    button.addSubview(border)
                    border.snp.makeConstraints {
                        $0.center.equalToSuperview()
                        $0.size.equalTo(31)
                    }
                }
                button.snp.makeConstraints { $0.height.equalTo(44) }
                button.addAction(UIAction { [weak self] _ in
                    guard let self else { return }
                    color = choice
                    tableView.reloadSections(IndexSet(integer: 1), with: .none)
                }, for: .touchUpInside)
                row.addArrangedSubview(button)
            }
        }
        return cell
    }

    private func commit() {
        guard let name = validate(field.text ?? "") else { return }
        let value = FileTagValue(name: name, color: color)
        if navigationController?.viewControllers.first === self {
            dismiss(animated: true) { self.completed(value) }
        } else {
            navigationController?.popViewController(animated: true)
            completed(value)
        }
    }
}
