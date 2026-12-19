import AlertController
import FilaBackendKit
import FilaBackendUI
import FilaClient
import FilaProtocol
import UIKit

/// Browser navigation, selection, and transfer UI. File actions are shared
/// with previews and editors through `FileActions`.
///
/// None of this decides whether an operation is allowed — `FilaGuard` runs in
/// the daemon and is the only thing that does. A greyed item here is a courtesy
/// to save a round trip, nothing more.
extension FileBrowserViewController {
    var deleteTitle: String {
        FileActions.deleteTitle
    }

    private var fileActions: FileActions {
        FileActions(presenter: self, directory: directory, removals: self)
    }

    // MARK: - Menus

    func contextMenu(for node: FileNode) -> UIMenu {
        let path = path(of: node)
        let actions = fileActions
        var file: [UIMenuElement] = []
        // Only folders: a tab is somewhere to be, and "open this PNG in a new
        // tab" has no answer that is not a viewer with no way back. Not in the
        // trash, where `FileActions` hands back Put Back and little else.
        if node.isNavigable, !isTrash {
            // Alone in its group: a folder's menu leads with where else the
            // folder can go, then everything that acts on it here.
            file += FilaMenu.groups([actions.openInNewTabAction(for: path)])
        }
        // A link's row now draws its target's icon, so "where does this
        // actually go" is the question the row raises and this is the answer to
        // it. Disabled rather than absent when the link dangles: the item
        // missing would read as the menu not having it, and an alert after the
        // tap makes a person ask a question they could have been spared.
        if node.kind == .symbolicLink, !isTrash, let link = node.link {
            let broken = link.isBroken
            file.append(UIAction(
                title: String(localized: "Show Original"),
                subtitle: broken ? String(localized: "The original item no longer exists.") : nil,
                image: UIImage(systemName: "arrowshape.turn.up.right.circle"),
                attributes: broken ? .disabled : [],
            ) { [weak self] _ in
                guard let self, let original = originalPath(of: node) else { return }
                // A directory is somewhere to be, a file is something to be
                // shown in its folder — the router's `.directory` and
                // `.reveal`, where `fila://` links land, so it goes through
                // them rather than past them. The kind is already known, so
                // there is no lookup. Both re-root the tab: see
                // `open(directory:)` for why going anywhere that is not a
                // child of this folder is a jump.
                shell?.follow(link.resolvedKind == .directory ? .directory(original) : .reveal(original))
            })
        }

        // No title: the menu was opened on the row, and its name is the row.
        return UIMenu(
            children: actions.menuElements(
                for: path,
                node: node,
                additional: file,
                select: isEditing ? nil : { [weak self] in self?.select(node) },
                preview: { [weak self] in self?.preview(node) },
            ).combined,
        )
    }

    /// Takes the trash's place in the folder menu, where New would be. Not
    /// while the listing still streams: emptying what has arrived so far
    /// would leave the rest with a confirmation that named the wrong count.
    private func emptyTrashAction() -> UIAction {
        UIAction(
            title: String(localized: "Empty Trash"),
            image: UIImage(systemName: "trash"),
            attributes: items.isEmpty || isLoading ? [.destructive, .disabled] : .destructive,
        ) { [weak self] _ in
            guard let self else { return }
            // Every entry, hidden ones included: the trash is emptied, not the
            // view of it. The permanent-delete confirmation names the count.
            delete(items.map(path(of:)), permanently: true)
        }
    }

    /// Put Back is not a job, so nothing tells this list to reload but the
    /// action itself — which `removalDidEnd` does.
    func putBack(_ paths: [String]) {
        fileActions.putBack(paths)
    }

    /// Where a symlink actually points, as a path something can be asked for.
    ///
    /// A target is whatever string `readlink(2)` gave back: absolute, or
    /// relative to the directory the link is in — `/etc -> private/etc` is the
    /// second kind and is the common one. The `..` in a relative target is
    /// folded away by `standardizedFileURL`, which is lexical and touches no
    /// file; resolving it for real is `realpath(3)` in the daemon, which runs
    /// on whatever finally arrives there anyway.
    func originalPath(of node: FileNode) -> String? {
        guard let target = node.link?.target, !target.isEmpty else { return nil }
        let joined = target.hasPrefix("/") ? target : (directory as NSString).appendingPathComponent(target)
        return URL(fileURLWithPath: joined).standardizedFileURL.path
    }

