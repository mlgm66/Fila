import UIKit

final class SearchFiltersViewController: UITableViewController {
    private var draft: SearchFilters
    private let apply: (SearchFilters) -> Void

    init(filters: SearchFilters, apply: @escaping (SearchFilters) -> Void) {
        draft = filters
        self.apply = apply
        super.init(style: .insetGrouped)
        title = String(localized: "Search Filters")
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: String(localized: "Cancel"), primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) },
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: String(localized: "Apply"), primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                let value = draft
                dismiss(animated: true) { self.apply(value) }
            },
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "Filter")
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { section == 0 ? 4 : 1 }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "Filter", for: indexPath)
        var content = cell.defaultContentConfiguration()
        cell.selectionStyle = .none
        cell.accessoryView = nil
        if indexPath.section == 1 {
            content.text = String(localized: "Reset Filters")
            content.textProperties.color = .tintColor
            cell.selectionStyle = .default
            cell.contentConfiguration = content
            return cell
        }

        let title: String
        let option: UIButton
        switch indexPath.row {
        case 0:
            title = String(localized: "Items")
            option = picker(title, draft.item) { $0.choose($1) }
        case 1:
            title = String(localized: "Type")
            option = picker(title, draft.fileType) { $0.choose($1) }
            option.isEnabled = draft.item != .folder
        case 2:
            title = String(localized: "Size")
            option = picker(title, draft.size) { $0.choose($1) }
            option.isEnabled = draft.item != .folder
        default:
            title = String(localized: "Date Modified")
            option = picker(title, draft.modified) { $0.modified = $1 }
        }
        content.text = title
        content.textProperties.color = option.isEnabled ? .label : .secondaryLabel
        cell.contentConfiguration = content
        cell.accessoryView = option
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard indexPath.section == 1 else { return }
        tableView.deselectRow(at: indexPath, animated: true)
        draft = SearchFilters()
        tableView.reloadData()
    }

    private func picker<Option: SearchFilterOption>(
        _ title: String, _ selected: Option, change: @escaping (inout SearchFilters, Option) -> Void,
    ) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.title = selected.title
        config.image = UIImage(systemName: "chevron.up.chevron.down")
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .caption1)
        config.imagePlacement = .trailing
        config.imagePadding = 6
        config.contentInsets = .init(top: 11, leading: 4, bottom: 11, trailing: 0)
        let button = UIButton(configuration: config)
        button.accessibilityLabel = title
        button.accessibilityValue = selected.title
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.showsMenuAsPrimaryAction = true
        button.menu = UIMenu(options: .singleSelection, children: Option.allCases.map { option in
            UIAction(title: option.title, state: option == selected ? .on : .off) { [weak self] _ in
                guard let self else { return }
                change(&draft, option)
                tableView.reloadData()
            }
        })
        button.sizeToFit()
        return button
    }
}
