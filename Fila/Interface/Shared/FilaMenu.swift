import FilaBackendKit
import FilaBackendUI
import FilaClient
import UIKit

@MainActor
enum FilaMenu {
    static func groups(_ groups: [UIMenuElement]...) -> [UIMenuElement] {
        groups.filter { !$0.isEmpty }.map { UIMenu(options: .displayInline, children: $0) }
    }

    static var staysOpenWhileToggling: UIMenuElement.Attributes {
        if #available(iOS 16.0, *) { return [.keepsMenuPresented] }
        return []
    }

    static func selectAction(enabled: Bool, perform: @escaping () -> Void) -> UIAction {
        UIAction(
            title: String(localized: "Select"),
            image: UIImage(systemName: "checkmark.circle"),
            attributes: enabled ? [] : .disabled,
        ) { _ in perform() }
    }

    static func selectionButton(_ title: String, _ symbol: String, perform: @escaping () -> Void) -> UIBarButtonItem {
        let item = UIBarButtonItem(image: UIImage(systemName: symbol), primaryAction: UIAction { _ in perform() })
        item.title = title
        item.accessibilityLabel = title
        return item
    }

    static func layoutToggle(_ layout: BrowserLayout, apply: @escaping (BrowserLayout) -> Void) -> UIAction {
        let isList = layout == .list
        return UIAction(
            title: isList ? String(localized: "Show as List") : String(localized: "Show as Grid"),
            image: UIImage(systemName: isList ? "list.bullet" : "square.grid.2x2"),
            attributes: staysOpenWhileToggling,
        ) { _ in apply(isList ? .grid : .list) }
    }

    static func fileSort(
        key: FileSortKey,
        ascending: Bool,
        foldersFirst: UIAction?,
        apply: @escaping (FileSortKey, Bool) -> Void,
    ) -> UIMenu {
        let titles: [FileSortKey: String] = [
            .name: String(localized: "Name"),
            .date: String(localized: "Date"),
            .size: String(localized: "Size"),
            .kind: String(localized: "Kind"),
        ]
        let keys = FileSortKey.allCases.map { option in
            UIAction(title: titles[option] ?? option.rawValue, state: key == option ? .on : .off) { _ in
                apply(option, ascending)
            }
        }
        let directions = [true, false].map { direction in
            UIAction(
                title: direction ? String(localized: "Ascending") : String(localized: "Descending"),
                state: ascending == direction ? .on : .off,
            ) { _ in apply(key, direction) }
        }
        return UIMenu(
            title: String(localized: "Sort By"),
            image: UIImage(systemName: "arrow.up.arrow.down"),
            identifier: UIMenu.Identifier("fila.sort"),
            children: [
                UIMenu(options: [.displayInline, .singleSelection], children: keys),
                UIMenu(options: [.displayInline, .singleSelection], children: directions),
            ] + groups([foldersFirst].compactMap { $0 }),
        )
    }

    static func foldersFirstAction(
        attributes: UIMenuElement.Attributes = [],
        didToggle: @escaping () -> Void = {},
    ) -> UIAction {
        let preferences = AppPreferences.shared
        return UIAction(
            title: String(localized: "Folders First"),
            identifier: UIAction.Identifier("fila.sort.foldersFirst"),
            attributes: attributes,
            state: preferences.foldersFirst ? .on : .off,
        ) { _ in
            preferences.foldersFirst.toggle()
            didToggle()
        }
    }

    static func folderDestinations(
        goToPath: @escaping () -> Void,
        open: @escaping (String) -> Void,
    ) -> [UIMenuElement] {
        let path = UIAction(title: String(localized: "Go to Path…")) { _ in goToPath() }
        let favorites = favoriteMenu(attributes: [], open: open).map { [$0] } ?? []
        let destinations = placeMenus(attributes: [], open: open, openLocation: nil)
            + otherCollections(includesRecents: true, attributes: [], showsPaths: false, open: open)
        return groups(favorites + destinations, [path])
    }

