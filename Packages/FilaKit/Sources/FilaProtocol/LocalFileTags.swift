import Foundation

public enum FileTagColor: UInt8, CaseIterable, Codable, Sendable {
    case none = 0, gray, green, purple, blue, yellow, red, orange
}

public struct FileTagValue: Hashable, Codable, Sendable {
    public var name: String
    public var color: FileTagColor

    public init(name: String, color: FileTagColor) {
        self.name = name
        self.color = color
    }

    public static func key(for name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .precomposedStringWithCanonicalMapping
    }

    public static func validName(_ name: String) -> String? {
        guard !name.unicodeScalars.contains(where: {
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
        }) else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return !trimmed.isEmpty && trimmed.utf8.count <= 255 ? trimmed : nil
    }

    fileprivate var record: String { "\(name)\n\(color.rawValue)" }

    fileprivate init?(record: String) {
        guard let separator = record.lastIndex(of: "\n") else {
            guard Self.validName(record) != nil else { return nil }
            self.init(name: record, color: .none)
            return
        }
        let name = String(record[..<separator])
        let suffix = record[record.index(after: separator)...]
        guard Self.validName(name) != nil, suffix.utf8.count == 1,
              let code = UInt8(suffix), let color = FileTagColor(rawValue: code) else { return nil }
        self.init(name: name, color: color)
    }
}

public struct LocalFileTags: Sendable {
    public static let attribute = "com.apple.metadata:_kMDItemUserTags"

    public enum MetadataError: Error {
        case unsupportedRepresentation
    }

    private var records: [String]

    public init(data: Data?) throws {
        guard let data else {
            records = []
            return
        }
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        guard let records = plist as? [String] else { throw MetadataError.unsupportedRepresentation }
        self.records = records
    }

    public var values: [FileTagValue] { records.compactMap(FileTagValue.init(record:)) }

    public mutating func insert(_ value: FileTagValue) {
        let key = FileTagValue.key(for: value.name)
        guard !values.contains(where: { FileTagValue.key(for: $0.name) == key }) else { return }
        records.append(value.record)
    }

    public mutating func replace(_ source: FileTagValue, with replacement: FileTagValue?) {
        records = records.compactMap { record in
            guard FileTagValue(record: record) == source else { return record }
            return replacement?.record
        }
    }

    public func encoded() throws -> Data? {
        guard !records.isEmpty else { return nil }
        return try PropertyListSerialization.data(fromPropertyList: records, format: .binary, options: 0)
    }
}


public struct FileTagWriteExpectation: Hashable, Sendable {
    public let device: UInt64
    public let inode: UInt64
    public let creation: Double
    public let data: Data?

    public init(device: UInt64, inode: UInt64, creation: Double, data: Data?) {
        self.device = device
        self.inode = inode
        self.creation = creation
        self.data = data
    }
}
