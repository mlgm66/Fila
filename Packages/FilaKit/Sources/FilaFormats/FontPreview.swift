import CoreText
import Foundation

public struct FontPreview: Sendable {
    public enum Kind: String, Sendable {
        case trueType = "TrueType"
        case openType = "OpenType"
        case collection = "TTC"
        case dataFork = "DFONT"
    }

    public struct Weight: Sendable {
        public let minimum: Double
        public let initial: Double
        public let maximum: Double

        fileprivate static let identifier = NSNumber(value: 0x7767_6874)
    }

    // Core Text 的字体描述符不可变，可以跨线程使用。
    public struct Face: @unchecked Sendable {
        public let family: String
        public let style: String
        public let weight: Weight?
        public let specimen: String
        public let uppercase: String
        public let lowercase: String
        public let digits: String
        public let chinese: String
        public let otherCharacters: String

        private let descriptor: CTFontDescriptor

        fileprivate init(_ descriptor: CTFontDescriptor) throws {
            self.descriptor = descriptor
            let font = CTFontCreateWithFontDescriptor(descriptor, 16, nil)
            guard CTFontGetGlyphCount(font) > 1 else { throw FormatFailure.notRecognised }
            family = CTFontCopyFamilyName(font) as String
            style = (CTFontCopyName(font, kCTFontStyleNameKey) as String?) ?? (CTFontCopyPostScriptName(font) as String)
            weight = Self.weightAxis(font)
            let coverage = CTFontCopyCharacterSet(font) as CharacterSet
            func covered(_ text: String) -> String {
                String(String.UnicodeScalarView(text.unicodeScalars.filter(coverage.contains)))
            }
            let uppercase = covered("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
            let lowercase = covered("abcdefghijklmnopqrstuvwxyz")
            let digits = covered("0123456789")
            let chinese = covered("字体汉中文繁體預覽天地山水日月風雨春夏秋冬人永")
            self.uppercase = uppercase
            self.lowercase = lowercase
            self.digits = digits
            self.chinese = chinese
            let common = uppercase + lowercase + digits + chinese
            otherCharacters = common.isEmpty ? Self.representativeCharacters(coverage) : ""
            let examples = common.isEmpty ? otherCharacters : common
            guard !examples.isEmpty else { throw FormatFailure.notRecognised }
            specimen = covered("Aa") == "Aa" ? "Aa" : String(examples.prefix(2))
        }

        public func font(size: CGFloat, weight value: Double?) -> CTFont {
            let selected: CTFontDescriptor
            if let weight, let value {
                let clamped = min(weight.maximum, max(weight.minimum, value))
                selected = CTFontDescriptorCreateCopyWithVariation(descriptor, Weight.identifier as CFNumber, clamped)
            } else {
                selected = descriptor
            }
            return CTFontCreateWithFontDescriptor(selected, size, nil)
        }

        private static func weightAxis(_ font: CTFont) -> Weight? {
            guard let axes = CTFontCopyVariationAxes(font) as? [[String: Any]] else { return nil }
            for axis in axes {
                guard axis[kCTFontVariationAxisIdentifierKey as String] as? NSNumber == Weight.identifier,
                      let minimum = (axis[kCTFontVariationAxisMinimumValueKey as String] as? NSNumber)?.doubleValue,
                      let initial = (axis[kCTFontVariationAxisDefaultValueKey as String] as? NSNumber)?.doubleValue,
                      let maximum = (axis[kCTFontVariationAxisMaximumValueKey as String] as? NSNumber)?.doubleValue,
                      minimum.isFinite, initial.isFinite, maximum.isFinite,
                      minimum < maximum, (minimum ... maximum).contains(initial)
                else { continue }
                return Weight(minimum: minimum, initial: initial, maximum: maximum)
            }
            return nil
        }

        private static func representativeCharacters(_ coverage: CharacterSet) -> String {
            let excluded = CharacterSet.controlCharacters.union(.whitespacesAndNewlines)
                .union(.nonBaseCharacters).union(.illegalCharacters)
            let bitmap = coverage.subtracting(excluded).bitmapRepresentation
            var result = String.UnicodeScalarView()
            var index = 0
            var plane = 0
            while bitmap.count - index >= 8192 {
                for byte in 0 ..< 8192 where bitmap[index + byte] != 0 {
                    for bit in 0 ..< 8 where bitmap[index + byte] & (1 << bit) != 0 {
                        if let scalar = Unicode.Scalar(plane * 65536 + byte * 8 + bit) {
                            result.append(scalar)
                            if result.count == 16 { return String(result) }
                        }
                    }
                }
                index += 8192
                guard index < bitmap.count else { break }
                plane = Int(bitmap[index])
                index += 1
            }
            return String(result)
        }
    }

