import AlertController
import FilaBackendUI
import FilaClient
import FilaFormats
import FilaLog
import FilaProtocol
import SnapKit
import UIKit

/// The seam between the browser and everything that opens a file.
///
/// The browser knows this one function and nothing else about viewers, so
/// adding a format is adding a file here — never a change to the list. That is
/// the whole reason the registry exists rather than a `switch` in the browser.
@MainActor
enum ViewerRegistry {
    enum Opening {
        case viewer(UIViewController)
        case extractArchive
        case unsupported
    }

    static func prepareOpening(
        for details: FileDetails,
        link: any LocalFileAccess,
        gallery: ImageGallery?,
        snapshot: StagedViewerFile?,
        allowsArchiveExtraction: Bool,
    ) async -> Opening {
        let kind = details.node.kind == .symbolicLink ? details.node.link?.resolvedKind : details.node.kind
        guard kind == .regular else { return .unsupported }
        let viewer = ViewerContainerViewController(details: details, link: link, gallery: gallery, snapshot: snapshot)
        let allowsExtraction = allowsArchiveExtraction && snapshot == nil
            && AppPreferences.shared.archiveTapAction == .extract && FileActions.canExtractOnTap(details.node.name)
        return await viewer.prepare(allowsExtraction: allowsExtraction)
    }

    /// The format-to-viewer table. The only place the mapping is written down.
    static func viewer(
        for format: FileFormat,
        details: FileDetails,
        file: DescriptorFile,
        link: any LocalFileAccess,
        gallery: ImageGallery?,
        snapshot: StagedViewerFile?,
    ) async throws -> UIViewController {
        let canWrite = snapshot == nil
        return switch format {
        case .propertyList:
            PropertyListEditorViewController(details: details, file: file, link: link, canWrite: canWrite)
        case .machO:
            MachOInspectorViewController(details: details, file: file, link: link)
        case .archive:
            ArchiveBrowserViewController(details: details, link: link, snapshot: snapshot)
        case .assetCatalog:
#if FILA_FULL
            try await catalogViewer(file, title: details.node.name)
#else
            HexViewerViewController(details: details, file: file, link: link, canWrite: canWrite)
#endif
        case .image:
            ImageViewerViewController(details: details, file: file, gallery: gallery)
        case .audio:
            MediaPlayerViewController(details: details, file: file, isVideo: false, includeFolder: snapshot == nil)
        case .video:
            MediaPlayerViewController(details: details, file: file, isVideo: true)
        case .pdf:
            PDFViewerViewController(details: details, file: file)
        case .document:
            DocumentViewerViewController(details: details, file: file)
        case .font:
            FontViewerViewController(file: file, name: (details.path as NSString).lastPathComponent)
        case .html:
            TextPreviewViewController(title: (details.path as NSString).lastPathComponent, source: .file(file), format: .html)
        case .records:
            TextPreviewViewController(
                title: (details.path as NSString).lastPathComponent, source: .file(file),
                format: TextPreview(recordFileName: details.path),
            )
        case .text:
            TextViewerViewController(details: details, file: file, link: link, canWrite: canWrite)
        case .sqlite:
            SQLiteViewerViewController(details: details, file: file, link: link, isSourceCopy: snapshot != nil)
        case .binary:
            HexViewerViewController(details: details, file: file, link: link, canWrite: canWrite)
        }
    }

#if FILA_FULL
    private static func catalogViewer(_ file: DescriptorFile, title: String) async throws -> ImageViewerViewController {
        let catalog = try await AssetCatalogPreview.open(file)
        let first = try await catalog.firstImage()
        let entries = catalog.entries
        let entry = entries[first.index]
        let current = ImagePageViewController(index: first.index, name: entry.name, size: entry.size, image: first.image)
        let overview = ImageOverview(title: title, count: entries.count, showsDimensions: true) { index in
            let entry = entries[index]
            return ImageOverview.Item(name: entry.name, size: entry.size, fileIcon: nil)
        } thumbnail: { index in
            await catalog.thumbnail(entries[index])
        }
        return ImageViewerViewController(current: current, overview: overview) { index in
            let entry = entries[index]
            return ImagePageViewController(index: index, name: entry.name, size: entry.size) {
                await catalog.image(entry)
            }
        }
    }
#endif
}

