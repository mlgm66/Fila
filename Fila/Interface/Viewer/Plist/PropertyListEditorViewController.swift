import AlertController
import FilaBackendUI
import FilaClient
import FilaFormats
import FilaProtocol
import SnapKit
import Then
import UIKit

final class PropertyListEditorViewController: TabContentViewController {
    private typealias Row = PropertyListOutline.Row

    private enum Source {
        case file(FileDetails, DescriptorFile, writeAccess: (any LocalFileAccess)?)
        case readOnly(PropertyListValue)
    }

    private let source: Source
    private var usesFlatOutline: Bool {
        if case .file = source { return true }
        return false
    }
    private var root: PropertyListValue?
    private lazy var outline = PropertyListOutline(includesRoot: usesFlatOutline)
    private var format = PropertyListSerialization.PropertyListFormat.binary
    private var openStep: OpenStepPropertyList?
    private var isStringsTable = false
    private var loadedIdentity: FileIdentity?
    private var saved: (root: PropertyListValue, format: PropertyListSerialization.PropertyListFormat, outline: PropertyListOutline)?
    private var canEdit = false
    private var isSaving = false
    private weak var exitAlert: AlertViewController?
    private weak var pendingEditor: PropertyListItemViewController?

    private lazy var table = UITableView(frame: .zero, style: usesFlatOutline ? .plain : .insetGrouped)
    private var rows: [Row] = []
    private lazy var saveItem = UIBarButtonItem(
        title: String(localized: "Save"), style: .plain, target: self, action: #selector(save),
    ).then { $0.isEnabled = false }
    private lazy var backItem = NavigationBackButton.makeItem { [weak self] in
        self?.leave()
    }

    init(details: FileDetails, file: DescriptorFile, link: any LocalFileAccess, canWrite: Bool) {
        source = .file(details, file, writeAccess: canWrite ? link : nil)
        loadedIdentity = file.identity
        super.init(nibName: nil, bundle: nil)
        title = URL(fileURLWithPath: details.path).lastPathComponent
    }

    init(title: String, value: PropertyListValue) {
        source = .readOnly(value)
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = usesFlatOutline ? .systemBackground : .systemGroupedBackground
        table.do {
            $0.delegate = self
            $0.dataSource = self
            if usesFlatOutline {
                $0.register(PropertyListOutlineCell.self, forCellReuseIdentifier: "Row")
                $0.backgroundColor = .systemBackground
            } else {
                $0.register(UITableViewCell.self, forCellReuseIdentifier: "StandardRow")
            }
        }
        view.addSubview(table)
        table.snp.makeConstraints { make in
            make.top.bottom.equalToSuperview()
            make.leading.trailing.equalTo(view.safeAreaLayoutGuide)
        }
        load()
        refresh()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshBarItems()
        if canEdit {
            (navigationController ?? parent ?? self).presentationController?.delegate = self
        }
    }

    private func load() {
        switch source {
        case let .readOnly(value):
            root = value
        case let .file(details, file, link):
            do {
                let data = try file.readAll(limit: ViewerLimits.propertyListByteCount)
                let object = try PropertyListBudget.parse(data, format: &format)
                let value = PropertyListValue(object)
                root = value
                if format == .openStep {
                    openStep = OpenStepPropertyList(data: data, isDictionary: object is [String: Any])
                }
                isStringsTable = (details.path as NSString).pathExtension.lowercased() == "strings" && object is [String: String]
                canEdit = link != nil && value.supportsEditing
            } catch {
                table.backgroundView = StatusView(content: .message(
                    symbol: "exclamationmark.triangle",
                    title: String(localized: "Unable to Read This File"),
                    detail: FailureMessage.text(for: error),
                ))
            }
        }
    }

    private func refresh() {
        if let root {
            rows = outline.rows(for: root)
            table.backgroundView = rows.isEmpty ? StatusView(content: .message(
                symbol: "list.bullet", title: String(localized: "No Entries"), detail: nil,
            )) : nil
            table.reloadData()
        }
        refreshBarItems()
    }