    public let kind: Kind
    public let faces: [Face]
    private static let maximumFaces = 64
    private static let maximumCollectionStyles = 4096

    public init(data: Data, name: String, isCancelled: () -> Bool = { false }) throws {
        try PreviewLimits.validate(byteCount: Int64(data.count), format: .font)
        let bytes = FontBytes(data: data)
        let payloads: [Range<Int>]
        if let kind = Self.headerKind(bytes) {
            self.kind = kind
            payloads = [0 ..< data.count]
        } else if (name as NSString).pathExtension.lowercased() == "dfont" {
            kind = .dataFork
            payloads = try Self.resourceFonts(bytes)
        } else {
            throw FormatFailure.notRecognised
        }
        var loaded: [Face] = []
        for range in payloads {
            if isCancelled() { throw CancellationError() }
            let payload = kind == .dataFork ? bytes.subdata(in: range) : data
            let faces = try Self.validateOutline(FontBytes(data: payload), requiresOutlines: kind == .dataFork)
            guard faces.count <= Self.maximumFaces - loaded.count else { throw FormatFailure.notRecognised }
            let descriptors = try Self.descriptors(for: faces, data: payload)
            for descriptor in descriptors {
                if isCancelled() { throw CancellationError() }
                loaded.append(try Face(descriptor))
            }
        }
        faces = loaded
    }

    static func hasOutlineHeader(_ data: Data) -> Bool {
        headerKind(FontBytes(data: data)) != nil
    }

    static func hasWebFontHeader(_ data: Data) -> Bool {
        let minimum: Int
        if data.starts(with: "wOFF".utf8) {
            minimum = 44
        } else if data.starts(with: "wOF2".utf8) {
            minimum = 48
        } else {
            return false
        }
        let bytes = FontBytes(data: data)
        return bytes.contains(0, length: minimum) && bytes.word(8) >= minimum && bytes.half(12) > 0
    }

    private static func headerKind(_ bytes: FontBytes) -> Kind? {
        guard bytes.contains(0, length: 12) else { return nil }
        switch bytes.word(0) {
        case 0x7474_6366:
            let version = bytes.word(4)
            let count = bytes.word(8)
            guard version == 0x0001_0000 || version == 0x0002_0000,
                  (1 ... maximumFaces).contains(count),
                  bytes.contains(12, length: count * 4)
            else { return nil }
            let end = 12 + count * 4 + (version == 0x0002_0000 ? 12 : 0)
            return (0 ..< count).allSatisfy { bytes.word(12 + $0 * 4) >= end && bytes.word(12 + $0 * 4) % 4 == 0 }
                ? .collection : nil
        case 0x0001_0000, 0x7472_7565, 0x4F54_544F:
            guard let count = tableCount(bytes, at: 0), bytes.contains(12, length: 16),
                  bytes.word(20) >= 12 + count * 16,
                  (12 ..< 16).allSatisfy({ (0x20 ... 0x7E).contains(bytes[$0]) })
            else { return nil }
            return bytes.word(0) == 0x4F54_544F ? .openType : .trueType
        default: return nil
        }
    }

    private static func tableCount(_ bytes: FontBytes, at offset: Int) -> Int? {
        guard bytes.contains(offset, length: 12), [0x0001_0000, 0x7472_7565, 0x4F54_544F].contains(bytes.word(offset))
        else { return nil }
        let count = bytes.half(offset + 4)
        return (1 ... 4095).contains(count) ? count : nil
    }

