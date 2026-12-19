import FilaProtocol
import SnapKit
import UIKit

final class TagPickerViewController: UITableViewController, UIAdaptivePresentationControllerDelegate {
    private enum Option: Hashable {
        case known(UUID)
        case existing(FileTagValue)
    }

    private let store = FileTagStore.shared
    private var items: [IndexedTagItem]
    private var drafts: [FileTagDefinition] = []
    private var edits: [Option: Bool] = [:]
    private var originalDefinitions: [UUID: FileTagValue] = [:]
    private var submitting = false
    private var options: [[Option]] = []
    private var dirty: Bool { !edits.isEmpty || !drafts.isEmpty }

    init(items: [IndexedTagItem]) {
        self.items = items
        super.init(style: .plain)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "File Tags")
        tableView.backgroundColor = .systemGroupedBackground
        tableView.separatorStyle = .none
        tableView.estimatedRowHeight = 46
        tableView.rowHeight = UITableView.automaticDimension
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.submit() })
        snapshot()
        NotificationCenter.default.addObserver(self, selector: #selector(catalogueChanged), name: .filaFileTagsChanged, object: store)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        navigationController?.presentationController?.delegate = self
    }

    private func value(_ row: Option) -> FileTagValue? {
        switch row {
        case let .existing(value): return value
        case let .known(id): return drafts.first { $0.id == id }?.value ?? store.definition(id)?.value
        }
    }

    private func has(_ value: FileTagValue, in item: IndexedTagItem, option _: Option) -> Bool {
        item.values.contains { FileTagValue.key(for: $0.name) == FileTagValue.key(for: value.name) && $0.color == value.color }
    }

    private func originallySelected(_ row: Option) -> Int {
        guard let value = value(row) else { return 0 }
        return items.filter { has(value, in: $0, option: row) }.count
    }

    @objc private func catalogueChanged() {
        guard !submitting else { return }
        items = items.map { store.currentSelection(for: $0) }
        snapshot()
    }

    private func snapshot() {
        let definitions = drafts + store.definitions
        let local = definitions.map { Option.known($0.id) }
        var seen = Set<FileTagValue>()
        let foreign = items.flatMap(\.values).filter { value in
            !definitions.contains { FileTagValue.key(for: $0.value.name) == FileTagValue.key(for: value.name) && $0.value.color == value.color }
                && seen.insert(value).inserted
        }.map(Option.existing)
        options = [local, foreign]
        tableView.reloadData()
        navigationController?.isModalInPresentation = dirty || submitting
    }

    override func numberOfSections(in _: UITableView) -> Int {
        options.count == 2 && !options[1].isEmpty ? 2 : 1
    }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        options.indices.contains(section) ? options[section].count + (section == 0 ? 1 : 0) : 0
    }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 1 ? String(localized: "Already on These Items") : nil
    }

    private func option(_ path: IndexPath) -> Option? {
        let index = path.row - (path.section == 0 ? 1 : 0)
        return index < 0 ? nil : options[path.section][index]
    }

    override func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell()
        cell.backgroundColor = .clear
        cell.selectionStyle = .none
        let card = UIView()
        card.layer.cornerRadius = 11
        card.layer.cornerCurve = .continuous
        card.backgroundColor = .secondarySystemGroupedBackground
        let content = UIListContentView(configuration: .cell())
        var configuration = UIListContentConfiguration.cell()
        configuration.directionalLayoutMargins = .init(top: 7, leading: 13, bottom: 7, trailing: 13)
        content.isAccessibilityElement = false
        content.accessibilityElementsHidden = true
        let indicator = UIImageView()
        indicator.tintColor = .tintColor
        let row = UIStackView(arrangedSubviews: [content, indicator])
        row.alignment = .center
        row.spacing = 8
        if let option = option(indexPath), let tag = value(option) {
            let baseline = originallySelected(option)
            let count = edits[option].map { $0 ? items.count : 0 } ?? baseline
            configuration.text = tag.name
            configuration.image = tag.color.image()
            if count > 0 {
                card.backgroundColor = tag.color.tint.withAlphaComponent(0.13)
                let full = count == items.count
                indicator.image = UIImage(systemName: full ? "checkmark" : "minus")
                if full { cell.accessibilityTraits.insert(.selected) }
                else { cell.accessibilityValue = String(localized: "Partially Selected") }
            }
        } else {
            configuration.text = String(localized: "Add New Tag…")
            configuration.image = UIImage(systemName: "plus")
            configuration.textProperties.color = .tintColor
        }
        content.configuration = configuration
        cell.isAccessibilityElement = true
        cell.accessibilityLabel = configuration.text
        cell.contentView.addSubview(card)
        card.addSubview(row)
        card.snp.makeConstraints {
            $0.leading.trailing.equalToSuperview().inset(16)
            $0.top.bottom.equalToSuperview().inset(3)
            $0.height.greaterThanOrEqualTo(40)
        }
        row.snp.makeConstraints {
            $0.top.leading.bottom.equalToSuperview()
            $0.trailing.equalToSuperview().inset(13)
        }
        indicator.snp.makeConstraints { $0.size.equalTo(18) }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
        tableView.deselectRow(at: path, animated: true)
        guard !submitting else { return }
        guard let row = option(path) else {
            let form = TagNameViewController(validate: { [weak self] name in
                guard let self else { return nil }
                return store.validate(name, draft: drafts)
            }) { [weak self] value in
                guard let self else { return }
                let draft = FileTagDefinition(value: value)
                drafts.insert(draft, at: 0)
                edits[.known(draft.id)] = true
                originalDefinitions[draft.id] = value
                snapshot()
            }
            navigationController?.pushViewController(form, animated: true)
            return
        }
        if case let .known(id) = row { originalDefinitions[id] = value(row) }
        let original = originallySelected(row)
        if case .existing = row {
            edits[row] = edits[row] == nil ? false : nil
            snapshot()
            return
        }
        switch edits[row] {
        case .none: edits[row] = original != items.count
        case true?: edits[row] = original == 0 ? nil : false
        case false?: edits[row] = original == items.count || original > 0 ? nil : true
        }
        snapshot()
    }

    func presentationControllerDidAttemptToDismiss(_: UIPresentationController) {
        guard dirty, !submitting else { return }
        let alert = FilaAlertViewController(title: String.LocalizationValue("Discard Tag Changes?")) { context in
            context.addAction(title: String.LocalizationValue("Keep Editing"), role: .cancel) { context.dispose() }
            context.addAction(title: String.LocalizationValue("Discard Changes"), role: .destructive) {
                context.dispose { self.dismiss(animated: true) }
            }
        }
        present(alert, animated: true)
    }

    private func submit() {
        guard !submitting else { return }
        guard dirty else { dismiss(animated: true); return }
        var removed = false
        for key in Array(edits.keys) {
            guard case let .known(id) = key, !drafts.contains(where: { $0.id == id }) else { continue }
            if store.definition(id)?.value != originalDefinitions[id] {
                edits[key] = nil
                removed = true
            }
        }
        if removed {
            snapshot()
            presentMessage(String(localized: "A Tag Changed. Review Your Selection."), message: "")
            return
        }
        let changes = edits.compactMap { row, adds -> FileTagStore.Change? in
            guard let value = value(row) else { return nil }
            switch row {
            case let .known(id): return .init(tagID: id, value: value, adds: adds)
            case .existing: return adds ? nil : .init(tagID: nil, value: value, adds: false)
            }
        }
        do {
            try store.create(Array(drafts.reversed()))
        } catch {
            presentMessage(String(localized: "Couldn’t Save File Tags"), message: error.localizedDescription)
            return
        }
        drafts.removeAll()
        submitting = true
        navigationItem.rightBarButtonItem?.isEnabled = false
        navigationController?.isModalInPresentation = true
        let targets = items
        Task { [weak self] in
            guard let self else { return }
            var failed: [IndexedTagItem] = []
            var reasons: [String] = []
            for target in targets {
                do { try await store.edit(target, changes: changes) }
                catch {
                    failed.append(target)
                    reasons.append(target.name + ": " + FailureMessage.text(for: error))
                }
            }
            submitting = false
            navigationItem.rightBarButtonItem?.isEnabled = true
            if failed.isEmpty { dismiss(animated: true); return }
            items = failed
            snapshot()
            let successes = targets.count - failed.count
            let failures = failed.count
            let summary = String(localized: "\(successes) updated, \(failures) failed") + "\n\n" + reasons.joined(separator: "\n")
            let alert = FilaAlertViewController(title: String.LocalizationValue("Some Tags Couldn’t Be Saved"), message: .init(summary)) { context in
                context.addAction(title: String.LocalizationValue("Close"), role: .cancel) { context.dispose { self.dismiss(animated: true) } }
                context.addAction(title: String.LocalizationValue("Try Again"), role: .normal) { context.dispose { self.submit() } }
            }
            present(alert, animated: true)
        }
    }
}