    /// 标签页菜单可打开后端位置，目录选择器只接受本地目录。
    static func sidebar(
        attributes: UIMenuElement.Attributes = [],
        open: @escaping (String) -> Void,
        openLocation: ((BackendLocation) -> Void)?,
        openFiles: ((UUID) -> Void)? = nil,
    ) -> [UIMenuElement] {
        placeMenus(attributes: attributes, open: open, openLocation: openLocation)
            + (favoriteMenu(attributes: attributes, open: open, openFiles: openFiles).map { [$0] } ?? [])
            + otherCollections(includesRecents: openLocation == nil, attributes: attributes, open: open)
    }

    private static func placeMenus(
        attributes: UIMenuElement.Attributes,
        open: @escaping (String) -> Void,
        openLocation: ((BackendLocation) -> Void)?,
    ) -> [UIMenu] {
        let places = placeActions(attributes: attributes, open: open, openLocation: openLocation)
        let servers = SidebarLocation.servers.compactMap {
            root($0, attributes: attributes, openLocation: openLocation)
        }
        func submenu(_ title: String, _ actions: [UIAction]) -> [UIMenu] {
            actions.isEmpty ? [] : [UIMenu(
                title: title,
                image: compositeIcon(actions.compactMap(\.image)) ?? FilePresentation.image(for: .artwork("folder")),
                children: actions,
            )]
        }
        return submenu(String(localized: "Places"), places)
            + submenu(String(localized: "Servers"), servers)
    }

    private static func placeActions(
        attributes: UIMenuElement.Attributes,
        open: @escaping (String) -> Void,
        openLocation: ((BackendLocation) -> Void)?,
    ) -> [UIAction] {
        SidebarLocation.orderedDestinations.compactMap { destination in
            switch destination {
            case let .directory(place):
                // A menu cannot wear a badge: the fact goes under the name,
                // where every other explanation in a menu goes.
                UIAction(
                    title: place.title,
                    subtitle: place.isReadOnly ? String(localized: "Read Only") : "",
                    image: preview(for: place),
                    attributes: attributes,
                ) { _ in open(place.path) }
            case let .catalog(catalog):
                root(catalog, attributes: attributes, openLocation: openLocation)
            }
        }
    }

    /// A catalogue or a server: a row only where the menu can open a
    /// location, not just a folder.
    private static func root(
        _ root: BackendRoot,
        attributes: UIMenuElement.Attributes,
        openLocation: ((BackendLocation) -> Void)?,
    ) -> UIAction? {
        openLocation.map { openLocation in
            UIAction(title: root.displayName, image: SidebarLocation.image(for: root), attributes: attributes) { _ in
                openLocation(root.location)
            }
        }
    }

    private static func preview(for place: SidebarPlace) -> UIImage? {
        FilePresentation.image(for: place.icon)
    }

    /// A menu row's picture side: a composed icon is drawn at 40 points so it
    /// sits in a menu row the way its siblings do.
    private static let rowIconSide: CGFloat = 40

