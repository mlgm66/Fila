import FilaFormats
import FilaProtocol
import Foundation

struct SearchFilters: Equatable {
    enum Item: CaseIterable, SearchFilterOption {
        case any, file, folder

        var title: String {
            switch self {
            case .any: String(localized: "All Items")
            case .file: String(localized: "Files")
            case .folder: String(localized: "Folders")
            }
        }
    }

    enum FileType: CaseIterable, SearchFilterOption {
        case any, text, image, document, audio, video, archive

        var title: String {
            switch self {
            case .any: String(localized: "Any Type")
            case .text: String(localized: "Text")
            case .image: String(localized: "Images")
            case .document: String(localized: "Documents")
            case .audio: String(localized: "Audio")
            case .video: String(localized: "Video")
            case .archive: String(localized: "Archives")
            }
        }

        func matches(_ filename: String) -> Bool {
            guard self != .any else { return true }
            switch FileFormat.detect(name: filename) {
            case .text, .html, .propertyList: return self == .text
            case .image: return self == .image
            case .pdf, .document: return self == .document
            case .audio: return self == .audio
            case .video: return self == .video
            case .archive: return self == .archive
            default: return false
            }
        }
    }

    enum Size: CaseIterable, SearchFilterOption {
        case any, small, medium, large

        var title: String {
            switch self {
            case .any: String(localized: "Any Size")
            case .small: String(localized: "Under 10 KB")
            case .medium: String(localized: "10 KB to Under 1 MB")
            case .large: String(localized: "1 MB or More")
            }
        }

        func matches(_ bytes: Int64) -> Bool {
            switch self {
            case .any: true
            case .small: bytes >= 0 && bytes < 10_000
            case .medium: bytes >= 10_000 && bytes < 1_000_000
            case .large: bytes >= 1_000_000
            }
        }
    }

    enum Modified: Int, CaseIterable, SearchFilterOption {
        case any = 0, today = 1, week = 7, month = 30

        var title: String {
            switch self {
            case .any: String(localized: "Any Date")
            case .today: String(localized: "Today")
            case .week: String(localized: "Last 7 Days")
            case .month: String(localized: "Last 30 Days")
            }
        }

        func interval(asOf now: Date, calendar: Calendar) -> ClosedRange<Double>? {
            guard self != .any,
                  let first = calendar.date(byAdding: .day, value: 1 - rawValue, to: calendar.startOfDay(for: now))
            else { return nil }
            return first.timeIntervalSince1970 ... now.timeIntervalSince1970
        }
    }

    private(set) var item: Item = .any
    private(set) var fileType: FileType = .any
    private(set) var size: Size = .any
    var modified: Modified = .any

    var count: Int {
        [item != .any, fileType != .any, size != .any, modified != .any].filter { $0 }.count
    }

    mutating func choose(_ item: Item) {
        self.item = item
        if item != .file {
            fileType = .any
            size = .any
        }
    }

    mutating func choose(_ type: FileType) {
        fileType = type
        if type != .any { item = .file }
    }

    mutating func choose(_ size: Size) {
        self.size = size
        if size != .any { item = .file }
    }
}

protocol SearchFilterOption: CaseIterable, Equatable {
    var title: String { get }
}

struct FileSearchCriteria {
    let text: String
    let includesHidden: Bool
    let filters: SearchFilters
    let isActive: Bool
    private let modificationDates: ClosedRange<Double>?

    init(text: String, filters: SearchFilters, includesHidden: Bool, now: Date = .now, calendar: Calendar = .current) {
        self.text = text
        self.filters = filters
        self.includesHidden = includesHidden
        isActive = !text.isEmpty || filters.count != 0
        modificationDates = filters.modified.interval(asOf: now, calendar: calendar)
    }

    func matches(_ node: FileNode) -> Bool {
        guard isActive, includesHidden || !node.isHidden,
              text.isEmpty || node.name.localizedStandardContains(text),
              modificationDates?.contains(node.modified) ?? true else { return false }
        switch filters.item {
        case .folder: return node.isNavigable
        case .any: return true
        case .file: return !node.isNavigable && filters.size.matches(node.size) && filters.fileType.matches(node.name)
        }
    }
}
