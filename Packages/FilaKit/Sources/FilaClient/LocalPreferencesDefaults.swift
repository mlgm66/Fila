import FilaBackendKit
import Foundation

/// The full-filesystem backend's storage: the same `UserDefaults` keys and
/// representation the app has always written, so an upgrade keeps every
/// favourite, every recent and every folder's view.
///
/// `favorites`, `recents`, `recentFiles`, `lastDirectory`, `sortKey`,
/// `sortAscending`, `showsHidden`, `layout`, `folderLayouts`, `presetOrder`
/// and `hiddenPresets` keep their legacy shapes. Paths are stored absolute,
/// as before, and read back as paths relative to `/`. Visit times are the
/// one addition, under `recentVisits`, beside the path array rather than in
/// place of it: an older build reading these defaults still finds its list.
/// `favoritesInstallRoot` is added the same way: the favourites stay real
/// absolute paths, and the install root they were saved under sits beside
/// them.
///
/// Only the full root uses this. The sandboxed backend is a different
/// namespace and stores its own record under its own key, so an old absolute
/// favourite is never reinterpreted as a container path.
///
/// A save writes only the keys whose value changed since the last load or
/// save: a key this build did not touch keeps whatever an older or newer
/// build put there, and recording a visit does not re-serialise every
/// folder's layout.
@MainActor
public final class LocalPreferencesDefaults: DefaultStorage {
    public typealias Value = LocalFilePreferences

    private let defaults: UserDefaults
    private let containerKey: String?
    private var unreadableContainerFavorites: Any?
    /// What the keys held when last read or written, per key group, so a
    /// save can leave untouched groups alone.
    private var known: LocalFilePreferences?

    public init(defaults: UserDefaults = .standard, containerKey: String? = nil) {
        self.defaults = defaults
        self.containerKey = containerKey
    }

    public func load() throws -> LocalFilePreferences? {
        let value = if let containerKey { try readContainer(containerKey) } else { read() }
        known = value
        return value
    }

    private func read() -> LocalFilePreferences {
        var files = FileBackendPreferences()
        if let favorites = defaults.stringArray(forKey: "favorites") {
            files.favorites = favorites.compactMap(Self.path)
        }
        // The legacy filter: an older build recorded opened files too, under
        // a second key, and hid them from the directory list by subtraction.
        let filesOnly = Set(defaults.stringArray(forKey: "recentFiles") ?? [])
        let visits = defaults.dictionary(forKey: "recentVisits") as? [String: Double] ?? [:]
        files.recents = (defaults.stringArray(forKey: "recents") ?? [])
            .filter { !filesOnly.contains($0) }
            .compactMap { absolute in
                Self.path(absolute).map {
                    FileBackendPreferences.Visit(path: $0, visited: visits[absolute].map(Date.init(timeIntervalSince1970:)))
                }
            }
        files.lastDirectory = defaults.string(forKey: "lastDirectory").flatMap(Self.path)
        files.sortKey = defaults.string(forKey: "sortKey").flatMap(FileSortKey.init) ?? .name
        files.sortAscending = defaults.object(forKey: "sortAscending") as? Bool ?? true
        files.showsHidden = defaults.object(forKey: "showsHidden") as? Bool ?? false
        files.layout = defaults.string(forKey: "layout").flatMap(BrowserLayout.init) ?? .list
        let layouts = defaults.dictionary(forKey: "folderLayouts") as? [String: String] ?? [:]
        // An older build kept whatever spelling it was handed, so two keys —
        // `/a/b` and `/a/b/` — can name one folder. The first in sorted
        // order wins, which is the plain spelling, and the same one on every
        // launch; a duplicate must never be a trap at startup.
        files.folderLayouts = Dictionary(
            layouts.sorted { $0.key < $1.key }.compactMap { absolute, raw in
                guard let path = Self.path(absolute), let layout = BrowserLayout(rawValue: raw) else { return nil }
                return (path, layout)
            },
            uniquingKeysWith: { first, _ in first },
        )
        let order = (defaults.array(forKey: "presetOrder") as? [Int] ?? []).compactMap(LocalPreset.init(rawValue:))
        let hidden = Set((defaults.array(forKey: "hiddenPresets") as? [Int] ?? []).compactMap(LocalPreset.init(rawValue:)))
        let aliasValues = defaults.dictionary(forKey: "favoriteAliases") as? [String: String] ?? [:]
        let aliases = Dictionary(
            aliasValues.sorted { $0.key < $1.key }.compactMap { raw, name in Self.path(raw).map { ($0, name) } },
            uniquingKeysWith: { first, _ in first },
        )
        var preferences = LocalFilePreferences(
            files: files,
            presetOrder: order,
            hiddenPresets: hidden,
            favoritesInstallRoot: defaults.string(forKey: "favoritesInstallRoot"),
            favoriteAliases: aliases,
        )
        if let record = defaults.object(forKey: "filesFavorites") {
            preferences.filesFavorites = (record as? Data).flatMap { try? JSONDecoder().decode(FilesFavorites.self, from: $0) }
            preferences.hasUnreadableFilesFavorites = preferences.filesFavorites == nil
        }
        return preferences
    }

