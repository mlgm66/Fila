import FilaBackendKit
import FilaFileOps
import FilaFormats
import FilaLog
import FilaProtocol
import Foundation

extension Notification.Name {
    /// A preference changed somewhere other than the screen that renders it —
    /// in practice, the settings screen. Browsers re-read their layout and
    /// re-apply their snapshot; a modal settings screen never triggers the
    /// presenting controller's appearance callbacks, so there is nothing else
    /// that would tell them.
    static let filaPreferencesChanged = Notification.Name("wiki.qaq.fila.preferences")
    static let filaTagResultsPresentationChanged = Notification.Name("wiki.qaq.fila.tagResultsPresentation")
}

/// Where the browser opens on launch. `AppPreferences.launchDirectory` resolves
/// it — the value is a choice; what was last visited is the local backend's.
///
/// 固定选项和目录共用一个存储键，目录在读写时按当前文件系统解析。
enum LaunchLocation: RawRepresentable, Equatable {
    case root
    case home
    case lastVisited
    case folder(String)

    init?(rawValue: String) {
        switch rawValue {
        case "root": self = .root
        case "home": self = .home
        case "lastVisited": self = .lastVisited
        default:
            guard rawValue.hasPrefix("/") else { return nil }
            self = .folder(rawValue)
        }
    }

    var rawValue: String {
        switch self {
        case .root: "root"
        case .home: "home"
        case .lastVisited: "lastVisited"
        case let .folder(path): path
        }
    }
}

/// What the app itself remembers between launches: switches that are the
/// app's policy rather than any one backend's. Bookmarks, history and listing
/// options belong to the backend they describe — see `LocalFileBackend`.
///
/// `UserDefaults` rather than a store of our own: it is a handful of switches
/// and a few strings, it has to survive a respring, and nothing here is worth a
/// file format.
@MainActor
final class AppPreferences {
    static let shared = AppPreferences()

    private let defaults = UserDefaults.standard

    private init() {}

    private func bool(_ key: String, default value: Bool) -> Bool {
        defaults.object(forKey: key) as? Bool ?? value
    }

    // MARK: - Browsing

    var usesCompactLayout: Bool {
        get { bool("usesCompactLayout", default: false) }
        set { defaults.set(newValue, forKey: "usesCompactLayout") }
    }

    struct MountVisibility: Codable {
        var order: [String] = []
        var hidden: Set<String> = []
    }

    func mountVisibility(for backend: String) -> MountVisibility {
        guard let data = defaults.data(forKey: "mountVisibility." + backend),
              let value = try? JSONDecoder().decode(MountVisibility.self, from: data) else { return MountVisibility() }
        return value
    }

    func saveMountVisibility(_ value: MountVisibility, for backend: String) throws {
        defaults.set(try JSONEncoder().encode(value), forKey: "mountVisibility." + backend)
        NotificationCenter.default.post(name: .filaPreferencesChanged, object: nil)
    }

    var collapsedSidebarSections: Set<String> {
        get { Set(defaults.stringArray(forKey: "collapsedSidebarSections") ?? []) }
        set { defaults.set(newValue.sorted(), forKey: "collapsedSidebarSections") }
    }

    var launchLocation: LaunchLocation {
        get {
            defaults.string(forKey: "launchLocation")
                .flatMap(FileSession.shared.local.restoredNavigationPath)
                .flatMap(LaunchLocation.init) ?? .lastVisited
        }
        set {
            let path = FileSession.shared.local.storedNavigationPath(newValue.rawValue)
            defaults.set(path, forKey: "launchLocation")
        }
    }

    var launchDirectory: String {
        let session = FileSession.shared
        switch launchLocation {
        case .root: return session.local.rootPath
        case .home:
            if case .local(.container) = session.hello?.backend { return session.local.rootPath }
            return "/var/mobile"
        case .lastVisited: return session.lastDirectoryPath
        case let .folder(path): return path
        }
    }

    var foldersFirst: Bool {
        get { bool("foldersFirst", default: true) }
        set {
            guard newValue != foldersFirst else { return }
            defaults.set(newValue, forKey: "foldersFirst")
            NotificationCenter.default.post(name: .filaFoldersFirstChanged, object: nil)
        }
    }