    private struct FaceStyles {
        var count = 1
        var preferred = 0

        init() {}

        init(_ bytes: FontBytes, at offset: Int, length: Int) throws {
            guard length >= 16, bytes.word(offset) == 0x0001_0000 else { throw FormatFailure.notRecognised }
            let axes = bytes.half(offset + 8)
            let axisSize = bytes.half(offset + 10)
            let axisStart = bytes.half(offset + 4)
            let instances = bytes.half(offset + 12)
            let instanceSize = bytes.half(offset + 14)
            let instanceStart = axisStart + axes * axisSize
            guard (1 ... 64).contains(axes), axisSize >= 20, axisStart >= 16, instanceSize >= 4 + axes * 4,
                  instances <= maximumCollectionStyles, instanceStart + instances * instanceSize <= length
            else { throw FormatFailure.notRecognised }
            let defaults = (0 ..< axes).map { bytes.word(offset + axisStart + $0 * axisSize + 8) }
            let namedDefault = (0 ..< instances).first { instance in
                let coordinates = offset + instanceStart + instance * instanceSize + 4
                return defaults.indices.allSatisfy { bytes.word(coordinates + $0 * 4) == defaults[$0] }
            }
            // Core Text 把没有命名实例的默认字款补在当前字款的实例之后。
            count = instances + (namedDefault == nil ? 1 : 0)
            preferred = namedDefault ?? instances
        }
    }

    private static func validateOutline(_ bytes: FontBytes, requiresOutlines: Bool) throws -> [FaceStyles] {
        guard let kind = headerKind(bytes) else { throw FormatFailure.notRecognised }
        let faceOffsets = kind == .collection ? (0 ..< bytes.word(8)).map { bytes.word(12 + $0 * 4) } : [0]
        guard Set(faceOffsets).count == faceOffsets.count else { throw FormatFailure.notRecognised }
        return try faceOffsets.map { offset in
            guard let count = tableCount(bytes, at: offset), bytes.contains(offset + 12, length: count * 16)
            else { throw FormatFailure.notRecognised }
            var hasOutline = false
            var styles = FaceStyles()
            for index in 0 ..< count {
                let table = offset + 12 + index * 16
                let size = bytes.word(table + 12)
                let start = bytes.word(table + 8)
                let tag = bytes.word(table)
                guard bytes.contains(start, length: size) else { throw FormatFailure.notRecognised }
                if [0x676C_7966, 0x4346_4620, 0x4346_4632].contains(tag), size > 0 {
                    hasOutline = true
                }
                if tag == 0x6676_6172 {
                    styles = try FaceStyles(bytes, at: start, length: size)
                }
            }
            guard hasOutline || !requiresOutlines else { throw FormatFailure.notRecognised }
            return styles
        }
    }

    private static func descriptors(for faces: [FaceStyles], data: Data) throws -> [CTFontDescriptor] {
        if faces.count == 1 {
            guard let descriptor = CTFontManagerCreateFontDescriptorFromData(data as CFData)
            else { throw FormatFailure.notRecognised }
            return [descriptor]
        }
        let styleCount = faces.reduce(0) { $0 + $1.count }
        guard styleCount <= maximumCollectionStyles,
              let descriptors = CTFontManagerCreateFontDescriptorsFromData(data as CFData) as? [CTFontDescriptor]
        else { throw FormatFailure.notRecognised }
        if descriptors.count == faces.count { return descriptors }
        guard descriptors.count == styleCount else { throw FormatFailure.notRecognised }
        var offset = 0
        return faces.map { face in
            defer { offset += face.count }
            return descriptors[offset + face.preferred]
        }
    }

