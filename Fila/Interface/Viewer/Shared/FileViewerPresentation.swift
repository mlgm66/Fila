import FilaFormats
import UIKit

extension FileFormat {
    static let settingsViewers: [FileFormat] = [
        .image, .pdf, .document, .font, .html, .audio, .video, .text, .propertyList, .records,
        .archive, .sqlite, .machO, .binary,
    ]

    var menuName: String {
        switch self {
        case .propertyList: String(localized: "Property List")
        case .machO: String(localized: "Mach-O")
        case .archive: String(localized: "Archive")
        case .image, .assetCatalog: String(localized: "Image")
        case .audio: String(localized: "Audio")
        case .video: String(localized: "Video")
        case .pdf: String(localized: "PDF")
        case .document: String(localized: "Document")
        case .font: String(localized: "Font")
        case .sqlite: String(localized: "Database")
        case .html: "HTML"
        case .records: String(localized: "Contacts and Calendars")
        case .text: String(localized: "Text")
        case .binary: String(localized: "Hex")
        }
    }

    var settingsName: String {
        switch self {
        case .image, .assetCatalog: String(localized: "Image Viewer")
        case .pdf: String(localized: "PDF Viewer")
        case .document: String(localized: "Document Preview")
        case .font: String(localized: "Font Viewer")
        case .html: String(localized: "Web Preview")
        case .audio: String(localized: "Audio Player")
        case .video: String(localized: "Video Player")
        case .text: String(localized: "Text Editor")
        case .propertyList: String(localized: "Property List Editor")
        case .records: String(localized: "Contact and Calendar Preview")
        case .archive: String(localized: "Archive Viewer")
        case .sqlite: String(localized: "Database Viewer")
        case .machO: String(localized: "Mach-O Viewer")
        case .binary: String(localized: "Hex Viewer")
        }
    }

    @MainActor
    var settingsIcon: UIImage? {
        let asset = switch self {
        case .image, .assetCatalog: "image"
        case .pdf: "pdf"
        case .document: "document"
        case .font: "font"
        case .html: "web-document"
        case .audio: "audio"
        case .video: "video"
        case .text: "text"
        case .propertyList: "plist"
        case .records: "contact"
        case .archive: "archive"
        case .sqlite: "database"
        case .machO: "executable"
        case .binary: "binary"
        }
        return FilePresentation.image(for: .artwork(asset))
    }
}
