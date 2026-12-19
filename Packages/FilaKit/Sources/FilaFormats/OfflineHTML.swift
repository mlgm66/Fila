import Foundation
import libxml2

enum OfflineHTML {
    private static let tags: Set<String> = [
        "a", "abbr", "address", "article", "aside", "b", "blockquote", "br", "caption", "cite", "code",
        "col", "colgroup", "dd", "details", "div", "dl", "dt", "em", "figcaption", "figure", "footer",
        "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "i", "img", "kbd", "li", "main",
        "mark", "nav", "ol", "p", "pre", "q", "s", "samp", "section", "small", "span", "strong",
        "sub", "summary", "sup", "table", "tbody", "td", "tfoot", "th", "thead", "time", "tr", "u", "ul",
    ]
    private static let voidTags: Set<String> = ["br", "col", "hr", "img"]
    private static let omittedSubtrees: Set<String> = [
        "applet", "audio", "canvas", "embed", "form", "frame", "frameset", "iframe", "math", "noscript",
        "object", "plaintext", "portal", "script", "select", "svg", "template", "textarea", "title", "video", "xmp",
    ]
    private static let attributes: Set<String> = [
        "alt", "class", "colspan", "dir", "height", "id", "lang", "rowspan", "scope", "style", "title", "width",
    ]
    private static let imageTypes = ["png", "jpeg", "gif", "webp", "avif"]

    static func document(_ source: String) throws -> String {
        if source.isEmpty { return PreviewHTML.document(body: "") }
        let options = Int32(HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue)
        guard let document = source.withCString({ htmlReadMemory($0, Int32(source.utf8.count), nil, "UTF-8", options) }) else {
            throw FormatFailure.damaged(.diagnostic("HTML"))
        }
        defer { xmlFreeDoc(document) }

        let root = xmlDocGetRootElement(document)
        let head = children(of: root).first { name(of: $0) == "head" }
        let body = children(of: root).first { name(of: $0) == "body" }
        let styles = children(of: head).filter { name(of: $0) == "style" }.map(style).joined()
        var output = """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'; form-action 'none'">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        \(styles)</head><body
        """
        if let body {
            output += safeAttributes(of: body)
        }
        output += ">"
        try append(children(of: body), to: &output)
        output += "</body></html>"
        return output
    }

    static func blocks(in source: String) throws -> [PreviewHTML.Block] {
        let options = Int32(HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue)
        guard let document = source.withCString({ htmlReadMemory($0, Int32(source.utf8.count), nil, "UTF-8", options) }) else {
            throw FormatFailure.damaged(.diagnostic("HTML"))
        }
        defer { xmlFreeDoc(document) }
        let root = xmlDocGetRootElement(document)
        let body = children(of: root).first { name(of: $0) == "body" }
        return try blocks(from: children(of: body))
    }

    private static func blocks(
        from nodes: UnfoldSequence<xmlNodePtr, xmlNodePtr?>,
        excluding excluded: xmlNodePtr? = nil,
    ) throws -> [PreviewHTML.Block] {
        var result: [PreviewHTML.Block] = []
        var inlineText = ""
        func flush() {
            let text = collapseWhitespace(inlineText)
            inlineText.removeAll(keepingCapacity: true)
            if !text.isEmpty { result.append(.text(text, .body)) }
        }
        for node in nodes where node != excluded {
            try Task.checkCancellation()
            if node.pointee.type == XML_TEXT_NODE {
                inlineText += content(of: node)
                continue
            }
            guard node.pointee.type == XML_ELEMENT_NODE else { continue }
            let tag = name(of: node)
            guard tag != "style", !omittedSubtrees.contains(tag), xmlHasProp(node, "hidden") == nil else { continue }
            switch tag {
            case "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "pre", "figcaption", "caption":
                flush()
                let style: PreviewHTML.Block.Style = switch tag {
                case "blockquote": .quote
                case "pre": .code
                case "figcaption", "caption": .caption
                default: .heading
                }
                let text = inlineContent(of: node, preserveWhitespace: style == .code)
                if !text.isEmpty { result.append(.text(text, style)) }
            case "details":
                flush()
                let summary = children(of: node).first { name(of: $0) == "summary" }
                result.append(.disclosure(
                    UUID(),
                    title: summary.map { inlineContent(of: $0) } ?? "",
                    expanded: xmlHasProp(node, "open") != nil,
                    content: try blocks(from: children(of: node), excluding: summary),
                ))
            case "table":
                flush()
                let rows = children(of: node).flatMap { child -> [xmlNodePtr] in
                    return switch name(of: child) {
                    case "tr": [child]
                    case "thead", "tbody", "tfoot": children(of: child).filter { name(of: $0) == "tr" }
                    default: []
                    }
                }
                let cells = rows.map { row in children(of: row).filter { ["td", "th"].contains(name(of: $0)) } }
                    .filter { !$0.isEmpty }
                let values = cells.map { $0.map { inlineContent(of: $0, preserveWhitespace: true) } }
                let hasHeader = cells.first?.allSatisfy { name(of: $0) == "th" } == true
                if let caption = children(of: node).first(where: { name(of: $0) == "caption" }) {
                    result.append(.text(inlineContent(of: caption), .caption))
                }
                result.append(.table(
                    headers: hasHeader ? values.first ?? [] : [],
                    rows: hasHeader ? Array(values.dropFirst()) : values,
                ))
            case "img":
                flush()
                let alternate = attribute("alt", of: node) ?? ""
                if let source = attribute("src", of: node),
                   let divider = source.firstIndex(of: ","),
                   imageTypes.contains(where: { source[..<divider].lowercased() == "data:image/\($0);base64" }),
                   let data = Data(base64Encoded: String(source[source.index(after: divider)...])) {
                    result.append(.image(data, alternateText: alternate))
                } else if !alternate.isEmpty {
                    result.append(.text(alternate, .caption))
                }
            case "li":
                flush()
                let text = inlineContent(of: node)
                if !text.isEmpty { result.append(.text("• " + text, .body)) }
            case "address", "article", "aside", "dd", "div", "dl", "dt", "figure", "footer", "header", "main",
                 "nav", "ol", "p", "section", "ul":
                flush()
                result += try blocks(from: children(of: node))
            case "br", "hr":
                inlineText += "\n"
            default:
                inlineText += inlineContent(of: node, preserveWhitespace: true)
            }
        }
        flush()
        return result
    }

