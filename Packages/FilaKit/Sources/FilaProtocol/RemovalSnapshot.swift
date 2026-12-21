import Foundation

public struct RemovalIdentity: Hashable, Codable, Sendable {
    public let inode: UInt64
    public let created: Double
    public let modified: Double
    public let size: Int64
    public let kind: UInt64

    public init(_ node: FileNode) {
        inode = node.inode
        created = node.created
        modified = node.modified
        size = node.size
        kind = node.kind.rawValue
    }

    public func matchesSelection(_ node: FileNode) -> Bool {
        inode == node.inode && created == node.created && kind == node.kind.rawValue
    }
}

public struct RemovalSnapshot: Hashable, Codable, Sendable {
    public let items: [RemovalIdentity]
    public let inTrash: Bool
    public let origin: String?

    public init(items: [RemovalIdentity], inTrash: Bool, origin: String? = nil) {
        self.items = items
        self.inTrash = inTrash
        self.origin = origin
    }

    public func validates(_ request: JobRequest) -> Bool {
        guard !items.isEmpty, items.count == request.sources.count, !request.overrideGuard,
              !request.overwrite, !request.keepBoth, request.folderConflict == nil else { return false }
        switch request.kind {
        case .delete:
            return origin == nil && !(inTrash && request.useTrash)
        case .restore:
            return inTrash && items.count == 1 && !request.useTrash && origin?.hasPrefix("/") == true
        default:
            return false
        }
    }
}
