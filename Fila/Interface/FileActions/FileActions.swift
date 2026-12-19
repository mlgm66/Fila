import AlertController
import FilaBackendUI
import FilaClient
import FilaFormats
import FilaProtocol
import FilaTerminal
import UIKit

/// A list that takes rows away the moment their delete or Put Back starts,
/// rather than when a listing after the job finally leaves them out — and
/// that is told when the job is over, whatever it did, so the next listing
/// can show what is really there.
@MainActor
protocol RemovalTracking: AnyObject {
    func removalWillStart(_ paths: [String])
    func removalDidEnd(_ paths: [String])
}

/// File menus share one implementation; the presenting screen owns navigation.
@MainActor
final class FileActions {
    struct MenuElements {
        let inspection: [UIMenuElement]
        let operations: [UIMenuElement]

        var viewerOpening: [UIMenuElement] = []
        var trailingOperations: [UIMenuElement] = []

        var combined: [UIMenuElement] { inspection + operations + viewerOpening + trailingOperations }

        var viewerMore: [UIMenuElement] { inspection + viewerOpening + trailingOperations }
    }

    weak var presenter: UIViewController?
    private let directory: String
    let didRemove: () -> Void
    weak var removals: RemovalTracking?
    var session: FileSession {
        .shared
    }

    init(
        presenter: UIViewController,
        directory: String,
        removals: RemovalTracking? = nil,
        didRemove: @escaping () -> Void = {},
    ) {
        self.presenter = presenter
        self.directory = directory
        self.removals = removals
        self.didRemove = didRemove
    }

    static var deleteTitle: String {
        movesToTrash ? String(localized: "Move to Trash") : String(localized: "Delete Permanently")
    }

    /// Whether the regular delete renames into the trash: the setting, where
    /// the live backend has a trash at all.
    static var movesToTrash: Bool {
        AppPreferences.shared.usesTrash && backendHasTrash
    }

    /// False on the sandboxed backend, which has no trash to offer: its trash
    /// would sit at the volume root, where the container cannot create a
    /// folder — the sidebar shows no Trash there for the same reason. Every
    /// delete there is the confirmed permanent one, whatever the setting says.
    static var backendHasTrash: Bool {
        if case .local(reach: .container) = FileSession.shared.hello?.backend { return false }
        return true
    }

    /// Whether `directory` is the trash: where `FileJob` renames deleted items
    /// for the live backend. Compared after resolving links and dropping the
    /// `/private` prefix, so `/var/jb/.fila-trash` and its realpath agree even
    /// though the app cannot stat the directory itself (root-owned 0700).
    static func isTrash(_ directory: String) -> Bool {
        guard let trash = normalizedTrash() else { return false }
        return normalized(directory) == trash
    }

    /// A trashed item: a direct child of the trash, wherever it was reached
    /// from — the trash itself, a search with hidden files on, a properties
    /// sheet. Its menu is Put Back or gone for good, and its delete is final.
    static func isInTrash(_ path: String) -> Bool {
        isTrash((path as NSString).deletingLastPathComponent)
    }

    /// The trash or any folder inside it: nowhere a copy, a move, an import or
    /// a save may deliver to, since nothing enters the trash but a delete — an
    /// item put there any other way has no origin to be put back to.
    static func isTrashDestination(_ directory: String) -> Bool {
        guard let base = normalizedTrash() else { return false }
        let candidate = normalized(directory)
        // By components, split on the byte 0x2F: a child whose name starts
        // with a combining mark is one `Character` with its slash, and a
        // string prefix would not see it as inside.
        return candidate == base || FilaGuard.isAncestor(base, of: candidate)
    }

    /// Resolves the parent and keeps the last component as written: the trash
    /// may not exist yet, and Foundation leaves a path it cannot stat to the
    /// end unresolved — `/var/jb/.fila-trash` would then never match the
    /// daemon's realpath of the same place.
    private static func normalized(_ path: String) -> String {
        let parent = ((path as NSString).deletingLastPathComponent as NSString).resolvingSymlinksInPath
        let resolved = (parent as NSString).appendingPathComponent((path as NSString).lastPathComponent)
        return resolved.hasPrefix("/private/") ? String(resolved.dropFirst("/private".count)) : resolved
    }

