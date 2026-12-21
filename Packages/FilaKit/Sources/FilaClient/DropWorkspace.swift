import Darwin
import FilaBackendKit
import FilaFileOps
import FilaProtocol
import Foundation

/// 每组拖入的文件独占一个临时目录，清理时核对目录身份。
public final class DropWorkspace: Sendable {
    private let url: URL
    private let descriptor: Int32

    public init(create: () throws -> URL) throws {
        let parent = try FilaPath.resolve(FileManager.default.temporaryDirectory.path)
        let folder: URL
        do {
            folder = try create()
        } catch let failure as FilaFailure where failure.systemError == EAGAIN {
            folder = URL(fileURLWithPath: parent).appendingPathComponent(UUID().uuidString, isDirectory: true)
            try filaCheck(folder.path) { mkdir(folder.path, 0o700) }
        }
        let path = try FilaPath.canonical(folder.path)
        guard FilaGuard.isAncestor(parent, of: path), UUID(uuidString: folder.lastPathComponent) != nil else {
            throw FilaFailure(errno: EINVAL, path: path)
        }
        url = URL(fileURLWithPath: path, isDirectory: true)
        descriptor = try filaCheck(path) { open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
    }

    deinit { close(descriptor) }

    public func directory() throws -> URL {
        var opened = stat()
        var named = stat()
        try filaCheck(url.path) { fstat(descriptor, &opened) }
        try filaCheck(url.path) { lstat(url.path, &named) }
        guard named.st_dev == opened.st_dev, named.st_ino == opened.st_ino,
              named.st_uid == geteuid(), named.st_mode & 0o777 == 0o700
        else { throw FilaFailure(errno: ESTALE, path: url.path) }
        return url
    }

    public func discard() {
        guard let folder = try? directory() else { return }
        try? FileOperations(bootstrapRoot: "").discardTemporary(folder.path)
    }

    @MainActor
    public func destination() throws -> TransferDestination {
        let service = try LocalFileServiceAdapter(
            access: LocalFileService(), rootPath: directory().path, observation: DirectoryObservation(),
        )
        return TransferDestination(backend: BackendID("drop-workspace"), service: service, directory: .root)
    }

    public func stage(_ source: URL, suggestedName: String?, preferredExtension: String? = nil) throws -> URL {
        let folder = try directory()
        let operations = FileOperations(bootstrapRoot: "", writableRoot: folder.path)
        var metadata = stat()
        try filaCheck(source.path) { lstat(source.path, &metadata) }
        let kind = metadata.st_mode & S_IFMT
        guard kind == S_IFDIR || kind == S_IFREG else { throw FilaFailure(errno: ENOTSUP, path: source.path) }

        let suggestion = suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var name = FilaGuard.isComponent(suggestion) ? suggestion : source.lastPathComponent
        if kind == S_IFREG, (name as NSString).pathExtension.isEmpty {
            let suffix = source.pathExtension.isEmpty ? preferredExtension : source.pathExtension
            if let suffix, FilaGuard.isComponent(suffix) { name += "." + suffix }
        }
        guard FilaGuard.isComponent(name) else { throw FilaFailure(errno: EINVAL, path: name) }
        let target = folder.appendingPathComponent(name, isDirectory: kind == S_IFDIR)
        if kind == S_IFREG {
            try operations.copyRegularFile(at: source.path, to: target.path)
        } else {
            try operations.stageProviderDirectory(at: source.path, to: target.path)
        }
        return target
    }
}