    private func refreshBarItems() {
        let guarded = saved != nil || pendingEditor != nil || isSaving
        saveItem.isEnabled = saved != nil && !isSaving
        backItem.isEnabled = !isSaving
        table.isUserInteractionEnabled = !isSaving
        if navigationItem.hidesBackButton != guarded {
            navigationItem.hidesBackButton = guarded
            navigationItem.leftBarButtonItem = guarded ? backItem : nil
            isModalInPresentation = guarded
        }
        trailingNavigationItems = canEdit ? [saveItem] : []
        if let container = parent as? ViewerContainerViewController {
            container.childMenuElements = formatMenu()
            container.confirmReplacement = { [weak self] prepare, replace in
                self?.confirmLeaving(replace, prepareToPresent: prepare)
            }
            container.refreshBarItems()
        }
    }

    private func formatMenu() -> [UIMenuElement] {
        guard canEdit else { return [] }
        let formats = [
            (String(localized: "Save as Binary"), PropertyListSerialization.PropertyListFormat.binary),
            (String(localized: "Save as XML"), PropertyListSerialization.PropertyListFormat.xml),
        ]
        return [UIMenu(
            title: String(localized: "Format"),
            image: UIImage(systemName: "doc.badge.gearshape"),
            options: .singleSelection,
            children: formats.map { label, choice in
                UIAction(title: label, attributes: isSaving ? .disabled : [], state: choice == format ? .on : .off) { [weak self] _ in
                    guard let self, !isSaving, let root, format != choice else { return }
                    if saved == nil { saved = (root, format, outline) }
                    format = choice
                    refreshBarItems()
                }
            },
        )]
    }

    private func leave() {
        confirmLeaving { [weak self] in
            guard let self, let navigationController,
                  navigationController.topViewController === (parent as? ViewerContainerViewController ?? self as UIViewController)
            else { return }
            navigationController.popViewController(animated: true)
        }
    }

    private func confirmLeaving(_ leave: @escaping () -> Void, prepareToPresent: () -> Void = {}) {
        guard !isSaving, exitAlert == nil else { return }
        guard saved != nil || pendingEditor != nil else {
            leave()
            return
        }
        prepareToPresent()
        let alert = FilaAlertViewController.discardChanges { [weak self] in
            guard let self else { return }
            if let saved = self.saved {
                self.root = saved.root
                self.format = saved.format
                self.outline = saved.outline
                self.saved = nil
            }
            self.pendingEditor?.discardInput()
            self.pendingEditor = nil
            self.refresh()
            leave()
        }
        exitAlert = alert
        presentDiscardPrompt(alert)
    }

    @discardableResult
    private func apply(
        _ transform: (PropertyListValue) -> PropertyListValue,
        updateOutline: (inout PropertyListOutline) -> Void = { _ in },
    ) -> Bool {
        guard canEdit, !isSaving, let root else { return false }
        let changed = transform(root)
        do {
            try PropertyListBudget.validate(changed.foundationObject)
            if saved == nil { saved = (root, format, outline) }
            self.root = changed
            updateOutline(&outline)
            refresh()
            return true
        } catch {
            refresh()
            showError(FailureMessage.text(for: error))
            return false
        }
    }

    func value(at path: PropertyListOutline.Path) -> PropertyListValue? {
        root?.value(at: path)
    }

    func editableKinds(isRoot: Bool) -> [PropertyListEntryKind] {
        if isStringsTable { return isRoot ? [.dictionary] : [.string] }
        if format == .openStep { return [.string, .array, .dictionary] }
        return PropertyListEntryKind.allCases
    }

    func setPendingInput(_ pending: Bool, from editor: PropertyListItemViewController) {
        if pending {
            pendingEditor = editor
        } else if pendingEditor === editor {
            pendingEditor = nil
        }
        refreshBarItems()
    }

    func updateItem(
        at path: PropertyListOutline.Path, name: String?, value: PropertyListValue?, resetsChildren: Bool = false,
    ) -> Bool {
        guard self.value(at: path) != nil else { return false }
        if let value, let kind = PropertyListEntryKind(value: value),
           !editableKinds(isRoot: path.isEmpty).contains(kind) { return false }
        return apply { root in
            let updated = value.map { root.replacing(path, with: $0) } ?? root
            return name.map { updated.renaming(path, to: $0) } ?? updated
        } updateOutline: { outline in
            if resetsChildren { outline.collapseBranch(path) }
            if let name { outline.rename(path, to: name) }
        }
    }

