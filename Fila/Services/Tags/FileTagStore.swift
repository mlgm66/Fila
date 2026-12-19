import FilaClient
import FilaFileOps
import FilaLog
import FilaProtocol
import Foundation
import UIKit

extension Notification.Name {
    static let filaFileTagsChanged = Notification.Name("com.mlgm.fila.fileTags")
}

struct FileTagDefinition: Identifiable, Equatable, Codable {
    var id = UUID()
    var value: FileTagValue
}

@MainActor
final class FileTagStore: NSObject {
    static let shared = FileTagStore()

    struct Failure: LocalizedError {
        let path: String
        let reason: String
        var errorDescription: String? { reason }
    }

    struct Change {
        let tagID: UUID?
        let value: FileTagValue
        let adds: Bool
    }

    struct Impact {
        let itemCount: Int
        let unavailableCount: Int
        let targets: Set<IndexedTagItem.Identity>
    }

    private struct Operation: Codable {
        let identity: UUID
        let original: FileTagDefinition
        let replacement: FileTagValue?
        var pending: [IndexedTagItem]
        var completed: Set<IndexedTagItem.Identity> = []
    }

    private struct Catalogue: Codable {
        var definitions: [FileTagDefinition]
        var suppressed: Set<String> = []
        var operations: [UUID: Operation] = [:]
    }

    private let session = FileSession.shared
    private lazy var inboxPath = BackendComposition.host.inboxDirectory
    private var index: FileTagIndex?
    private var catalogue = Catalogue(definitions: [])
    private var items: [String: IndexedTagItem] = [:]
    private var resolvedDirectories: [String: String] = [:]
    private var directoryScans: [String: Task<Void, Never>] = [:]
    private var initialScan: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var editingItems: Set<IndexedTagItem.Identity> = []
    private var waiters: [IndexedTagItem.Identity: [CheckedContinuation<Void, Never>]] = [:]
    private var editingTags: Set<UUID> = []
    private var initialScanComplete = false
    private var pendingReads: [String: IndexedTagItem.Identity] = [:]

    var definitions: [FileTagDefinition] { catalogue.definitions }
    var isIndexing: Bool { initialScan != nil }
    var hasCompleteInitialIndex: Bool { initialScanComplete }

    func isUpdating(_ id: UUID) -> Bool { editingTags.contains(id) }

    func pendingOperationID(for id: UUID) -> UUID? { catalogue.operations[id]?.identity }