    struct TagResultsPresentation: Codable, Equatable {
        var layout: BrowserLayout = .list
        var sortKey: FileSortKey = .name
        var ascending = true
    }

    var tagResultsPresentation: TagResultsPresentation {
        get {
            guard let data = defaults.data(forKey: "tagResultsPresentation"),
                  let value = try? JSONDecoder().decode(TagResultsPresentation.self, from: data) else {
                return TagResultsPresentation()
            }
            return value
        }
        set {
            guard newValue != tagResultsPresentation, let data = try? JSONEncoder().encode(newValue) else { return }
            defaults.set(data, forKey: "tagResultsPresentation")
            NotificationCenter.default.post(name: .filaTagResultsPresentationChanged, object: nil)
        }
    }

    var searchesSubfolders: Bool {
        get { defaults.bool(forKey: "searchesSubfolders") }
        set { defaults.set(newValue, forKey: "searchesSubfolders") }
    }

    // MARK: - File operations

    var customImportDirectory: String? {
        get {
            guard let path = defaults.string(forKey: "importDirectory") else { return nil }
            if path.utf8.first == UInt8(ascii: "/") { return path }
            return FilaPath.join(FileSession.shared.local.documentsPath, path)
        }
        set {
            guard let path = newValue else {
                defaults.removeObject(forKey: "importDirectory")
                return
            }
            let documents = FileSession.shared.local.documentsPath
            let base = (try? FilaPath.resolve(documents)) ?? documents
            let folder = (try? FilaPath.resolve(path)) ?? path
            if folder == base {
                defaults.removeObject(forKey: "importDirectory")
            } else if FilaGuard.isAncestor(base, of: folder) {
                let relative = String(decoding: folder.utf8.dropFirst(base.utf8.count + 1), as: UTF8.self)
                defaults.set(relative, forKey: "importDirectory")
            } else {
                defaults.set(path, forKey: "importDirectory")
            }
        }
    }

    /// The regular delete action follows this choice; items already in the trash
    /// are always deleted permanently.
    var usesTrash: Bool {
        get { bool("usesTrash", default: true) }
        set { defaults.set(newValue, forKey: "usesTrash") }
    }

    /// Text viewer: soft-wrap long lines. Off is what a log or a minified
    /// file wants; on is what everything else wants.
    var wrapsLines: Bool {
        get { bool("wrapsLines", default: true) }
        set { defaults.set(newValue, forKey: "wrapsLines") }
    }

    /// Text viewer: colour by grammar. Off reads a file as plain text.
    var highlightsSyntax: Bool {
        get { bool("highlightsSyntax", default: true) }
        set { defaults.set(newValue, forKey: "highlightsSyntax") }
    }

    enum ArchiveTapAction: String, CaseIterable {
        case browse
        case extract
    }

    var archiveTapAction: ArchiveTapAction {
        get { defaults.string(forKey: "archiveTapAction").flatMap(ArchiveTapAction.init) ?? .extract }
        set { defaults.set(newValue.rawValue, forKey: "archiveTapAction") }
    }

    var associatedFormats: [String: FileFormat] {
        fileAssociations.compactMapValues(FileFormat.init(rawValue:))
    }

    func associatedFormat(for association: FileAssociation) -> FileFormat? {
        guard let raw = fileAssociations[association.suffix], let format = FileFormat(rawValue: raw),
              association.formats.contains(format) else { return nil }
        return format
    }

    func associatedFormat(for name: String) -> FileFormat? {
        FileAssociation.matching(name).flatMap { associatedFormat(for: $0) }
    }

    func setAssociatedFormat(_ format: FileFormat?, for association: FileAssociation) {
        guard format.map(association.formats.contains) ?? true else { return }
        var associations = fileAssociations
        associations[association.suffix] = format?.rawValue
        defaults.set(associations, forKey: "fileAssociations")
    }

    private var fileAssociations: [String: String] {
        defaults.dictionary(forKey: "fileAssociations") as? [String: String] ?? [:]
    }

    // MARK: - Scripts