    func removeItem(at path: PropertyListOutline.Path) -> Bool {
        guard !path.isEmpty, value(at: path) != nil else { return false }
        return apply { $0.replacing(path, with: nil) } updateOutline: { $0.remove(path) }
    }

    func showItem(at path: PropertyListOutline.Path, from presenter: UIViewController) {
        guard canEdit, !isSaving, value(at: path) != nil,
              let navigation = presenter.navigationController,
              navigation.topViewController === presenter,
              navigation.transitionCoordinator == nil else { return }
        navigation.pushViewController(PropertyListItemViewController(document: self, path: path), animated: true)
    }

    func addEntry(at path: PropertyListOutline.Path, from presenter: UIViewController, completion: @escaping () -> Void) {
        guard canEdit, !isSaving, let container = value(at: path), container.isContainer else { return }
        let title = path.isEmpty ? PropertyListOutline.rootLabel : path.map(PropertyListOutline.label).joined(separator: " › ")
        let choices = editableKinds(isRoot: false)
        let form = PropertyListEntryViewController(destination: title, container: container, choices: choices) { [weak self] key, value in
            guard let self, let current = self.value(at: path), current.isContainer else { return }
            if case .dictionary = current, current[.key(key)] != nil {
                showError(String(localized: "A key with this name already exists. Choose a different name."))
                return
            }
            guard let kind = PropertyListEntryKind(value: value),
                  editableKinds(isRoot: false).contains(kind) else { return }
            guard apply({ $0.inserting(value, key: key, into: path) }, updateOutline: { $0.expand(path) }) else { return }
            completion()
        }
        presenter.presentAsSheet(UINavigationController(rootViewController: form))
    }

    private func showError(_ message: String) {
        TopPresenter.whenReady(from: self) {
            $0.presentMessage(String(localized: "Unable to Make This Change"), message: message)
        }
    }

    @objc private func save() {
        guard saved != nil, canEdit, !isSaving, let root,
              case let .file(details, _, link?) = source else { return }
        isSaving = true
        refreshBarItems()
        let format = format
        let loaded = loadedIdentity
        Task { [weak self] in
            guard let self else { return }
            do {
                let data = try PropertyListBudget.serialize(root.foundationObject, format: format, openStep: openStep)
                switch try await AtomicSave.save(data, to: details.path, expecting: loaded, link: link, from: self) {
                case let .saved(written):
                    loadedIdentity = written
                    saved = nil
                case .kept:
                    break
                }
                isSaving = false
                refreshBarItems()
            } catch {
                isSaving = false
                refreshBarItems()
                showError(FailureMessage.text(for: error, whileWriting: true))
            }
        }
    }

    private func toggleBranch(at indexPath: IndexPath) {
        guard let root else { return }
        let path = rows[indexPath.row].path
        outline.toggle(path)
        let nextRows = outline.rows(for: root)
        let delta = nextRows.count - rows.count
        if let cell = table.cellForRow(at: indexPath) {
            let expanded = outline.expanded.contains(path)
            if let cell = cell as? PropertyListOutlineCell {
                cell.configureDisclosure(isContainer: true, expanded: expanded)
            } else if var content = cell.contentConfiguration as? UIListContentConfiguration {
                configureStandardDisclosure(on: cell, content: &content, expanded: expanded)
                cell.contentConfiguration = content
            }
        }
        guard delta != 0 else { return }

        let first = indexPath.row + 1
        let changed = (first ..< first + abs(delta)).map { IndexPath(row: $0, section: indexPath.section) }
        let oldNext = first + max(0, -delta)
        let newNext = first + max(0, delta)
        let refreshNext = oldNext < rows.count && newNext < nextRows.count
            && rows[oldNext].context != nextRows[newNext].context
        let animation: UITableView.RowAnimation = UIAccessibility.isReduceMotionEnabled ? .none : .top
        table.performBatchUpdates {
            rows = nextRows
            if delta > 0 {
                table.insertRows(at: changed, with: animation)
            } else {
                table.deleteRows(at: changed, with: animation)
            }
            if refreshNext {
                table.reloadRows(at: [IndexPath(row: oldNext, section: indexPath.section)], with: .none)
            }
        }
    }

