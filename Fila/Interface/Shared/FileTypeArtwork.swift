import FilaFormats
import UIKit

enum FileTypeArtwork {
    private static let assets: [String: String] = [
        "vcf": "contact", "vcard": "contact", "ics": "calendar",
        "eml": "mail", "epub": "ebook", "csv": "csv", "rtf": "rtf",
        "ipa": "ipa", "tipa": "ipa",
        "h": "c-header", "m": "objective-c-source", "c": "c-source", "cpp": "cpp-source",
        "swift": "swift", "strings": "strings", "stringsdict": "stringsdict",
        "entitlements": "entitlements", "mobileconfig": "mobileconfig",
    ]

    private static let packageAssets: [String: String] = [
        "app": "application", "bundle": "bundle",
        "kext": "kext", "framework": "kext", "xcframework": "xcframework",
        "xcodeproj": "xcodeproj", "xcworkspace": "xcworkspace",
        "dsym": "dsym", "xctest": "xctest",
        "pkg": "installer", "mpkg": "installer",
    ]

    static func packageIcon(extension ext: String) -> FilePresentation.Icon? {
        if let name = packageAssets[ext] { return .artwork(name) }
        switch ext {
        case "xcassets": return label(ext, on: "package")
        case "sparsebundle": return label(ext, on: "disk-document")
        default: return nil
        }
    }

    static func icon(extension ext: String, format: FileFormat?) -> FilePresentation.Icon {
        if let name = assets[ext] { return .artwork(name) }
        if let icon = packageIcon(extension: ext) { return icon }
        switch ext {
        case "doc", "dot":
            return .artwork("word-legacy")
        case "docx", "docm", "dotx", "dotm", "odt":
            return .artwork("word")
        case "xls", "xlt", "xla", "xlsx", "xlsm", "xlsb", "xltx", "xltm", "ods":
            return .artwork("excel")
        case "ppt", "pps", "pot":
            return .artwork("powerpoint-legacy")
        case "pptx", "pptm", "ppsx", "ppsm", "potx", "potm", "odp":
            return .artwork("powerpoint")
        case "apng", "avif", "heic", "heif", "ico", "icns", "jp2", "psd", "svg", "tga", "webp":
            return label(ext, on: "image")
        case "3gp", "3g2", "avi", "m4v", "mkv", "mpg", "mpeg", "webm", "wmv":
            return label(ext, on: "video")
        case "aac", "aif", "aiff", "alac", "caf", "flac", "m4a", "ogg", "opus", "wav", "wma":
            return label(ext, on: "audio")
        case "html", "htm", "xhtml", "webloc":
            return label(ext, on: "web-document")
        case "css", "js", "ts", "json", "xml", "yaml", "yml", "toml", "ini", "conf", "cfg", "caml",
             "md", "markdown", "tsv", "srt", "vtt", "sh", "py", "mm", "rb",
             "cxx", "hpp", "pch", "pbxproj", "xcconfig", "xcscheme", "xm", "x", "xi", "tbd":
            return label(ext, on: "code-document")
        case "db", "sqlite", "sqlite3":
            return label(ext, on: "database")
        case "a", "bin", "o", "elf", "exe", "dll", "so", "wasm", "class", "dex":
            return label(ext, on: "binary")
        case "apk", "jar", "car", "xpi", "crx":
            return label(ext, on: "package")
        case "dmg":
            return label(ext, on: "disk-image")
        case "iso", "img", "sparseimage", "vhd", "vhdx", "vmdk", "qcow2", "ipsw":
            return label(ext, on: "disk-document")
        case "dylib":
            return .artwork("executable")
        default:
            break
        }
        switch format {
        case .propertyList: return .artwork("plist")
        case .machO: return .artwork("executable")
        case .archive: return label(ext, on: "archive")
        case .image: return label(ext, on: "image")
        case .audio: return label(ext, on: "audio")
        case .video: return label(ext, on: "video")
        case .assetCatalog: return label(ext, on: "package")
        case .pdf: return .artwork("pdf")
        case .font: return label(ext, on: "font")
        case .html: return label(ext, on: "web-document")
        case .records: return label(ext, on: "code-document")
        case .text where ext.isEmpty || ext == "txt" || ext == "text": return .artwork("text")
        case .text: return label(ext, on: "code-document")
        case .sqlite: return label(ext, on: "database")
        case .binary where ext == "dat": return label(ext, on: "binary")
        case .document: return .device(ext)
        case .binary, nil: return label(ext, on: "document")
        }
    }

    private static func label(_ ext: String, on name: String) -> FilePresentation.Icon {
        let bytes = ext.utf8
        guard (1 ... 12).contains(bytes.count), bytes.contains(where: { $0 >= UInt8(ascii: "a") }), bytes.allSatisfy({
            (UInt8(ascii: "a") ... UInt8(ascii: "z")).contains($0) || (UInt8(ascii: "0") ... UInt8(ascii: "9")).contains($0)
        }) else { return .artwork(name) }
        return .labeled(name, ext.uppercased())
    }

    @MainActor
    static func labeledImage(_ base: UIImage, label: String, key: String) -> UIImage {
        let cacheKey = key as NSString
        if let image = labeledCache.object(forKey: cacheKey) { return image }
        let size = base.size
        let format = UIGraphicsImageRendererFormat()
        format.scale = base.scale
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            base.draw(at: .zero)
            let font = UIFont.systemFont(ofSize: size.height * 0.145, weight: .semibold)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: UIColor(white: 0.34, alpha: 1),
            ]
            let text = label as NSString
            let measured = text.size(withAttributes: attributes)
            let factor = min(1, size.width * 0.55 / max(1, measured.width))
            var fitted = attributes
            fitted[.font] = font.withSize(font.pointSize * factor)
            let bounds = text.size(withAttributes: fitted)
            text.draw(at: CGPoint(
                x: (size.width - bounds.width) / 2,
                y: size.height * 0.82 - bounds.height / 2,
            ), withAttributes: fitted)
        }.withRenderingMode(.alwaysOriginal)
        labeledCache.setObject(image, forKey: cacheKey, cost: Int(size.width * size.height * base.scale * base.scale * 4))
        return image
    }

    @MainActor
    private static let labeledCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 128
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()
}
