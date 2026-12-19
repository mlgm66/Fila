import FilaBackendUI
import FilaClient
import FilaProtocol
import UIKit

/// Native grouped settings with direct feature, diagnostic and about destinations.
final class SettingsViewController: UIViewController {
    private enum Page { case main, about }
    private let page: Page

    convenience init() {
        self.init(page: .main)
    }

    private init(page: Page) {
        self.page = page
        super.init(nibName: nil, bundle: nil)
        navigationItem.backButtonDisplayMode = .minimal
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    private enum Section: Hashable {
        case groups
        case operations
        case connectivity
        case about
        case branding
        case backends
    }

    /// One case per row, so the snapshot is a list of facts rather than a list
    /// of view models. Everything a row draws is read from `AppPreferences` or
    /// from `hello` at configure time, which is why flipping a switch needs no
    /// mirrored copy of the setting to keep in step.
    private enum Row: Hashable {
        case general, fileAssociations, fileViewers, sharing, servers, about
        case tasks
        case log
        case version
        case upstreamSource, currentSource, socialProfile
        case daemon
        case protocolVersion
        case installRoot
        case license
        /// One bootstrapped module, by its bundle identifier: which modules
        /// this build composed over is itself the answer, and the two
        /// compositions differ.
        case backend(String)

        var externalURL: URL? {
            switch self {
            case .upstreamSource: URL(string: "https://github.com/owngoal-dev/Fila")
            case .currentSource: URL(string: "https://github.com/mlgm66/Fila")
            case .socialProfile: URL(string: "https://x.com/mlgm66")
            default: nil
            }
        }
    }

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Row>!

    /// Nil until the daemon answers, which is what the About section says while
    /// it waits. Never a failure: the daemon is on-demand.
    private var hello: LocalHello?

    override func viewDidLoad() {
        super.viewDidLoad()
        switch page {
        case .main: title = String(localized: "Settings")
        case .about: title = String(localized: "Details")
        }
        view.backgroundColor = .systemGroupedBackground

        collectionView = makeInsetGroupedList(bottomInset: page == .main ? 0 : FilaUI.Spacing.settingsTail)
        buildDataSource()
        apply()

        if page == .about {
            Task { [weak self] in
                let hello = await FileSession.shared.ready()
                self?.hello = hello
                self?.apply()
            }
        }
    }

    // MARK: - Content

    private func buildDataSource() {
        let cell = UICollectionView.CellRegistration<UICollectionViewListCell, Row> { [weak self] cell, _, row in
            self?.configure(cell, for: row)
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { collection, indexPath, row in
            collection.dequeueConfiguredReusableCell(using: cell, for: indexPath, item: row)
        }
        dataSource.installGroupedHeadersAndFooters(
            header: Self.header,
            footer: { [weak self] section, content in
                content.text = self?.footer(for: section)
                if section == .branding {
                    content.textProperties.alignment = .center
                    content.textProperties.numberOfLines = 0
                    content.directionalLayoutMargins.top = FilaUI.Spacing.settingsTail
                    content.directionalLayoutMargins.bottom = FilaUI.Spacing.settingsTail
                }
            },
        )
    }

    private func apply() {
        var snapshot = NSDiffableDataSourceSnapshot<Section, Row>()
        switch page {
        case .main:
            snapshot.appendSections([.groups, .operations, .connectivity, .about, .branding])
            // Servers only where a module offers a way to add one: a
            // build without a remote module has no page to push.
            let servers: [Row] = BackendComposition.registry.connectionSetups.isEmpty ? [] : [.servers]
            snapshot.appendItems([.general, .fileAssociations, .fileViewers], toSection: .groups)
            snapshot.appendItems([.tasks, .log], toSection: .operations)
            snapshot.appendItems([.sharing] + servers, toSection: .connectivity)
            snapshot.appendItems([.version, .upstreamSource, .currentSource, .socialProfile, .about, .license], toSection: .about)
        case .about:
            snapshot.appendSections([.about, .backends])
            snapshot.appendItems([.daemon, .protocolVersion, .installRoot], toSection: .about)
            snapshot.appendItems(
                BackendComposition.registry.modules.map { Row.backend($0.bundleIdentifier) },
                toSection: .backends,
            )
        }
        // Reload rather than apply: the item identifiers never change, so a
        // plain apply after the handshake lands would be an empty diff and the
        // About section would still say "Connecting…".
        dataSource.applySnapshotUsingReloadData(snapshot)
    }

    // MARK: - Rows

    private func configure(_ cell: UICollectionViewListCell, for row: Row) {
        cell.accessibilityTraits.remove(.link)
        switch row {
        case .general:
            configureDisclosure(cell, title: String(localized: "General"))
        case .fileAssociations:
            configureDisclosure(cell, title: String(localized: "File Associations"))
        case .fileViewers:
            configureDisclosure(cell, title: String(localized: "File Viewers"))
        case .sharing:
            configureDisclosure(cell, title: String(localized: "File Sharing"))
        case .tasks:
            configureDisclosure(cell, title: String(localized: "Tasks"))
        case .servers:
            configureDisclosure(cell, title: String(localized: "Servers"))
        case .about:
            configureDisclosure(cell, title: String(localized: "Details"))
        case .log:
            configureDisclosure(cell, title: String(localized: "Log"))
        case .version:
            configureFact(cell, title: String(localized: "Version"), value: Self.version(of: .main))
        case .upstreamSource:
            configureLink(cell, title: String(localized: "Upstream Source"), value: "owngoal-dev/Fila")
        case .currentSource:
            configureLink(cell, title: String(localized: "Current Source"), value: "mlgm66/Fila")
        case .socialProfile:
            configureLink(cell, title: "X", value: "@mlgm66")
        case .daemon:
            configureFact(cell, title: String(localized: "Daemon"), value: daemonState)
        case .protocolVersion:
            // The protocol is what the two processes agreed on, so with no
            // daemon there is nothing to report — the version this build was
            // compiled with is not an agreement with anybody.
            configureFact(
                cell,
                title: String(localized: "Protocol Version"),
                value: privileged.map { String($0.protocolVersion) } ?? "—",
            )
        case .installRoot:
            // Likewise the bootstrap prefix: `InstallRoot` derives it from the
            // daemon's own `proc_pidpath`, and there is no daemon here.
            configureFact(
                cell,
                title: String(localized: "Install Root"),
                value: privileged.map { $0.installRoot.isEmpty ? "/" : $0.installRoot } ?? "—",
            )
        case .license:
            configureDisclosure(cell, title: String(localized: "Open Source Licenses"))
        case let .backend(identifier):
            // The framework's own name and its own version: a module is
            // identified by the bundle it was loaded from, and a stale one
            // beside a fresh app is exactly what this row is for.
            let module = BackendComposition.registry.modules.first { $0.bundleIdentifier == identifier }
            configureFact(
                cell,
                title: module?.frameworkName ?? identifier,
                value: Self.version(of: Bundle(identifier: identifier)),
            )
        }
    }

    /// The handshake, but only when it came from `filad`. Every About row that
    /// describes the daemon reads this instead of `hello`, so none of them can
    /// report a daemon fact for a build that has no daemon.
    private var privileged: LocalHello? {
        hello?.isPrivileged == true ? hello : nil
    }

    /// Four states, not two. "Connecting…" is the honest answer while the
    /// handshake is out — `filad` is on-demand and a miss only means launchd
    /// has not spawned it yet — but it stops being honest the moment the app
    /// has settled on running without it, and the user is owed that. A build
    /// sealed in its own container has no daemon to wait for at all, and
    /// "Not Running" would read as something the user could fix.
    private var daemonState: String {
        switch hello?.backend {
        case .none: String(localized: "Connecting…")
        case .daemon: String(localized: "Connected")
        case .local(.container): String(localized: "Sandboxed")
        case .local(.user): String(localized: "Not Running")
        }
    }

    /// Disclosure rows push; switches and menus act in place.
    private func configureDisclosure(_ cell: UICollectionViewListCell, title: String) {
        var content = UIListContentConfiguration.cell()
        content.text = title
        cell.contentConfiguration = content
        cell.accessories = [.disclosureIndicator()]
    }

    private func configureFact(_ cell: UICollectionViewListCell, title: String, value: String) {
        var content = UIListContentConfiguration.valueCell()
        content.text = title
        content.secondaryText = value
        content.secondaryTextProperties.numberOfLines = 0
        cell.contentConfiguration = content
        cell.accessories = []
    }

    private func configureLink(_ cell: UICollectionViewListCell, title: String, value: String) {
        configureFact(cell, title: title, value: value)
        let symbol = UIImage.SymbolConfiguration(textStyle: .footnote)
        let arrow = UIImageView(image: UIImage(systemName: "arrow.up.right", withConfiguration: symbol))
        arrow.isAccessibilityElement = false
        cell.accessories = [.customView(configuration: .init(customView: arrow, placement: .trailing()))]
        cell.accessibilityTraits.insert(.link)
    }

    // MARK: - Text

    private static func header(for section: Section) -> String? {
        switch section {
        case .groups: nil
        case .operations: String(localized: "Operations")
        case .connectivity: String(localized: "Connectivity")
        case .backends: String(localized: "Backends")
        case .about: String(localized: "About")
        case .branding: nil
        }
    }

    private func footer(for section: Section) -> String? {
        switch section {
        case .branding:
            String(localized: "Original project OwnGoal Studio · Fork maintained by mlgm")
        case .about:
            // The only place a user is ever told they are running the
            // unprivileged build, so it says what is true and what to do about
            // it. Two different sentences because they are two very different
            // situations: a TrollStore install browses most of the device,
            // while a sideloaded one is sealed in its own container, and
            // telling the first user they can see nothing would read as the app
            // being broken.
            switch hello?.backend {
            case .none, .daemon:
                nil
            case .local(.user):
                String(localized: "Fila is running without root access. It can read most of the device, but it can only change files that belong to it. Install the Fila .deb on a supported device for full access.")
            case .local(.container):
                String(localized: "Fila is running without root access. iOS limits it to its own files and the files you open in it. Install the Fila .deb on a supported device for full access.")
            }
        case .groups, .operations, .connectivity, .backends:
            nil
        }
    }

    private static func version(of bundle: Bundle?) -> String {
        guard let short = bundle?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else { return "—" }
        let parts = short.split(separator: ".")
        return parts.count == 3 && parts.last == "0" ? parts.prefix(2).joined(separator: ".") : short
    }
}

extension SettingsViewController: UICollectionViewDelegate {
    func collectionView(_: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        let row = dataSource.itemIdentifier(for: indexPath)
        if row == .tasks || row?.externalURL != nil {
            return true
        }
        return [.general, .fileAssociations, .fileViewers, .sharing, .servers, .about, .license, .log].contains(row)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        let row = dataSource.itemIdentifier(for: indexPath)
        if let url = row?.externalURL {
            UIApplication.shared.open(url)
            return
        }
        // Pushed rather than presented: settings is itself usually a sheet, and
        // a sheet over a sheet leaves either screen at half the height it needs.
        switch row {
        case .general:
            navigationController?.pushViewController(GeneralSettingsViewController(), animated: true)
        case .fileAssociations:
            navigationController?.pushViewController(FileViewerSettingsViewController(.associations), animated: true)
        case .fileViewers:
            navigationController?.pushViewController(FileViewerSettingsViewController(.viewers), animated: true)
        case .sharing:
            navigationController?.pushViewController(FileSharingViewController(), animated: true)
        case .tasks:
            navigationController?.pushViewController(TransfersViewController(), animated: true)
        case .license:
            navigationController?.pushViewController(LicensesViewController(), animated: true)
        case .log:
            // The page is pushed full: both processes' lines are in it, and
            // it is parked at the newest, before the transition starts.
            Task { [weak self] in
                let log = LogViewController()
                await log.loadEverything()
                guard let self, let navigation = navigationController, navigation.topViewController === self
                else { return }
                navigation.pushViewController(log, animated: true)
            }
        case .servers:
            navigationController?.pushViewController(ServersSettingsViewController(), animated: true)
        case .about:
            navigationController?.pushViewController(SettingsViewController(page: .about), animated: true)
        default:
            break
        }
    }
}

extension UIViewController {
    /// Settings from a screen that has no room for it in its own hierarchy —
    /// the browser's ⋯ menu. The navigation controller and the Close button are
    /// this presentation's business, not the settings screen's.
    func presentSettings() {
        let settings = SettingsViewController()
        let navigation = UINavigationController(rootViewController: settings)
        settings.navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "checkmark"),
            primaryAction: UIAction { [weak navigation] _ in navigation?.dismiss(animated: true) },
        )
        settings.navigationItem.rightBarButtonItem?.accessibilityLabel = String(localized: "Close")
        if (presentedViewController as? UINavigationController)?.viewControllers.first is SidebarViewController {
            dismiss(animated: true) { [weak self] in self?.presentAsSheet(navigation) }
        } else {
            presentAsSheet(navigation)
        }
    }
}
