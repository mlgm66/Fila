import Darwin
import FilaClient
import FilaProtocol
import Foundation

struct FilesFavoriteAccess: Sendable {
    struct Entry: Hashable, Sendable {
        let name: String
        let isDirectory: Bool
    }

    struct LocalDirectory: Sendable {
        let path: String
        let device: UInt64
        let inode: UInt64
        let created: Double

        func matches(_ node: FileNode, device: UInt64) -> Bool {
            node.kind == .directory && self.device == device && inode == node.inode && created == node.created
        }
    }

    let favorite: FilesFolderFavorite

    static func capture(_ url: URL) throws -> FilesFolderFavorite {
        guard url.startAccessingSecurityScopedResource() else { throw CocoaError(.fileReadNoPermission) }
        defer { url.stopAccessingSecurityScopedResource() }
        return try coordinate(url) { directory in
            let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .localizedNameKey])
            guard values.isDirectory == true else { throw CocoaError(.fileReadUnknown) }
            return try bookmark(url, name: values.localizedName ?? url.lastPathComponent)
        }
    }

    func browse(_ components: [String]) throws -> (entries: [Entry], local: LocalDirectory?, refreshed: FilesFolderFavorite?) {
        let result = try withItem(components) { directory in
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .nameKey]
            let contents = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
            let entries: [Entry] = contents.compactMap { child in
                guard let values = try? child.resourceValues(forKeys: keys), values.isSymbolicLink != true else { return nil }
                return Entry(name: child.lastPathComponent, isDirectory: values.isDirectory == true)
            }
            return (entries, Self.localDirectory(directory))
        }
        return (result.value.0, result.value.1, result.refreshed)
    }

    private static func localDirectory(_ url: URL) -> LocalDirectory? {
        let files = FileManager.default
        guard url.isFileURL, let documents = files.urls(for: .documentDirectory, in: .userDomainMask).first
        else { return nil }
        let root = documents.resolvingSymlinksInPath().path
        let path = url.resolvingSymlinksInPath().path
        guard path == root || FilaGuard.isAncestor(root, of: path),
              files.isWritableFile(atPath: path) else { return nil }
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        return LocalDirectory(
            path: path, device: UInt64(UInt32(bitPattern: info.st_dev)), inode: UInt64(info.st_ino),
            created: Double(info.st_birthtimespec.tv_sec) + Double(info.st_birthtimespec.tv_nsec) / 1_000_000_000,
        )
    }

    func favorite(atScopePath components: [String]) throws -> FilesFolderFavorite {
        let result = try withItem(components, withinFavorite: false) { directory in
            let name = try directory.resourceValues(forKeys: [.localizedNameKey]).localizedName
            return FilesFolderFavorite(bookmark: favorite.bookmark, path: directory.standardizedFileURL.path,
                                       name: name ?? directory.lastPathComponent, subdirectory: components)
        }
        var child = result.value
        if let refreshed = result.refreshed { child.bookmark = refreshed.bookmark }
        return child
    }

    func snapshot(_ components: [String], to workspace: URL) throws -> URL {
        guard let file = components.last else { throw CocoaError(.fileReadNoSuchFile) }
        return try withItem(Array(components.dropLast()), file: file) { coordinated in
            let values = try coordinated.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { throw CocoaError(.fileReadNoPermission) }
            let target = workspace.appendingPathComponent(file)
            try FileManager.default.copyItem(at: coordinated, to: target)
            return target
        }.value
    }

    private func withItem<T>(
        _ components: [String], file: String? = nil, withinFavorite: Bool = true,
        body: (URL) throws -> T,
    ) throws -> (value: T, refreshed: FilesFolderFavorite?) {
        let favoriteComponents = favorite.subdirectory ?? []
        let scopeComponents = withinFavorite ? favoriteComponents + components : components
        guard scopeComponents.allSatisfy(FilaGuard.isComponent), file.map(FilaGuard.isComponent) ?? true
        else { throw CocoaError(.fileReadInvalidFileName) }
        var stale = false
        let root = try URL(resolvingBookmarkData: favorite.bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        guard root.startAccessingSecurityScopedResource() else { throw CocoaError(.fileReadNoPermission) }
        defer { root.stopAccessingSecurityScopedResource() }
        var directory = root
        for name in scopeComponents {
            directory.appendPathComponent(name, isDirectory: true)
            let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { throw CocoaError(.fileReadNoPermission) }
            guard values.isDirectory == true else { throw CocoaError(.fileReadNoSuchFile) }
        }

        let target = file.map { directory.appendingPathComponent($0) } ?? directory
        let value = try Self.coordinate(target, body)
        let saved = favoriteComponents.reduce(root) { $0.appendingPathComponent($1, isDirectory: true) }
        let savedPath = saved.standardizedFileURL.path
        let refreshed: FilesFolderFavorite? = if stale || savedPath != favorite.path {
            FilesFolderFavorite(
                bookmark: try root.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil),
                path: savedPath, name: saved.lastPathComponent, subdirectory: favorite.subdirectory,
            )
        } else { nil }
        return (value, refreshed)
    }

    private static func bookmark(_ url: URL, name: String) throws -> FilesFolderFavorite {
        let data = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        return FilesFolderFavorite(bookmark: data, path: url.standardizedFileURL.path, name: name)
    }

    private static func coordinate<T>(_ url: URL, _ body: (URL) throws -> T) throws -> T {
        var error: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { item in
            result = Result { try body(item) }
        }
        if let error { throw error }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }
}