    /// The trash, normalized once per trash path: a drop asks on every move
    /// of the finger, on the main thread, and resolving the trash's parent
    /// each time is file-system work for an answer that does not change.
    private static func normalizedTrash() -> String? {
        guard let trash = FileSession.shared.trashDirectory else { return nil }
        if let cached = normalizedTrashCache, cached.path == trash {
            return cached.normalized
        }
        let value = normalized(trash)
        normalizedTrashCache = (trash, value)
        return value
    }

    private static var normalizedTrashCache: (path: String, normalized: String)?

    func openInNewTabAction(for path: String) -> UIAction {
        UIAction(
            title: String(localized: "Open in New Tab"),
            image: UIImage(systemName: "plus.square.on.square"),
        ) { [weak presenter] _ in
            presenter?.shell?.openInNewTab(path)
        }
    }

    /// Editors provide their existing unsaved-changes boundary. Reading a path or
    /// opening metadata does not leave editing; file-content actions do.
    func menuElements(
        for path: String,
        node: FileNode,
        additional: [UIMenuElement] = [],
        viewAs: UIMenu? = nil,
        includesProperties: Bool = true,
        includesShare: Bool = true,
        offersExtraction: Bool = true,
        select: (() -> Void)? = nil,
        preview: (() -> Void)? = nil,
        confirm: @escaping (@escaping () -> Void) -> Void = { $0() },
    ) -> MenuElements {
        let viewing: [UIMenuElement] = viewAs.map { [$0] } ?? []
        if Self.isInTrash(path) {
            return MenuElements(
                inspection: trashMenuElements(
                    for: path, additional: additional + viewing, includesProperties: includesProperties, confirm: confirm,
                ),
                operations: [],
            )
        }
        let run: [UIMenuElement] = SystemCapabilities.runsPrograms && Self.canRun(node) ? [UIMenu(
            title: String(localized: "Run"),
            image: UIImage(systemName: "play"),
            children: [
                runAction(path, user: .root, title: String(localized: "Run as root"), confirm: confirm),
                runAction(path, user: .mobile, title: String(localized: "Run as mobile"), confirm: confirm),
            ],
        )] : []
        let properties: [UIMenuElement] = includesProperties ? [propertiesAction(for: path)] : []
        let install = installAction(path, node: node, confirm: confirm).map { [$0] } ?? []
        // Selection from the row itself: the same act the ellipsis performs,
        // started at the row the thumb is on instead of at nothing. A screen
        // with no selection mode passes no closure and the entry is absent.
        let selection: [UIMenuElement] = select.map { choose in
            [UIAction(title: String(localized: "Select"), image: UIImage(systemName: "checkmark.circle")) { _ in
                confirm(choose)
            }]
        } ?? []
        let previewActions: [UIMenuElement] = preview.map { open in
            [UIAction(title: String(localized: "Preview"), image: UIImage(systemName: "eye")) { _ in confirm(open) }]
        } ?? []
        // By name alone: a menu is built from a listing row, and sniffing the
        // bytes of every archive-shaped name would be an `open(2)` per row.
        // A name that lies costs one failed job, not a wrong file — but a
        // folder called `Backup.zip` is not an archive under any reading.
        let isArchive = !node.isNavigable && FileFormat.detect(head: Data(), name: node.name) == .archive
        let extraction: [UIMenuElement] = isArchive && offersExtraction ? [
            UIAction(
                title: String(localized: "Extract"),
                image: UIImage(systemName: OperationCenter.Kind.extract.symbol),
            ) { [self] _ in
                confirm { self.extract(path) }
            },
        ] : []
        let tags: [UIMenuElement] = FileTagStore.shared.supports(path, kind: node.kind) ? [tagsAction([path], confirm: confirm)] : []
        let inspection = additional + selection + previewActions + extraction + tags + properties
        let isFolder = node.kind == .directory
        let operations = itemOperations(for: path, isFolder: isFolder, confirm: confirm)
        let shareSheet: [UIMenuElement] = includesShare && node.isShareable ? [
            shareAction(openWith: !isFolder) { [self] in
                confirm { self.share([path], folders: isFolder ? [path] : []) }
            },
        ] : []
        let saveToPhotos = includesShare && node.isShareable && !isFolder ? saveToPhotosAction(for: path) : nil
        let sharing = shareSheet + [saveToPhotos].compactMap { $0 }
        let opening = (viewing.isEmpty ? sharing : []) + run + install
        let destructive: [UIMenuElement] = [
            UIAction(
                title: Self.deleteTitle,
                image: UIImage(systemName: "trash"),
                attributes: .destructive,
            ) { [self] _ in
                confirm { self.delete([path]) }
            },
        ]
        return MenuElements(
            inspection: FilaMenu.groups(inspection),
            operations: FilaMenu.groups(operations),
            viewerOpening: viewing.isEmpty ? [] : FilaMenu.groups(viewing + sharing),
            trailingOperations: FilaMenu.groups(opening, destructive),
        )
    }