    private func readContainer(_ key: String) throws -> LocalFilePreferences? {
        unreadableContainerFavorites = nil
        guard let data = defaults.data(forKey: key) else { return nil }
        let decoder = JSONDecoder()
        do {
            return try decoder.decode(LocalFilePreferences.self, from: data)
        } catch {
            guard var payload = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let unreadable = payload.removeValue(forKey: "filesFavorites")
            else { throw error }
            let ordinary = try JSONSerialization.data(withJSONObject: payload)
            var preferences = try decoder.decode(LocalFilePreferences.self, from: ordinary)
            unreadableContainerFavorites = unreadable
            preferences.hasUnreadableFilesFavorites = true
            return preferences
        }
    }

    public func save(_ value: LocalFilePreferences) throws {
        if let containerKey {
            let data = try JSONEncoder().encode(value)
            if value.hasUnreadableFilesFavorites, let unreadableContainerFavorites,
               var payload = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            {
                payload["filesFavorites"] = unreadableContainerFavorites
                try defaults.set(JSONSerialization.data(withJSONObject: payload), forKey: containerKey)
            } else {
                defaults.set(data, forKey: containerKey)
                unreadableContainerFavorites = nil
            }
            known = value
            return
        }
        let files = value.files
        let was = known
        func changed(_ keyPath: KeyPath<LocalFilePreferences, some Equatable>) -> Bool {
            guard let was else { return true }
            return was[keyPath: keyPath] != value[keyPath: keyPath]
        }
        if !value.hasUnreadableFilesFavorites,
           changed(\.filesFavorites) || was?.hasUnreadableFilesFavorites == true
        {
            let data = try value.filesFavorites.map { try JSONEncoder().encode($0) }
            defaults.set(data, forKey: "filesFavorites")
        }
        if changed(\.files.favorites) {
            if let favorites = files.favorites {
                defaults.set(favorites.map(Self.absolute), forKey: "favorites")
            } else {
                defaults.removeObject(forKey: "favorites")
            }
        }
        if changed(\.favoriteAliases) {
            defaults.set(Dictionary(uniqueKeysWithValues: value.favoriteAliases.map { (Self.absolute($0.key), $0.value) }), forKey: "favoriteAliases")
        }
        if changed(\.files.recents) {
            defaults.set(files.recents.map { Self.absolute($0.path) }, forKey: "recents")
            var visits: [String: Double] = [:]
            for visit in files.recents {
                if let date = visit.visited {
                    visits[Self.absolute(visit.path)] = date.timeIntervalSince1970
                }
            }
            defaults.set(visits, forKey: "recentVisits")
            defaults.removeObject(forKey: "recentFiles")
        }
        if changed(\.files.lastDirectory) {
            if let last = files.lastDirectory {
                defaults.set(Self.absolute(last), forKey: "lastDirectory")
            } else {
                defaults.removeObject(forKey: "lastDirectory")
            }
        }
        if changed(\.files.sortKey) {
            defaults.set(files.sortKey.rawValue, forKey: "sortKey")
        }
        if changed(\.files.sortAscending) {
            defaults.set(files.sortAscending, forKey: "sortAscending")
        }
        if changed(\.files.showsHidden) {
            defaults.set(files.showsHidden, forKey: "showsHidden")
        }
        if changed(\.files.layout) {
            defaults.set(files.layout.rawValue, forKey: "layout")
        }
        if changed(\.files.folderLayouts) {
            defaults.set(
                Dictionary(uniqueKeysWithValues: files.folderLayouts.map { (Self.absolute($0.key), $0.value.rawValue) }),
                forKey: "folderLayouts",
            )
        }
        if changed(\.presetOrder) {
            defaults.set(value.presetOrder.map(\.rawValue), forKey: "presetOrder")
        }
        if changed(\.hiddenPresets) {
            defaults.set(value.hiddenPresets.map(\.rawValue).sorted(), forKey: "hiddenPresets")
        }
        if changed(\.favoritesInstallRoot) {
            if let root = value.favoritesInstallRoot {
                defaults.set(root, forKey: "favoritesInstallRoot")
            } else {
                defaults.removeObject(forKey: "favoritesInstallRoot")
            }
        }
        known = value
    }

    /// `/var/mobile` ↔ `var/mobile`; `/` ↔ the root. A stored string that is
    /// not a path — one with `..` in it, say — is dropped rather than
    /// guessed at.
    static func path(_ absolute: String) -> ServicePath? {
        try? ServicePath(absolute)
    }

    static func absolute(_ path: ServicePath) -> String {
        "/" + path.description
    }
}
