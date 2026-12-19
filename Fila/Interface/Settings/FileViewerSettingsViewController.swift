import FilaBackendUI
import FilaFormats
import UIKit
import UniformTypeIdentifiers

final class FileViewerSettingsViewController: UITableViewController {
    enum Page {
        case associations
        case chooseViewer(FileAssociation)
        case viewers
        case archive
    }

    private enum Row {
        case association(FileAssociation)
        case viewer(FileFormat)
        case choice(FileFormat?)
        case archiveAction(AppPreferences.ArchiveTapAction)
    }

    private struct Section {
        var header: String?
        var footer: String?
        let rows: [Row]
    }

    private let page: Page
    private let preferences = AppPreferences.shared
    private var sections: [Section] = []

    init(_ page: Page) {
        self.page = page
        super.init(style: .insetGrouped)
        navigationItem.backButtonDisplayMode = .minimal
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "ViewerSetting")
        switch page {
        case .associations:
            title = String(localized: "File Associations")
            sections = FileAssociation.Group.allCases.map { group in
                var associations = group.associations
#if !FILA_FULL
                associations.removeAll { $0.suggestedFormat == .assetCatalog }
#endif
                return Section(header: group.settingsTitle, rows: associations.map(Row.association))
            }
        case let .chooseViewer(association):
            title = String(localized: "Choose Viewer")
            sections = [
                Section(
                    header: association.settingsTitle,
                    footer: String(localized: "This choice applies when opening files of this type in Fila."),
                    rows: [.choice(nil)] + association.formats.map { .choice($0) },
                ),
            ]
        case .viewers:
            title = String(localized: "File Viewers")
            sections = [Section(rows: FileFormat.settingsViewers.map(Row.viewer))]
        case .archive:
            title = FileFormat.archive.settingsName
            sections = [
                Section(
                    header: String(localized: "When Tapping an Archive"),
                    footer: String(localized: "Applies to archives such as ZIP, RAR, and 7z."),
                    rows: AppPreferences.ArchiveTapAction.allCases.map(Row.archiveAction),
                ),
            ]
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        tableView.reloadData()
    }

    override func numberOfSections(in _: UITableView) -> Int {
        sections.count
    }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        sections[section].header
    }

    override func tableView(_: UITableView, titleForFooterInSection section: Int) -> String? {
        sections[section].footer
    }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].rows.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "ViewerSetting", for: indexPath)
        var content = UIListContentConfiguration.valueCell()
        let iconSize = CGSize(width: FilaUI.IconSize.file, height: FilaUI.IconSize.file)
        content.imageProperties.maximumSize = iconSize
        content.textProperties.lineBreakMode = .byTruncatingTail
        content.secondaryTextProperties.lineBreakMode = .byTruncatingTail
        cell.accessoryType = .none
        cell.selectionStyle = .default
        cell.accessibilityTraits.remove(.selected)
        switch sections[indexPath.section].rows[indexPath.row] {
        case let .association(association):
            content.text = ".\(association.suffix)"
            content.image = FilePresentation.image(kind: .regular, name: "file." + association.suffix)
            let format = preferences.associatedFormat(for: association) ?? association.suggestedFormat
            content.secondaryText = format.settingsName
            cell.accessoryType = .disclosureIndicator
        case let .viewer(format):
            content.text = format.settingsName
            content.image = format.settingsIcon
            if format == .archive {
                content.secondaryText = preferences.archiveTapAction.settingsTitle
                cell.accessoryType = .disclosureIndicator
            } else {
                cell.selectionStyle = .none
            }
        case let .choice(format):
            if case let .chooseViewer(association) = page {
                content.text = format?.settingsName ?? String(localized: "Automatic Detection")
                content.image = format?.settingsIcon
                content.imageProperties.reservedLayoutSize = iconSize
                content.secondaryText = format == nil ? association.suggestedFormat.settingsName : nil
                markSelected(preferences.associatedFormat(for: association) == format, on: cell)
            }
        case let .archiveAction(action):
            content.text = action.settingsTitle
            markSelected(preferences.archiveTapAction == action, on: cell)
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
        if case let .viewer(format) = sections[indexPath.section].rows[indexPath.row], format != .archive {
            return nil
        }
        return indexPath
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch sections[indexPath.section].rows[indexPath.row] {
        case let .association(association):
            navigationController?.pushViewController(FileViewerSettingsViewController(.chooseViewer(association)), animated: true)
        case .viewer(.archive):
            navigationController?.pushViewController(FileViewerSettingsViewController(.archive), animated: true)
        case let .choice(format):
            guard case let .chooseViewer(association) = page else { return }
            preferences.setAssociatedFormat(format, for: association)
            tableView.reloadData()
        case let .archiveAction(action):
            preferences.archiveTapAction = action
            tableView.reloadData()
        case .viewer:
            break
        }
    }

    private func markSelected(_ isSelected: Bool, on cell: UITableViewCell) {
        guard isSelected else { return }
        cell.accessoryType = .checkmark
        cell.accessibilityTraits.insert(.selected)
    }
}

private extension FileAssociation {
    var settingsTitle: String {
        let description: String?
        switch suffix {
        case "apng": description = UTType.png.localizedDescription
        case "jfif": description = UTType.jpeg.localizedDescription
        case "ts": description = "TypeScript"
        case "key": description = "Keynote"
        case "car": description = String(localized: "Asset Catalog")
        case "so", "elf", "bin", "wasm": description = nil
        default:
            if let type = UTType(filenameExtension: suffix), !type.isDynamic, type != .data, type != .item {
                description = type.localizedDescription
            } else {
                description = nil
            }
        }
        return description.map { ".\(suffix) · \($0)" } ?? ".\(suffix)"
    }
}

private extension FileAssociation.Group {
    var settingsTitle: String {
        switch self {
        case .images: String(localized: "Images and Resources")
        case .documents: String(localized: "Documents")
        case .fonts: String(localized: "Fonts")
        case .textAndData: String(localized: "Text and Data")
        case .sourceCode: String(localized: "Source Code and Scripts")
        case .web: String(localized: "Web and Front End")
        case .propertyLists: String(localized: "Property Lists and Project Files")
        case .media: String(localized: "Audio and Video")
        case .archives: String(localized: "Archives and Packages")
        case .binaryData: String(localized: "Databases and Binary Files")
        }
    }
}

private extension AppPreferences.ArchiveTapAction {
    var settingsTitle: String {
        switch self {
        case .browse: String(localized: "Browse Contents")
        case .extract: String(localized: "Extract")
        }
    }
}