    func titleMenuElements(
        for path: String,
        isFolder: Bool,
        supportsSharing: Bool,
        mediaFormat: FileFormat? = nil,
        allowsTransfer: Bool = true,
        allowsMutation: Bool = true,
        onRenamed: ((String) -> Void)? = nil,
        confirm: @escaping (@escaping () -> Void) -> Void = { $0() },
    ) -> [UIMenuElement] {
        let properties = propertiesAction(for: path)
        if Self.isTrashDestination(path) { return [properties] }
        let operations = itemOperations(
            for: path, isFolder: isFolder, allowsTransfer: allowsTransfer, allowsMutation: allowsMutation,
            onRenamed: onRenamed, confirm: confirm,
        )
        var sharing: [UIMenuElement] = supportsSharing && allowsTransfer ? [
            shareAction { [self] in
                confirm { self.share([path], folders: isFolder ? [path] : []) }
            },
        ] : []
        if supportsSharing, allowsTransfer, !isFolder, let save = saveToPhotosAction(for: path, format: mediaFormat) {
            sharing.append(save)
        }
        let tags: [UIMenuElement] = allowsMutation && FileTagStore.shared.supports(path, kind: isFolder ? .directory : .regular)
            ? [tagsAction([path], confirm: confirm)] : []
        return FilaMenu.groups(operations, tags + [properties] + sharing)
    }

    func imageTitleMenuElements(
        name: String, image: CGImage?, index: Int, catalogPath: String, showProperties: @escaping () -> Void,
    ) -> [UIMenuElement] {
        let copyName = Self.copyNameAction(name)
        guard let image else { return [copyName] }
        return FilaMenu.groups([copyName], [
            Self.propertiesAction(showProperties),
            shareAction { [self] in shareCatalogImage(image, name: name) },
            saveCatalogImageToPhotosAction(image, name: name, at: index, in: catalogPath),
        ])
    }

    private func itemOperations(
        for path: String,
        isFolder: Bool,
        allowsTransfer: Bool = true,
        allowsMutation: Bool = true,
        onRenamed: ((String) -> Void)? = nil,
        confirm: @escaping (@escaping () -> Void) -> Void,
    ) -> [UIMenuElement] {
        var actions: [UIMenuElement] = []
        if allowsTransfer {
            let title = isFolder ? String(localized: "Copy Folder") : String(localized: "Copy File")
            actions.append(UIAction(title: title, image: UIImage(systemName: "doc.on.doc")) { _ in
                confirm { FileClipboard.shared.take([path], cut: false) }
            })
        }
        let name = path == "/" ? path : (path as NSString).lastPathComponent
        actions.append(Self.copyNameAction(name))
        actions.append(Self.copyTextAction(path, title: String(localized: "Copy Path"), symbol: "text.quote"))
        if allowsMutation {
            actions.append(UIAction(title: String(localized: "Move"), image: UIImage(systemName: OperationCenter.Kind.move.symbol)) { _ in
                confirm { FileClipboard.shared.take([path], cut: true) }
            })
            actions.append(UIAction(title: String(localized: "Rename…"), image: UIImage(systemName: "pencil")) { [self] _ in
                confirm { self.promptRename(path, onRenamed: onRenamed) }
            })
        }
        if allowsTransfer { actions.append(compressAction(paths: { [path] }, confirm: confirm)) }
        return actions
    }