/// Opens the file once, detects what it is, and hosts the viewer that resulted.
///
/// One descriptor for the whole screen: the container opens it, reads the
/// detection window, and hands ownership to the child. Detecting in one place
/// and opening in another would mean two `open(2)`s per tap, and on a device
/// each one is a round trip to a daemon that may still be launching.
final class ViewerContainerViewController: TabContentViewController {
    /// 预览器自己的操作放在更多菜单中。
    var childMenuElements: [UIMenuElement] = []
    /// Editors request a visible presenter only when a save/discard prompt is
    /// needed. Closing a clean background tab never needs to display its page.
    var confirmReplacement: ((_ prepareToPresent: () -> Void, _ replace: @escaping () -> Void) -> Void)?

    /// The file on screen. A gallery moves it when the user swipes to another
    /// image (`follow`), and everything the screen does to "this file" reads it.
    private var details: FileDetails
    private let link: any LocalFileAccess
    private var gallery: ImageGallery?
    private let snapshot: StagedViewerFile?
    private var child: UIViewController?
    private var detectedFormat: FileFormat?
    private var imageFormat: FileFormat = .image
    /// What the bytes alone say, without the name — the archive browser for a
    /// ZIP, hex for an OLE compound file, text for RTF. A document opens in
    /// it when it is empty or too large.
    private var contentFormat: FileFormat = .binary
    private lazy var menuItem: UIBarButtonItem = {
        let item = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: UIMenu())
        item.accessibilityLabel = String(localized: "More")
        return item
    }()
    private var fileName: String {
        (details.path as NSString).lastPathComponent
    }

    init(details: FileDetails, link: any LocalFileAccess, gallery: ImageGallery?, snapshot: StagedViewerFile?) {
        self.details = details
        self.link = link
        self.gallery = gallery
        self.snapshot = snapshot
        super.init(nibName: nil, bundle: nil)
        title = fileName
        trailingNavigationItems = [menuItem]
        setMenusEnabled(false)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
    }

    fileprivate func prepare(allowsExtraction: Bool) async -> ViewerRegistry.Opening {
        do {
            let file = try await DescriptorFile.open(details.path, link: link)
            let head = try file.read(at: 0, count: FileFormat.detectionByteCount)
            let automaticFormat = FileFormat.detect(head: head, name: fileName)
            contentFormat = FileFormat.detect(head: head, name: "")
            var format = AppPreferences.shared.associatedFormat(for: fileName) ?? automaticFormat
            if allowsExtraction, format == .archive, automaticFormat == .archive,
               await isArchive(file)
            {
                return .extractArchive
            }
            // A document with nothing in it, or too much to draw, opens as its
            // bytes: an empty `.rtf` is a text file to write in, and a 300 MB
            // `.docx` browses as the archive it is.
            if format == .document, file.byteCount == 0
                || (try? PreviewLimits.validate(byteCount: file.byteCount, format: format)) == nil
            {
                format = contentFormat
            }
#if FILA_FULL
            if automaticFormat == .assetCatalog || format == .assetCatalog { imageFormat = .assetCatalog }
#else
            if format == .assetCatalog { format = .binary }
#endif
            // Detection is a guess from the first bytes and it will eventually
            // be wrong on a jailbroken filesystem. The line says which guess it
            // made, which is the difference between "the editor is broken" and
            // "that plist is not a plist".
            FilaLog.info("open \(details.path) as \(format) (\(details.node.size) bytes)")
            try await present(format: format, file: file)
        } catch {
            FilaLog.warning("open \(details.path) failed: \(Self.describe(error))")
            present(failure: error)
        }
        return .viewer(self)
    }

    private func isArchive(_ file: DescriptorFile) async -> Bool {
        if contentFormat == .archive { return true }
        guard let descriptor = try? file.duplicate() else { return false }
        return await Task.detached(priority: .userInitiated) {
            defer { Darwin.close(descriptor) }
            do {
                let reader = try ArchiveReader(descriptor: descriptor)
                return try reader.next() != nil
            } catch FormatFailure.wrongPassword {
                return true
            } catch {
                return false
            }
        }.value
    }

    /// A `FilaFailure` in the log's own words, anything else as itself.
    private static func describe(_ error: Error) -> String {
        (error as? FilaFailure).map { FilaLog.describe($0) } ?? "\(error)"
    }

    private func present(format: FileFormat, file: DescriptorFile) async throws {
        try PreviewLimits.validate(byteCount: file.byteCount, format: format)
        let viewer = try await ViewerRegistry.viewer(
            for: format, details: details, file: file, link: link, gallery: gallery, snapshot: snapshot,
        )
        if let imageViewer = viewer as? ImageViewerViewController {
            await imageViewer.prepare()
        } else if let preparable = viewer as? PreviewPreparing {
            await preparable.prepare(within: preparable.preparationBudget)
        }
        try Task.checkCancellation()
        detectedFormat = format
        // Cleared before the child loads, because the child sets it while its
        // view is being made and clearing afterwards would wipe it.
        childMenuElements = []
        confirmReplacement = nil
        embed(viewer)
        refreshBarItems()
        setMenusEnabled(true)
    }

    private func present(failure: Error) {
        // Never `localizedDescription`: this is usually a `FilaFailure` from the
        // open, and that type has no `LocalizedError`, so the raw description is
        // "(FilaProtocol.FilaFailure error 1.)" — filling the screen with the
        // one message a user can neither read nor act on.
        let message = FailureMessage.text(for: failure)
        if canChangePermissions(after: failure) {
            present(failurePage: ViewerFailureViewController(
                message: message + "\n\n"
                    + String(localized: "Change the file's permissions in Properties, then open it again."),
                button: String(localized: "Change Permissions…"),
            ) { [weak self] in
                self?.showProperties()
            })
        } else {
            present(failurePage: ViewerFailureViewController(message: message))
        }
    }

    private func present(failurePage: ViewerFailureViewController) {
        childMenuElements = []
        confirmReplacement = nil
        embed(failurePage)
        refreshBarItems()
        setMenusEnabled(true)
    }

    private func embed(_ controller: UIViewController) {
        if let child {
            child.willMove(toParent: nil)
            child.view.removeFromSuperview()
            child.removeFromParent()
        }

        child = controller
        loadViewIfNeeded()
        embedViewerChild(controller, in: view)
    }

    /// The child owns the screen's title, its buttons and its refusal to be
    /// left; the container is a frame. A child's own navigation item is never
    /// the one the bar reads, so what it puts there is copied here — and a
    /// child whose buttons change calls this again.
    ///
    /// "Open as" is the container's own, and the escape hatch for when
    /// detection guessed wrong, which on a jailbroken filesystem it eventually
    /// will: an extensionless file whose first bytes happen to be printable is
    /// text until someone says otherwise.
    func refreshBarItems() {
        let item = child?.navigationItem
        navigationItem.title = item?.title ?? fileName
        navigationItem.prompt = nil
        navigationItem.hidesBackButton = item?.hidesBackButton ?? false
        navigationItem.scrollEdgeAppearance = item?.scrollEdgeAppearance
        isModalInPresentation = child?.isModalInPresentation ?? false
        navigationController?.isModalInPresentation = isModalInPresentation

        var choices: [FileFormat] = [.text, .binary, .propertyList, .machO, .archive, imageFormat]
        let namedFormat = FileFormat.detect(name: fileName)
        let compatible: [FileFormat] = [.document, .font, .html, .records, .sqlite, .pdf, .audio, .video]
        for format in compatible where namedFormat == format || contentFormat == format || detectedFormat == format {
            choices.append(format)
        }
        let openAs = UIMenu(
            title: String(localized: "Open As"),
            image: UIImage(systemName: "doc.text.magnifyingglass"),
            options: .singleSelection,
            children: choices.map { format in
                UIAction(title: format.menuName, state: format == detectedFormat ? .on : .off) { [weak self] _ in
                    self?.reopen(as: format)
                }
            },
        )
        menuItem.menu = UIMenu(children: viewerMoreElements(openAs: openAs))
        refreshTitleMenu()
        let primaryItem = (child as? TabContentViewController)?.trailingNavigationItems.first
        trailingNavigationItems = [menuItem, primaryItem].compactMap(\.self)
        let leadingItems = item?.leftBarButtonItems ?? []
        if let shell, shell.content.visibleTop === self {
            shell.configureSidebarButton(for: self, leadingItems: leadingItems)
        } else if (navigationItem.leftBarButtonItems ?? []) != leadingItems {
            navigationItem.leftBarButtonItems = leadingItems.isEmpty ? nil : leadingItems
        }
    }

    func followMusic(_ details: FileDetails) {
        self.details = details
        refreshBarItems()
    }

    /// The title and file menu follow the gallery. Until that file's details
    /// arrive — or if they never do — the menu stays off: everything in it
    /// acts on `details`, and that is still the image just left.
    func follow(_ details: FileDetails?, galleryIndex: Int, contentFormat: FileFormat?) {
        guard var gallery, gallery.entries.indices.contains(galleryIndex) else { return }
        gallery.index = galleryIndex
        self.gallery = gallery
        if let details {
            self.details = details
        }
        self.contentFormat = contentFormat ?? .binary
        title = child?.title ?? fileName
        refreshBarItems()
        setMenusEnabled(details != nil)
    }

    private func setMenusEnabled(_ enabled: Bool) {
        menuItem.isEnabled = enabled
        refreshTitleMenu()
    }

    private func refreshTitleMenu() {
        let isEnabled = menuItem.isEnabled && viewIfLoaded?.isUserInteractionEnabled == true
        if isEnabled {
            navigationItem.setFileTitleMenu { [weak self] in
                guard let self, menuItem.isEnabled, view.isUserInteractionEnabled else { return [] }
                return titleMenuElements()
            }
        } else {
            navigationItem.clearFileTitleMenu()
        }
    }

    private func fileActions() -> FileActions {
        let directory = (details.path as NSString).deletingLastPathComponent
        return FileActions(presenter: self, directory: directory) { [weak self] in
            guard let self, let navigation = navigationController,
                  navigation.topViewController === self,
                  let index = navigation.viewControllers.firstIndex(where: { $0 === self }), index > 0 else { return }
            navigation.popToViewController(navigation.viewControllers[index - 1], animated: true)
        }
    }

    private func confirmFileAction(_ action: @escaping () -> Void) {
        guard menuItem.isEnabled, view.isUserInteractionEnabled else { return }
        let perform = { [weak self] in
            guard let self, navigationController?.topViewController === self else { return }
            action()
        }
        if let confirmReplacement {
            confirmReplacement({}, perform)
        } else {
            perform()
        }
    }

    private func titleMenuElements() -> [UIMenuElement] {
        let actions = fileActions()
        if detectedFormat == .assetCatalog, let viewer = child as? ImageViewerViewController {
            return viewer.catalogTitleMenu(actions: actions, path: details.path)
        }
        let mediaFormat: FileFormat? = contentFormat == .image ? .image : detectedFormat == .video ? .video : nil
        if let snapshot {
            let share = actions.shareAction { actions.share(snapshot) }
            let save = actions.saveToPhotosAction(for: details.path, format: mediaFormat, snapshot: snapshot)
            return [share, save].compactMap { $0 }
        }
        return actions.titleMenuElements(
            for: details.path,
            isFolder: false,
            supportsSharing: details.node.isShareable,
            mediaFormat: mediaFormat,
            allowsMutation: !details.isDestructionProtected,
            confirm: { [weak self] in self?.confirmFileAction($0) },
        )
    }

    private func viewerMoreElements(openAs: UIMenu) -> [UIMenuElement] {
        guard snapshot == nil else { return FilaMenu.groups(childMenuElements, [openAs]) }
        return fileActions().menuElements(
            for: details.path,
            node: details.node,
            additional: childMenuElements,
            viewAs: openAs,
            includesProperties: false,
            includesShare: false,
            offersExtraction: detectedFormat != .archive,
            confirm: { [weak self] in self?.confirmFileAction($0) },
        ).viewerMore
    }

    /// Whether the open was refused for the file's mode or flags, and
    /// Properties could change them: the daemon changes anything as root,
    /// and without it the app changes only what its own user owns. Not the
    /// daemon refusing the app, which carries no errno.
    private func canChangePermissions(after error: Error) -> Bool {
        guard snapshot == nil, let failure = error as? FilaFailure,
              failure.systemError == EACCES || failure.systemError == EPERM else { return false }
        return FileSession.shared.hello?.isPrivileged == true || details.node.ownerID == getuid()
    }

    /// Through the same path as Properties in the menu, which reads the
    /// file's details again: the ones this screen holds predate the refusal.
    private func showProperties() {
        guard snapshot == nil, menuItem.isEnabled, presentedViewController == nil else { return }
        fileActions().showProperties(details.path)
    }

    private func reopen(as format: FileFormat) {
        guard format != detectedFormat, menuItem.isEnabled else { return }
        let replace: () -> Void = { [weak self] in self?.open(as: format) }
        if let confirmReplacement {
            confirmReplacement({}, replace)
        } else {
            replace()
        }
    }

    private func open(as format: FileFormat) {
        // Once leaving is approved, keep this editor still until the new
        // descriptor arrives. Open after a possible atomic save so the new
        // viewer sees the replacement inode, never a stale pre-save handle.
        view.endEditing(true)
        view.isUserInteractionEnabled = false
        let buttons = trailingNavigationItems.map { ($0, $0.isEnabled) }
        for (button, _) in buttons {
            button.isEnabled = false
        }
        menuItem.isEnabled = false
        refreshTitleMenu()
        let details = details
        let link = link
        Task { [weak self] in
            defer {
                self?.view.isUserInteractionEnabled = true
                for (button, wasEnabled) in buttons {
                    button.isEnabled = wasEnabled
                }
                self?.refreshTitleMenu()
            }
            do {
                let file = try await DescriptorFile.open(details.path, link: link)
                try await self?.present(format: format, file: file)
            } catch {
                self?.presentMessage(String(localized: "Unable to Open This File"), message: FailureMessage.text(for: error))
            }
        }
    }

}

/// What a viewer shows when the file could not be opened, or when a document
/// could not be drawn. The caller supplies an action when available.
final class ViewerFailureViewController: TabContentViewController {
    private let heading: String
    private let message: String
    private let button: String?
    private let action: (() -> Void)?

    init(
        title: String = String(localized: "Unable to Open This File"),
        message: String,
        button: String? = nil,
        action: (() -> Void)? = nil,
    ) {
        heading = title
        self.message = message
        self.button = button
        self.action = action
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        let status = StatusView(content: .message(
            symbol: "exclamationmark.triangle",
            title: heading,
            detail: message,
            button: button,
        ))
        status.action = action
        view.addSubview(status)
        status.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
    }
}
