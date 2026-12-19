import Foundation

struct PropertyListOutline {
    typealias Path = [PropertyListStep]

    struct Row {
        let path: Path
        let label: String
        let value: PropertyListValue
        let context: String?
        let depth: Int
    }

    static let indentLimit = 3
    static var rootLabel: String { String(localized: "Root Object") }
    private let includesRoot: Bool
    private(set) var expanded: Set<Path>

    init(includesRoot: Bool) {
        self.includesRoot = includesRoot
        expanded = includesRoot ? [[]] : []
    }

    mutating func toggle(_ path: Path) {
        if expanded.remove(path) == nil {
            expanded.insert(path)
        }
    }

    mutating func expand(_ path: Path) {
        expanded.insert(path)
    }

    mutating func collapseBranch(_ path: Path) {
        expanded = expanded.filter { !$0.starts(with: path) }
    }

    mutating func rename(_ path: Path, to key: String) {
        let replacement = Array(path.dropLast()) + [.key(key)]
        expanded = Set(expanded.map { candidate in
            candidate.starts(with: path) ? replacement + candidate.dropFirst(path.count) : candidate
        })
    }

    mutating func remove(_ path: Path) {
        expanded = Set(expanded.compactMap { candidate in
            if candidate.starts(with: path) { return nil }
            let depth = path.count - 1
            guard let step = path.last, case let .index(removed) = step,
                  candidate.count > depth, candidate.starts(with: path.prefix(depth)),
                  case let .index(index) = candidate[depth], index > removed
            else { return candidate }

            var shifted = candidate
            shifted[depth] = .index(index - 1)
            return shifted
        })
    }

    static func label(for step: PropertyListStep) -> String {
        switch step {
        case let .key(key): key
        case let .index(index): String(localized: "Item \(index)")
        }
    }

    func rows(for root: PropertyListValue) -> [Row] {
        var rows: [Row] = []
        if includesRoot {
            rows.append(Row(path: [], label: Self.rootLabel, value: root, context: nil, depth: 0))
        } else if !root.isContainer {
            return [Row(path: [], label: String(localized: "Value"), value: root, context: nil, depth: 0)]
        }
        if root.isContainer, !includesRoot || expanded.contains([]) {
            append(root, at: [], to: &rows)
        }
        return rows
    }

    private func append(_ container: PropertyListValue, at path: Path, to rows: inout [Row]) {
        let depth = path.count + (includesRoot ? 1 : 0)
        let depthCapped = depth > Self.indentLimit
        var showsContext = depthCapped
        let context = showsContext ? path.suffix(2).map(Self.label).joined(separator: " › ") : nil
        func appendChild(_ step: PropertyListStep, _ value: PropertyListValue) {
            let child = path + [step]
            rows.append(Row(path: child, label: Self.label(for: step), value: value, context: showsContext ? context : nil, depth: depth))
            let open = value.isContainer && expanded.contains(child)
            if open {
                append(value, at: child, to: &rows)
            }
            showsContext = depthCapped && open && value.childCount > 0
        }

        switch container {
        case let .dictionary(pairs):
            for pair in pairs {
                appendChild(.key(pair.key), pair.value)
            }
        case let .array(items):
            for (index, item) in items.enumerated() {
                appendChild(.index(index), item)
            }
        default:
            break
        }
    }
}