    private override init() {
        super.init()
        do {
            let support = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true,
            )
            let database = try FileTagIndex(at: support.appendingPathComponent("FileTags.sqlite"))
            index = database
            items = try database.readItems()
            if let existing = try database.state("catalogue", as: Catalogue.self) {
                catalogue = existing
            } else {
                let defaults: [(String, FileTagColor)] = [
                    (String(localized: "Red"), .red), (String(localized: "Orange"), .orange),
                    (String(localized: "Yellow"), .yellow), (String(localized: "Green"), .green),
                    (String(localized: "Blue"), .blue), (String(localized: "Purple"), .purple),
                    (String(localized: "Gray"), .gray),
                ]
                try save(Catalogue(definitions: defaults.map {
                    FileTagDefinition(value: FileTagValue(name: $0.0, color: $0.1))
                }))
            }
            initialScanComplete = try database.state("documentsScanned", as: Bool.self) == true
            pendingReads = try database.state("pendingReads", as: [String: IndexedTagItem.Identity].self) ?? [:]
        } catch {
            FilaLog.error("file tags: \(error)")
        }
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(filesChanged(_:)), name: .filaJobFinished, object: nil)
    }

    func activate() {
        guard !initialScanComplete, initialScan == nil, index != nil else { return }
        initialScan = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            defer {
                initialScan = nil
                announce()
            }
            _ = await session.ready()
            let path = session.local.documentsPath
            if await scan(path, recursively: true) {
                do {
                    try index?.saveState(true, named: "documentsScanned")
                    initialScanComplete = true
                } catch {
                    FilaLog.error("file tags: \(error)")
                }
            }
        }
    }

    func values(at path: String) -> [FileTagValue] {
        let parent = normalize(FilaPath.directory(of: path))
        let resolved = resolvedDirectories[parent].map { FilaPath.join($0, FilaPath.name(of: path)) } ?? path
        let actual = items[key(for: resolved)]?.values ?? []
        let order = Dictionary(uniqueKeysWithValues: definitions.enumerated().map {
            (FileTagValue.key(for: $0.element.value.name), $0.offset)
        })
        return actual.enumerated().sorted {
            let first = order[FileTagValue.key(for: $0.element.name)] ?? .max
            let second = order[FileTagValue.key(for: $1.element.name)] ?? .max
            return first == second ? $0.offset < $1.offset : first < second
        }.map(\.element)
    }

    func definition(_ id: UUID) -> FileTagDefinition? {
        definitions.first(where: { $0.id == id })
    }

    func unfinished(_ id: UUID) -> [IndexedTagItem] {
        catalogue.operations[id]?.pending ?? []
    }

    func contains(_ item: IndexedTagItem, tag: FileTagDefinition) -> Bool {
        let expected = [tag.value, catalogue.operations[tag.id]?.original.value].compactMap(\.self)
        return item.values.contains { value in expected.contains { matches(value, $0) } }
    }

    func results(_ id: UUID) -> [IndexedTagItem] {
        guard let tag = definition(id) else { return [] }
        var seen = Set<IndexedTagItem.Identity>()
        return items.values
            .filter { !$0.trashed && contains($0, tag: tag) }
            .sorted { $0.path < $1.path }
            .filter { seen.insert($0.identity).inserted }
    }

    func path(of item: IndexedTagItem) -> String {
        absolutePath(for: item.path)
    }

    private func absolutePath(for key: String) -> String {
        if key.hasPrefix("documents:") {
            return session.local.documentsPath + key.dropFirst("documents:".count)
        }
        return String(key.dropFirst("local:".count))
    }

    func supports(_ path: String, kind: FileKind) -> Bool {
        guard kind == .directory || kind == .regular else { return false }
        return !FileActions.isTrashDestination(path) && !isInInbox(path)
    }

    func inspect(_ path: String) async throws -> IndexedTagItem {
        let (item, _, _) = try await read(path)
        try update(item, readAt: path)
        announce()
        return item
    }

    func currentSelection(for item: IndexedTagItem) -> IndexedTagItem {
        guard index != nil else { return item }
        if let current = items[item.path] {
            return current.identity == item.identity ? current : item
        }
        var untagged = item
        untagged.values = []
        return untagged
    }

    func edit(_ item: IndexedTagItem, changes: [Change]) async throws {
        let target = path(of: item)
        guard changes.allSatisfy({ change in
            guard let id = change.tagID else { return !change.adds }
            return definition(id)?.value == change.value && catalogue.operations[id] == nil
        }) else { throw problem(target, String(localized: "A Tag Changed. Review Your Selection.")) }
        _ = try await mutate(at: target, identity: item.identity) { metadata in
            for change in changes {
                if change.adds {
                    let key = FileTagValue.key(for: change.value.name)
                    if metadata.values.contains(where: { FileTagValue.key(for: $0.name) == key && !matches($0, change.value) }) {
                        throw problem(target, String(localized: "This Item Already Has a Tag With This Name"))
                    }
                    metadata.insert(change.value)
                } else {
                    for actual in metadata.values where matches(actual, change.value) {
                        metadata.replace(actual, with: nil)
                    }
                }
            }
        }
    }

    func validate(_ name: String, editing id: UUID? = nil, draft: [FileTagDefinition] = []) -> String? {
        guard let cleaned = FileTagValue.validName(name) else { return nil }
        let key = FileTagValue.key(for: cleaned)
        guard !(definitions + draft).contains(where: {
            $0.id != id && FileTagValue.key(for: $0.value.name) == key
        }), !catalogue.operations.values.contains(where: {
            $0.original.id != id && FileTagValue.key(for: $0.original.value.name) == key
        }) else { return nil }
        return cleaned
    }

    func knownItemCount(for name: String) -> Int {
        let key = FileTagValue.key(for: name)
        return Set(items.values.filter { item in
            item.values.contains { FileTagValue.key(for: $0.name) == key }
        }.map(\.identity)).count
    }

    func create(_ tags: [FileTagDefinition]) throws {
        var next = catalogue
        for tag in tags {
            guard let name = validate(tag.value.name, draft: next.definitions.filter { current in
                !definitions.contains(where: { $0.id == current.id })
            }), name == tag.value.name else {
                throw problem(tag.value.name, String(localized: "Enter a Unique Tag Name"))
            }
            next.suppressed.remove(FileTagValue.key(for: name))
            next.definitions.insert(tag, at: 0)
        }
        try save(next)
        announce()
    }

    func move(_ id: UUID, relativeTo target: UUID) throws {
        var next = catalogue
        guard id != target, let source = next.definitions.firstIndex(where: { $0.id == id }),
              let destination = next.definitions.firstIndex(where: { $0.id == target }) else { return }
        next.definitions.insert(next.definitions.remove(at: source), at: destination)
        try save(next)
        announce()
    }

    func impact(_ id: UUID) async throws -> Impact {
        activate()
        await initialScan?.value
        guard initialScanComplete else {
            throw problem(session.local.documentsPath, String(localized: "Some Locations Couldn’t Be Checked for Tags"))
        }
        guard let tag = definition(id) else { throw problem("", String(localized: "This Tag Was Removed")) }
        let references = items.values.filter { contains($0, tag: tag) }
        await revalidate(references)
        return impact(for: tag)
    }

    func impact(for tag: FileTagDefinition) -> Impact {
        let references = items.values.filter { contains($0, tag: tag) }
        let all = Set(references.map(\.identity))
        let available = Set(references.filter { !$0.unavailable }.map(\.identity))
        return Impact(itemCount: all.count, unavailableCount: all.subtracting(available).count, targets: all)
    }

    func perform(
        _ id: UUID, operationID: UUID, replacement: FileTagValue?, confirmed: Impact?,
        progress: (JobProgress) -> Void,
    ) async throws -> [IndexedTagItem] {
        guard editingTags.insert(id).inserted else { return unfinished(id) }
        defer {
            editingTags.remove(id)
            announce()
        }
        guard let original = definition(id) else { return [] }
        var next = catalogue
        if next.operations[id] == nil {
            let impact = try await impact(id)
            if let confirmed, !impact.targets.isSubset(of: confirmed.targets) {
                throw problem(original.value.name, String(localized: "Tagged Items Changed. Review Before Continuing."))
            }
            if let replacement {
                guard validate(replacement.name, editing: id) != nil else {
                    throw problem(replacement.name, String(localized: "Enter a Unique Tag Name"))
                }
                if replacement == original.value { return [] }
            }
            let references = items.values.filter { contains($0, tag: original) }
            next = catalogue
            next.operations[id] = Operation(identity: operationID, original: original, replacement: replacement, pending: references)
            if let replacement, let position = next.definitions.firstIndex(where: { $0.id == id }) {
                next.definitions[position].value = replacement
            }
            try save(next)
            announce()
        }
        guard let operation = catalogue.operations[id] else { return [] }
        let remaining = Set(operation.pending.map(\.identity))
        let total = operation.completed.count + remaining.count
        for identity in remaining {
            if Task.isCancelled { break }
            guard let current = catalogue.operations[id] else { break }
            let known = items.values.filter { $0.identity == identity }
            let candidates = (known + current.pending.filter { $0.identity == identity })
                .sorted { $0.unavailable && !$1.unavailable ? false : $0.path < $1.path }
            var changed = false
            var allGone = true
            for candidate in candidates {
                progress(JobProgress(bytesDone: 0, bytesTotal: 0, itemsDone: Int64(current.completed.count),
                                     itemsTotal: Int64(total), currentPath: path(of: candidate)))
                do {
                    let key = FileTagValue.key(for: current.original.value.name)
                    let values = try await mutate(at: path(of: candidate), identity: identity) { metadata in
                        for value in metadata.values where matches(value, current.original.value) {
                            if let replacement = current.replacement,
                               FileTagValue.key(for: replacement.name) != key,
                               metadata.values.contains(where: { FileTagValue.key(for: $0.name) == FileTagValue.key(for: replacement.name) }) {
                                throw self.problem(self.path(of: candidate), String(localized: "This Item Already Has a Tag With This Name"))
                            }
                            let destination = current.replacement.map {
                                FileTagValue(name: $0.name, color: $0.color == current.original.value.color ? value.color : $0.color)
                            }
                            metadata.replace(value, with: destination)
                        }
                    }
                    for alias in known where alias.path != candidate.path {
                        var updated = alias
                        updated.values = values
                        try update(updated)
                    }
                    changed = true
                    break
                } catch let failure as FilaFailure where failure.systemError == ENOENT || failure.systemError == ESTALE {
                    if await parentIsOnVolume(path(of: candidate), identity: identity) {
                        if items[candidate.path]?.identity == identity { try remove(candidate.path) }
                    } else {
                        allGone = false
                    }
                } catch {
                    allGone = false
                    FilaLog.warning("file tag update: \(error)")
                }
            }
            if changed || allGone, var latest = catalogue.operations[id] {
                latest.pending.removeAll { $0.identity == identity }
                latest.completed.insert(identity)
                var updated = catalogue
                updated.operations[id] = latest
                try save(updated)
            }
        }
        guard let current = catalogue.operations[id], current.pending.isEmpty else { return unfinished(id) }
        next = catalogue
        next.operations[id] = nil
        if let replacement = current.replacement {
            if FileTagValue.key(for: replacement.name) != FileTagValue.key(for: current.original.value.name) {
                next.suppressed.insert(FileTagValue.key(for: current.original.value.name))
            }
        } else {
            next.suppressed.insert(FileTagValue.key(for: current.original.value.name))
            next.definitions.removeAll { $0.id == id }
        }
        try save(next)
        return []
    }

    func scanDirectory(_ path: String, recursively: Bool = false) {
        activate()
        guard directoryScans[path] == nil, !FileActions.isTrashDestination(path), !isInInbox(path) else { return }
        directoryScans[path] = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            _ = await scan(path, recursively: recursively)
            directoryScans[path] = nil
        }
    }

    func scanDeliveredItem(_ path: String) {
        Task { [weak self] in
            guard let self else { return }
            if let result = try? await inspect(path), result.folder { scanDirectory(path, recursively: true) }
        }
    }

    @objc func refresh() {
        activate()
        guard refreshTask == nil else { return }
        refreshTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            await reconcileWrites()
            await revalidate(Array(items.values))
            refreshTask = nil
        }
    }

    @objc private func filesChanged(_ notification: Notification) {
        for path in (notification.object as? [String]) ?? [] {
            scanDirectory(path)
        }
        refresh()
    }

    func indexedItems(under path: String) -> [IndexedTagItem] {
        let root = key(for: path)
        return items.values.filter { $0.path == root || $0.path.hasPrefix(root + "/") }
    }

    func relocated(from original: String, to destination: String, items affected: [IndexedTagItem]? = nil) {
        let affected = affected ?? indexedItems(under: original)
        guard !affected.isEmpty else { return }
        let sourceKey = key(for: original)
        Task { [weak self] in
            guard let self else { return }
            for item in affected {
                let source = path(of: item)
                let moved = destination + item.path.dropFirst(sourceKey.count)
                let remaining = try? await read(source).0
                if remaining?.identity == item.identity { continue }
                if let (new, _, _) = try? await read(moved) {
                    do {
                        try update(new)
                        if item.path != new.path, items[item.path]?.identity == item.identity {
                            try remove(item.path)
                        }
                    } catch { FilaLog.warning("tag index relocate: \(error)") }
                }
            }
            announce()
        }
    }

    private func scan(_ directory: String, recursively: Bool) async -> Bool {
        var pending = [directory]
        var complete = true
        while let current = pending.popLast() {
            let isTrash = FileActions.isTrashDestination(current)
            var found = Set<String>()
            do {
                let directoryPath = FilaPath.join(current, ".")
                let resolved = try await session.perform(retryOnDisconnect: true) { try await $0.details(of: directoryPath).path }
                rememberDirectory(current, resolved: resolved)
                for try await page in DirectoryReader.pages(in: resolved, session: session) {
                    try Task.checkCancellation()
                    for node in page {
                        let path = FilaPath.join(current, node.name)
                        let taggableKind = node.kind == .directory || node.kind == .regular
                        guard taggableKind, supports(path, kind: node.kind) || isTrash else { continue }
                        let actualPath = FilaPath.join(resolved, node.name)
                        let itemKey = key(for: actualPath)
                        found.insert(itemKey)
                        let previous = items[itemKey]
                        do {
                            let raw = try await readAttribute(actualPath)
                            if raw != nil || previous != nil || items[key(for: path)] != nil {
                                let (item, _, _) = try await read(actualPath, knownNode: node)
                                if items[itemKey] == previous, !editingItems.contains(item.identity) {
                                    try update(item, readAt: path)
                                }
                            }
                        } catch {
                            complete = false
                            if var item = previous, items[itemKey] == item, !item.unavailable, !editingItems.contains(item.identity) {
                                item.unavailable = true
                                try update(item)
                            }
                        }
                        if recursively && node.kind == .directory { pending.append(path) }
                    }
                    announce()
                    await Task.yield()
                }
                let missing = items.values.filter {
                    normalize(FilaPath.directory(of: path(of: $0))) == normalize(resolved) && !found.contains($0.path)
                }
                if !missing.isEmpty { await revalidate(missing) }
            } catch {
                if Task.isCancelled { return false }
                complete = false
            }
        }
        return complete
    }

    private func revalidate(_ references: [IndexedTagItem]) async {
        for item in references {
            if Task.isCancelled { break }
            guard items[item.path] == item, !editingItems.contains(item.identity) else { continue }
            let path = path(of: item)
            do {
                let (actual, _, _) = try await read(path)
                guard items[item.path] == item, !editingItems.contains(actual.identity) else { continue }
                try update(actual, readAt: path)
            } catch let error as FilaFailure {
                var unavailable = item
                unavailable.unavailable = true
                let isMissing = error.systemError == ENOENT ? await parentIsOnVolume(path, identity: item.identity) : false
                guard items[item.path] == item, !editingItems.contains(item.identity) else { continue }
                if isMissing {
                    try? remove(item.path)
                } else {
                    try? update(unavailable)
                }
            } catch {
                guard items[item.path] == item, !editingItems.contains(item.identity) else { continue }
                var unavailable = item
                unavailable.unavailable = true
                try? update(unavailable)
            }
        }
        announce()
    }

    private func parentIsOnVolume(_ path: String, identity: IndexedTagItem.Identity) async -> Bool {
        var parent = FilaPath.directory(of: path)
        while true {
            let candidate = parent
            if let volume = try? await session.perform({ try await $0.volumeInfo(for: candidate) }) {
                return volume.deviceIdentifier == identity.volume
            }
            guard parent != "/" else { return false }
            parent = FilaPath.directory(of: parent)
        }
    }

    private func read(_ path: String, knownNode: FileNode? = nil) async throws -> (IndexedTagItem, LocalFileTags, Data?) {
        let actualPath: String
        let node: FileNode
        if let knownNode {
            actualPath = path
            node = knownNode
        } else {
            let details = try await session.perform(retryOnDisconnect: true) { try await $0.details(of: path) }
            actualPath = details.path
            node = details.node
        }
        guard node.kind == .directory || node.kind == .regular else {
            throw FilaFailure(errno: EINVAL, path: path)
        }
        rememberDirectory(FilaPath.directory(of: path), resolved: FilaPath.directory(of: actualPath))
        let volume = try await session.perform { try await $0.volumeInfo(for: actualPath) }.deviceIdentifier
        let data = try await readAttribute(actualPath)
        let metadata = try LocalFileTags(data: data)
        let item = IndexedTagItem(
            path: key(for: actualPath), identity: .init(volume: volume, node: node), name: node.name,
            folder: node.kind == .directory, modified: node.modified, byteCount: node.size,
            values: metadata.values, trashed: FileActions.isTrashDestination(actualPath),
        )
        return (item, metadata, data)
    }

    private func readAttribute(_ path: String) async throws -> Data? {
        do {
            return try await session.perform(retryOnDisconnect: true) { try await $0.extendedAttribute(LocalFileTags.attribute, at: path) }
        } catch let error as FilaFailure where error.systemError == ENOATTR {
            return nil
        }
    }

    private func reconcileWrites() async {
        for (key, identity) in pendingReads where !editingItems.contains(identity) {
            let path = absolutePath(for: key)
            do {
                let (item, _, _) = try await read(path)
                guard pendingReads[key] == identity, !editingItems.contains(identity) else { continue }
                try update(item, readAt: path)
                try recordReview(key, nil)
            } catch let failure as FilaFailure where failure.systemError == ENOENT {
                if await parentIsOnVolume(path, identity: identity) {
                    try? remove(key)
                    try? recordReview(key, nil)
                }
            } catch {
                FilaLog.warning("tag write review: \(error)")
            }
        }
    }

    private func recordReview(_ key: String, _ identity: IndexedTagItem.Identity?) throws {
        guard let index else { throw problem(key, String(localized: "Couldn’t Save File Tags")) }
        var next = pendingReads
        next[key] = identity
        try index.saveState(next, named: "pendingReads")
        pendingReads = next
    }

    private func mutate(
        at path: String, identity: IndexedTagItem.Identity,
        applying transform: (inout LocalFileTags) throws -> Void,
    ) async throws -> [FileTagValue] {
        await acquire(identity)
        defer { release(identity) }
        try Task.checkCancellation()
        for _ in 0 ..< 3 {
            let (item, tags, before) = try await read(path)
            guard item.identity == identity else { throw FilaFailure(errno: ESTALE, path: path) }
            var edited = tags
            try transform(&edited)
            if edited.values == tags.values {
                try update(item, readAt: path)
                if pendingReads[item.path] != nil { try recordReview(item.path, nil) }
                announce()
                return item.values
            }
            let after = try edited.encoded()
            let expectation = FileTagWriteExpectation(
                device: identity.volume, inode: identity.inode, creation: identity.creation, data: before,
            )
            if pendingReads[item.path] != identity { try recordReview(item.path, identity) }
            do {
                try await session.perform { link in
                    try await link.setAttributes(
                        .init(extendedAttribute: (LocalFileTags.attribute, after), tagExpectation: expectation), at: path,
                    )
                }
            } catch let failure as FilaFailure where [EBUSY, ENOATTR, EEXIST].contains(failure.systemError) {
                continue
            }
            let (saved, _, bytes) = try await read(path)
            guard saved.identity == identity, bytes == after else { continue }
            try update(saved, readAt: path)
            try recordReview(saved.path, nil)
            announce()
            return saved.values
        }
        throw FilaFailure(errno: EBUSY, path: path)
    }

    private func acquire(_ identity: IndexedTagItem.Identity) async {
        guard !editingItems.insert(identity).inserted else { return }
        await withCheckedContinuation { waiters[identity, default: []].append($0) }
    }

    private func release(_ identity: IndexedTagItem.Identity) {
        if let next = waiters[identity]?.first {
            waiters[identity]?.removeFirst()
            if waiters[identity]?.isEmpty == true { waiters[identity] = nil }
            next.resume()
        } else {
            editingItems.remove(identity)
        }
    }

    private func save(_ next: Catalogue) throws {
        guard let index else { throw problem("", String(localized: "Couldn’t Save File Tags")) }
        try index.saveState(next, named: "catalogue")
        catalogue = next
    }

    private func update(_ item: IndexedTagItem, readAt path: String) throws {
        try update(item)
        let requested = key(for: path)
        if requested != item.path { try remove(requested) }
    }

    private func update(_ item: IndexedTagItem) throws {
        if item.values.isEmpty {
            try remove(item.path)
            return
        }
        guard item != items[item.path], let index else { return }
        try index.save(item)
        items[item.path] = item
        let known = Set(definitions.map { FileTagValue.key(for: $0.value.name) })
        let retired = Set(catalogue.operations.values.map { FileTagValue.key(for: $0.original.value.name) })
        var unique = known.union(catalogue.suppressed).union(retired)
        let discovered = item.values.filter { unique.insert(FileTagValue.key(for: $0.name)).inserted }
        if !discovered.isEmpty {
            try create(discovered.map { FileTagDefinition(value: $0) })
        }
    }

    private func remove(_ path: String) throws {
        guard items[path] != nil else { return }
        try index?.remove(path)
        items[path] = nil
    }

    private func key(for path: String) -> String {
        let path = normalize(path)
        let documents = normalize(session.local.documentsPath)
        if isInside(path, root: documents) {
            return "documents:" + path.dropFirst(documents.count)
        }
        return "local:" + path
    }

    private func normalize(_ path: String) -> String {
        path.hasPrefix("/private/var/") ? String(path.dropFirst("/private".count)) : path
    }

    private func rememberDirectory(_ path: String, resolved: String) {
        let source = normalize(path)
        let actual = normalize(resolved)
        resolvedDirectories[source] = source == actual ? nil : actual
    }

    private func isInside(_ path: String, root: String) -> Bool {
        path == root || FilaGuard.isAncestor(root, of: path)
    }

    private func isInInbox(_ path: String) -> Bool {
        let appInbox = NSHomeDirectory() + "/Documents/Inbox"
        if isInside(normalize(path), root: normalize(appInbox)) { return true }
        guard let inbox = inboxPath else { return false }
        return isInside(normalize(path), root: normalize(inbox))
    }

    private func problem(_ path: String, _ reason: String) -> Failure {
        Failure(path: path, reason: reason)
    }

    private func matches(_ lhs: FileTagValue, _ rhs: FileTagValue) -> Bool {
        lhs.color == rhs.color && FileTagValue.key(for: lhs.name) == FileTagValue.key(for: rhs.name)
    }

    private func announce() {
        NotificationCenter.default.post(name: .filaFileTagsChanged, object: self)
    }
}
