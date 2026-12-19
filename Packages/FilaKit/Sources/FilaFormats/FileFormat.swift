import Foundation
import UniformTypeIdentifiers

/// What a file looks like from the outside, so the app can pick a viewer.
///
/// Detection is by content first and extension second, because on a jailbroken
/// filesystem half the interesting files have no extension at all — a Mach-O
/// binary in `/usr/libexec`, a binary plist named `com.apple.something`, a
/// launchd job with a `.plist` that is XML this week and binary the next.
public enum FileFormat: String, Sendable, Hashable, CaseIterable {
    case propertyList
    case machO
    case archive
    case assetCatalog
    case image
    case audio
    case video
    case pdf
    case font
    /// Office、iWork 和 RTF 通过系统文档预览打开。
    case document
    case sqlite
    case html
    case records
    case text
    /// Binary content without a dedicated viewer.
    case binary

    /// Content signatures take precedence, followed by known extensions and
    /// system MIME types. Otherwise prefer text unless binary controls say
    /// otherwise. `head` may be short, including empty for list icons.
    ///
    /// A document needs both: its container's bytes say only "ZIP" or "OLE
    /// compound file", and its extension says which document that is. A name
    /// alone is not enough — `server.key` is usually a PEM key, and a
    /// `README.doc` is often plain text — so a document whose bytes are some
    /// other container is detected as those bytes are. With no bytes at all,
    /// as for a list icon, the name decides.
    public static func detect(head: Data, name: String) -> FileFormat {
        let head = Data(head.prefix(detectionByteCount))
        if let document = documentTypes[extensionOf(name)] {
            if head.isEmpty || head.starts(with: document.signature) {
                return .document
            }
            return signatureMatch(head) ?? (hasBinaryControls(head) ? .binary : .text)
        }
        if let signature = signatureMatch(head) {
            return signature
        }
        if extensionOf(name) == "car", !head.isEmpty {
            if head.starts(with: "BOMStore".utf8) {
                return .assetCatalog
            }
            return hasBinaryControls(head) ? .binary : .text
        }
        if extensionOf(name) == "ts", head.count > 376,
           head[0] == 0x47, head[188] == 0x47, head[376] == 0x47
        {
            return .video
        }
        let named = extensionMatch(name)
        if named == .font, FontPreview.hasWebFontHeader(head) {
            return .binary
        }
        if !head.isEmpty, named == .machO || ["elf", "so", "wasm"].contains(extensionOf(name)) {
            return hasBinaryControls(head) ? .binary : .text
        }
        return named ?? (hasBinaryControls(head) ? .binary : .text)
    }

    /// What the name alone says: nil for a missing or unknown extension,
    /// where `detect` with an empty head guesses text.
    public static func detect(name: String) -> FileFormat? {
        extensionMatch(name)
    }

    /// How many bytes `detect` wants. Reading more is waste; reading fewer
    /// misses the longest signature.
    public static let detectionByteCount = 512

    public static func isCoreAudio(head: Data, name: String) -> Bool {
        extensionOf(name) == "caf" || hasCAFHeader(head)
    }

    public static func hasCAFHeader(_ head: Data) -> Bool {
        head.count >= 8 && head.starts(with: "caff\0\u{1}".utf8)
    }
}

private func signatureMatch(_ head: Data) -> FileFormat? {
    func hasPrefix(_ bytes: [UInt8]) -> Bool {
        guard head.count >= bytes.count else { return false }
        return Array(head.prefix(bytes.count)) == bytes
    }

    if hasPrefix([0x62, 0x70, 0x6C, 0x69, 0x73, 0x74]) {
        return .propertyList
    } // "bplist"
    if hasPrefix([0x53, 0x51, 0x4C, 0x69, 0x74, 0x65, 0x20, 0x66]) {
        return .sqlite
    } // "SQLite f"
    if hasPrefix([0x25, 0x50, 0x44, 0x46]) {
        return .pdf
    } // "%PDF"
    if FontPreview.hasOutlineHeader(head) {
        return .font
    }
    if hasPrefix([0x50, 0x4B, 0x03, 0x04]) || hasPrefix([0x50, 0x4B, 0x05, 0x06]) {
        return .archive
    } // zip
    if hasPrefix([0x1F, 0x8B]) {
        return .archive
    } // gzip
    if hasPrefix([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]) {
        return .archive
    } // xz, what most repos put data.tar in
    if hasPrefix([0x42, 0x5A, 0x68]) {
        return .archive
    } // bzip2
    if hasPrefix([0x21, 0x3C, 0x61, 0x72, 0x63, 0x68, 0x3E]) {
        return .archive
    } // "!<arch>", a .deb
    // The formats that arrived with libarchive and were never worth writing by
    // hand. All of them turn up on a jailbroken filesystem sooner or later.
    if hasPrefix([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]) {
        return .archive
    } // 7z
    if hasPrefix([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07]) {
        return .archive
    } // "Rar!", rar and rar5
    if hasPrefix([0x28, 0xB5, 0x2F, 0xFD]) {
        return .archive
    } // zstd
    if hasPrefix([0x04, 0x22, 0x4D, 0x18]) {
        return .archive
    } // lz4
    if hasPrefix([0x78, 0x61, 0x72, 0x21]) {
        return .archive
    } // "xar!"
    if hasPrefix([0xFF, 0xD8, 0xFF]) {
        return .image
    } // jpeg
    if hasPrefix([0x89, 0x50, 0x4E, 0x47]) {
        return .image
    } // png
    if hasPrefix([0x47, 0x49, 0x46, 0x38]) {
        return .image
    } // gif
    if FileFormat.hasCAFHeader(head) {
        return .audio
    }
    // Mach-O, thin and fat, both byte orders.
    for magic in [
        [0xCF, 0xFA, 0xED, 0xFE], [0xCE, 0xFA, 0xED, 0xFE],
        [0xFE, 0xED, 0xFA, 0xCF], [0xFE, 0xED, 0xFA, 0xCE],
        [0xCA, 0xFE, 0xBA, 0xBE], [0xBE, 0xBA, 0xFE, 0xCA],
        [0xCA, 0xFE, 0xBA, 0xBF], [0xBF, 0xBA, 0xFE, 0xCA],
    ] {
        if hasPrefix(magic.map(UInt8.init)) {
            return .machO
        }
    }
    if isXMLPropertyList(head) {
        return .propertyList
    }
    // tar's only signature is 257 bytes in, which is why `detectionByteCount`
    // is 512 and not something smaller: a `data.tar` extracted out of a deb has
    // no extension and nothing else says what it is.
    if head.count >= 262, Array(head[257 ..< 262]) == [0x75, 0x73, 0x74, 0x61, 0x72] {
        return .archive
    } // "ustar"
    return nil
}

