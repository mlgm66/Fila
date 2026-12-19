@testable import FilaFormats
import Foundation
import Testing

struct TextPreviewTests {
    @Test
    func `HTML keeps static formatting and discards active markup`() throws {
        let source = """
        <head>
          <meta http-equiv="refresh" content="0;url=https://example.invalid">
          <style>strong { color: navy; }</style>
        </head><body class="page">
          <h1>Preview &amp; styles</h1><p><strong style="font-size: 18px">Sample</strong></p>
          <script>unexpectedScript()</script>
          <a href="https://example.invalid">External link</a>
          <img src="https://example.invalid/picture.png" onload="unexpectedEvent()">
        </body>
        """
        let preview = try TextPreview.html.render(source).html
        #expect(preview.contains("<style>strong { color: navy; }</style>"))
        #expect(preview.contains("<body class=\"page\">"))
        #expect(preview.contains("<h1>Preview &amp; styles</h1>"))
        #expect(preview.contains("<strong style=\"font-size: 18px\">Sample</strong>"))
        #expect(preview.contains("<a>External link</a>"))
        #expect(preview.contains("default-src 'none'"))
        #expect(!preview.contains("example.invalid"))
        #expect(!preview.contains("unexpected"))
    }

    @Test
    func `HTML keeps disclosure state and safe text inside unknown wrappers`() throws {
        let source = """
        <h1>Inspection notes</h1>
        <details open=""><summary>Expanded</summary><doc-section><p>Checklist &amp; evidence</p></doc-section></details>
        <details><summary>Collapsed</summary><p>More notes</p></details>
        <doc-section hidden><p>Hidden text</p></doc-section>
        <form><label>Form text</label></form><template><p>Template text</p></template>
        <iframe src="https://example.invalid">Frame text</iframe>
        <script>Script text</script>
        """
        let preview = try TextPreview.html.render(source).html
        #expect(preview.contains("<h1>Inspection notes</h1>"))
        #expect(preview.contains("<details open><summary>Expanded</summary><p>Checklist &amp; evidence</p></details>"))
        #expect(preview.contains("<details><summary>Collapsed</summary><p>More notes</p></details>"))
        for removed in ["doc-section", "Hidden text", "Form text", "Template text", "Frame text", "Script text", "example.invalid"] {
            #expect(!preview.contains(removed))
        }
    }

    @Test
    func `Native HTML preserves disclosure state and exact SQLite table values`() throws {
        let html = try TextPreview.html.render("""
        <h1>Acceptance notes</h1>
        <details open><summary>Opened</summary><wrap><p>Safe &amp; visible</p></wrap></details>
        <details><summary>Closed</summary><p>Visible on demand</p></details>
        <template><p>Hidden</p></template><script>Hidden script</script>
        """).html
        let blocks = try PreviewHTML.blocks(in: html)
        #expect(blocks.count == 3)
        #expect(blocks.first == .text("Acceptance notes", .heading))
        guard blocks.count == 3,
              case let .disclosure(openID, openTitle, isOpen, openContent) = blocks[1],
              case let .disclosure(closedID, closedTitle, isClosedOpen, closedContent) = blocks[2]
        else { Issue.record("Expected two native disclosure rows"); return }
        #expect(openID != closedID)
        #expect(openTitle == "Opened" && isOpen && openContent == [.text("Safe & visible", .body)])
        #expect(closedTitle == "Closed" && !isClosedOpen && closedContent == [.text("Visible on demand", .body)])

        let values = [["1", " CHECKPOINTED "], ["2", "COMMITTED IN WAL\n& <complete>"]]
        let table = PreviewHTML.document(body: PreviewHTML.table(headers: ["id", "value"], rows: values))
        let tableBlocks = try PreviewHTML.blocks(in: table)
        #expect(tableBlocks == [.table(headers: ["id", "value"], rows: values)])
    }

    @Test
    func `Markdown keeps document structure and escapes code`() throws {
        let source = """
        # Title **bold**

        - One
        - Two *em*

        | Name | Count |
        | --- | --- |
        | 标签 | 2 |

            <script>tag</script>
        """
        let preview = try TextPreview.markdown.render(source)
        #expect(preview.html.contains("<h1>Title <strong>bold</strong></h1>"))
        #expect(preview.html.contains("<ul><li><p>One</p></li><li><p>Two <em>em</em></p></li></ul>"))
        #expect(preview.html.contains("<th>Name</th><th>Count</th>"))
        #expect(preview.html.contains("<td>标签</td><td>2</td>"))
        #expect(preview.html.contains("&lt;script&gt;tag&lt;/script&gt;"))
        #expect(!preview.truncated)
    }

    @Test
    func `CSV preserves quoted newlines, double quotes and textual numbers`() throws {
        let input = "Name,Code,Notes\r\n\"a,b\",001,\"line 1\r\nline \"\"2\"\"\"\r\n"
        let parsed = try CSVPreview.parse(input)
        #expect(parsed.rows == [["Name", "Code", "Notes"], ["a,b", "001", "line 1\r\nline \"2\""]])
        #expect(!parsed.truncated)
        let rendered = try TextPreview.csv.render("Header\r\n<script>hello</script>")
        #expect(rendered.html.contains("<td>&lt;script&gt;hello&lt;/script&gt;</td>"))
        #expect(throws: FormatFailure.damaged(.diagnostic("CSV"))) { try CSVPreview.parse("a,\"unfinished") }
    }

    @Test
    func `CSV discloses when the preview drops remaining rows`() throws {
        let parsed = try CSVPreview.parse("header\n" + String(repeating: "value\n", count: 501))
        #expect(parsed.rows.count == 501)
        #expect(parsed.truncated)
    }
}
