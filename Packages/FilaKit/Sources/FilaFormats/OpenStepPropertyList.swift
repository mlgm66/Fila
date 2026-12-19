import Foundation

public struct OpenStepPropertyList: Sendable, Hashable {
    private let encoding: String.Encoding
    private let byteOrderMark: [UInt8]
    private let hasUnbracedDictionary: Bool

    public init(data: Data = Data(), isDictionary: Bool = false) {
        let signatures: [([UInt8], String.Encoding)] = [
            ([0x00, 0x00, 0xFE, 0xFF], .utf32BigEndian),
            ([0xFF, 0xFE, 0x00, 0x00], .utf32LittleEndian),
            ([0xFE, 0xFF], .utf16BigEndian),
            ([0xFF, 0xFE], .utf16LittleEndian),
            ([0xEF, 0xBB, 0xBF], .utf8),
        ]
        (byteOrderMark, encoding) = signatures.first { data.starts(with: $0.0) } ?? ([], .utf8)
        if isDictionary, let text = String(data: data.dropFirst(byteOrderMark.count), encoding: encoding) {
            hasUnbracedDictionary = Self.firstToken(in: text[...]) != "{"
        } else {
            hasUnbracedDictionary = false
        }
    }

    private static func firstToken(in text: Substring) -> Character? {
        var remaining = text
        while true {
            remaining = remaining.drop(while: \.isWhitespace)
            if remaining.hasPrefix("//") {
                remaining = remaining.drop(while: { !$0.isNewline })
            } else if remaining.hasPrefix("/*"), let end = remaining.dropFirst(2).range(of: "*/") {
                remaining = remaining[end.upperBound...]
            } else {
                return remaining.first
            }
        }
    }

    func encode(_ object: Any) throws -> Data {
        var writer = Writer()
        if hasUnbracedDictionary, let values = object as? [String: Any] {
            try writer.writeEntries(values, depth: 0)
        } else {
            try writer.write(object, depth: 0)
        }
        try writer.append("\n")
        guard let body = writer.text.data(using: encoding) else {
            throw CocoaError(.propertyListWriteInvalid)
        }
        let count = Int64(byteOrderMark.count + body.count)
        guard count <= PreviewLimits.textByteCount else {
            throw FormatFailure.tooLarge(byteCount: count, limit: PreviewLimits.textByteCount)
        }
        return byteOrderMark.isEmpty ? body : Data(byteOrderMark) + body
    }

    private struct Writer {
        private(set) var text = ""
        private var byteCount: Int64 = 0

        mutating func append(_ fragment: some StringProtocol) throws {
            byteCount += Int64(fragment.utf8.count)
            guard byteCount <= PreviewLimits.textByteCount else {
                throw FormatFailure.tooLarge(byteCount: byteCount, limit: PreviewLimits.textByteCount)
            }
            text.append(contentsOf: fragment)
        }

        private mutating func writeString(_ value: String) throws {
            try append("\"")
            let scalars = value.unicodeScalars
            var start = scalars.startIndex
            for index in scalars.indices {
                let escaped: String
                switch scalars[index] {
                case "\"": escaped = "\\\""
                case "\\": escaped = "\\\\"
                case "\n": escaped = "\\n"
                case "\r": escaped = "\\r"
                case "\t": escaped = "\\t"
                case let scalar where scalar.value < 32: escaped = String(format: "\\U%04X", scalar.value)
                default: continue
                }
                try append(value[start ..< index])
                try append(escaped)
                start = scalars.index(after: index)
            }
            try append(value[start...])
            try append("\"")
        }

        mutating func writeEntries(_ values: [String: Any], depth: Int) throws {
            for (key, value) in values.sorted(by: { $0.key < $1.key }) {
                try indent(depth)
                try writeString(key)
                try append(" = ")
                try write(value, depth: depth)
                try append(";\n")
            }
        }

        mutating func write(_ object: Any, depth: Int) throws {
            switch object {
            case let value as String:
                try writeString(value)
            case let values as [String: Any]:
                try append("{\n")
                try writeEntries(values, depth: depth + 1)
                try indent(depth)
                try append("}")
            case let values as [Any]:
                try append("(\n")
                for (index, value) in values.enumerated() {
                    try indent(depth + 1)
                    try write(value, depth: depth + 1)
                    try append(index == values.count - 1 ? "\n" : ",\n")
                }
                try indent(depth)
                try append(")")
            case let data as Data:
                try append("<")
                let digits = Array("0123456789abcdef".utf8)
                let count = Int64(data.count) * 2
                guard byteCount + count <= PreviewLimits.textByteCount else {
                    throw FormatFailure.tooLarge(byteCount: byteCount + count, limit: PreviewLimits.textByteCount)
                }
                let hex = String(unsafeUninitializedCapacity: Int(count)) { output in
                    for (index, byte) in data.enumerated() {
                        output[index * 2] = digits[Int(byte >> 4)]
                        output[index * 2 + 1] = digits[Int(byte & 0x0F)]
                    }
                    return Int(count)
                }
                try append(hex)
                try append(">")
            default:
                throw CocoaError(.propertyListWriteInvalid)
            }
        }

        private mutating func indent(_ depth: Int) throws {
            try append(String(repeating: "    ", count: depth))
        }
    }
}
