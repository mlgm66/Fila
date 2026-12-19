import FilaProtocol
import UIKit

@MainActor
final class RecentDirectoryCache: NSObject {
    static let shared = RecentDirectoryCache()
    static let didInvalidate = Notification.Name("wiki.qaq.fila.recents.invalidated")

    struct Anchor: Equatable, Sendable {
        let path: String
        private let kind: FileKind
        private let inode: UInt64
        private let created: Double
        private let link: SymbolicLink?

        init(_ details: FileDetails) {
            path = details.path
            kind = details.node.kind
            inode = details.node.inode
            created = details.node.created
            link = details.node.link
        }

        func matches(_ node: FileNode) -> Bool {
            kind == node.kind && link == node.link
                && (inode == 0 || node.inode == 0 || inode == node.inode)
                && (created == 0 || node.created == 0 || created == node.created)
        }
    }

    struct Row: Equatable {
        let image: UIImage?
        let name: String?
        let entry: Anchor
        let target: Anchor?

        var anchors: [Anchor] { [entry] + [target].compactMap { $0 } }
    }

    enum Entry: Equatable {
        case directory(Row)
        case missing
        case unavailable
    }

    enum Check: Sendable {
        case directory(node: FileNode, entry: Anchor, target: Anchor?)
        case notDirectory
        case missing
        case unavailable(FilaFailure?)
    }

    static func check(_ path: String, session: FileSession) async -> Check {
        guard !Task.isCancelled else { return .unavailable(nil) }
        do {
            return try await session.perform(retryOnDisconnect: true) { link in
                let details = try await link.details(of: path)
                guard details.node.isNavigable else { return .notDirectory }
                let target: Anchor?
                if details.node.kind == .symbolicLink {
                    // 末尾的点要求后端解析链接本身，原路径仍用于显示。
                    let directory = try await link.details(of: details.path + "/.")
                    guard directory.node.kind == .directory else { return .notDirectory }
                    target = Anchor(directory)
                } else {
                    target = nil
                }
                return .directory(node: details.node, entry: Anchor(details), target: target)
            }
        } catch let failure as FilaFailure where failure.code == .notFound || failure.systemError == ENOENT
            || failure.systemError == ENOTDIR {
            return .missing
        } catch {
            return .unavailable(error as? FilaFailure)
        }
    }

    private var entries: [String: Entry] = [:]
    private var decorated = false

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(invalidateAfterForeground), name: UIApplication.willEnterForegroundNotification, object: nil,
        )
    }

    func snapshot(decorated: Bool) -> [String: Entry] {
        decorated == self.decorated ? entries : [:]
    }

    func update(_ updates: [String: Entry], for paths: Set<String>, decorated: Bool) {
        if self.decorated != decorated {
            entries.removeAll()
            self.decorated = decorated
        }
        entries = entries.filter { paths.contains($0.key) }
        for (path, entry) in updates where paths.contains(path) {
            if case .unavailable = entry { entries[path] = nil }
            else { entries[path] = entry }
        }
    }

    func invalidate(_ roots: [String]) {
        guard !roots.isEmpty else { return }
        entries = entries.filter { !Self.affects($0.key, entry: $0.value, roots: roots) }
        NotificationCenter.default.post(name: Self.didInvalidate, object: roots)
    }

    func reconcile(directory: String, children: [FileNode]) {
        guard !entries.isEmpty else { return }
        let prefix = Self.components(of: directory)
        var navigable: [String: FileNode]?
        func wasReplaced(_ path: String, anchor: Anchor) -> Bool {
            let components = Self.components(of: path)
            guard components.count > prefix.count, components.starts(with: prefix) else { return false }
            if navigable == nil {
                navigable = Dictionary(
                    children.lazy.filter(\.isNavigable).map { ($0.name, $0) },
                    uniquingKeysWith: { _, latest in latest },
                )
            }
            guard let child = navigable?[components[prefix.count]] else { return true }
            return components.count == prefix.count + 1 && !anchor.matches(child)
        }
        let stale = entries.compactMap { path, entry -> String? in
            guard case let .directory(row) = entry else { return nil }
            let isStale = wasReplaced(path, anchor: row.entry) || row.anchors.contains { wasReplaced($0.path, anchor: $0) }
            return isStale ? path : nil
        }
        invalidate(stale)
    }

    @objc private func invalidateAfterForeground() {
        entries.removeAll()
        NotificationCenter.default.post(name: Self.didInvalidate, object: nil)
    }

    static func affects(_ path: String, entry: Entry?, roots: [String]) -> Bool {
        let path = normalized(path)
        let anchors: [String]
        if case let .directory(row) = entry {
            anchors = row.anchors.map { normalized($0.path) }
        } else {
            anchors = []
        }
        let locations = [path] + anchors
        return roots.contains {
            let root = normalized($0)
            return locations.contains { root == $0 || FilaGuard.isAncestor(root, of: $0) }
        }
    }

    private static func components(of path: String) -> [String] {
        normalized(path).utf8.split(separator: UInt8(ascii: "/")).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func normalized(_ path: String) -> String {
        let path = FilaGuard.normalize(path)
        return path == "/private/var" || path.hasPrefix("/private/var/") ? String(path.dropFirst("/private".count)) : path
    }
}