    private func propertiesAction(for path: String) -> UIAction {
        Self.propertiesAction { [self] in showProperties(path) }
    }

    private static func propertiesAction(_ show: @escaping () -> Void) -> UIAction {
        UIAction(title: String(localized: "Properties"), image: UIImage(systemName: "info.circle")) { _ in show() }
    }

    /// A trashed item's menu: back where it came from, or gone for good.
    /// Nothing that opens, copies or renames — the trash is not a folder to
    /// work in, and an item that is wanted goes home first.
    private func trashMenuElements(
        for path: String,
        additional: [UIMenuElement],
        includesProperties: Bool,
        confirm: @escaping (@escaping () -> Void) -> Void,
    ) -> [UIMenuElement] {
        [
            UIMenu(
                options: .displayInline,
                children: additional + [
                    UIAction(
                        title: String(localized: "Put Back"),
                        image: UIImage(systemName: "arrow.uturn.backward"),
                    ) { [self] _ in
                        confirm { self.putBack([path]) }
                    },
                ] + (includesProperties ? [propertiesAction(for: path)] : []),
            ),
            UIMenu(
                options: .displayInline,
                children: [
                    UIAction(
                        title: String(localized: "Delete Permanently"),
                        image: UIImage(systemName: "trash"),
                        attributes: .destructive,
                    ) { [self] _ in
                        confirm { self.delete([path], permanently: true) }
                    },
                ],
            ),
        ]
    }

    /// Renames each trashed item to the path the trash job wrote on it. The
    /// items that can go home go home; the first refusal is reported after,
    /// and an item without a note gets its own explanation.
    func putBack(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        presenter?.setEditing(false, animated: true)
        // A put back off the trash volume copies the whole file back, which is
        // as long as the delete that put it there. Same card, same reasons.
        let cover = jobCover()
        removals?.removalWillStart(paths)
        Task {
            let outcome: Error?
            do {
                try await session.operations.putBack(trashed: paths) { cover.show(job: $0, in: self.session.operations) }
                outcome = nil
            } catch { outcome = error }
            removals?.removalDidEnd(paths)
            cover.settle { [self] in
                switch outcome {
                case let failure as FilaFailure where failure.systemError == ENOATTR:
                    let name = failure.path.map { ($0 as NSString).lastPathComponent } ?? ""
                    activePresenter?.presentMessage(
                        String(localized: "Cannot Put Back"),
                        message: String(localized: "The original location of “\(name)” is unknown. It can only be deleted permanently."),
                    )
                case let error?: report(error)
                case nil: break
                }
                didRemove()
            }
        }
    }

    /// A symlink's own `st_mode` is `0120755` on Darwin, so its execute bits
    /// describe the link, never the target — and `SymbolicLink` carries no
    /// target mode. A link to a program gets no Run entry; it opens as a file.
    private static func canRun(_ node: FileNode) -> Bool {
        node.kind == .regular && node.mode & (S_IXUSR | S_IXGRP | S_IXOTH) != 0
    }

    /// Offered only while `SystemCapabilities.runsPrograms` says so; and without
    /// `filad` the terminal itself refuses, for either identity — see
    /// `TerminalAccess.openTerminal` — so nothing here pretends otherwise.
    private func runAction(
        _ path: String,
        user: TerminalUser,
        title: String,
        confirm: @escaping (@escaping () -> Void) -> Void,
    ) -> UIAction {
        // Root is marked destructive so the menu itself says which of the two
        // is the one to think about; the terminal spawns as soon as it appears.
        UIAction(title: title, attributes: user == .root ? .destructive : []) { [self] _ in
            confirm { self.openTerminal(.executable(path: path), user: user) }
        }
    }

