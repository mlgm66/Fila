import Foundation

enum MarkdownPreview {
    private struct Element: Equatable {
        let identity: Int
        let opening: String
        let closing: String
    }

    static func body(_ source: String) throws -> String {
        let markdown = try AttributedString(markdown: source)
        var result = ""
        var stack: [Element] = []

        for run in markdown.runs {
            try Task.checkCancellation()
            let components = run.presentationIntent?.components ?? []
            let isHeader = components.contains { $0.kind == .tableHeaderRow }
            let next = components.reversed().map { element($0, tableHeader: isHeader) }
            let shared = zip(stack, next).prefix { $0.0 == $0.1 }.count
            for item in stack.dropFirst(shared).reversed() { result += item.closing }
            for item in next.dropFirst(shared) { result += item.opening }
            stack = next
            if components.first?.kind == .thematicBreak { continue }

            var text = PreviewHTML.escape(String(markdown[run.range].characters))
            let inline = run.inlinePresentationIntent ?? []
            if inline.contains(.lineBreak) { text = "<br>" }
            if inline.contains(.code) { text = "<code>\(text)</code>" }
            if inline.contains(.stronglyEmphasized) { text = "<strong>\(text)</strong>" }
            if inline.contains(.emphasized) { text = "<em>\(text)</em>" }
            if inline.contains(.strikethrough) { text = "<s>\(text)</s>" }
            if run.link != nil { text = "<span class=\"link\">\(text)</span>" }
            result += text
        }
        for item in stack.reversed() { result += item.closing }
        return result
    }

    private static func element(_ component: PresentationIntent.IntentType, tableHeader: Bool) -> Element {
        let tag: String
        switch component.kind {
        case .paragraph: tag = "p"
        case let .header(level): tag = "h\(level)"
        case .orderedList: tag = "ol"
        case .unorderedList: tag = "ul"
        case .listItem: tag = "li"
        case .blockQuote: tag = "blockquote"
        case .table: tag = "table"
        case .tableHeaderRow, .tableRow: tag = "tr"
        case .tableCell: tag = tableHeader ? "th" : "td"
        case .codeBlock: return Element(identity: component.identity, opening: "<pre><code>", closing: "</code></pre>")
        case .thematicBreak: return Element(identity: component.identity, opening: "<hr>", closing: "")
        default: tag = "div"
        }
        return Element(identity: component.identity, opening: "<\(tag)>", closing: "</\(tag)>")
    }
}
