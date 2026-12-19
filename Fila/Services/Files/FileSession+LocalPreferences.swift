import FilaBackendKit
import FilaClient
import FilaLog
import FilaProtocol
import Foundation

/// The local backend's preferences, for the screens that still speak in
/// absolute paths. Each call converts at the root boundary and reports a
/// failed save in the log; a preference that did not stick is not worth an
/// alert, and the screen keeps showing the backend's actual state.
extension FileSession {
    var lastDirectoryPath: String {
        local.lastDirectory.map(local.absolutePath) ?? local.rootPath
    }

    func setLastDirectory(_ path: String) {
        guard let location = local.servicePath(forAbsolute: path) else { return }
        record("last directory") { try local.setLastDirectory(location) }
    }

    /// Only explicit use records a directory; appearing or dwelling never does.
    func noteVisit(directory path: String) {
        guard let location = local.servicePath(forAbsolute: path) else { return }
        record("visit") { try local.recordVisit(location) }
    }

    /// A recent that is gone from disk is dropped, not left to fail again.
    func forgetVisit(_ path: String) {
        guard let location = local.servicePath(forAbsolute: path) else { return }
        record("forget visit") { try local.forgetVisit(location) }
    }

    var favoritePaths: [String] {
        local.favorites.map(local.absolutePath)
    }

    func favoriteAlias(_ path: String) -> String? {
        local.servicePath(forAbsolute: path).flatMap(local.favoriteAlias)
    }

    func setFavoriteAlias(_ name: String, for path: String) -> Bool {
        guard let location = local.servicePath(forAbsolute: path) else { return false }
        return record("favorite alias") { try local.setFavoriteAlias(name, for: location) }
    }

    var personalFavorites: [PersonalFavoriteID] { local.personalFavorites }

    func favoriteName(_ id: PersonalFavoriteID, localName: String? = nil) -> String {
        switch id {
        case let .local(path):
            return local.favoriteAlias(path) ?? localName ?? path.name ?? URL(fileURLWithPath: local.absolutePath(path)).lastPathComponent
        case let .files(id):
            guard let favorite = local.filesFavorite(id) else { return "" }
            return favorite.alias ?? favorite.name
        }
    }

    func favoritePath(_ id: PersonalFavoriteID) -> String {
        switch id {
        case let .local(path): local.absolutePath(path)
        case let .files(id): local.filesFavorite(id)?.path ?? ""
        }
    }

    func setFavoriteAlias(_ name: String, for id: PersonalFavoriteID) -> Bool {
        switch id {
        case let .local(path): setFavoriteAlias(name, for: local.absolutePath(path))
        case let .files(id): record("favorite alias") { try local.setFilesFavoriteAlias(name, for: id) }
        }
    }

    func removeFavorite(_ id: PersonalFavoriteID) -> Bool {
        switch id {
        case let .local(path): removeFavorite(local.absolutePath(path))
        case let .files(id): record("favorite") { try local.removeFilesFavorite(id) }
        }
    }

    func reorderFavorites(_ order: [PersonalFavoriteID], replacing expected: [PersonalFavoriteID]) -> Bool {
        do {
            return try local.setPersonalFavoriteOrder(order, replacing: expected)
        } catch {
            FilaLog.error("favorite order not saved: \(error)")
            return false
        }
    }

    enum FavoriteError: Error { case invalidDirectory, duplicate }

    func addPersonalFavorite(path raw: String, alias: String) async throws {
        let input = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard input.utf8.first == UInt8(ascii: "/"), !input.utf8.contains(0) else { throw FavoriteError.invalidDirectory }
        let path = input
        let existing = personalFavorites.map { favoritePath($0) }
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        if let (access, components) = filesAccess(for: standardized) {
            var candidate: FilesFolderFavorite
            do { candidate = try await Task.detached { try access.favorite(atScopePath: components) }.value }
            catch let error as CocoaError where [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) {
                throw FavoriteError.invalidDirectory
            }
            try Task.checkCancellation()
            let alias = alias.trimmingCharacters(in: .whitespacesAndNewlines)
            candidate.alias = alias.isEmpty ? nil : alias
            try persistFavorite { try local.addFilesFavorite(candidate) }
            return
        }
        let resolved = try await perform(retryOnDisconnect: true) { access in
            if existing.contains(path) { throw FavoriteError.duplicate }
            let directory: FileDetails
            do { directory = try await access.details(of: path == "/" ? path : path + "/.") }
            catch let failure as FilaFailure where [ENOENT, ENOTDIR].contains(failure.systemError) {
                throw FavoriteError.invalidDirectory
            }
            guard directory.node.kind == .directory else { throw FavoriteError.invalidDirectory }
            for candidate in existing {
                let details = try? await access.details(of: candidate == "/" ? candidate : candidate + "/.")
                if details?.path == directory.path { throw FavoriteError.duplicate }
            }
            return directory.path
        }
        try Task.checkCancellation()
        let canonicalRoot = URL(fileURLWithPath: local.rootPath).resolvingSymlinksInPath().path
        let target: ServicePath?
        if let location = local.servicePath(forAbsolute: resolved) {
            target = location
        } else if resolved == canonicalRoot || resolved.utf8.starts(with: (canonicalRoot + "/").utf8) {
            target = try? ServicePath(String(decoding: resolved.utf8.dropFirst(canonicalRoot.utf8.count), as: UTF8.self))
        } else {
            target = nil
        }
        guard let target else { throw FavoriteError.invalidDirectory }
        try persistFavorite { try local.addFavorite(target, alias: alias) }
    }

