import FilaBackendKit
import Foundation

/// The fixed sidebar places a local root can offer, and the identities the
/// user's ordering and hiding are stored under. Persisted raw values — keep
/// them stable when adding a preset.
public enum LocalPreset: Int, CaseIterable, Codable, Sendable {
    case root = 0, bootstrap = 1, applications = 2, mobile = 3
    case pictures = 4, music = 5, inbox = 6, trash = 7
}

public enum PersonalFavoriteID: Codable, Hashable, Sendable {
    case local(ServicePath)
    case files(UUID)
}

public struct FilesFolderFavorite: Codable, Equatable, Sendable {
    public var bookmark: Data
    public var path: String
    public var name: String
    public var alias: String?
    public var subdirectory: [String]?

    public var scopePath: String {
        (subdirectory ?? []).reduce(path) { base, _ in (base as NSString).deletingLastPathComponent }
    }

    public init(bookmark: Data, path: String, name: String, subdirectory: [String]? = nil) {
        self.bookmark = bookmark
        self.path = path
        self.name = name
        self.subdirectory = subdirectory
    }
}

struct FilesFavorites: Codable, Equatable, Sendable {
    var folders: [UUID: FilesFolderFavorite] = [:]
    var order: [PersonalFavoriteID] = []
}

/// Everything the local backend remembers: the shared file preferences plus
/// the local-only preset order. Sidebar presets are a local concept — a share
/// has no bootstrap and no trash of this kind — so they are not in
/// `FileBackendPreferences`.
public struct LocalFilePreferences: Codable, Equatable, Sendable {
    public var files: FileBackendPreferences
    var filesFavorites: FilesFavorites?
    public internal(set) var hasUnreadableFilesFavorites = false
    private var storedFavoriteAliases: [ServicePath: String]?
    public var favoriteAliases: [ServicePath: String] {
        get { storedFavoriteAliases ?? [:] }
        set { storedFavoriteAliases = newValue.isEmpty ? nil : newValue }
    }
    /// The user's order, with any preset they never moved appended in the
    /// declared order by the backend at read time.
    public var presetOrder: [LocalPreset]
    public var hiddenPresets: Set<LocalPreset>
    /// The relocated install root the favourites were last checked against.
    /// roothide and rootless both randomize it per jailbreak, so a favourite
    /// saved under the old one is moved to the new one when a daemon reports
    /// a different root. Nil until a relocated daemon has answered once.
    public var favoritesInstallRoot: String?

    private enum CodingKeys: String, CodingKey {
        case files, filesFavorites, storedFavoriteAliases, presetOrder, hiddenPresets, favoritesInstallRoot
    }

    public init(
        files: FileBackendPreferences = FileBackendPreferences(),
        presetOrder: [LocalPreset] = [],
        hiddenPresets: Set<LocalPreset> = [],
        favoritesInstallRoot: String? = nil,
        favoriteAliases: [ServicePath: String] = [:],
    ) {
        self.files = files
        self.presetOrder = presetOrder
        self.hiddenPresets = hiddenPresets
        self.favoritesInstallRoot = favoritesInstallRoot
        self.favoriteAliases = favoriteAliases
    }

    /// Saved order first, then every preset the user never placed, so a
    /// preset added in an update appears without being lost.
    public var orderedPresets: [LocalPreset] {
        var seen = Set<LocalPreset>()
        return (presetOrder + LocalPreset.allCases).filter { seen.insert($0).inserted }
    }
}