    /// On by default, because a script written `#!/bin/sh` is every script and
    /// a rootless device has no `/bin/sh` — off, the kernel refuses it and the
    /// user sees a file that will not run. Off is for the case where honouring
    /// the line is wrong: a script that means the system's own interpreter,
    /// on a bootstrap that ships a different one under the same name.
    var redirectsScriptInterpreters: Bool {
        get { bool("redirectsScriptInterpreters", default: true) }
        set { defaults.set(newValue, forKey: "redirectsScriptInterpreters") }
    }

    // MARK: - WebDAV server

    /// 8080 rather than 80: a port under 1024 needs privilege the app does not
    /// have, and the app is `mobile` on purpose.
    var serverPort: UInt16 {
        get {
            let stored = defaults.integer(forKey: "serverPort")
            return (1024 ... 65535).contains(stored) ? UInt16(stored) : 8080
        }
        set { defaults.set(Int(newValue), forKey: "serverPort") }
    }

    var serverUsername: String {
        get {
            let stored = defaults.string(forKey: "serverUsername") ?? ""
            return stored.isEmpty ? "fila" : stored
        }
        set { defaults.set(newValue, forKey: "serverUsername") }
    }

    /// **Generated on first read, never empty.** There is no shipped default —
    /// a fixed password on a server that publishes `/` is a published
    /// credential — so each install draws its own, and the screen shows it in
    /// the clear because the user has to type it into another device.
    ///
    /// ponytail: `UserDefaults`, not the keychain. The app's container is
    /// readable by root, and root is the premise of this entire application —
    /// the keychain would raise the bar for a non-root attacker on the device
    /// and for nobody else. Move it if Fila ever runs somewhere that is not
    /// already rooted.
    var serverPassword: String {
        get {
            if let stored = defaults.string(forKey: "serverPassword"), !stored.isEmpty {
                return stored
            }
            // No 0/O/1/l/I: it is read off one screen and typed into another.
            let alphabet = Array("abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789")
            let generated = String((0 ..< 10).map { _ in alphabet.randomElement()! })
            defaults.set(generated, forKey: "serverPassword")
            return generated
        }
        set { defaults.set(newValue, forKey: "serverPassword") }
    }

    /// The folder the server publishes. Fila's own Documents by default: a
    /// jailbroken device is one the user chose to open, but a network share
    /// that starts at `/` is one they did not. Anything else is their choice.
    /// Stored as typed; `FileSharingServer` canonicalises it through the
    /// daemon at start, because the server compares canonical paths.
    var serverRoot: String {
        get {
            let stored = defaults.string(forKey: "serverRoot") ?? ""
            return stored.isEmpty ? Self.defaultServerRoot : stored
        }
        set { defaults.set(newValue, forKey: "serverRoot") }
    }

    private static var defaultServerRoot: String {
        (try? FileManager.default.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true,
        ).path)
            ?? NSHomeDirectory() + "/Documents"
    }

    /// Whether the server is left up when the app leaves the screen. Off by
    /// default, and even on it only buys the background grace period — see
    /// `FileSharingServer.applicationWillResign`.
    var keepsServerRunningInBackground: Bool {
        get { bool("serverBackground", default: false) }
        set { defaults.set(newValue, forKey: "serverBackground") }
    }

    // MARK: - History policy

    /// Whether visits are recorded at all. On by default — the list is the
    /// point of having one — but this is a root file manager, so the trail it
    /// leaves is a list of every sensitive directory its user opened, sitting
    /// in a plist any other root process can read. That is a reason to be able
    /// to say no.
    ///
    /// One policy for every backend: each records its own history and this
    /// switch reaches all of them, offline ones included. Turning it off
    /// clears what is already there — a switch that stops adding but leaves
    /// the history behind has not done what its label says.
    var recordsRecents: Bool {
        get { bool("recordsRecents", default: true) }
        set {
            defaults.set(newValue, forKey: "recordsRecents")
            for backend in BackendComposition.fileBackends {
                do { try backend.setRecordsVisits(newValue) }
                catch { FilaLog.error("history policy not applied to \(backend.id): \(error)") }
            }
        }
    }
}