    private func filesAccess(for absolute: String) -> (FilesFavoriteAccess, [String])? {
        for id in personalFavorites {
            guard case let .files(id) = id, let folder = local.filesFavorite(id) else { continue }
            let root = folder.scopePath
            if absolute == root { return (FilesFavoriteAccess(favorite: folder), []) }
            guard absolute.utf8.starts(with: (root + "/").utf8),
                  let relative = try? ServicePath(String(decoding: absolute.utf8.dropFirst(root.utf8.count), as: UTF8.self))
            else { continue }
            return (FilesFavoriteAccess(favorite: folder), relative.components)
        }
        return nil
    }

    func favoritePathWarning(_ raw: String) -> String? {
        let path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.isEmpty { return String(localized: "Enter a folder path.") }
        guard path.utf8.first == UInt8(ascii: "/"), !path.utf8.contains(0)
        else { return String(localized: "Enter an absolute path beginning with /.") }
        if local.personalFavoriteID(forAbsolute: path) != nil {
            return String(localized: "This folder is already in Favorites.")
        }
        return nil
    }

    func addFilesFavorite(_ url: URL) async throws {
        let candidate = try await Task.detached { try FilesFavoriteAccess.capture(url) }.value
        try Task.checkCancellation()
        try persistFavorite { try local.addFilesFavorite(candidate) }
    }

    private func persistFavorite(_ save: () throws -> Void) throws {
        do {
            try save()
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            throw FavoriteError.duplicate
        }
    }

    /// Newest first; undated history after dated visits, in its stored order.
    func recentPaths(limit: Int) -> [String] {
        Array(local.recents.prefix(limit).map { local.absolutePath($0.path) })
    }

    func isFavorite(_ path: String) -> Bool {
        local.personalFavoriteID(forAbsolute: path) != nil
    }

    func toggleFavorite(_ path: String) {
        if let favorite = local.personalFavoriteID(forAbsolute: path) {
            removeFavorite(favorite)
            return
        }
        guard let location = local.servicePath(forAbsolute: path) else { return }
        record("favorite") { try local.setFavorite(location, included: true) }
    }

    func removeFavorite(_ path: String) -> Bool {
        guard let location = local.servicePath(forAbsolute: path) else { return false }
        return record("favorite") { try local.setFavorite(location, included: false) }
    }

    var showsHidden: Bool {
        local.showsHidden
    }

    func setShowsHidden(_ shows: Bool) {
        record("hidden files") { try local.setShowsHidden(shows) }
    }

    var sortKey: FileSortKey {
        local.sortKey
    }

    var sortAscending: Bool {
        local.sortAscending
    }

    func setSort(key: FileSortKey, ascending: Bool) {
        record("sort") { try local.setSort(key: key, ascending: ascending) }
    }

    func layout(for path: String) -> BrowserLayout {
        local.servicePath(forAbsolute: path).map(local.layout(for:)) ?? .list
    }

    func setLayout(_ layout: BrowserLayout, for path: String) {
        guard let location = local.servicePath(forAbsolute: path) else { return }
        record("layout") { try local.setLayout(layout, for: location) }
    }

    /// The trash the live backend uses, once the handshake said which.
    var trashDirectory: String? {
        hello.map { local.trashDirectory(backend: $0.backend) }
    }

    @discardableResult
    private func record(_ what: String, _ change: () throws -> Void) -> Bool {
        do {
            try change()
            return true
        } catch {
            FilaLog.error("\(what) not saved: \(error)")
            return false
        }
    }
}