    private static func inlineContent(of node: xmlNodePtr, preserveWhitespace: Bool = false) -> String {
        var text = ""
        func append(_ node: xmlNodePtr) {
            if node.pointee.type == XML_TEXT_NODE {
                text += content(of: node)
                return
            }
            guard node.pointee.type == XML_ELEMENT_NODE else { return }
            let tag = name(of: node)
            guard !omittedSubtrees.contains(tag), tag != "style", xmlHasProp(node, "hidden") == nil else { return }
            if tag == "br" {
                text += "\n"
            } else if tag == "img" {
                text += attribute("alt", of: node) ?? ""
            } else {
                children(of: node).forEach(append)
            }
        }
        append(node)
        return preserveWhitespace ? text : collapseWhitespace(text)
    }

    private static func collapseWhitespace(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func attribute(_ key: String, of node: xmlNodePtr) -> String? {
        guard let bytes = xmlGetProp(node, key) else { return nil }
        defer { xmlFree(bytes) }
        return String(cString: bytes)
    }

    private static func children(of node: xmlNodePtr?) -> UnfoldSequence<xmlNodePtr, xmlNodePtr?> {
        sequence(state: node?.pointee.children) { next in
            guard let node = next else { return nil }
            next = node.pointee.next
            return node
        }
    }

    private static func name(of node: xmlNodePtr) -> String {
        node.pointee.name.map { String(cString: $0) } ?? ""
    }

    private static func style(_ node: xmlNodePtr) -> String {
        let css = content(of: node).replacingOccurrences(of: "<", with: "\\3c ")
        return "<style>\(css)</style>"
    }

    private static func content(of node: xmlNodePtr) -> String {
        guard let bytes = xmlNodeGetContent(node) else { return "" }
        defer { xmlFree(bytes) }
        return String(cString: bytes)
    }

    private static func append(
        _ nodes: UnfoldSequence<xmlNodePtr, xmlNodePtr?>,
        to output: inout String,
    ) throws {
        for node in nodes {
            try Task.checkCancellation()
            if node.pointee.type == XML_TEXT_NODE {
                output += PreviewHTML.escape(content(of: node))
                continue
            }
            guard node.pointee.type == XML_ELEMENT_NODE else { continue }
            let tag = name(of: node)
            guard !omittedSubtrees.contains(tag), xmlHasProp(node, "hidden") == nil else { continue }
            if tag == "style" {
                output += style(node)
            } else if tags.contains(tag) {
                output += "<\(tag)\(safeAttributes(of: node))>"
                if !voidTags.contains(tag) {
                    try append(children(of: node), to: &output)
                    output += "</\(tag)>"
                }
            } else {
                try append(children(of: node), to: &output)
            }
        }
    }

    private static func safeAttributes(of node: xmlNodePtr) -> String {
        var result = ""
        guard let first = node.pointee.properties else { return result }
        for attribute in sequence(first: first, next: { $0.pointee.next }) {
            let key = String(cString: attribute.pointee.name)
            if key == "open", name(of: node) == "details" {
                result += " open"
                continue
            }
            let embeddedImage = key == "src" && name(of: node) == "img"
            guard attributes.contains(key) || embeddedImage,
                  let bytes = xmlNodeListGetString(node.pointee.doc, attribute.pointee.children, 1)
            else { continue }
            let value = String(cString: bytes)
            xmlFree(bytes)
            if embeddedImage {
                let prefix = value.prefix(26).lowercased()
                guard imageTypes.contains(where: { prefix.hasPrefix("data:image/\($0);base64,") }) else { continue }
            }
            let escaped = PreviewHTML.escape(value).replacingOccurrences(of: "\"", with: "&quot;")
            result += " \(key)=\"\(escaped)\""
        }
        return result
    }
}