    func browserMenuElements(selectAction: UIAction) -> [UIMenuElement] {
        let navigation: [UIMenuElement] = [
            favoriteToggleAction(),
            fileActions.openInNewTabAction(for: directory),
            UIAction(
                title: String(localized: "Go to Path…"),
                image: UIImage(systemName: "arrow.right.circle"),
            ) { [weak self] _ in self?.promptGoToPath() },
        ]
        let display: [UIMenuElement] = [
            layoutToggleAction(),
            hiddenFilesToggleAction(),
        ]
        let sort = sortMenu()
        if isTrash {
            return FilaMenu.groups([selectAction] + navigation, display + [sort], [emptyTrashAction()])
        }
        return FilaMenu.groups([selectAction] + creationActions(), navigation, display, [importMenu()], [sort])
    }

    /// The layout the list is in now, named and pictured: "Show as List" while
    /// it is a list, "Show as Grid" once it is a grid. Tapping flips to the
    /// other one and the row turns with it, so what it says is always the
    /// state rather than a promise about the next tap.
    private func layoutToggleAction() -> UIAction {
        FilaMenu.layoutToggle(session.layout(for: directory)) { [weak self] layout in
            guard let self else { return }
            session.setLayout(layout, for: directory)
            viewPreferenceChanged(relayout: true)
        }
    }

    /// The same shape for hidden files: one switch, wording first, mark on the
    /// state — it used to be Show/Hide inside a submenu called Hidden Files.
    private func hiddenFilesToggleAction() -> UIAction {
        UIAction(
            title: String(localized: "Show Hidden Files"),
            image: UIImage(systemName: "eye"),
            attributes: FilaMenu.staysOpenWhileToggling,
            state: session.showsHidden ? .on : .off,
        ) { [weak self] _ in
            self?.toggleHiddenFiles()
        }
    }

    private func favoriteToggleAction() -> UIAction {
        let favorite = session.isFavorite(directory)
        return UIAction(
            title: favorite
                ? String(localized: "Remove from Favorites")
                : String(localized: "Add to Favorites"),
            image: UIImage(systemName: favorite ? "star.slash" : "star"),
            attributes: FilaMenu.staysOpenWhileToggling,
        ) { [weak self] _ in
            guard let self else { return }
            session.toggleFavorite(directory)
            refreshMoreMenu()
        }
    }

    private func sortMenu() -> UIMenu {
        let foldersFirst = isTrash ? nil : FilaMenu.foldersFirstAction(attributes: FilaMenu.staysOpenWhileToggling) { [weak self] in
            guard let self else { return }
            updateVisibleSortMenu(sortMenu())
        }
        return FilaMenu.fileSort(key: session.sortKey, ascending: session.sortAscending, foldersFirst: foldersFirst) { [weak self] key, ascending in
            guard let self else { return }
            session.setSort(key: key, ascending: ascending)
            viewPreferenceChanged(relayout: false)
        }
    }

    private func creationActions() -> [UIAction] {
        [
            UIAction(
                title: String(localized: "New Folder"),
                image: UIImage(systemName: "folder.badge.plus"),
            ) { [weak self] _ in
                self?.promptCreate(.directory)
            },
            UIAction(
                title: String(localized: "New Text File"),
                image: UIImage(systemName: "doc.badge.plus"),
            ) { [weak self] _ in
                self?.promptCreate(.emptyFile)
            },
            UIAction(
                title: String(localized: "New Symbolic Link"),
                image: UIImage(systemName: "arrowshape.turn.up.right"),
            ) { [weak self] _ in
                self?.promptCreateLink()
            },
        ]
    }

    private func importMenu() -> UIMenu {
        UIMenu(title: String(localized: "Import"), image: UIImage(systemName: "square.and.arrow.down"), children: [
            UIAction(
                title: String(localized: "Import Photos…"),
                image: UIImage(systemName: "photo.on.rectangle"),
            ) { [weak self] _ in
                self?.importPhotos()
            },
            UIAction(
                title: String(localized: "Import Files…"),
                image: UIImage(systemName: "square.and.arrow.down"),
            ) { [weak self] _ in
                self?.importDocuments()
            },
            UIAction(
                title: String(localized: "Download from URL…"),
                image: UIImage(systemName: "arrow.down.circle"),
            ) { [weak self] _ in
                self?.promptDownload()
            },
        ])
    }

    // MARK: - Operations

    func takeSelection(cut: Bool) {
        let paths = selectedPaths()
        guard !paths.isEmpty else { return }
        FileClipboard.shared.take(paths, cut: cut)
        setEditing(false, animated: true)
    }