    /// A submenu's icon composed from what it holds — a square grid of the
    /// first pictures inside it on a rounded tile — so a row that opens a
    /// list says what kind of list, rather than showing the same folder for
    /// Places, Favorites and Recents alike. Exactly three shapes: one
    /// picture fills the tile, nine or more make a 3×3 of the first nine,
    /// and anything between is a 2×2 of the first four — with two or three
    /// pictures the remaining cells stay empty, because a 2×1 or a 3×2 is
    /// a different tile beside its siblings. Nil for an empty list, and the
    /// caller falls back to the plain folder.
    private static func compositeIcon(_ pictures: [UIImage]) -> UIImage? {
        guard !pictures.isEmpty else { return nil }
        let columns = pictures.count == 1 ? 1 : pictures.count >= 9 ? 3 : 2
        let pictures = Array(pictures.prefix(columns * columns))
        let side = rowIconSide
        let inset: CGFloat = 3
        let gap: CGFloat = 2
        let cell = (side - 2 * inset - CGFloat(columns - 1) * gap) / CGFloat(columns)
        let top = inset
        let tile = CGRect(x: 0, y: 0, width: side, height: side)
        // Rendered on every open of the menu (the callers are deferred
        // elements), so the fill resolves for the current appearance.
        let image = UIGraphicsImageRenderer(size: tile.size).image { _ in
            UIColor.secondarySystemFill.setFill()
            UIBezierPath(roundedRect: tile, cornerRadius: side * 0.22).fill()
            for (index, picture) in pictures.enumerated() {
                let box = CGRect(
                    x: inset + CGFloat(index % columns) * (cell + gap),
                    y: top + CGFloat(index / columns) * (cell + gap),
                    width: cell,
                    height: cell,
                )
                // Aspect fit: the artwork is square, but a symbol is not.
                let scale = min(box.width / max(picture.size.width, 1), box.height / max(picture.size.height, 1))
                let size = CGSize(width: picture.size.width * scale, height: picture.size.height * scale)
                picture.draw(in: CGRect(
                    x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height,
                ))
            }
        }
        return image.withRenderingMode(.alwaysOriginal)
    }

    private static func folderIcon(named name: String) -> UIImage? {
        FilePresentation.image(kind: .directory, name: (name as NSString).lastPathComponent)
    }

    private struct FolderMenuRow {
        let path: String
        let name: String
        let image: UIImage?
        let open: () -> Void
    }

    private static func folders(
        _ paths: @escaping @MainActor () -> [String],
        attributes: UIMenuElement.Attributes,
        showsPaths: Bool,
        open: @escaping (String) -> Void,
    ) -> UIDeferredMenuElement {
        folderActions(attributes: attributes, subtitle: { row, _ in showsPaths ? row.path : nil }) { localRow in
            var rows: [FolderMenuRow] = []
            for path in paths() {
                if let row = await localRow(path, nil, { open(path) }) { rows.append(row) }
            }
            return rows
        }
    }

    private typealias LocalFolderRow = (String, String?, @escaping () -> Void) async -> FolderMenuRow?

    private static func folderActions(
        attributes: UIMenuElement.Attributes,
        subtitle: @escaping (FolderMenuRow, Int) -> String?,
        rows: @escaping (LocalFolderRow) async -> [FolderMenuRow],
    ) -> UIDeferredMenuElement {
        UIDeferredMenuElement.uncached { completion in
            Task { @MainActor in
                let session = FileSession.shared
                await session.ready()
                let decoration = await SystemCapabilities.applications?.decorationLookup() ?? { _ in nil }
                let entries = await rows { path, alias, open in
                    guard let details = try? await session.perform({ try await $0.details(of: path) }),
                          details.node.isNavigable else { return nil }
                    let presentation = decoration(path)
                    var image = FilePresentation.image(for: details.node)
                    if let identifier = presentation?.applicationIdentifier, let artwork = SystemCapabilities.applicationArtwork {
                        image = await artwork.icon(for: identifier) ?? image
                    }
                    let name = alias ?? presentation?.name ?? URL(fileURLWithPath: path).lastPathComponent
                    return FolderMenuRow(path: path, name: name, image: image, open: open)
                }
                let counts = Dictionary(grouping: entries, by: \.name).mapValues(\.count)
                completion(entries.map { row in
                    UIAction(
                        title: FilePresentation.visibleName(row.name),
                        subtitle: subtitle(row, counts[row.name] ?? 0),
                        image: row.image,
                        attributes: attributes,
                    ) { _ in row.open() }
                })
            }
        }
    }

    static func collections(
        includesShortcuts: Bool = true,
        attributes: UIMenuElement.Attributes = [],
        open: @escaping (String) -> Void,
    ) -> [UIMenu] {
        let favorites = includesShortcuts ? favoriteMenu(attributes: attributes, open: open) : nil
        return (favorites.map { [$0] } ?? [])
            + otherCollections(includesRecents: includesShortcuts, attributes: attributes, open: open)
    }

