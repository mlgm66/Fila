import Foundation

enum CalendarPreview {
    private struct Line {
        let name: Substring
        let parameters: Substring
        let value: Substring

        init?(_ line: Substring) {
            var quoted = false
            guard let separator = line.firstIndex(where: { character in
                if character == "\"" { quoted.toggle() }
                return character == ":" && !quoted
            }) else { return nil }
            value = line[line.index(after: separator)...]
            let parts = line[..<separator].split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
            name = parts[0]
            parameters = parts.count == 2 ? parts[1] : ""
        }

        var text: String {
            var decoded = String()
            var escaped = false
            for character in value {
                if escaped {
                    decoded.append(character == "n" || character == "N" ? "\n" : character)
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else {
                    decoded.append(character)
                }
            }
            if escaped { decoded.append("\\") }
            return decoded
        }

        var zoneIdentifier: String? {
            parameters.split(separator: ";").first { $0.uppercased().hasPrefix("TZID=") }
                .map { String($0.dropFirst(5)).trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
        }
    }

    static func render(_ source: String) throws -> (html: String, truncated: Bool) {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n ", with: "")
            .replacingOccurrences(of: "\n\t", with: "")
            .split(separator: "\n")
        var components: [String] = []
        var event: [String: Line] = [:]
        var records: [String] = []
        let limit = 200
        for raw in lines {
            guard let line = Line(raw) else { continue }
            let name = line.name.uppercased()
            switch name {
            case "BEGIN":
                guard components.count < 32 else {
                    throw FormatFailure.damaged(.unreadableContents)
                }
                components.append(line.value.uppercased())
                if components == ["VCALENDAR", "VEVENT"] { event.removeAll(keepingCapacity: true) }
            case "END":
                guard components.last == line.value.uppercased() else {
                    throw FormatFailure.damaged(.unreadableContents)
                }
                if components == ["VCALENDAR", "VEVENT"] {
                    let record = renderEvent(event)
                    if !record.isEmpty {
                        if records.count == limit { return (PreviewHTML.document(body: records.joined()), true) }
                        records.append(record)
                    }
                }
                components.removeLast()
            case "SUMMARY", "DTSTART", "DTEND", "LOCATION", "DESCRIPTION":
                if components == ["VCALENDAR", "VEVENT"], event[name] == nil {
                    event[name] = line
                }
            default:
                break
            }
        }
        guard !records.isEmpty, components.isEmpty else {
            throw FormatFailure.damaged(.unreadableContents)
        }
        return (PreviewHTML.document(body: records.joined()), false)
    }

    private static func renderEvent(_ fields: [String: Line]) -> String {
        let title = fields["SUMMARY"]?.text ?? ""
        let start = fields["DTSTART"].map { date($0, exclusiveEnd: false) }
        let end = fields["DTEND"].map { date($0, exclusiveEnd: true) }
        let span = [start, end == start ? nil : end].compactMap { $0 }.joined(separator: " – ")
        let details = [span, fields["LOCATION"]?.text ?? "", fields["DESCRIPTION"]?.text ?? ""]
        guard !title.isEmpty || details.contains(where: { !$0.isEmpty }) else { return "" }
        return PreviewHTML.record(title: title, details: details)
    }

    private static func date(_ line: Line, exclusiveEnd: Bool) -> String {
        let value = String(line.value)
        let allDay = value.utf8.count == 8
        let utc = value.hasSuffix("Z")
        let zone = line.zoneIdentifier.flatMap(TimeZone.init(identifier:))
        let gmt = TimeZone(secondsFromGMT: 0)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = utc || allDay ? gmt : zone ?? gmt
        formatter.dateFormat = allDay ? "yyyyMMdd" : (utc ? "yyyyMMdd'T'HHmmss'Z'" : "yyyyMMdd'T'HHmmss")
        guard var instant = formatter.date(from: value), formatter.string(from: instant) == value else { return value }
        if allDay, exclusiveEnd {
            instant = instant.addingTimeInterval(-86_400)
        }
        let output = DateFormatter()
        output.dateStyle = .medium
        output.timeStyle = allDay ? .none : .short
        if allDay || (!utc && zone == nil) { output.timeZone = gmt }
        let suffix = if let identifier = line.zoneIdentifier, zone == nil, !allDay { " (\(identifier))" } else { "" }
        return output.string(from: instant) + suffix
    }
}