    func paste(mode: TransferMode) {
        // Nothing is created in the trash, by any route: a pasted item would
        // sit there with no origin to put it back to.
        guard !isTrash, !FileClipboard.shared.isEmpty else { return }
        recordDirectoryUse()
        ClipboardPaste.paste(into: .local(directory), mode: mode, from: self)
    }

    func delete(_ paths: [String], permanently: Bool = false) {
        fileActions.delete(paths, permanently: permanently)
    }

    func presentSearch() {
        recordDirectoryUse()
        navigationController?.pushViewController(SearchViewController(root: directory), animated: true)
    }

    // MARK: - Prompts

    func promptCreate(_ template: NodeTemplate) {
        guard !isTrash else { return }
        recordDirectoryUse()
        let title = template == .directory
            ? String.LocalizationValue("New Folder")
            : String.LocalizationValue("New Text File")
        let initial = template == .directory ? "" : String(localized: "Untitled.txt")
        prompt(
            title: title,
            message: String.LocalizationValue("Enter a name for the new item in this folder."),
            placeholder: template == .directory
                ? String.LocalizationValue("Folder name")
                : String.LocalizationValue("File name"),
            initial: initial,
            confirm: String.LocalizationValue("Create"),
        ) { [weak self] name in
            guard let self, !name.isEmpty else { return }
            guard FileActions.isItemName(name) else { return refuseName(name) }
            let path = path(ofName: name)
            run { try await $0.create(template, at: path) }
        }
    }

    /// The same refusal Rename gives: a typed slash or `..` would create the
    /// item outside the folder the prompt promised.
    private func refuseName(_ name: String) {
        FileActions.refuseName(name)
    }

    /// The target is picked, not typed: the folder panel in its file-picking
    /// mode, then one name prompt already filled with the target's own name.
    func promptCreateLink() {
        let picker = SaveDestinationViewController(
            picksFiles: true,
            link: session.link,
        ) { [weak self] target in
            guard let self else { return }
            prompt(
                title: String.LocalizationValue("New Symbolic Link"),
                message: String.LocalizationValue("Enter a name for the link to the item you chose."),
                placeholder: String.LocalizationValue("Link name"),
                initial: target.lastPathComponent,
                confirm: String.LocalizationValue("Create"),
            ) { [weak self] name in
                guard let self, !name.isEmpty else { return }
                guard FileActions.isItemName(name) else { return refuseName(name) }
                let path = path(ofName: name)
                run { try await $0.create(.symbolicLink(target: target.path), at: path) }
            }
        }
        presentAsSheet(UINavigationController(rootViewController: picker))
    }

    /// The address goes to `OperationCenter`, which gives it a transfers row
    /// with a progress bar and a stop button like any other transfer. Only
    /// `http` and `https` — a `file://` URL would be `URLSession` reading a path
    /// as `mobile`, which is the one way of reaching the filesystem this app
    /// does not have.
    func promptDownload() {
        prompt(
            title: String.LocalizationValue("Download from URL"),
            message: String.LocalizationValue("Enter an http or https URL. The file is saved in this folder."),
            placeholder: String.LocalizationValue("URL"),
            initial: "https://",
            confirm: String.LocalizationValue("Download"),
        ) { [weak self] text in
            guard let self,
                  let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  url.host?.isEmpty == false else { return }
            let center = session.operations
            let operationID = center.download(url, into: directory)
            // Use the extraction card's delayed presentation and cancellation;
            // the returned identity also keeps simultaneous downloads separate.
            OperationCoverViewController.present(.operation(operationID, in: center), from: self)
        }
    }

    func promptGoToPath() {
        promptForPath(initial: directory) { [weak self] path in
            self?.open(directory: path)
        }
    }

    private func prompt(
        title: String.LocalizationValue,
        message: String.LocalizationValue,
        placeholder: String.LocalizationValue,
        initial: String,
        confirm: String.LocalizationValue,
        handler: @escaping (String) -> Void,
    ) {
        let alert = AlertInputViewController(
            title: title,
            message: message,
            placeholder: placeholder,
            text: initial,
            doneButtonText: confirm,
            onConfirm: handler,
        ).typingLiterally().withFilledAlertButtons()
        present(alert, animated: true)
    }

    // MARK: - Plumbing

    private func run(_ body: @escaping (any LocalFileAccess) async throws -> Void) {
        Task { [weak self] in
            guard let self else { return }
            do {
                try await session.perform(body)
            } catch let failure as FilaFailure {
                self.report(failure)
            } catch {}
            reload()
        }
    }
}
