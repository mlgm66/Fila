import FilaBackendKit
import FilaBackendUI
import FilaClient
import FilaLog
import Then
import UIKit

/// Appearance and behaviour on one page: what the browser shows, what it does
/// with a delete, what it runs, and the order of the places in the sidebar.
/// They were two pushed screens with four rows between them, which is a
/// hierarchy the settings did not earn.
///
final class GeneralSettingsViewController: UITableViewController {
    private enum Section: Int, CaseIterable { case browsing, fileOperations, scripts }
    private enum BrowsingRow: Int, CaseIterable { case launchLocation, compactLayout, showsHidden, recordsRecents }
    private enum FileOperationRow: Int, CaseIterable { case trash, importDirectory, emptyTrash }

    private let preferences = AppPreferences.shared
    private let session = FileSession.shared

    init() {
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        tableView.reloadWithAnimation()
        session.refreshTrashState()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "General")
        NotificationCenter.default.addObserver(
            self, selector: #selector(refreshTrashRow), name: FileSession.trashStateChanged, object: session,
        )
        navigationItem.backButtonDisplayMode = .minimal
        tableView.do {
            $0.rowHeight = UITableView.automaticDimension
            $0.estimatedRowHeight = FilaUI.minimumTapTarget
            $0.contentInset.bottom = FilaUI.Spacing.settingsTail
        }
    }

    private var emptyTrashRow: IndexPath {
        IndexPath(row: FileOperationRow.emptyTrash.rawValue, section: Section.fileOperations.rawValue)
    }

    @objc private func refreshTrashRow() {
        guard isViewLoaded, FileActions.backendHasTrash else { return }
        tableView.reloadRows(at: [emptyTrashRow], with: .none)
    }

    override func tableView(_: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
        indexPath == emptyTrashRow && session.trashHasItems ? indexPath : nil
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath == emptyTrashRow, let path = session.trashDirectory else { return }
        FileActions(presenter: self, directory: path).emptyTrash()
    }

    override func numberOfSections(in _: UITableView) -> Int {
        Section.allCases.count
    }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .browsing: BrowsingRow.allCases.count
        case .fileOperations: FileActions.backendHasTrash ? FileOperationRow.allCases.count : FileOperationRow.emptyTrash.rawValue
        default: 1
        }
    }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .browsing: String(localized: "Browsing")
        case .fileOperations: String(localized: "File Operations")
        case .scripts: String(localized: "Scripts")
        case nil: nil
        }
    }

    override func tableView(_: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .browsing:
            String(localized: "Turning off Remember Recents also deletes the history already recorded.")
        case .fileOperations:
            FileActions.backendHasTrash
                ? String(localized: "Move deleted items to the trash so they can be put back.")
                : String(
                    localized: "There is no trash here: deleting removes items permanently, after you confirm.",
                    comment: "Settings footer under Use Trash when the sandboxed backend has no trash to move items into.",
                )
        case .scripts:
            String(localized: "Fila finds the program a script needs if it isn't in the usual place. Turn this off to run scripts exactly as written.")
        case nil: nil
        }
    }

    override func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        if indexPath == emptyTrashRow {
            var content = cell.defaultContentConfiguration()
            content.text = String(localized: "Empty Trash")
            content.textProperties.color = session.trashHasItems ? .systemRed : .tertiaryLabel
            content.textProperties.numberOfLines = 0
            cell.contentConfiguration = content
            cell.accessibilityTraits = session.trashHasItems ? .button : [.button, .notEnabled]
            return cell
        }
        cell.selectionStyle = .none
        if Section(rawValue: indexPath.section) == .browsing,
           BrowsingRow(rawValue: indexPath.row) == .launchLocation
        {
            return launchLocationCell(cell)
        }
        if Section(rawValue: indexPath.section) == .fileOperations,
           FileOperationRow(rawValue: indexPath.row) == .importDirectory
        {
            return importDirectoryCell(cell)
        }
        let title: String
        let enabled: Bool
        let update: (Bool) -> Void
        var available = true
        switch Section(rawValue: indexPath.section) {
        case .fileOperations:
            title = String(localized: "Use Trash")
            // Shown off and fixed where there is no trash, without touching
            // the stored setting.
            available = FileActions.backendHasTrash
            enabled = preferences.usesTrash && available
            update = { [preferences] in preferences.usesTrash = $0 }
        case .scripts:
            title = String(localized: "Find Script Interpreters")
            enabled = preferences.redirectsScriptInterpreters
            update = { [preferences] in preferences.redirectsScriptInterpreters = $0 }
        case .browsing where BrowsingRow(rawValue: indexPath.row) == .compactLayout:
            title = String(localized: "Compact Layout")
            enabled = preferences.usesCompactLayout
            update = { [preferences] in preferences.usesCompactLayout = $0 }
        case .browsing where BrowsingRow(rawValue: indexPath.row) == .recordsRecents:
            title = String(localized: "Remember Recents")
            enabled = preferences.recordsRecents
            update = { [preferences] in preferences.recordsRecents = $0 }
        default:
            title = String(localized: "Show Hidden Files")
            enabled = session.showsHidden
            update = { [session] in session.setShowsHidden($0) }
        }
        var content = cell.defaultContentConfiguration()
        content.text = title
        content.textProperties.numberOfLines = 0
        cell.contentConfiguration = content
        cell.accessoryView = UISwitch.filaToggle(isOn: enabled, isEnabled: available, label: title) { isOn in
            update(isOn)
            NotificationCenter.default.post(name: .filaPreferencesChanged, object: nil)
        }
        return cell
    }

    private func importDirectoryCell(_ cell: UITableViewCell) -> UITableViewCell {
        let title = String(localized: "Default Import Location")
        let path = preferences.customImportDirectory ?? session.local.documentsPath
        var content = cell.defaultContentConfiguration()
        content.text = title
        content.textProperties.numberOfLines = 0
        cell.contentConfiguration = content
        let name = path == "/" ? "/" : (path as NSString).lastPathComponent
        let button = UIButton(type: .system).then {
            $0.setTitle(name, for: .normal)
            $0.titleLabel?.font = .preferredFont(forTextStyle: .body)
            $0.titleLabel?.adjustsFontForContentSizeCategory = true
            $0.titleLabel?.lineBreakMode = .byTruncatingTail
            $0.accessibilityLabel = title
            $0.accessibilityValue = path
            $0.showsMenuAsPrimaryAction = true
        }
        button.menu = UIMenu(children: [
            UIAction(title: String(localized: "Choose Folder"), image: UIImage(systemName: "folder")) { [weak self] _ in
                self?.chooseImportDirectory()
            },
            UIAction(
                title: String(localized: "Restore Default"),
                image: UIImage(systemName: "arrow.counterclockwise"),
                attributes: preferences.customImportDirectory == nil ? .disabled : [],
            ) { [weak self] _ in self?.setImportDirectory(nil) },
        ])
        button.sizeToFit()
        button.frame.size.width = min(button.frame.width, tableView.bounds.width / 3)
        cell.editingAccessoryView = button
        cell.accessoryView = button
        return cell
    }

    private func chooseImportDirectory() {
        Task { [weak self, session, preferences] in
            await session.ready()
            let documents = session.local.documentsPath
            let saved = preferences.customImportDirectory ?? documents
            let start = (try? await session.validatedImportDirectory(saved)) ?? documents
            guard let self, viewIfLoaded?.window != nil, presentedViewController == nil else { return }
            let picker = SaveDestinationViewController(
                directory: URL(fileURLWithPath: start, isDirectory: true),
                choosesFolder: true,
                link: session.link,
            ) { [weak self] folder in
                Task { await self?.saveImportDirectory(folder.path) }
            }
            presentAsSheet(UINavigationController(rootViewController: picker))
        }
    }

    private func saveImportDirectory(_ path: String) async {
        do {
            _ = try await session.validatedImportDirectory(path)
            setImportDirectory(path)
        } catch {
            presentMessage(
                String(localized: "Import Location Unavailable"),
                message: FailureMessage.text(for: error, whileWriting: true),
            )
        }
    }

    private func setImportDirectory(_ path: String?) {
        preferences.customImportDirectory = path
        tableView.reloadWithAnimation()
    }

    /// A pull-down button rather than a pushed list of radio rows. The three
    /// fixed answers sit above the same Favorites / Mount Points / Recents
    /// submenus every Go menu draws — a folder the user already
    /// bookmarked is the likeliest fourth answer, and building it out of
    /// `FilaMenu.collections` means it stays the same list in both places.
    private func launchLocationCell(_ cell: UITableViewCell) -> UITableViewCell {
        let title = String(localized: "Open at Launch")
        var content = cell.defaultContentConfiguration()
        content.text = title
        content.textProperties.numberOfLines = 0
        cell.contentConfiguration = content

        let selected = preferences.launchLocation
        let button = UIButton(type: .system).then {
            $0.setTitle(Self.name(of: selected), for: .normal)
            $0.titleLabel?.font = .preferredFont(forTextStyle: .body)
            $0.titleLabel?.adjustsFontForContentSizeCategory = true
            $0.accessibilityLabel = title
            // The label names the setting, so the chosen folder has to be the
            // value or it is lost behind it.
            $0.accessibilityValue = Self.name(of: selected)
            $0.showsMenuAsPrimaryAction = true
        }
        let choose: (LaunchLocation) -> Void = { [weak self] location in
            self?.preferences.launchLocation = location
            self?.tableView.reloadWithAnimation()
        }
        let fixed: [UIMenuElement] = [LaunchLocation.root, .home, .lastVisited].map { location in
            UIAction(
                title: Self.name(of: location),
                state: selected == location ? .on : .off,
            ) { _ in choose(location) }
        }
        button.menu = UIMenu(children: FilaMenu.groups(
            fixed,
            FilaMenu.collections { path in choose(.folder(path)) },
        ))
        button.sizeToFit()
        cell.editingAccessoryView = button
        cell.accessoryView = button
        return cell
    }

    private static func name(of location: LaunchLocation) -> String {
        switch location {
        case .root: String(localized: "Root")
        case .home: String(localized: "Home")
        case .lastVisited: String(localized: "Last Visited")
        // The folder's own name, not its path: the button is one line beside
        // a title and a full path would push the row's own label off it.
        case let .folder(path): path == "/" ? "/" : (path as NSString).lastPathComponent
        }
    }

}
