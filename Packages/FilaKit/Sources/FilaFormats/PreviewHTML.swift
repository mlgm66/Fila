import Foundation

public enum PreviewHTML {
    public indirect enum Block: Sendable, Equatable {
        public enum Style: Sendable, Equatable {
            case body, heading, quote, code, caption
        }

        case text(String, Style)
        case disclosure(UUID, title: String, expanded: Bool, content: [Block])
        case table(headers: [String], rows: [[String]])
        case image(Data, alternateText: String)
    }

    public static func blocks(in document: String) throws -> [Block] {
        try OfflineHTML.blocks(in: document)
    }

    public static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\0", with: "�")
    }

    public static func table(headers: [String], rows: [[String]]) -> String {
        let heading = headers.isEmpty ? "" : "<thead>\(tableRow(headers, tag: "th"))</thead>"
        let body = rows.map { tableRow($0, tag: "td") }.joined()
        return "<table>\(heading)<tbody>\(body)</tbody></table>"
    }

    static func record(title: String, details: [String]) -> String {
        let heading = title.isEmpty ? "" : "<h2>\(escape(title))</h2>"
        let paragraphs = details.filter { !$0.isEmpty }.map { "<p>\(escape($0))</p>" }.joined()
        return "<article>\(heading)\(paragraphs)</article>"
    }

    private static func tableRow(_ values: [String], tag: String) -> String {
        let cells = values.map { "<\(tag)>\(escape($0))</\(tag)>" }.joined()
        return "<tr>\(cells)</tr>"
    }

    public static func document(body: String) -> String {
        """
        <!doctype html>
        <html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; form-action 'none'">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
        :root { color-scheme: light dark }
        body { margin: 16px; font: -apple-system-body; line-height: 1.5; overflow-wrap: anywhere }
        table { border-collapse: separate; border-spacing: 0; width: max-content; min-width: 100%; margin-block: 0.5em 1em }
        th,td { text-align: start; border-bottom: 1px solid rgba(128,128,128,.32);
                padding: .45em .7em; min-width: 7ch; max-width: 38ch; white-space: pre-wrap; vertical-align: top }
        th { position: sticky; top: 0; background: Canvas }
        tbody tr:nth-child(2n) { background: rgba(128,128,128,.08) }
        blockquote { border-inline-start: 3px solid gray; padding-inline-start: .9em; margin-inline: 0 }
        pre { overflow-x: auto; padding: .6em; background: rgba(128,128,128,.12); border-radius: 4px }
        article { padding: 0.8em 1em; margin-block: 0 0.85em; border-radius: 0.75em; background: rgba(128,128,128,.10) }
        article h2 { margin-block: 0 .35em; font-size: 1.2em }
        article p { margin-block: .25em; white-space: pre-wrap }
        a, .link { color: #087cb9 }
        </style></head><body>\(body)</body></html>
        """
    }
}
