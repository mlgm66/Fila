import Foundation

public enum TextPreview: Sendable {
    case html
    case markdown
    case csv
    case calendar
    case contactCard

    public static let maximumSourceBytes: Int64 = 4 * 1024 * 1024

    public init?(editorFileName: String) {
        switch (editorFileName as NSString).pathExtension.lowercased() {
        case "md", "markdown": self = .markdown
        case "csv": self = .csv
        default: return nil
        }
    }

    public init(recordFileName: String) {
        self = (recordFileName as NSString).pathExtension.lowercased() == "ics" ? .calendar : .contactCard
    }

    /// 返回离线显示用的内容，CSV 截断时由界面显示提示。
    public func render(_ source: String) throws -> (html: String, truncated: Bool) {
        let count = Int64(source.utf8.count)
        guard count <= Self.maximumSourceBytes else {
            throw FormatFailure.tooLarge(byteCount: count, limit: Self.maximumSourceBytes)
        }
        switch self {
        case .html:
            return (try OfflineHTML.document(source), false)
        case .markdown:
            return (PreviewHTML.document(body: try MarkdownPreview.body(source)), false)
        case .csv:
            let csv = try CSVPreview.parse(source)
            let html = PreviewHTML.table(headers: csv.rows.first ?? [], rows: Array(csv.rows.dropFirst()))
            return (PreviewHTML.document(body: html), csv.truncated)
        case .calendar:
            return try CalendarPreview.render(source)
        case .contactCard:
            return try ContactCardPreview.render(source)
        }
    }
}
