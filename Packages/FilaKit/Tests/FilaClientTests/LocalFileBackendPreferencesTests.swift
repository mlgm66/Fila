import FilaBackendKit
@testable import FilaClient
import Foundation
import Testing

/// Bookmarks, history and listing options as the local backend owns them,
/// against an in-memory store — and the same expectations against the
/// sandboxed subclass, whose only differences are its root and its empty
/// default favourites.
@Suite("Local backend preferences")
@MainActor
struct LocalFileBackendPreferencesTests {
    private struct Boom: Error {}

    private func full(_ storage: MemoryStorage<LocalFilePreferences>? = nil) -> LocalFileBackend {
        LocalFileBackend(access: LocalFileService(), storage: storage ?? MemoryStorage())
    }

    private func sandboxed(_ storage: MemoryStorage<LocalFilePreferences>? = nil) -> LocalFileBackend {
        SandboxedLocalFileBackend(
            documents: URL(fileURLWithPath: "/tmp/fila-sandbox", isDirectory: true),
            storage: storage ?? MemoryStorage(),
        )
    }

    @Test
    func `Absent favourites are the defaults; explicitly empty ones stay empty`() throws {
        let storage = MemoryStorage<LocalFilePreferences>()
        let backend = full(storage)
        #expect(backend.favorites == LocalFileBackend.fullRootFavorites())
        #expect(sandboxed().favorites.isEmpty)

        for path in LocalFileBackend.fullRootFavorites() {
            try backend.setFavorite(path, included: false)
        }
        #expect(backend.favorites.isEmpty)
        #expect(storage.stored?.files.favorites == [])
        // A relaunch reads the empty list, not the defaults.
        #expect(full(storage).favorites.isEmpty)
    }