    private func configureStandardDisclosure(
        on cell: UITableViewCell, content: inout UIListContentConfiguration, expanded: Bool,
    ) {
        content.image = UIImage(systemName: expanded ? "chevron.down" : "chevron.forward")
        cell.accessibilityValue = expanded ? String(localized: "Expanded") : String(localized: "Collapsed")
    }

    private func standardCell(for row: Row, at indexPath: IndexPath) -> UITableViewCell {
        let cell = table.dequeueReusableCell(withIdentifier: "StandardRow", for: indexPath)
        var content = UIListContentConfiguration.subtitleCell()
        content.text = row.label
        content.textProperties.font = .preferredFont(forTextStyle: .body)
        content.textProperties.numberOfLines = 0
        content.textProperties.lineBreakMode = .byCharWrapping
        let summary = String(row.value.summary.prefix(512))
        let secondary = row.value.typeName + " · " + summary
        content.secondaryText = row.context.map { $0 + "\n" + secondary } ?? secondary
        content.secondaryTextProperties.numberOfLines = row.context == nil ? 2 : 3
        content.secondaryTextProperties.color = .secondaryLabel
        content.secondaryTextProperties.font = .preferredFont(forTextStyle: .subheadline)
        content.directionalLayoutMargins.leading += CGFloat(min(row.depth, PropertyListOutline.indentLimit)) * FilaUI.Spacing.medium
        cell.accessibilityValue = nil
        if row.value.isContainer {
            configureStandardDisclosure(on: cell, content: &content, expanded: outline.expanded.contains(row.path))
            content.imageProperties.tintColor = .secondaryLabel
            content.imageProperties.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .footnote)
            content.imageProperties.reservedLayoutSize = CGSize(width: FilaUI.Spacing.medium, height: FilaUI.Spacing.medium)
            content.imageToTextPadding = FilaUI.Spacing.compact
            content.directionalLayoutMargins.leading -= FilaUI.Spacing.medium + FilaUI.Spacing.compact
        }
        cell.contentConfiguration = content
        return cell
    }
}

extension PropertyListEditorViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int { rows.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = rows[indexPath.row]
        let cell: UITableViewCell
        if usesFlatOutline {
            let outlineCell = tableView.dequeueReusableCell(withIdentifier: "Row", for: indexPath) as! PropertyListOutlineCell
            let onEdit: (() -> Void)? = canEdit ? { [weak self, path = row.path] in
                guard let self else { return }
                self.showItem(at: path, from: self.parent ?? self)
            } : nil
            outlineCell.configure(for: row, expanded: outline.expanded.contains(row.path), onEdit: onEdit)
            cell = outlineCell
        } else {
            cell = standardCell(for: row, at: indexPath)
        }
        cell.selectionStyle = row.value.isContainer || !canEdit ? .default : .none
        return cell
    }

    func tableView(_: UITableView, titleForHeaderInSection _: Int) -> String? {
        guard !usesFlatOutline, let root, root.isContainer else { return nil }
        return root.typeName + " · " + root.summary
    }

    func tableView(_: UITableView, titleForFooterInSection _: Int) -> String? {
        guard root?.supportsEditing == false else { return nil }
        return String(localized: "This property list contains values that can be viewed but not edited.")
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard rows.indices.contains(indexPath.row) else { return }
        let row = rows[indexPath.row]
        if row.value.isContainer {
            toggleBranch(at: indexPath)
        } else if !canEdit {
            let detail = KeyValueListViewController(title: row.label, rows: [(row.value.typeName, row.value.summary)])
            presentAsSheet(UINavigationController(rootViewController: detail))
        }
    }

    func tableView(
        _: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point _: CGPoint,
    ) -> UIContextMenuConfiguration? {
        let row = rows[indexPath.row]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIMenu(children: [
                UIAction(title: String(localized: "Copy"), image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIPasteboard.general.string = row.value.summary
                },
            ])
        }
    }
}

extension PropertyListEditorViewController: UIAdaptivePresentationControllerDelegate {
    func presentationControllerDidAttemptToDismiss(_: UIPresentationController) {
        confirmLeaving { [weak self] in self?.dismiss(animated: true) }
    }
}
