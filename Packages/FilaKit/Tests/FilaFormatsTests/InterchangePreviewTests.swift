import FilaFormats
import Foundation
import Testing

struct InterchangePreviewTests {
    @Test
    func `An iCalendar preview preserves folded text and excludes nested alarms`() throws {
        let source = [
            "BEGIN:VCALENDAR", "BEGIN:VEVENT",
            "SUMMARY:Quarterly <Review>", "DESCRIPTION:First line\\nSecond ",
            " line\\, more text", "LOCATION:Building A",
            "DTSTART;TZID=Europe/Paris:20260203T090000", "DTEND;TZID=Europe/Paris:20260203T100000",
            "BEGIN:VALARM", "DESCRIPTION:Alarm text", "END:VALARM",
            "END:VEVENT", "BEGIN:VEVENT", "SUMMARY:Holiday", "DTSTART;VALUE=DATE:20261225",
            "DTEND;VALUE=DATE:20261226", "END:VEVENT", "END:VCALENDAR",
        ].joined(separator: "\r\n")
        let preview = try TextPreview.calendar.render(source)
        #expect(preview.html.contains("Quarterly &lt;Review&gt;"))
        #expect(preview.html.contains("First line\nSecond line, more text"))
        #expect(preview.html.contains("Building A"))
        #expect(preview.html.contains("Holiday"))
        #expect(!preview.html.contains("Alarm text"))
        #expect(!preview.html.contains("20260203T090000"))
        #expect(!preview.truncated)
    }

    @Test
    func `An invalid calendar is not a successful empty preview`() {
        #expect(throws: FormatFailure.self) {
            try TextPreview.calendar.render("BEGIN:VCALENDAR\nBEGIN:VEVENT\nSUMMARY:unfinished")
        }
    }

    @Test
    func `A vCard preview shows each individual and escapes its text`() throws {
        let source = [
            "BEGIN:VCARD", "VERSION:3.0", "N:Sample;Fila;;;", "FN:Fila Sample",
            "ORG:A & B", "TEL;TYPE=CELL:1234", "EMAIL:sample@example.invalid", "END:VCARD",
            "BEGIN:VCARD", "VERSION:3.0", "N:Other;Contact;;;", "FN:Contact Other", "END:VCARD",
        ].joined(separator: "\r\n") + "\r\n"
        let preview = try TextPreview.contactCard.render(source)
        #expect(preview.html.contains("Sample"))
        #expect(preview.html.contains("Other"))
        #expect(preview.html.contains("A &amp; B"))
        #expect(preview.html.contains("sample@example.invalid"))
        #expect(preview.html.contains("1234"))
    }

    @Test(arguments: ["event.ics", "person.VCF", "person.vcard"])
    func `Both interchange formats use the record viewer by name`(name: String) {
        #expect(FileFormat.detect(name: name) == .records)
        #expect(FileFormat.detect(head: Data("%PDF-1.7".utf8), name: name) == .pdf)
    }
}