    @discardableResult
    func openTerminal(
        _ program: TerminalProgram,
        user: TerminalUser,
        onProcessExit: (@MainActor @Sendable () -> Void)? = nil,
    ) -> Bool {
        // No privileged module, no terminal: `runsPrograms` already hides
        // every entry that leads here, so this is the last line of defence,
        // not a path a user can reach.
        guard let presenter = activePresenter, let access = session.terminalAccess else { return false }
        let terminal = TerminalViewController(
            program: program,
            user: user,
            redirectsScriptInterpreter: AppPreferences.shared.redirectsScriptInterpreters,
            link: access,
            onProcessExit: onProcessExit,
        )
        if let navigation = presenter.navigationController {
            navigation.pushViewController(terminal, animated: true)
        } else if let shell = presenter.shell {
            shell.push(terminal)
        } else {
            return false
        }
        return true
    }

    func showProperties(_ path: String) {
        Task {
            do {
                let details = try await session.perform(retryOnDisconnect: true) { try await $0.details(of: path) }
                guard let presenter = activePresenter else { return }
                presenter.presentAsSheet(UINavigationController(
                    rootViewController: PropertiesViewController(details: details, link: session.link),
                ))
            } catch { report(error) }
        }
    }

    /// One entry's name, never a path: what every prompt that names a new or
    /// renamed item accepts. A slash or a `..` would put the item somewhere
    /// other than the folder on screen, as root.
    static func isItemName(_ name: String) -> Bool {
        FilaGuard.isComponent(name)
    }

    /// What a prompt says about a name `isItemName` refused: what to type
    /// instead, never "try again" — the same name can never succeed.
    static func refuseName(_ name: String) {
        FeedbackAlert.show(
            String(localized: "Invalid Name"),
            message: name.isEmpty
                ? String(localized: "A name cannot be empty. Enter a name for the item.")
                : String(localized: "“\(name)” is not a valid name. Enter a name without slashes, and do not use “.” or “..”."),
        )
    }

