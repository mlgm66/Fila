import FilaBackendKit
@testable import FilaClient
import Foundation
import Testing

/// The full root's storage keeps the keys and shapes the app has always
/// written, so an upgrade loses nothing and a downgrade still finds its list.
@Suite("Legacy local preference keys")
@MainActor
struct LocalPreferencesDefaultsTests {
    /// A suite of its own per test, removed again so a run leaves no plist
    /// behind.
    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let name = "wiki.qaq.fila.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults)
    }

    @Test
    func `Local and Files favorites keep a shared order and independent aliases`() throws {
        try withDefaults { defaults in
            let local = try ServicePath("/var/mobile/Documents")
            let later = try ServicePath("/var/mobile/Other")
            defaults.set(["/var/mobile/Documents"], forKey: "favorites")
            let make = { LocalFileBackend(access: LocalFileService(), storage: LocalPreferencesDefaults(defaults: defaults)) }
            let backend = make()
            let folder = FilesFolderFavorite(
                bookmark: Data([1, 2, 3]), path: "/provider/Folder/Subfolder", name: "Subfolder", subdirectory: ["Subfolder"],
            )
            try backend.addFilesFavorite(folder)
            try backend.addFavorite(later, alias: " Later ")
            let picked = try #require(backend.personalFavorites.dropFirst().first)
            guard case let .files(id) = picked else {
                Issue.record("Expected a Files favorite after the existing local favorite")
                return
            }
            #expect(backend.personalFavorites == [.local(local), .files(id), .local(later)])
            try backend.setFilesFavoriteAlias("Pinned", for: id)
            let initialOrder = backend.personalFavorites
            let originalOrder = [.local(later), .files(id), .local(local)] as [PersonalFavoriteID]
            #expect(try backend.setPersonalFavoriteOrder(originalOrder, replacing: initialOrder))
            #expect(try !backend.setPersonalFavoriteOrder(initialOrder, replacing: initialOrder))

            let restored = make()
            #expect(restored.personalFavorites == originalOrder)
            #expect(restored.favoriteAlias(later) == "Later")
            #expect(restored.filesFavorite(id)?.alias == "Pinned")
            #expect(restored.filesFavorite(id)?.bookmark == folder.bookmark)
            #expect(restored.filesFavorite(id)?.scopePath == "/provider/Folder")

            try restored.setFavorite(later, included: false)
            try restored.setFavorite(later, included: true)
            #expect(restored.personalFavorites == [.files(id), .local(local), .local(later)])
            try restored.removeFilesFavorite(id)
            #expect(make().personalFavorites == [.local(local), .local(later)])
            #expect(make().filesFavorite(id) == nil)
        }
    }

    @Test
    func `Unreadable Files bookmarks leave ordinary preferences writable in both stores`() throws {
        try withDefaults { defaults in
            let path = try ServicePath("/var/mobile/Documents")
            let raw = Data(#"{"folders":17,"order":[]}"#.utf8)
            defaults.set(["/var/mobile/Documents"], forKey: "favorites")
            defaults.set(raw, forKey: "filesFavorites")
            let original = LocalFilePreferences(files: FileBackendPreferences(favorites: [path]))
            var container = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
            container["filesFavorites"] = try JSONSerialization.jsonObject(with: raw)
            defaults.set(try JSONSerialization.data(withJSONObject: container), forKey: "container")

            for key in [nil, "container"] as [String?] {
                let store = LocalPreferencesDefaults(defaults: defaults, containerKey: key)
                let backend = LocalFileBackend(access: LocalFileService(), storage: store)
                #expect(backend.loadFailure == nil)
                #expect(backend.preferences.hasUnreadableFilesFavorites)
                #expect(backend.favorites == [path])
                try backend.setShowsHidden(true)
                #expect(try store.load()?.files.showsHidden == true)
                #expect(try store.load()?.hasUnreadableFilesFavorites == true)
                let folder = FilesFolderFavorite(bookmark: Data([1]), path: "/provider/Other", name: "Other")
                #expect(throws: CocoaError.self) { try backend.addFilesFavorite(folder) }
                if key == nil {
                    #expect(defaults.data(forKey: "filesFavorites") == raw)
                }
                try backend.resetUnreadableFilesFavorites()
                try backend.addFilesFavorite(folder)
                #expect(try store.load()?.filesFavorites?.folders.values.first == folder)
                #expect(try store.load()?.files.favorites == [path])
                #expect(try store.load()?.hasUnreadableFilesFavorites == false)
            }
        }
    }

    @Test
    func `A bookmarked location and its native alias share one personal favorite`() throws {
        try withDefaults { defaults in
            let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let folder = base.appendingPathComponent("Folder", isDirectory: true)
            let alias = base.appendingPathComponent("Alias", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: base) }
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: folder)
            let backend = LocalFileBackend(access: LocalFileService(), storage: LocalPreferencesDefaults(defaults: defaults))
            let local = try ServicePath(alias.path)
            let selected = FilesFolderFavorite(bookmark: Data([1]), path: folder.path, name: "Folder")
            try backend.addFilesFavorite(selected)
            guard case let .files(id) = backend.personalFavoriteID(forAbsolute: alias.path) else {
                Issue.record("Expected the stored Files favorite")
                return
            }
            try backend.setFavorite(local, included: true)
            #expect(!backend.isFavorite(local))
            #expect(throws: CocoaError.self) { try backend.addFavorite(local, alias: "") }
            #expect(throws: CocoaError.self) { try backend.addFilesFavorite(selected) }
            try backend.removeFilesFavorite(id)
            try backend.addFavorite(local, alias: "")
            #expect(throws: CocoaError.self) { try backend.addFilesFavorite(selected) }
            #expect(backend.personalFavoriteID(forAbsolute: folder.path) == .local(local))
        }
    }

    @Test
    func `Nothing stored loads as nothing chosen, not as empty`() throws {
        try withDefaults { defaults in
            let loaded = try LocalPreferencesDefaults(defaults: defaults).load()
            #expect(loaded?.files.favorites == nil)
            #expect(loaded?.files.recents.isEmpty == true)
            #expect(loaded?.files.lastDirectory == nil)
            #expect(loaded?.files.sortKey == .name)
            #expect(loaded?.presetOrder.isEmpty == true)
        }
    }

    @Test
    func `An existing installation's keys read back as they were written`() throws {
        try withDefaults { defaults in
            defaults.set(["/var/mobile/Documents", "/etc"], forKey: "favorites")
            defaults.set(["/var/mobile", "/var/mobile/file.txt", "/"], forKey: "recents")
            defaults.set(["/var/mobile/file.txt"], forKey: "recentFiles")
            defaults.set("/var/mobile", forKey: "lastDirectory")
            defaults.set("size", forKey: "sortKey")
            defaults.set(false, forKey: "sortAscending")
            defaults.set(true, forKey: "showsHidden")
            defaults.set("grid", forKey: "layout")
            defaults.set(["/etc": "list", "bad/../path": "grid"], forKey: "folderLayouts")
            defaults.set([7, 0, 99], forKey: "presetOrder")
            defaults.set([4], forKey: "hiddenPresets")

            let loaded = try #require(try LocalPreferencesDefaults(defaults: defaults).load())
            #expect(loaded.files.favorites?.map(\.description) == ["var/mobile/Documents", "etc"])
            #expect(loaded.files.recents.map(\.path.description) == ["var/mobile", ""], "files are filtered out, the root survives")
            #expect(loaded.files.recents.allSatisfy { $0.visited == nil }, "no invented times")
            #expect(loaded.files.lastDirectory?.description == "var/mobile")
            #expect(loaded.files.sortKey == .size && !loaded.files.sortAscending && loaded.files.showsHidden)
            #expect(loaded.files.layout == .grid)
            #expect(try loaded.files.folderLayouts == [ServicePath("etc"): .list], "a string that is not a path is dropped")
            #expect(loaded.presetOrder == [.trash, .root], "an unknown preset is dropped")
            #expect(loaded.hiddenPresets == [.pictures])
        }
    }

    @Test
    func `Legacy layout keys that name one folder load as one entry instead of trapping`() throws {
        try withDefaults { defaults in
            // An older build stored whatever spelling it was handed.
            defaults.set(
                ["/var/mobile/Documents": "grid", "/var/mobile/Documents/": "list", "var/mobile/Documents": "list"],
                forKey: "folderLayouts",
            )
            let loaded = try #require(try LocalPreferencesDefaults(defaults: defaults).load())
            #expect(try loaded.files.folderLayouts == [ServicePath("var/mobile/Documents"): .grid], "the plain spelling wins")
        }
    }

    @Test
    func `Saving writes the legacy keys, dated visits beside the path list, and round-trips`() throws {
        try withDefaults { defaults in
            let storage = LocalPreferencesDefaults(defaults: defaults)
            let when = Date(timeIntervalSince1970: 1_700_000_000)
            var value = try LocalFilePreferences(
                files: FileBackendPreferences(
                    favorites: [],
                    recents: [
                        .init(path: ServicePath("var/mobile"), visited: when),
                        .init(path: ServicePath("etc"), visited: nil),
                    ],
                    lastDirectory: ServicePath("var"),
                    sortKey: .date,
                    sortAscending: false,
                    showsHidden: true,
                    layout: .grid,
                    folderLayouts: [ServicePath("var"): .list],
                ),
                presetOrder: [.mobile, .root],
                hiddenPresets: [.trash, .inbox],
                favoritesInstallRoot: "/var/jb",
            )
            try storage.save(value)
            #expect(defaults.stringArray(forKey: "favorites") == [])
            #expect(defaults.string(forKey: "favoritesInstallRoot") == "/var/jb")
            #expect(defaults.stringArray(forKey: "recents") == ["/var/mobile", "/etc"])
            #expect(defaults.dictionary(forKey: "recentVisits") as? [String: Double] == ["/var/mobile": when.timeIntervalSince1970])
            #expect(defaults.string(forKey: "lastDirectory") == "/var")
            #expect(defaults.dictionary(forKey: "folderLayouts") as? [String: String] == ["/var": "list"])
            #expect(defaults.array(forKey: "presetOrder") as? [Int] == [3, 0])
            #expect(defaults.array(forKey: "hiddenPresets") as? [Int] == [6, 7])
            #expect(try storage.load() == value)

            value.files.favorites = nil
            value.favoritesInstallRoot = nil
            try storage.save(value)
            #expect(defaults.object(forKey: "favorites") == nil, "absent stays absent")
            #expect(defaults.object(forKey: "favoritesInstallRoot") == nil)
            #expect(try storage.load()?.files.favorites == nil)
        }
    }

    @Test
    func `A save touches only the keys whose value changed, so unknown values elsewhere survive`() throws {
        try withDefaults { defaults in
            // A newer build hid a preset this build does not know.
            defaults.set([4, 99], forKey: "hiddenPresets")
            defaults.set(["/var//odd"], forKey: "favorites")
            let storage = LocalPreferencesDefaults(defaults: defaults)
            var value = try #require(try storage.load())
            value.files.lastDirectory = try ServicePath("var")
            try storage.save(value)
            #expect(defaults.array(forKey: "hiddenPresets") as? [Int] == [4, 99])
            #expect(defaults.stringArray(forKey: "favorites") == ["/var//odd"])
            #expect(defaults.string(forKey: "lastDirectory") == "/var")

            // Nothing was loaded first: everything is written.
            let fresh = LocalPreferencesDefaults(defaults: defaults)
            try fresh.save(LocalFilePreferences(hiddenPresets: [.trash]))
            #expect(defaults.array(forKey: "hiddenPresets") as? [Int] == [7])
        }
    }
}
