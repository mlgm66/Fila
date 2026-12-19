import Foundation

enum CSVPreview {
    private enum Field {
        case unquoted, quoted, closed
    }

    static func parse(_ source: String) throws -> (rows: [[String]], truncated: Bool) {
        var rows: [[String]] = []
        var record: [String] = []
        var field: [UInt8] = []
        var state = Field.unquoted
        var skipLineFeed = false
        var cellCount = 0

        func finishField() -> Bool {
            guard cellCount < 20_000 else { return false }
            record.append(String(decoding: field, as: UTF8.self))
            field.removeAll(keepingCapacity: true)
            state = .unquoted
            cellCount += 1
            return true
        }

        func finishRecord() -> Bool {
            guard rows.count < 501, finishField() else { return false }
            rows.append(record)
            record.removeAll(keepingCapacity: true)
            return true
        }

        for (index, byte) in source.utf8.enumerated() {
            if index % 4096 == 0 { try Task.checkCancellation() }
            if skipLineFeed {
                skipLineFeed = false
                if byte == 10 { continue }
            }
            if state == .quoted {
                if byte == 34 { state = .closed } else { field.append(byte) }
                continue
            }
            switch byte {
            case 34 where state == .closed:
                field.append(byte)
                state = .quoted
            case 34 where field.isEmpty:
                state = .quoted
            case 44:
                guard finishField() else { return (rows, true) }
            case 10, 13:
                guard finishRecord() else { return (rows, true) }
                skipLineFeed = byte == 13
            case 34:
                throw FormatFailure.damaged(.diagnostic("CSV"))
            default:
                guard state != .closed else { throw FormatFailure.damaged(.diagnostic("CSV")) }
                field.append(byte)
            }
        }
        guard state != .quoted else { throw FormatFailure.damaged(.diagnostic("CSV")) }
        if !record.isEmpty || !field.isEmpty || state == .closed {
            guard finishRecord() else { return (rows, true) }
        }
        return (rows, false)
    }
}