    private static func favoriteMenu(
        attributes: UIMenuElement.Attributes,
        open: @escaping (String) -> Void,
        openFiles: ((UUID) -> Void)? = nil,
    ) -> UIMenu? {
        let session = FileSession.shared
        let favorites = {
            session.personalFavorites.filter {
                if case .local = $0 { return true }
                return openFiles != nil
            }
        }
        let paths = favorites().map { session.favoritePath($0) }
        guard !paths.isEmpty else { return nil }
        let actions = folderActions(attributes: attributes, subtitle: { row, count in
            count > 1 ? (row.path as NSString).deletingLastPathComponent : nil
        }) { localRow in
            var rows: [FolderMenuRow] = []
            for id in favorites() {
                let path = session.favoritePath(id)
                switch id {
                case let .local(location):
                    if let row = await localRow(path, session.local.favoriteAlias(location), { open(path) }) {
                        rows.append(row)
                    }
                case let .files(id):
                    guard let openFiles, let item = session.local.filesFavorite(id) else { continue }
                    rows.append(FolderMenuRow(path: path, name: item.alias ?? item.name, image: folderIcon(named: path)) { openFiles(id) })
                }
            }
            return rows
        }
        return UIMenu(
            title: String(localized: "Favorites"),
            image: compositeIcon(paths.compactMap(folderIcon(named:))) ?? FilePresentation.image(for: .artwork("folder")),
            children: [actions],
        )
    }

    private static func otherCollections(
        includesRecents: Bool,
        attributes: UIMenuElement.Attributes,
        showsPaths: Bool = true,
        open: @escaping (String) -> Void,
    ) -> [UIMenu] {
        let session = FileSession.shared
        let mounts = UIDeferredMenuElement.uncached { completion in
            Task { @MainActor in
                let mounts = await (try? FileSession.shared.perform { try await $0.mountPoints() }) ?? []
                completion(mounts.map { mount in
                    let name = mount.path == "/"
                        ? String(localized: "Root")
                        : (mount.path as NSString).lastPathComponent
                    return UIAction(
                        title: name,
                        subtitle: showsPaths ? mount.path : nil,
                        image: UIImage(named: "FileIcons/drive-internal")?.withRenderingMode(.alwaysOriginal),
                        attributes: attributes,
                    ) { _ in open(mount.path) }
                })
            }
        }
        let folder = FilePresentation.image(for: .artwork("folder"))
        let drive = FilePresentation.image(for: .artwork("drive-internal"))
        let recents = session.recentPaths(limit: 8)
        // As the sidebar: an empty list is no row, and a sandboxed process
        // has no mount table to show.
        var menus: [UIMenu] = []
        if let backend = session.hello?.backend, backend != .local(reach: .container) {
            menus.append(UIMenu(
                // The mounts are listed when the menu opens; the tile says
                // "volumes" with the drive picture, four up.
                title: String(localized: "Mount Points"),
                image: compositeIcon(Array(repeating: drive, count: 4).compactMap(\.self)) ?? drive,
                children: [mounts],
            ))
        }
        if includesRecents, !recents.isEmpty {
            menus.append(UIMenu(
                title: String(localized: "Recents"),
                image: compositeIcon(recents.compactMap(folderIcon(named:))) ?? folder,
                children: [folders({ recents }, attributes: attributes, showsPaths: showsPaths, open: open)],
            ))
        }
        return menus
    }

    /// Palettes suit a small set of mutually exclusive, recognizable icons.
    /// Keep the same action titles and selection state on older systems.
    static func selection(title: String, actions: [UIAction]) -> UIMenu {
        var options: UIMenu.Options = [.displayInline, .singleSelection]
        if #available(iOS 17.0, *) {
            options.insert(.displayAsPalette)
        }
        return UIMenu(title: title, options: options, children: actions)
    }
}