    private static func resourceFonts(_ bytes: FontBytes) throws -> [Range<Int>] {
        let failure = FormatFailure.notRecognised
        guard bytes.contains(0, length: 16) else { throw failure }
        let data = bytes.word(0)
        let map = bytes.word(4)
        let dataLength = bytes.word(8)
        let mapLength = bytes.word(12)
        guard data >= 16, map >= 16, mapLength >= 28,
              bytes.contains(data, length: dataLength), bytes.contains(map, length: mapLength),
              !(data ..< data + dataLength).overlaps(map ..< map + mapLength)
        else { throw failure }
        let types = map + bytes.half(map + 24)
        let names = map + bytes.half(map + 26)
        guard types >= map + 28, names <= map + mapLength, types + 2 <= names else { throw failure }
        let count = bytes.half(types) + 1
        let typesEnd = types + 2 + count * 8
        guard typesEnd <= names, count <= 1024 else { throw failure }

        var ranges: [Range<Int>] = []
        for index in 0 ..< count {
            let type = types + 2 + index * 8
            guard bytes.word(type) == 0x7366_6E74 else { continue } // sfnt
            let resources = bytes.half(type + 4) + 1
            let references = types + bytes.half(type + 6)
            guard resources <= maximumFaces - ranges.count, references >= typesEnd, references + resources * 12 <= names
            else { throw failure }
            for resource in 0 ..< resources {
                let reference = references + resource * 12
                let nameOffset = bytes.half(reference + 2)
                if nameOffset != 0xFFFF {
                    let start = names + nameOffset
                    guard start < map + mapLength, start + 1 + Int(bytes[start]) <= map + mapLength else { throw failure }
                }
                let start = data + (bytes.word(reference + 4) & 0x00FF_FFFF)
                guard start + 4 <= data + dataLength else { throw failure }
                let size = bytes.word(start)
                guard size > 0, start + 4 + size <= data + dataLength else { throw failure }
                ranges.append(start ..< start + 4 + size)
            }
        }
        let ordered = ranges.sorted { $0.lowerBound < $1.lowerBound }
        guard !ranges.isEmpty, zip(ordered, ordered.dropFirst()).allSatisfy({ !$0.overlaps($1) }) else { throw failure }
        return ranges.map { ($0.lowerBound + 4) ..< $0.upperBound }
    }

    public static func attributed(_ text: String, font: CTFont) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ])
    }

    public static func missingGlyphs(in run: CTRun, for font: CTFont) -> IndexSet {
        let attributes = CTRunGetAttributes(run) as NSDictionary
        let count = CTRunGetGlyphCount(run)
        guard let runFont = attributes[kCTFontAttributeName], CFEqual(runFont as CFTypeRef, font) else {
            return IndexSet(integersIn: 0 ..< count)
        }
        var glyphs = [CGGlyph](repeating: 0, count: count)
        CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
        return IndexSet(glyphs.indices.filter { glyphs[$0] == 0 })
    }

    public static func missingCharacters(_ text: String, font: CTFont) -> [String] {
        let source = text as NSString
        let line = CTLineCreateWithAttributedString(attributed(text, font: font))
        var locations = IndexSet()
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            for glyph in missingGlyphs(in: run, for: font) {
                var index: CFIndex = 0
                CTRunGetStringIndices(run, CFRange(location: glyph, length: 1), &index)
                guard index >= 0, index < source.length else { continue }
                locations.insert(source.rangeOfComposedCharacterSequence(at: index).location)
            }
        }
        return Array(Set(locations.map { source.substring(with: source.rangeOfComposedCharacterSequence(at: $0)) })).sorted()
    }
}

private struct FontBytes {
    private let storage: Data

    init(data: Data) { storage = data }

    func subdata(in range: Range<Int>) -> Data {
        storage.subdata(in: (storage.startIndex + range.lowerBound) ..< (storage.startIndex + range.upperBound))
    }

    func contains(_ start: Int, length: Int) -> Bool {
        start >= 0 && length >= 0 && start <= storage.count && length <= storage.count - start
    }

    subscript(_ index: Int) -> UInt8 { storage[storage.startIndex + index] }

    func half(_ index: Int) -> Int { (Int(self[index]) << 8) | Int(self[index + 1]) }

    func word(_ index: Int) -> Int { (half(index) << 16) | half(index + 2) }
}