    func promptRename(_ path: String, onRenamed: ((String) -> Void)? = nil) {
        guard let presenter = activePresenter else { return }
        // NSString, not URL: a file URL decomposes its components, so the
        // field would offer a different form of the name than the disk holds,
        // and every new name would be stored decomposed whatever was typed.
        let current = (path as NSString).lastPathComponent
        let alert = AlertInputViewController(
            title: String.LocalizationValue("Rename"),
            message: String.LocalizationValue("Enter a new name. The item stays in the same folder."),
            placeholder: String.LocalizationValue("New name"),
            text: current,
            doneButtonText: String.LocalizationValue("Rename"),
        ) { name in
            // By scalars: `String` equality is canonical equivalence, and a
            // rename from one Unicode form of a name to the other is a real
            // change the file system keeps.
            guard !name.unicodeScalars.elementsEqual(current.unicodeScalars) else { return }
            guard Self.isItemName(name) else {
                Self.refuseName(name)
                return
            }
            self.rename(
                path,
                to: ((path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(name),
                replacingExisting: false,
                onRenamed: onRenamed,
            )
        }.typingLiterally().withFilledAlertButtons()
        presenter.present(alert, animated: true)
    }

    private func rename(_ source: String, to destination: String, replacingExisting: Bool, onRenamed: ((String) -> Void)?) {
        Task {
            do {
                try await withSourceLocked {
                    try await session.perform {
                        try await $0.rename(source, to: destination, exclusive: !replacingExisting)
                    }
                }
                RecentDirectoryCache.shared.invalidate([source, destination])
                FileTagStore.shared.relocated(from: source, to: destination)
                session.local.invalidate([directory])
                NotificationCenter.default.post(name: .filaJobFinished, object: [directory])
                onRenamed?(destination)
                didRemove()
            } catch let failure as FilaFailure where failure.systemError == EEXIST && !replacingExisting {
                confirmDestruction(
                    title: URL(fileURLWithPath: destination).lastPathComponent,
                    message: String(localized: "An item with this name already exists. Replacing it cannot be undone — the replaced item does not go to the trash."),
                    confirm: String(localized: "Replace"),
                ) { self.rename(source, to: destination, replacingExisting: true, onRenamed: onRenamed) }
            } catch { report(error) }
        }
    }

    /// *Compress…*: the form, then the job.
    func compressAction(
        paths: @escaping () -> [String],
        confirm: @escaping (@escaping () -> Void) -> Void = { $0() },
    ) -> UIAction {
        UIAction(title: String(localized: "Compress…"), image: UIImage(systemName: "doc.zipper")) { [self] _ in
            let selection = paths()
            confirm { self.promptCompress(selection) }
        }
    }

    func promptCompress(_ paths: [String]) {
        guard !paths.isEmpty, let presenter = activePresenter else { return }
        let base = paths.count == 1
            ? URL(fileURLWithPath: paths[0]).lastPathComponent
            : "Archive"
        CompressViewController.present(
            from: presenter,
            suggestedName: base.isEmpty ? "Archive" : base,
            directory: directory,
            itemCount: paths.count,
            link: session.link,
        ) { [self] choice in
            let suffix = "." + choice.options.format.filenameExtension
            let stem = choice.name.hasSuffix(suffix) ? String(choice.name.dropLast(suffix.count)) : choice.name
            compress(paths, stem: stem, into: choice.directory, options: choice.options)
        }
    }

    /// Starts the daemon job — the work runs in `fila-archive`, or in-process
    /// without a daemon — and covers the screen with its progress.
    func compress(_ paths: [String], stem: String, into directory: String, options: ArchiveOptions) {
        guard !paths.isEmpty else { return }
        presenter?.setEditing(false, animated: true)
        let center = session.operations
        Task {
            do {
                let destination = try await freePath(
                    base: stem,
                    extension: options.format.filenameExtension,
                    in: directory,
                )
                let request = JobRequest(kind: .compress, sources: paths, destination: destination, archive: options)
                try await jobCover().show(job: center.startJob(
                    request,
                    kind: .compress,
                    title: OperationCenter.Kind.compress.runningTitle,
                    subtitle: OperationCenter.describe(paths, destination: directory),
                ), in: center)
            } catch { report(error) }
        }
    }

    private static func copyNameAction(_ name: String) -> UIAction {
        copyTextAction(name, title: String(localized: "Copy Name"), symbol: "textformat")
    }

    static func copyTextAction(_ text: String, title: String, symbol: String) -> UIAction {
        UIAction(title: title, image: UIImage(systemName: symbol)) { _ in
            UIPasteboard.general.string = text
            Toast.show(String(localized: "Copied"))
        }
    }

    func shareAction(openWith: Bool = false, isEnabled: Bool = true, _ perform: @escaping () -> Void) -> UIAction {
        UIAction(
            title: openWith ? String(localized: "Open With…") : String(localized: "Share File Item", defaultValue: "Share"),
            image: UIImage(systemName: "square.and.arrow.up"),
            attributes: isEnabled ? [] : .disabled,
        ) { _ in
            perform()
        }
    }

    private func stageFolderForSharing(_ path: String) async throws -> StagedViewerFile {
        let directory = try await session.makeTemporaryDirectory()
        let cover = jobCover()
        do {
            let outcome = try await session.operations.awaitJob(
                JobRequest(kind: .copy, sources: [path], destination: directory.path),
                kind: .copy, subtitle: OperationCenter.describe([path]), feedback: .silent,
            ) { identifier in
                cover.show(job: identifier, in: self.session.operations)
            }
            guard outcome.code == .success else { throw outcome }
            guard let published = outcome.path else { throw FilaFailure(errno: EIO, path: path) }
            let name = (published as NSString).lastPathComponent
            guard Self.isItemName(name) else { throw FilaFailure(errno: EIO, path: path) }
            await cover.settled()
            return StagedViewerFile(file: directory.appendingPathComponent(name, isDirectory: true))
        } catch {
            await session.discardTemporary(directory.path)
            await cover.settled()
            throw error
        }
    }

    func share(_ snapshot: StagedViewerFile) {
        presentShareSheet([snapshot])
    }

    private func presentShareSheet(_ snapshots: [StagedViewerFile]) {
        guard let presenter = activePresenter else { return }
        let sheet = UIActivityViewController(activityItems: snapshots.map(\.file), applicationActivities: nil)
        sheet.completionWithItemsHandler = { [snapshots] _, _, _, _ in withExtendedLifetime(snapshots) {} }
        presenter.anchor(sheet, to: presenter.view)
        presenter.present(sheet, animated: true)
    }

    func share(_ paths: [String], folders: Set<String> = []) {
        guard !paths.isEmpty else { return }
        presenter?.setEditing(false, animated: true)
        Task {
            do {
                var snapshots: [StagedViewerFile] = []
                for path in paths {
                    if folders.contains(path) {
                        snapshots.append(try await stageFolderForSharing(path))
                    } else {
                        snapshots.append(StagedViewerFile(file: try await session.stage(path)))
                    }
                }
                presentShareSheet(snapshots)
            } catch { report(error) }
        }
    }

    /// Keep an editor from accepting new changes while its file is renamed or
    /// deleted. Navigation may continue; completion never owns a newer screen.
    func withSourceLocked<T>(_ body: () async throws -> T) async rethrows -> T {
        let presenter = presenter
        let enabled = presenter?.view.isUserInteractionEnabled ?? true
        let buttons = (presenter?.navigationItem.rightBarButtonItems ?? []).map { ($0, $0.isEnabled) }
        presenter?.view.endEditing(true)
        presenter?.view.isUserInteractionEnabled = false
        buttons.forEach { $0.0.isEnabled = false }
        defer {
            presenter?.view.isUserInteractionEnabled = enabled
            buttons.forEach { $0.0.isEnabled = $0.1 }
        }
        return try await body()
    }

    /// The delayed progress card for whatever job this action is about to
    /// start. It reads `activePresenter` at the moment the job exists, not now.
    func jobCover() -> JobCover {
        JobCover { [weak self] in self?.activePresenter }
    }

    var activePresenter: UIViewController? {
        guard let presenter, presenter.viewIfLoaded?.window != nil,
              presenter.navigationController?.topViewController === presenter else { return nil }
        var front: UIViewController = presenter
        var ancestor: UIViewController? = presenter
        while let controller = ancestor {
            guard !controller.isBeingDismissed else { return nil }
            if let presented = controller.presentedViewController {
                // The page's own active search field is a presentation too,
                // and a menu on one of its results is still the page in
                // front: the card goes over the field. Anything else
                // covering the page means it is not in front.
                guard front === presenter,
                      let search = presented as? UISearchController,
                      search === presenter.navigationItem.searchController,
                      search.presentedViewController == nil,
                      !search.isBeingDismissed else { return nil }
                front = search
            }
            ancestor = controller.parent
        }
        return front
    }

    func confirmDestruction(title: String, message: String, confirm: String, handler: @escaping () -> Void) {
        guard let presenter = activePresenter else { return }
        let alert = FilaAlertViewController(title: .init(title), message: .init(message)) { context in
            context.addAction(title: String.LocalizationValue("Cancel"), role: .cancel) {
                context.dispose()
            }
            context.addAction(title: .init(confirm), role: .normal) {
                context.dispose { handler() }
            }
        }
        presenter.present(alert, animated: true)
    }

    func report(_ error: Error) {
        if let failure = error as? FilaFailure, failure.code == .success || failure.code == .cancelled {
            return
        }
        if error is CancellationError {
            return
        }
        guard let presenter = activePresenter else {
            FeedbackAlert.show(String(localized: "Operation Failed"), message: FailureMessage.text(for: error))
            return
        }
        if let failure = error as? FilaFailure {
            presenter.report(failure); return
        }
        presenter.presentMessage(String(localized: "Operation Failed"), message: FailureMessage.text(for: error))
    }

    /// The first name this directory does not already hold. An empty extension
    /// is the extraction folder; anything else is the archive being written.
    private func freePath(base: String, extension suffix: String, in directory: String) async throws -> String {
        let dot = suffix.isEmpty ? "" : ".\(suffix)"
        for index in 1 ... Int.max {
            try Task.checkCancellation()
            let name = index == 1 ? "\(base)\(dot)" : "\(base) \(index)\(dot)"
            let candidate = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent(name).path
            do {
                _ = try await session.perform(retryOnDisconnect: true) { try await $0.details(of: candidate) }
            } catch let failure as FilaFailure where failure.code == .notFound {
                return candidate
            }
        }
        throw FilaFailure(code: .operationFailed, systemError: EEXIST, path: directory)
    }
}
