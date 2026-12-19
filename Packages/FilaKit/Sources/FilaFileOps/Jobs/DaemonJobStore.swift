import Darwin
import FilaProtocol
import Foundation

public final class DaemonJobStore: @unchecked Sendable {
    public static let defaultLimit = 20
    public static let maximumSourcesPerSnapshot = 64
    public static let maximumFileByteCount = 256 * 1024

    private let url: URL
    private let limit: Int
    private let lock = NSLock()
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(url: URL = DaemonJobStore.defaultURL, limit: Int = DaemonJobStore.defaultLimit) {
        self.url = url
        self.limit = max(1, limit)
    }

    public static var defaultURL: URL {
        if geteuid() == 0 {
            return URL(fileURLWithPath: "/var/run/wiki.qaq.filad-jobs.json", isDirectory: false)
        }
        return FileManager.default.temporaryDirectory
            .resolvingSymlinksInPath()
            .appendingPathComponent("wiki.qaq.filad-jobs.json", isDirectory: false)
    }

    public func load() -> [JobSnapshot] {
        lock.lock()
        defer { lock.unlock() }
        return readEntries()
    }

    private func readEntries() -> [JobSnapshot] {
        guard let data = readOwnedRegularFile(),
              let decoded = try? decoder.decode([JobSnapshot].self, from: data)
        else { return [] }
        return Array(decoded.filter { entry in
            guard case .completed = entry.status else { return false }
            return entry.identifier > 0 && entry.kind.persistsAcrossDisconnect && !entry.sources.isEmpty
                && entry.sources.count <= Self.maximumSourcesPerSnapshot
        }.suffix(limit))
    }

    public func record(_ snapshot: JobSnapshot) {
        guard case .completed = snapshot.status, snapshot.kind.persistsAcrossDisconnect,
              snapshot.identifier != 0, !snapshot.sources.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var compact = snapshot
        if compact.sources.count > Self.maximumSourcesPerSnapshot {
            compact.sources = Array(compact.sources.prefix(Self.maximumSourcesPerSnapshot))
        }
        var entries = readEntries()
        entries.removeAll { $0.taskID == compact.taskID }
        entries.append(compact)
        if entries.count > limit {
            entries.removeFirst(entries.count - limit)
        }
        save(entries)
    }

    private func readOwnedRegularFile() -> Data? {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }

        var info = stat()
        guard fstat(descriptor, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1, info.st_mode & 0o077 == 0,
              info.st_size > 0,
              info.st_size <= Self.maximumFileByteCount
        else { return nil }

        let expected = Int(info.st_size)
        var buffer = Data(count: expected)
        var total = 0
        let ok: Bool = buffer.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return false }
            while total < expected {
                let count = read(descriptor, base.advanced(by: total), expected - total)
                if count < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if count == 0 { break }
                total += count
            }
            return true
        }
        guard ok, total == expected else { return nil }
        return buffer
    }

    private func save(_ entries: [JobSnapshot]) {
        var trimmed = entries
        var encoded: Data?
        while !trimmed.isEmpty {
            if let data = try? encoder.encode(trimmed), data.count <= Self.maximumFileByteCount {
                encoded = data
                break
            }
            trimmed.removeFirst()
        }
        guard let data = encoded else { return }

        let directory = url.deletingLastPathComponent()
        let temporary = directory.appendingPathComponent(".wiki.qaq.filad-jobs-\(UUID().uuidString)", isDirectory: false)
        let descriptor = open(temporary.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return }
        let wrote: Bool = data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var offset = 0
            while offset < raw.count {
                let count = write(descriptor, base.advanced(by: offset), raw.count - offset)
                if count < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if count == 0 { return false }
                offset += count
            }
            return true
        }
        let synced = wrote && fsync(descriptor) == 0
        let closed = close(descriptor) == 0
        guard synced, closed, rename(temporary.path, url.path) == 0 else {
            unlink(temporary.path)
            return
        }
    }
}