    @Test
    func `Default favourites follow the active bootstrap layout`() {
        let backend = full()
        backend.handshakeLanded(LocalHello(protocolVersion: 1, backend: .daemon(installRoot: "/var/jb")))
        #expect(backend.documentsPath == "/var/mobile/Documents")
        #expect(sandboxed().documentsPath == "/tmp/fila-sandbox")
        #expect(backend.favorites.map(backend.absolutePath) == [
            "/var/mobile/Documents",
            "/var/mobile/Library/Preferences",
            "/var/jb/Library/MobileSubstrate/DynamicLibraries",
            "/var/jb/Applications",
            "/var/mobile/Library/Logs/CrashReporter",
        ])

        let scratch = LocalScratch()
        let jbroot = scratch.directory("jbroot")
        _ = scratch.directory("jbroot/usr/libexec")
        backend.handshakeLanded(LocalHello(protocolVersion: 1, backend: .daemon(installRoot: jbroot)))
        #expect(backend.documentsPath == jbroot + "/var/mobile/Documents")
        #expect(backend.favorites.map(backend.absolutePath) == [
            jbroot + "/var/mobile/Documents",
            jbroot + "/var/mobile/Library/Preferences",
            jbroot + "/Library/MobileSubstrate/DynamicLibraries",
            jbroot + "/Applications",
            "/var/mobile/Library/Logs/CrashReporter",
        ])
        #expect(backend.preferences.files.favorites == nil)
    }

    @Test
    func `Favourites toggle, deduplicate and persist in the user's order`() throws {
        let storage = MemoryStorage<LocalFilePreferences>()
        let backend = sandboxed(storage)
        let a = try ServicePath("a"), b = try ServicePath("b")
        try backend.setFavorite(a, included: true)
        try backend.setFavorite(b, included: true)
        try backend.setFavorite(a, included: true)
        #expect(backend.favorites == [a, b])
        #expect(backend.isFavorite(a))
        #expect(storage.saveCount == 2)
        try backend.setFavorite(a, included: false)
        #expect(backend.favorites == [b])
        #expect(!backend.isFavorite(a))
    }

    @Test
    func `Favourite aliases belong to the target and disappear on removal`() throws {
        let storage = MemoryStorage<LocalFilePreferences>()
        let backend = sandboxed(storage)
        let a = try ServicePath("a/Documents"), b = try ServicePath("b/Documents")
        try backend.setFavorite(a, included: true)
        try backend.setFavorite(b, included: true)
        try backend.setFavoriteAlias("   Work  ", for: a)
        try backend.setFavoriteAlias("Work", for: b)
        #expect(sandboxed(storage).favoriteAlias(a) == "Work")
        #expect(backend.favorites == [a, b])
        try backend.setFavoriteAlias("  ", for: a)
        #expect(backend.favoriteAlias(a) == nil)
        try backend.setFavorite(b, included: false)
        try backend.setFavorite(b, included: true)
        #expect(backend.favoriteAlias(b) == nil)
    }

    @Test
    func `Explicit and default favourites carry aliases to a replacement RootHide root`() throws {
        let scratch = LocalScratch()
        let oldRoot = scratch.directory("old-parent") + "/.jbroot-OLD"
        let newRoot = scratch.directory("replacement")
        _ = scratch.directory("replacement/usr/libexec")
        let oldPath = try ServicePath(oldRoot + "/var/mobile/Documents")
        let newPath = try ServicePath(newRoot + "/var/mobile/Documents")
        let unlinked = try ServicePath("/var/mobile/Library/Logs/CrashReporter")
        for saved: [ServicePath]? in [nil, [oldPath, unlinked]] {
            let storage = MemoryStorage(LocalFilePreferences(
                files: FileBackendPreferences(favorites: saved),
                favoritesInstallRoot: oldRoot,
                favoriteAliases: [oldPath: "Work", unlinked: "Crashes"],
            ))
            let backend = full(storage)
            backend.handshakeLanded(LocalHello(protocolVersion: 1, backend: .daemon(installRoot: newRoot)))
            #expect(backend.favoriteAlias(newPath) == "Work")
            #expect(backend.favoriteAlias(unlinked) == "Crashes")
            #expect(backend.favoriteAlias(oldPath) == nil)
            #expect((storage.stored?.files.favorites == nil) == (saved == nil))
        }
    }

    @Test
    func `Favourites inside a relocated bootstrap follow it to a new root`() throws {
        let old = "/private/var/containers/Bundle/Application/.jbroot-OLD"
        let new = "/private/var/containers/Bundle/Application/.jbroot-NEW"
        let storage = try MemoryStorage(LocalFilePreferences(
            files: FileBackendPreferences(favorites: [
                ServicePath(old + "/var/mobile/x"),
                // The same folder through the top-level `/var` alias.
                ServicePath("var/containers/Bundle/Application/.jbroot-OLD/var/mobile/x"),
                ServicePath("var/mobile/Documents"),
                // What a development build saved for a bootstrap folder.
                ServicePath("jbroot/etc/apt"),
                ServicePath(old + "-sibling/y"),
            ]),
            favoritesInstallRoot: old,
        ))
        let backend = full(storage)
        backend.handshakeLanded(LocalHello(protocolVersion: 1, backend: .daemon(installRoot: new)))
        let expected = try [
            ServicePath(new + "/var/mobile/x"),
            // Kept in its own spelling: the browser shows `/var/…` when the
            // user goes that way, and compares favourites by that path.
            ServicePath("var/containers/Bundle/Application/.jbroot-NEW/var/mobile/x"),
            ServicePath("var/mobile/Documents"),
            ServicePath(new + "/etc/apt"),
            ServicePath(old + "-sibling/y"),
        ]
        #expect(backend.favorites == expected)
        #expect(storage.stored?.favoritesInstallRoot == new)
        #expect(storage.stored?.files.favorites == expected)
        #expect(try backend.isFavorite(ServicePath(new + "/var/mobile/x")))
    }

    @Test
    func `Nothing moves while the old bootstrap is still on disk`() throws {
        let scratch = LocalScratch()
        let old = scratch.directory("jb-A")
        let saved = try [ServicePath(old + "/x")]
        let storage = MemoryStorage(LocalFilePreferences(
            files: FileBackendPreferences(favorites: saved),
            favoritesInstallRoot: old,
        ))
        let backend = full(storage)
        let new = scratch.root + "/jb-B"
        backend.handshakeLanded(LocalHello(protocolVersion: 1, backend: .daemon(installRoot: new)))
        #expect(backend.favorites == saved)
        #expect(storage.stored?.favoritesInstallRoot == new)
    }

    @Test
    func `RootHide navigation restores an old absolute path and a saved relative path`() async throws {
        let scratch = LocalScratch()
        let old = ".jbroot-C573DEE46BB06631"
        let new = ".jbroot-A0F2C7E39D6B51BA"
        let suffix = "/var/mobile/Documents"
        let oldRoot = scratch.directory(old)
        let oldDirectory = scratch.directory(old + suffix)
        scratch.directory(old + "/usr/libexec")
        let original = full()
        original.handshakeLanded(LocalHello(protocolVersion: 1, backend: .daemon(installRoot: oldRoot)))
        let stored = original.storedNavigationPath(oldDirectory)
        #expect(stored == "jbroot:" + suffix)
        #expect(original.storedNavigationPath(oldRoot) == "jbroot:/")
        #expect(original.restoredNavigationPath("jbroot:/") == oldRoot)

        try FileManager.default.removeItem(atPath: oldRoot)
        let newRoot = scratch.directory(new)
        let newDirectory = scratch.directory(new + suffix)
        scratch.directory(new + "/usr/libexec")
        scratch.file(new + suffix + "/marker.txt")
        let node = try ServicePath(oldDirectory)
        let timestamp = Date(timeIntervalSince1970: 1)
        let storage = MemoryStorage(LocalFilePreferences(files: .init(
            recents: [.init(path: node, visited: timestamp)],
            lastDirectory: node,
            folderLayouts: [node: .grid],
        ), favoritesInstallRoot: newRoot))
        let reopened = full(storage)
        reopened.handshakeLanded(LocalHello(protocolVersion: 1, backend: .daemon(installRoot: newRoot)))

        let current = try ServicePath(newDirectory)
        #expect(reopened.lastDirectory == current)
        #expect(reopened.recents == [.init(path: current, visited: timestamp)])
        #expect(reopened.layout(for: current) == .grid)
        #expect(storage.stored?.files.lastDirectory == current)
        for saved in [oldDirectory, stored] {
            let path = try #require(reopened.restoredNavigationPath(saved))
            #expect(path == newDirectory)
            let contents = try await reopened.access.list(directory: path, cursor: 0)
            #expect(contents.entries.map(\.name) == ["marker.txt"])
        }

        let ordinary = "/var/mobile/Documents"
        let sibling = scratch.path(old + "-backup" + suffix)
        let nested = scratch.path("ordinary/" + old + suffix)
        for path in [ordinary, sibling, nested] {
            #expect(reopened.storedNavigationPath(path) == path)
            #expect(reopened.restoredNavigationPath(path) == path)
        }
        scratch.directory(old + "/usr/libexec")
        #expect(reopened.restoredNavigationPath(oldDirectory) == oldDirectory)
        #expect(reopened.restoredNavigationPath("jbroot:/../var") == nil)
        #expect(full().restoredNavigationPath(stored) == nil)
    }

    @Test
    func `The first relocated root is recorded without moving anything`() throws {
        let root = "/private/preboot/UUID/jb-A/procursus"
        let saved = try [ServicePath("private/preboot/UUID/jb-Z/procursus/x"), ServicePath("var/jb/y")]
        let storage = MemoryStorage(LocalFilePreferences(files: FileBackendPreferences(favorites: saved)))
        let backend = full(storage)
        backend.handshakeLanded(LocalHello(protocolVersion: 1, backend: .daemon(installRoot: root)))
        #expect(backend.favorites == saved)
        #expect(storage.stored?.favoritesInstallRoot == root)
    }

    @Test
    func `Rootful, in-process and sandboxed backends leave the favourites and the root alone`() throws {
        let saved = try [ServicePath("jbroot"), ServicePath("var/mobile/x")]
        for hello in [LocalBackend.daemon(installRoot: ""), .local(reach: .user)] {
            let storage = MemoryStorage(LocalFilePreferences(files: FileBackendPreferences(favorites: saved)))
            let backend = full(storage)
            backend.handshakeLanded(LocalHello(protocolVersion: 1, backend: hello))
            #expect(backend.favorites == saved)
            #expect(storage.saveCount == 0)
        }
        let storage = MemoryStorage(LocalFilePreferences(files: FileBackendPreferences(favorites: saved)))
        let backend = sandboxed(storage)
        backend.handshakeLanded(LocalHello(protocolVersion: 1, backend: .daemon(installRoot: "/var/jb")))
        #expect(backend.favorites == saved)
        #expect(storage.saveCount == 0)
    }

    @Test
    func `Visits are dated, newest first, deduplicated and capped; undated history survives`() throws {
        let legacy = try FileBackendPreferences.Visit(path: ServicePath("old"), visited: nil)
        let storage = MemoryStorage(LocalFilePreferences(files: FileBackendPreferences(recents: [legacy])))
        let backend = full(storage)
        #expect(backend.recents == [legacy])

        let before = Date()
        try backend.recordVisit(ServicePath("one"))
        try backend.recordVisit(ServicePath("two"))
        try backend.recordVisit(ServicePath("one"))
        #expect(backend.recents.map(\.path.description) == ["one", "two", "old"])
        #expect(try #require(backend.recents[0].visited) >= before)
        #expect(backend.recents[2].visited == nil)

        for index in 0 ..< FileBackendPreferences.recentLimit + 5 {
            try backend.recordVisit(ServicePath("dir-\(index)"))
        }
        #expect(backend.recents.count == FileBackendPreferences.recentLimit)
        #expect(backend.recents.first?.path.description == "dir-\(FileBackendPreferences.recentLimit + 4)")

        try backend.forgetVisit(ServicePath("dir-0"))
        #expect(!backend.recents.contains { $0.path.description == "dir-0" })
    }

    @Test
    func `Turning history off clears it and stops recording; on records again`() throws {
        let backend = full()
        try backend.recordVisit(ServicePath("one"))
        try backend.setRecordsVisits(false)
        #expect(backend.recents.isEmpty)
        try backend.recordVisit(ServicePath("two"))
        #expect(backend.recents.isEmpty)
        try backend.setRecordsVisits(true)
        try backend.recordVisit(ServicePath("two"))
        #expect(backend.recents.map(\.path.description) == ["two"])
    }

    @Test
    func `Listing options and per-folder layouts persist; the layout map drops wholesale at its cap`() throws {
        let storage = MemoryStorage<LocalFilePreferences>()
        let backend = full(storage)
        #expect(backend.sortKey == .name && backend.sortAscending && !backend.showsHidden)
        try backend.setSort(key: .size, ascending: false)
        try backend.setShowsHidden(true)
        try backend.setLastDirectory(ServicePath("var/mobile"))
        let folder = try ServicePath("var")
        #expect(backend.layout(for: folder) == .list)
        try backend.setLayout(.grid, for: folder)
        #expect(backend.layout(for: folder) == .grid)
        #expect(backend.layout(for: .root) == .grid, "the default follows the last choice")

        let again = full(storage)
        #expect(again.sortKey == .size && !again.sortAscending && again.showsHidden)
        #expect(try again.lastDirectory == ServicePath("var/mobile"))
        #expect(again.layout(for: folder) == .grid)

        // One folder is remembered already; fill up to the cap exactly.
        for index in 1 ..< FileBackendPreferences.folderLayoutLimit {
            try again.setLayout(.list, for: ServicePath("f\(index)"))
        }
        #expect(again.preferences.files.folderLayouts.count == FileBackendPreferences.folderLayoutLimit)
        // A known folder changing its mind at the cap does not wipe the map.
        try again.setLayout(.grid, for: ServicePath("f1"))
        #expect(again.preferences.files.folderLayouts.count == FileBackendPreferences.folderLayoutLimit)
        // A new one does.
        try again.setLayout(.grid, for: ServicePath("overflow"))
        #expect(again.preferences.files.folderLayouts.count == 1)
    }

    @Test
    func `Presets keep their order, append unplaced ones, and hide without forgetting`() throws {
        let backend = full()
        #expect(backend.orderedPresets == LocalPreset.allCases)
        try backend.setPresetOrder([.trash, .root])
        #expect(backend.orderedPresets.prefix(2) == [.trash, .root])
        #expect(Set(backend.orderedPresets) == Set(LocalPreset.allCases))
        try backend.setPreset(.pictures, enabled: false)
        #expect(!backend.isPresetEnabled(.pictures))
        #expect(backend.orderedPresets.contains(.pictures))
        try backend.setPreset(.pictures, enabled: true)
        #expect(backend.isPresetEnabled(.pictures))
    }

    @Test
    func `A store that failed to load is never written over`() throws {
        let storage = try MemoryStorage(LocalFilePreferences(files: FileBackendPreferences(favorites: [ServicePath("keep")])))
        storage.failure = Boom()
        let backend = full(storage)
        #expect(backend.loadFailure != nil)
        #expect(backend.favorites == LocalFileBackend.fullRootFavorites(), "defaults, not what could not be read")
        storage.failure = nil
        #expect(throws: Boom.self) { try backend.setFavorite(ServicePath("new"), included: true) }
        #expect(try storage.stored?.files.favorites == [ServicePath("keep")])
        #expect(storage.saveCount == 0)
    }

    @Test
    func `A failed save keeps the prior state visible and reports the error`() throws {
        let storage = MemoryStorage<LocalFilePreferences>()
        let backend = full(storage)
        storage.failure = Boom()
        #expect(throws: Boom.self) { try backend.setFavorite(ServicePath("new"), included: true) }
        #expect(backend.favorites == LocalFileBackend.fullRootFavorites())
    }

    /// Collects a sidebar stream from a task that is never cancelled.
    private final class Snapshots: @unchecked Sendable {
        private let lock = NSLock()
        private var received: [BackendSidebar] = []
        private var task: Task<Void, Never>?
        var all: [BackendSidebar] {
            lock.withLock { received }
        }

        var latest: BackendSidebar? {
            all.last
        }

        init(_ stream: AsyncStream<BackendSidebar>) {
            task = Task { [weak self] in
                for await snapshot in stream {
                    guard let self else { return }
                    lock.withLock { self.received.append(snapshot) }
                }
            }
        }

        /// Generous on purpose: every caller waits for something that does
        /// happen, so the limit only matters on a starved machine, and a
        /// check after the last sleep keeps a late wake-up from losing it.
        func latest(where condition: @escaping (BackendSidebar) -> Bool, within seconds: Double = 10) async -> BackendSidebar? {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                if let latest, condition(latest) {
                    return latest
                }
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
            return latest.flatMap { condition($0) ? $0 : nil }
        }

        deinit { task?.cancel() }
    }

    @Test
    func `Sidebar streams start with the current snapshot, replace it on change, and each subscriber sees the latest`() async throws {
        let backend = sandboxed()
        let first = Snapshots(backend.sidebarUpdates())
        var second = backend.sidebarUpdates().makeAsyncIterator()
        let initial = await first.latest(where: { _ in true })
        #expect(initial?.favorites.isEmpty == true)
        #expect(initial?.places.isEmpty == true, "no handshake yet, so no places")

        try backend.setFavorite(ServicePath("a"), included: true)
        try backend.setFavorite(ServicePath("b"), included: true)
        let latest = await first.latest(where: { $0.favorites.count == 2 })
        #expect(latest?.favorites.map(\.path?.description) == ["a", "b"])
        #expect(latest?.favorites.first?.kind == .favorite)
        #expect(latest?.favorites.first?.location == BackendLocation(backend: backend.id, item: "a"))
        // The second subscriber was never read; it still holds only the
        // newest snapshot.
        let other = await second.next()
        #expect(other?.favorites.count == 2)

        try backend.recordVisit(ServicePath("a"))
        let visited = await first.latest(where: { !$0.recents.isEmpty })
        #expect(visited?.recents.map(\.path.description) == ["a"])

        // Options do not republish the sidebar: nothing on it changed.
        let count = first.all.count
        try backend.setShowsHidden(true)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(first.all.count == count)

        let handshake = LocalHello(protocolVersion: 1, backend: .local(reach: .container))
        backend.handshakeLanded(handshake)
        let placed = await first.latest(where: { !$0.places.isEmpty })
        #expect(placed?.places.map(\.kind) == [.home])
        #expect(placed?.places.first?.id == LocalFileBackend.placeID(.root))
    }

    @Test
    func `Places follow the handshake: bootstrap only under a relocated daemon, trash always, presets ordered and hidden`() throws {
        let scratch = LocalScratch()
        scratch.directory("var/mobile/Media/DCIM")
        scratch.directory("jb")
        let inbox = scratch.directory("inbox")
        let backend = LocalFileBackend(
            access: LocalFileService(),
            rootPath: scratch.root,
            displayName: "Scratch",
            artworkName: "folder",
            storage: MemoryStorage(),
            environment: .init(inboxDirectory: inbox, trashVolume: scratch.root),
            defaultFavorites: [],
        )
        // The unprivileged full root: no bootstrap row, trash on the volume.
        var rows = backend.availablePlaces(backend: .local(reach: .user))
        #expect(rows[.root]?.kind == .root)
        #expect(rows[.bootstrap] == nil)
        #expect(rows[.inbox]?.path?.description == "inbox")
        #expect(rows[.mobile] == nil, "/var/mobile is outside this root")
        #expect(rows[.trash]?.kind == .trash)
        #expect(backend.trashDirectory(backend: .local(reach: .user)).hasPrefix(scratch.root))

        // A relocated daemon: the bootstrap row and the trash under it.
        rows = backend.availablePlaces(backend: .daemon(installRoot: scratch.path("jb")))
        #expect(rows[.bootstrap]?.path?.description == "jb")
        #expect(backend.trashDirectory(backend: .daemon(installRoot: scratch.path("jb"))).hasPrefix(scratch.path("jb")))

        // The bootstrap's own mobile: only under a relocated daemon, and
        // only once the folder exists.
        #expect(backend.bootstrapHome(backend: .daemon(installRoot: scratch.path("jb"))) == nil)
        scratch.directory("jb/var/mobile")
        let bootstrapHome = backend.bootstrapHome(backend: .daemon(installRoot: scratch.path("jb")))
        #expect(bootstrapHome?.path?.description == "jb/var/mobile")
        #expect(bootstrapHome?.kind == .bootstrapHome)
        #expect(bootstrapHome?.id == LocalFileBackend.bootstrapHomeID)
        #expect(backend.bootstrapHome(backend: .daemon(installRoot: "")) == nil)
        #expect(backend.bootstrapHome(backend: .local(reach: .user)) == nil)

        // A sandboxed process: home and inbox only.
        rows = backend.availablePlaces(backend: .local(reach: .container))
        #expect(Set(rows.keys) == [.root, .inbox])
        #expect(rows[.root]?.kind == .home)

        backend.handshakeLanded(LocalHello(protocolVersion: 1, backend: .local(reach: .user)))
        try backend.setPresetOrder([.trash, .inbox, .root])
        try backend.setPreset(.inbox, enabled: false)
        #expect(backend.sidebar().places.map(\.id) == [LocalFileBackend.placeID(.trash), LocalFileBackend.placeID(.root)])
    }
}