private enum DocumentContainer {
    case zip
    case compoundFile
    case rtf

    var signature: [UInt8] {
        switch self {
        case .zip: [0x50, 0x4B, 0x03, 0x04]
        case .compoundFile: [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]
        case .rtf: Array("{\\rtf".utf8)
        }
    }
}

/// 签名确定封装格式，扩展名确定文档类型。
private let documentTypes: [String: DocumentContainer] = [
    "doc": .compoundFile,
    "dot": .compoundFile,
    "docx": .zip,
    "dotx": .zip,
    "docm": .zip,
    "dotm": .zip,
    "xls": .compoundFile,
    "xlt": .compoundFile,
    "xla": .compoundFile,
    "xlsx": .zip,
    "xltx": .zip,
    "xlsm": .zip,
    "xlsb": .zip,
    "xltm": .zip,
    "ppt": .compoundFile,
    "pps": .compoundFile,
    "pot": .compoundFile,
    "pptx": .zip,
    "ppsx": .zip,
    "potx": .zip,
    "pptm": .zip,
    "ppsm": .zip,
    "potm": .zip,
    "pages": .zip,
    "numbers": .zip,
    "key": .zip,
    "rtf": .rtf,
]

private func extensionOf(_ name: String) -> String {
    (name as NSString).pathExtension.lowercased()
}

private func extensionMatch(_ name: String) -> FileFormat? {
    let ext = extensionOf(name)
    // Before the table below and the system types: a `.docx` conforms to
    // ZIP and an `.rtf` to text, and neither is what a person opens them for.
    if documentTypes[ext] != nil {
        return .document
    }
    if let association = FileAssociation.matching(name) {
        return association.suggestedFormat
    }
    switch ext {
    case "avif": return .image
    case "mkv", "avi": return .video
    case "caml": return .text
    default: break
    }

    // System declarations fill gaps in the viewer table. A dynamic UTI or a
    // generic data type says nothing about whether the bytes are text.
    guard !ext.isEmpty, let type = UTType(filenameExtension: ext), !type.isDynamic else { return nil }
    if type.conforms(to: .image) {
        return .image
    }
    if type.conforms(to: .audio) {
        return .audio
    }
    if type.conforms(to: .movie) {
        return .video
    }
    if type.conforms(to: .archive) {
        return .archive
    }
    if type.conforms(to: .text) {
        return .text
    }
    guard let mime = type.preferredMIMEType, mime != "application/octet-stream" else { return nil }
    if mime.hasPrefix("text/") || mime.hasSuffix("+xml") || mime.hasSuffix("+json")
        || mime == "application/xml" || mime == "application/json"
    {
        return .text
    }
    return .binary
}

/// Like file(1), distinguish printable bytes and common text controls from
/// binary controls. A cut UTF-8 sequence or a legacy 8-bit encoding alone is
/// not evidence of binary content; the text viewer can preserve those bytes.
private func hasBinaryControls(_ head: Data) -> Bool {
    head.contains { byte in
        switch byte {
        case 0x07 ... 0x0D, 0x1A, 0x1B: false
        case 0x00 ... 0x1F, 0x7F: true
        default: false
        }
    }
}

/// An XML declaration identifies XML, not a plist. Inspect only the root
/// element in the bounded detection window; CAML and other XML remain text.
private func isXMLPropertyList(_ head: Data) -> Bool {
    guard !head.isEmpty else { return false }
    let root = PropertyListRoot()
    let parser = XMLParser(data: head)
    parser.delegate = root
    parser.shouldResolveExternalEntities = false
    parser.externalEntityResolvingPolicy = .never
    parser.parse()
    return root.isPropertyList
}

private final class PropertyListRoot: NSObject, XMLParserDelegate {
    var isPropertyList = false

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI _: String?,
        qualifiedName _: String?,
        attributes _: [String: String],
    ) {
        isPropertyList = elementName == "plist"
        parser.abortParsing()
    }
}
