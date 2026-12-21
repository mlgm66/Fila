import Darwin
import FilaProtocol
import Foundation

public enum SharedInbox {
    public static let localDirectoryName = "Shared Inbox"

    public static func containerURL(in bundle: Bundle = .main) -> URL? {
        let configured = bundle.object(forInfoDictionaryKey: "FilaAppGroupIdentifier") as? String
        if let configured, replacementGroup([configured]) != nil,
           let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: configured)
        {
            return url
        }
        guard let profile = bundle.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: profile),
              let group = replacementGroup(provisioningGroupIdentifiers(from: data)), group != configured
        else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    }

    static func replacementGroup(_ groups: [String]) -> String? {
        let valid = Set(groups.filter { $0.hasPrefix("group.") && $0.count > 6 && !$0.contains("*") && !$0.contains("$(") })
        return valid.count == 1 ? valid.first : nil
    }

    static func provisioningGroupIdentifiers(from data: Data) -> [String] {
        guard let start = data.range(of: Data("<plist".utf8))?.lowerBound,
              let end = data.range(of: Data("</plist>".utf8), in: start ..< data.endIndex)?.upperBound,
              let plist = try? PropertyListSerialization.propertyList(from: data[start ..< end], format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any],
              let groups = entitlements["com.apple.security.application-groups"] as? [String]
        else { return [] }
        return groups.filter { replacementGroup([$0]) != nil }
    }

    public static func directory(in group: URL) throws -> URL {
        try directory(named: "Inbox", in: group)
    }

    public static func localDirectory(in documents: URL) throws -> URL {
        try directory(named: localDirectoryName, in: documents)
    }

    private static func directory(named name: String, in parent: URL) throws -> URL {
        let path = try FilaPath.resolve(parent.path)
        let inbox = FilaPath.join(path, name)
        try filaWithDirectory(path) { descriptor in
            if mkdirat(descriptor, name, 0o700) != 0, errno != EEXIST {
                throw FilaFailure(errno: errno, path: inbox)
            }
            var status = stat()
            try filaCheck(inbox) { fstatat(descriptor, name, &status, AT_SYMLINK_NOFOLLOW) }
            guard status.st_mode & S_IFMT == S_IFDIR else { throw FilaFailure(errno: EINVAL, path: inbox) }
        }
        return URL(fileURLWithPath: inbox, isDirectory: true)
    }

    private static func checkedDirectory(_ url: URL) throws -> String {
        guard url.isFileURL else { throw FilaFailure(errno: EINVAL) }
        let path = try FilaPath.canonical(url.path)
        var status = stat()
        try filaCheck(path) { lstat(path, &status) }
        guard status.st_mode & S_IFMT == S_IFDIR else { throw FilaFailure(errno: EINVAL, path: path) }
        return path
    }

    static func sanitizedName(_ suggested: String?, fallback: String) -> String {
        for raw in [suggested, fallback].compactMap({ $0 }) {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: "\0", with: "-")
            if FilaGuard.isComponent(name) { return name }
        }
        return "Untitled"
    }

    private static func stagingName(_ name: String) -> Bool {
        for prefix in [".fila-provider-", ".fila-copy-"] where name.hasPrefix(prefix) {
            return UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
        }
        return false
    }

    private static func publish(
        named name: String, directory: Bool, in folder: String, descriptor: Int32,
        perform: (String, String) throws -> Void,
    ) throws -> URL {
        guard FilaGuard.isComponent(name) else { throw FilaFailure(errno: EINVAL) }
        let ext = directory ? "" : (name as NSString).pathExtension
        let suffix = ext.isEmpty ? "" : "." + ext
        var stem = suffix.isEmpty ? name : (name as NSString).deletingPathExtension
        for index in 0 ..< 1000 {
            let number = index == 0 ? "" : "(\(index))"
            while !stem.isEmpty, stem.utf8.count + number.utf8.count + suffix.utf8.count > Int(NAME_MAX) {
                stem.removeLast()
            }
            guard !stem.isEmpty else { throw FilaFailure(errno: ENAMETOOLONG) }
            let candidate = stem + number + suffix
            guard FilaGuard.isComponent(candidate), !stagingName(candidate) else { continue }
            var status = stat()
            if fstatat(descriptor, candidate, &status, AT_SYMLINK_NOFOLLOW) == 0 { continue }
            guard errno == ENOENT else { throw FilaFailure(errno: errno, path: folder) }
            let target = FilaPath.join(folder, candidate)
            do {
                try perform(candidate, target)
                return URL(fileURLWithPath: target, isDirectory: directory)
            } catch let error as FilaFailure where error.systemError == EEXIST { continue }
        }
        throw FilaFailure(errno: EEXIST, path: folder)
    }

    @discardableResult
    public static func save(
        _ source: URL, suggestedName: String?, in inbox: URL, preferredExtension: String? = nil,
    ) throws -> URL {
        guard source.isFileURL else { throw FilaFailure(errno: EINVAL) }
        let folder = try checkedDirectory(inbox)
        let path = try FilaPath.canonical(source.path)
        var status = stat()
        try filaCheck(path) { lstat(path, &status) }
        let directory = status.st_mode & S_IFMT == S_IFDIR
        guard directory || status.st_mode & S_IFMT == S_IFREG else { throw FilaFailure(errno: ENOTSUP, path: path) }
        var name = suggestedName ?? source.lastPathComponent
        guard FilaGuard.isComponent(name) else { throw FilaFailure(errno: EINVAL) }
        if !directory, (name as NSString).pathExtension.isEmpty {
            let ext = source.pathExtension.isEmpty ? preferredExtension : source.pathExtension
            if let ext, FilaGuard.isComponent(ext) { name += "." + ext }
        }
        return try filaWithDirectory(folder) { descriptor in
            try publish(named: name, directory: directory, in: folder, descriptor: descriptor) { _, target in
                if directory {
                    try FileJob.copyInboxItem(path, version: FileVersion(status), to: target, moving: false)
                } else {
                    try FileOperations(bootstrapRoot: "", writableRoot: folder).copyRegularFile(at: path, to: target)
                }
            }
        }
    }

    @discardableResult
    public static func drain(
        from source: URL, into destination: URL, onFailure: (Error) -> Void = { _ in },
    ) throws -> Int {
        let incoming = try checkedDirectory(source)
        let local = try checkedDirectory(destination)
        guard incoming != local else { return 0 }
        guard !FilaGuard.isAncestor(incoming, of: local), !FilaGuard.isAncestor(local, of: incoming) else {
            throw FilaFailure(errno: EINVAL, path: local)
        }
        let from = try filaOpenDirectory(incoming)
        defer { close(from) }
        let into = try filaOpenDirectory(local)
        defer { close(into) }
        let names = try FileManager.default.contentsOfDirectory(atPath: incoming).sorted()
        var moved = 0
        for name in names where !stagingName(name) {
            var status = stat()
            guard fstatat(from, name, &status, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            let directory = status.st_mode & S_IFMT == S_IFDIR
            guard directory || status.st_mode & S_IFMT == S_IFREG else { continue }
            let path = FilaPath.join(incoming, name)
            do {
                _ = try publish(named: name, directory: directory, in: local, descriptor: into) { candidate, target in
                    if renameatx_np(from, name, into, candidate, UInt32(RENAME_EXCL)) == 0 { return }
                    let code = errno
                    let locked = UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND)
                    guard [EXDEV, ENOTSUP, EPERM, EACCES].contains(code), status.st_flags & locked == 0 else {
                        throw FilaFailure(errno: code, path: path)
                    }
                    try FileJob.copyInboxItem(path, version: FileVersion(status), to: target, moving: true)
                }
                moved += 1
            } catch { onFailure(error) }
        }
        return moved
    }
}
