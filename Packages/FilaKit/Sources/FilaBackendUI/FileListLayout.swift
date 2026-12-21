import Foundation

public struct FileListLayout: Equatable, Sendable {
    public let compact: Bool

    public init(compact: Bool = false) {
        self.compact = compact
    }

    public var iconSize: CGFloat { compact ? 22 : 30 }
    public var badgeSize: CGFloat { compact ? 10 : 12 }
    public var verticalPadding: CGFloat { compact ? 4 : 8 }
    public var lineSpacing: CGFloat { compact ? 1 : 2 }
    public var itemSpacing: CGFloat { compact ? 10 : 12 }
    public var minimumHeight: CGFloat { compact ? 40 : 46 }

    public static func margin(width: CGFloat, regularWidth: Bool, besideAccessory: Bool = false) -> CGFloat {
        if besideAccessory { return 8 }
        return regularWidth || width >= 414 ? 20 : 16
    }
}
