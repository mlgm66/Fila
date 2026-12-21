import FilaClient
import FilaLog
import FilaProtocol
import Foundation
import AlertController
import UIKit

extension Notification.Name {
    /// Something the sidebar renders changed: favorites, recents, tabs, or the
    /// operation list. One notification for all of them because the sidebar
    /// rebuilds its whole snapshot anyway.
    static let filaOperationsChanged = Notification.Name("wiki.qaq.fila.sidebar")

    /// An operation finished. The notification's object is the `[String]` of
    /// directories it touched; a browser showing one of them reloads.
    ///
    /// The name says "job" for the browsers that already listen to it. It now
    /// fires for renames and creations too, which is why they no longer need to
    /// reload by hand.
    static let filaJobFinished = Notification.Name("wiki.qaq.fila.job.finished")
}

/// Every filesystem change the user asked for, in one list.
///
/// Three shapes go in and one comes out. A **daemon job** — copy, move, delete,
/// trash — reports over `LocalFileAccess.jobEvents` and stops over XPC. A **single
/// round trip** — rename, create, setAttributes, replaceItem — has no progress
/// and is over before a bar could be read. **Work the app runs itself** —
/// compressing to a zip, extracting one — reports from its own callback and
/// stops by dropping its task. Nothing above this class is allowed to care
/// which of the three it was looking at.
///
/// `announce(_:)` owns ordinary operation feedback. A caller that needs its own
/// recovery choices awaits a silent operation and presents that result once.
@MainActor
final class OperationCenter: ObservableObject {
    /// Running first, then what recently finished, newest first.
    @Published private(set) var operations: [Operation] = []

    var runningCount: Int {
        operations.lazy.filter(\.isRunning).count
    }

    /// Internal, not private: `OperationCenter+PutBack.swift` is a sibling file.
    unowned let session: FileSession

    private let jobs = JobTracker()
    private struct Breadcrumb: Codable {
        let id: UUID
        let kind: String
        let title: String
        let subtitle: String
        let taskID: UUID?
    }

    private var daemonTasks: [UUID: Breadcrumb] = [:]
    private var backgroundTime: UIBackgroundTaskIdentifier = .invalid
    private var childJobs: [UUID: LocalJobID] = [:]

    private final class PendingConflict {
        let prompt: FileDelivery.Conflict
        let completion: CheckedContinuation<FileDelivery.ConflictChoice?, Never>
        weak var alert: AlertViewController?
        var isPresenting = false
        var hasNotified = false

        init(prompt: FileDelivery.Conflict, completion: CheckedContinuation<FileDelivery.ConflictChoice?, Never>) {
            self.prompt = prompt
            self.completion = completion
        }
    }
    private var pendingConflicts: [UUID: PendingConflict] = [:]
    private var minimizedOperations: Set<UUID> = []

    /// How many finished rows the list keeps. It is a receipt, not a history.
    private static let finishedLimit = 20
    private static let breadcrumbKey = "wiki.qaq.fila.operations.inflight"

    init(session: FileSession) {
        self.session = session
        restoreOperations()
        Task { [weak self] in
            for await update in session.link.jobEvents {
                self?.jobs.receive(update)
            }
        }
    }

    // MARK: - Daemon jobs

    func copy(_ paths: [String], to destination: String, overwrite: Bool = false) {
        let request = JobRequest(kind: .copy, sources: paths, destination: destination, overwrite: overwrite)
        // No undo: the inverse of a copy is a delete, and a "undo" that removes
        // files is not one.
        begin(request, kind: .copy, subtitle: Self.describe(paths, destination: destination))
    }

    func move(_ paths: [String], to destination: String, overwrite: Bool = false) {
        let request = JobRequest(kind: .move, sources: paths, destination: destination, overwrite: overwrite)
        begin(request, kind: .move, subtitle: Self.describe(paths, destination: destination))
    }

    let removals = RemovalBatch()

    func prepareDelete(
        _ paths: [String], useTrash: Bool, inTrash: Bool, selection: [String: RemovalIdentity]?,
    ) async throws -> (request: JobRequest, canUndo: Bool) {
        var sources: [String] = []
        var items: [RemovalIdentity] = []
        var canUndo = useTrash
        for path in paths {
            try Task.checkCancellation()
            let details = try await session.perform(retryOnDisconnect: true) { try await $0.details(of: path) }
            if let selection, selection[path]?.matchesSelection(details.node) != true {
                throw FilaFailure(errno: ESTALE, path: path)
            }
            sources.append(details.path)
            items.append(RemovalIdentity(details.node))
            if details.node.kind != .directory, details.node.linkCount != 1 { canUndo = false }
        }
        var request = JobRequest(kind: .delete, sources: sources, useTrash: useTrash, trashID: useTrash ? UUID() : nil)
        request.removal = RemovalSnapshot(items: items, inTrash: inTrash)
        return (request, canUndo)
    }

    func awaitRemoval(
        _ request: JobRequest, selection: [String: RemovalIdentity]?, prepared: @escaping (JobRequest) -> Void,
    ) async throws {
        let identity = UUID()
        let kind: Kind = request.kind == .restore ? .restore : (request.useTrash ? .trash : .delete)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            run(
                identity: identity, kind: kind, title: kind.runningTitle, subtitle: Self.describe(request.sources),
                affected: Self.affectedDirectories(for: request), affectedRecentPaths: request.sources,
                feedback: .successOnly,
                whenFinished: { failure in
                    if failure.code == .success { continuation.resume() }
                    else { continuation.resume(throwing: failure) }
                },
            ) { [self] _ in
                if request.kind == .restore {
                    try await putBack(trashed: request.sources, selection: selection, operation: identity)
                } else if request.useTrash {
                    let checked = try await prepareDelete(request.sources, useTrash: true, inTrash: false, selection: selection)
                    prepared(checked.request)
                    try await trash(checked.request, canUndo: checked.canUndo, operation: identity)
                } else {
                    guard request.removal != nil else { throw FilaFailure(code: .invalidRequest) }
                    let outcome = try await awaitChildJob(request, operation: identity)
                    guard outcome.code == .success else { throw outcome }
                }
            }
        }
    }

    private func trash(_ request: JobRequest, canUndo: Bool, operation: UUID) async throws {
        let origins = request.sources
        let tags = FileTagStore.shared
        let tracked = origins.map { ($0, tags.indexedItems(under: $0)) }.filter { !$0.1.isEmpty }
        let outcome = try await awaitChildJob(request, operation: operation)
        if let batch = request.trashID {
            if !tracked.isEmpty { await indexTaggedTrash(tracked, job: batch) }
            if canUndo, outcome.code == .success, let index = operations.firstIndex(where: { $0.id == operation }) {
                operations[index].undo = Undo(title: String(localized: "Put Back")) { [weak self] id in
                    try await self?.putBack(origins, identity: batch, operation: id)
                }
            }
        }
        guard outcome.code == .success else { throw outcome }
    }

    func restored(from source: String, to target: String, operation: UUID) {
        RecentDirectoryCache.shared.invalidate([source, target])
        let parent = (target as NSString).deletingLastPathComponent
        if let index = operations.firstIndex(where: { $0.id == operation }), !operations[index].affected.contains(parent) {
            operations[index].affected.append(parent)
        }
    }

    /// Starts a job and adds its row. Throws only if the daemon refused to
    /// *start* it; everything after that arrives on `jobEvents`.
    ///
    /// Callers that present progress use the returned job identifier to find
    /// the operation they started.
    @discardableResult
    func startJob(
        _ request: JobRequest,
        kind: Kind,
        title: String,
        subtitle: String,
        undo: Undo? = nil,
        feedback: Feedback = .automatic,
        whenFinished: ((FilaFailure) -> Void)? = nil,
    ) async throws -> LocalJobID {
        let identity = UUID()
        return try await startTrackedJob(request, identity: identity, persistent: feedback != .silent) { identifier in
            let operation = Operation(
                id: identity,
                kind: kind,
                title: title,
                subtitle: subtitle,
                logSubject: Self.describeForLog(request.sources, destination: request.destination),
                state: .running(nil),
                affected: Self.affectedDirectories(for: request),
                affectedRecentPaths: Self.affectedRecentPaths(for: request),
                control: .job(identifier),
                undo: undo,
                feedback: feedback,
                whenFinished: whenFinished,
            )
            append(operation)
            return { [weak self, identity = operation.id] event in
                switch event {
                case let .progress(progress):
                    self?.report(identity, progress: progress)
                case let .completed(failure, skipped):
                    self?.finish(identity, failure, skipped: skipped)
                }
            }
        }
    }

    private static func affectedDirectories(for request: JobRequest) -> [String] {
        var directories = request.sources.map { ($0 as NSString).deletingLastPathComponent }
        if let destination = request.destination {
            directories.append(destination)
            directories.append((destination as NSString).deletingLastPathComponent)
        }
        return Array(Set(directories))
    }

    private static func affectedRecentPaths(for request: JobRequest) -> [String] {
        switch request.kind {
        case .delete, .restore:
            return request.sources
        case .move:
            guard let destination = request.destination else { return request.sources }
            return request.sources + request.sources.map {
                (destination as NSString).appendingPathComponent(($0 as NSString).lastPathComponent)
            }
        default:
            return []
        }
    }

    @discardableResult
    private func startTrackedJob(
        _ request: JobRequest, identity: UUID, persistent: Bool, isDelivery: Bool = false,
        register: (LocalJobID) -> JobTracker.Handler,
    ) async throws -> LocalJobID {
        let hello = await session.ready()
        guard persistent, hello.isPrivileged, request.kind.persistsAcrossDisconnect else {
            return try await jobs.start({ try await session.perform { try await $0.startJob(request) } }, register: register)
        }
        let kind: Kind
        switch request.kind {
        case .copy: kind = .copy
        case .move: kind = .move
        case .compress: kind = .compress
        case .extract: kind = .extract
        default: throw FilaFailure(code: .invalidRequest)
        }
        let taskID = UUID()
        var submitted = request
        submitted.taskID = taskID
        submitted.notification = JobNotification(
            operationID: identity, subject: String(localized: "Tasks"), completedTitle: kind.completionTitle,
            failedTitle: String(localized: "Operation Failed"), skippedTitle: String(localized: "Some Items Were Not Extracted"),
            isDelivery: isDelivery,
        )
        daemonTasks[identity] = Breadcrumb(
            id: identity, kind: kind.rawValue, title: kind.runningTitle,
            subtitle: Self.describe(request.sources, destination: request.destination), taskID: taskID,
        )
        writeBreadcrumb()
        do {
            return try await jobs.start({
                try await session.perform { try await $0.startJob(submitted) }
            }, recover: { [self] in
                try await lookup(taskID, kind: kind)
            }, onDisconnect: disconnectHandler(identity), register: register)
        } catch {
            daemonTasks[identity] = nil
            writeBreadcrumb()
            throw error
        }
    }

    /// Starts a job, waits for it, and hands back the daemon's own verdict.
    ///
    /// Used when subsequent work or recovery choices depend on the verdict:
    /// Shortcuts, WebDAV responses, clipboard completion and delete failures.
    ///
    /// `started` receives the job identifier once its row exists, for a caller
    /// that wants to show progress for the job it is waiting on. A job that
    /// finished inside `startJob` has no row left by then; a caller reading it
    /// back gets nothing, which is what a finished job should show.
    func awaitJob(
        _ request: JobRequest,
        kind: Kind,
        subtitle: String,
        undo: Undo? = nil,
        feedback: Feedback = .automatic,
        started: ((LocalJobID) -> Void)? = nil,
    ) async throws -> FilaFailure {
        try await withCheckedThrowingContinuation { continuation in
            Task { @MainActor in
                do {
                    // A job small enough to finish inside `startJob` resumes the
                    // continuation before this call returns, which is exactly
                    // once — the same as every other path out of here.
                    let identifier = try await startJob(
                        request,
                        kind: kind,
                        title: kind.runningTitle,
                        subtitle: subtitle,
                        undo: undo,
                        feedback: feedback,
                    ) { continuation.resume(returning: $0) }
                    started?(identifier)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func begin(
        _ request: JobRequest, kind: Kind, subtitle: String, undo: Undo? = nil,
        whenFinished: ((FilaFailure) -> Void)? = nil,
    ) {
        guard !request.sources.isEmpty else { return }
        let logSubject = Self.describeForLog(request.sources, destination: request.destination)
        Task { [weak self] in
            guard let self else { return }
            do {
                let tags = taggedSources(for: request)
                try await startJob(request, kind: kind, title: kind.runningTitle, subtitle: subtitle, undo: undo) { failure in
                    self.indexDelivery(request, outcome: failure, tagged: tags)
                    whenFinished?(failure)
                }
            } catch {
                record(
                    kind: kind,
                    subtitle: subtitle,
                    logSubject: logSubject,
                    failure: (error as? FilaFailure) ?? FilaFailure(code: .operationFailed),
                )
            }
        }
    }

    // MARK: - Single round trips

    func rename(_ path: String, to destination: String) {
        let directory = (path as NSString).deletingLastPathComponent
        perform(
            kind: .rename,
            subtitle: Self.describe([path], destination: destination),
            affected: [directory, (destination as NSString).deletingLastPathComponent],
            undo: Undo(title: String(localized: "Undo")) { [weak self] _ in
                try await self?.session.perform { try await $0.rename(destination, to: path, exclusive: true) }
                RecentDirectoryCache.shared.invalidate([path, destination])
            },
        ) {
            try await $0.rename(path, to: destination)
            RecentDirectoryCache.shared.invalidate([path, destination])
        }
    }

    func create(_ template: NodeTemplate, at path: String) {
        // No undo: the inverse is a delete, and by the time the offer expires
        // the new file may already hold something.
        perform(
            kind: .create,
            subtitle: (path as NSString).lastPathComponent,
            affected: [(path as NSString).deletingLastPathComponent],
        ) { try await $0.create(template, at: path) }
    }

    /// One request, one reply, no progress. It still gets a row, so that the
    /// failure a toast points at has somewhere to point.
    func perform(
        kind: Kind,
        subtitle: String,
        affected: [String],
        undo: Undo? = nil,
        _ body: @escaping (any LocalFileAccess) async throws -> Void,
    ) {
        run(kind: kind, title: kind.runningTitle, subtitle: subtitle, affected: affected, undo: undo) { [session] _ in
            try await session.perform(body)
        }
    }

    // MARK: - Work the app runs itself

    /// Compressing, extracting, downloading: the work is in the app, so the
    /// progress is too. `body` is handed a reporter to say how far it has got —
    /// the same `JobProgress` a daemon job sends, so the row cannot tell the
    /// two apart and neither can anything reading it.
    ///
    /// Cancelling drops the task, which only bites where `body` cooperates —
    /// see the note on `cancel(_:)`.
    @discardableResult
    func run(
        identity: UUID = UUID(),
        kind: Kind,
        title: String,
        subtitle: String,
        logSubject: String? = nil,
        affected: [String],
        affectedRecentPaths: [String] = [],
        undo: Undo? = nil,
        feedback: Feedback = .automatic,
        whenFinished: ((FilaFailure) -> Void)? = nil,
        isDelivery: Bool = false,
        success: @escaping () -> FilaFailure = { FilaFailure(code: .success) },
        _ body: @escaping (@escaping (JobProgress) -> Void) async throws -> Void,
    ) -> UUID {
        if kind == .tags {
            operations.removeAll { $0.id == identity && !$0.isRunning }
        }
        let operation = Operation(
            id: identity,
            kind: kind,
            title: title,
            subtitle: subtitle,
            logSubject: logSubject,
            state: .running(nil),
            affected: affected,
            affectedRecentPaths: affectedRecentPaths,
            control: nil,
            undo: undo,
            feedback: feedback,
            isDelivery: isDelivery,
            whenFinished: whenFinished,
        )
        append(operation)
        // Safe to attach afterwards: the task body cannot run until this
        // actor-isolated function suspends, which it never does.
        let task = Task { [weak self] in
            do {
                try await body { [weak self] progress in self?.report(identity, progress: progress) }
                self?.finish(identity, success())
            } catch let failure as FilaFailure {
                self?.finish(identity, failure)
            } catch is CancellationError {
                self?.finish(identity, FilaFailure(code: .cancelled))
            } catch {
                self?.finish(identity, FilaFailure(code: .operationFailed))
            }
        }
        if let index = operations.firstIndex(where: { $0.id == identity }) {
            operations[index].control = .task(task)
        }
        return identity
    }

    func awaitDelivery(
        _ request: JobRequest, body: @escaping (UUID) async throws -> FilaFailure,
    ) async throws -> FilaFailure {
        let identity = UUID()
        let kind: Kind = request.kind == .move ? .move : .copy
        var published = FilaFailure(code: .success)
        return try await withCheckedThrowingContinuation { continuation in
            run(
                identity: identity, kind: kind, title: kind.runningTitle,
                subtitle: Self.describe(request.sources, destination: request.destination),
                logSubject: Self.describeForLog(request.sources, destination: request.destination),
                affected: Self.affectedDirectories(for: request), feedback: .silent,
                whenFinished: { failure in
                    if failure.code == .success { continuation.resume(returning: failure) }
                    else { continuation.resume(throwing: failure) }
                },
                isDelivery: true, success: { published },
            ) { _ in
                published = try await body(identity)
            }
        }
    }

    func awaitDeliveryJob(_ request: JobRequest, operation identity: UUID, partOfBatch: Bool = false) async throws -> FilaFailure {
        let tags = taggedSources(for: request)
        let outcome = try await awaitChildJob(request, operation: identity, persistent: !partOfBatch)
        if request.kind == .move {
            RecentDirectoryCache.shared.invalidate(Self.affectedRecentPaths(for: request) + [outcome.path].compactMap { $0 })
        }
        indexDelivery(request, outcome: outcome, tagged: tags)
        return outcome
    }

    func awaitChildJob(_ request: JobRequest, operation identity: UUID, persistent: Bool = false) async throws -> FilaFailure {
        try Task.checkCancellation()
        if let index = operations.firstIndex(where: { $0.id == identity }), operations[index].progress?.isCommitting == true {
            operations[index].state = .running(nil)
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<FilaFailure, Error>) in
                Task { [self] in
                    do {
                        guard !parentIsCancelled(identity) else { throw CancellationError() }
                        try await startTrackedJob(request, identity: identity, persistent: persistent, isDelivery: persistent) { identifier in
                            childJobs[identity] = identifier
                            return { [weak self] event in
                                switch event {
                                case let .progress(progress):
                                    self?.report(identity, progress: progress)
                                case let .completed(failure, _):
                                    if request.needsConflictChoice(failure) {
                                        self?.daemonTasks[identity] = nil
                                        self?.writeBreadcrumb()
                                    }
                                    self?.childJobs[identity] = nil
                                    if failure.systemError == ECONNRESET {
                                        continuation.resume(throwing: failure)
                                    } else {
                                        continuation.resume(returning: failure)
                                    }
                                }
                            }
                        }
                        if parentIsCancelled(identity) {
                            await stopChildJob(identity)
                        }
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in await self?.stopChildJob(identity) }
        }
    }

    private func taggedSources(for request: JobRequest) -> [String: [IndexedTagItem]] {
        guard request.kind == .move else { return [:] }
        return Dictionary(request.sources.map { ($0, FileTagStore.shared.indexedItems(under: $0)) },
                          uniquingKeysWith: { first, _ in first })
    }

    private func indexDelivery(_ request: JobRequest, outcome: FilaFailure, tagged: [String: [IndexedTagItem]]) {
        guard request.kind == .move || request.kind == .copy, let destination = request.destination else { return }
        if outcome.code != .success, outcome.reason == .destinationExists || outcome.reason == .sameLocation || outcome.reason == .sameItem {
            return
        }
        let store = FileTagStore.shared
        for backup in outcome.recoveryPaths {
            store.scanDeliveredItem(backup)
        }
        for source in request.sources {
            let verifiedTarget = outcome.code == .success && request.sources.count == 1 ? outcome.path : nil
            let target = verifiedTarget ?? (destination as NSString).appendingPathComponent((source as NSString).lastPathComponent)
            if request.kind == .move, let items = tagged[source] {
                store.relocated(from: source, to: target, items: items)
            }
            store.scanDeliveredItem(target)
        }
    }

    private func parentIsCancelled(_ identity: UUID) -> Bool {
        guard let operation = operations.first(where: { $0.id == identity }), case let .task(task) = operation.control else { return true }
        return task.isCancelled
    }

    private func stopChildJob(_ identity: UUID) async {
        guard let identifier = childJobs[identity] else { return }
        try? await session.perform { access in
            guard childJobs[identity] == identifier else { return }
            try await access.cancelJob(identifier)
        }
    }

    func waitForConflict(
        _ conflict: FileDelivery.Conflict, operation identity: UUID, from presenter: UIViewController?,
    ) async -> FileDelivery.ConflictChoice? {
        guard !Task.isCancelled, let index = operations.firstIndex(where: { $0.id == identity }) else { return nil }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let pending = PendingConflict(prompt: conflict, completion: continuation)
                pendingConflicts[identity] = pending
                operations[index].state = .waitingForConflict
                if minimizedOperations.contains(identity) || !presentConflict(for: identity, from: presenter) {
                    notifyOfConflict(pending, for: identity)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.answerConflict(for: identity, choice: nil) }
        }
    }

    @discardableResult
    func presentConflict(for identity: UUID, from presenter: UIViewController?) -> Bool {
        guard let pending = pendingConflicts[identity], !pending.isPresenting,
              FileDelivery.Conflict.canPresent(from: presenter) else { return false }
        pending.isPresenting = true
        Task { [weak self, weak presenter] in
            guard let self, pendingConflicts[identity] === pending else { return }
            let choice = await pending.prompt.ask(from: presenter) { pending.alert = $0 }
            guard pendingConflicts[identity] === pending else { return }
            pending.isPresenting = false
            if let choice {
                answerConflict(for: identity, choice: choice)
            } else {
                notifyOfConflict(pending, for: identity)
            }
        }
        return true
    }

    func minimize(_ identity: UUID) {
        guard operations.contains(where: { $0.id == identity && $0.isRunning }) else { return }
        minimizedOperations.insert(identity)
    }

    private func notifyOfConflict(_ conflict: PendingConflict, for id: UUID) {
        guard !conflict.hasNotified else { return }
        conflict.hasNotified = true
        Toast.show(String(localized: "Task Waiting for a Decision")) { [weak self] in
            guard self?.pendingConflicts[id] != nil else { return }
            TransfersViewController.presentAsSheet()
        }
    }

    private func answerConflict(for id: UUID, choice: FileDelivery.ConflictChoice?) {
        guard let pending = pendingConflicts.removeValue(forKey: id) else { return }
        if let index = operations.firstIndex(where: { $0.id == id }) {
            operations[index].state = .running(nil)
        }
        if choice == nil, let alert = pending.alert, !alert.isBeingDismissed { alert.dismiss(animated: true) }
        pending.completion.resume(returning: choice)
    }

    // MARK: - Stopping and putting back

    /// Asks an operation to stop.
    ///
    /// A daemon job stops at its next `copyfile`/`removefile` callback. Work
    /// running in the app stops wherever it checks for cancellation, which for
    /// a body that never checks is when it finishes — the button is honest
    /// about asking, not about arriving.
    func cancel(_ operation: Operation) {
        guard let operation = operations.first(where: { $0.id == operation.id }), operation.isCancellable else { return }
        FilaLog.info("cancel requested · \(operation.kind.rawValue) \(operation.logged)")
        switch operation.control {
        case let .job(identifier):
            Task { [weak self, identity = operation.id] in
                guard let self else { return }
                try? await session.perform { access in
                    guard let current = self.operation(forJob: identifier),
                          current.id == identity, current.isCancellable else { return }
                    try await access.cancelJob(identifier)
                }
            }
        case let .task(task):
            task.cancel()
        case nil:
            break
        }
    }

    /// Runs an operation's inverse as an operation of its own, because a failed
    /// undo has to be as visible as a failed anything else.
    func undo(_ operation: Operation) {
        // Read the offer off the live row, not off the copy the caller is
        // holding: a toast keeps its snapshot for six seconds, and the same
        // undo taken twice puts the file back and then takes it away again.
        guard let index = operations.firstIndex(where: { $0.id == operation.id }),
              let undo = operations[index].undo else { return }
        operations[index].undo = nil
        changed()
        let identity = UUID()
        run(
            identity: identity,
            kind: operation.kind == .trash ? .restore : operation.kind,
            title: undo.title,
            subtitle: operation.subtitle,
            affected: operation.affected,
        ) { _ in try await undo.perform(identity) }
    }

    func clearFinished() {
        operations.removeAll { !$0.isRunning }
        changed()
    }

    // MARK: - Events

    /// The row a daemon job is running on, for a screen that wants to watch
    /// exactly the operation it just started.
    func operation(forJob identifier: LocalJobID) -> Operation? {
        operations.first {
            guard case let .job(current) = $0.control else { return false }
            return current == identifier
        }
    }

    private func report(_ identity: UUID, progress: JobProgress) {
        guard let index = operations.firstIndex(where: { $0.id == identity }),
              operations[index].isRunning else { return }
        operations[index].state = .running(progress)
        // @Published updates task rows; progress does not change sidebar icons.
    }

    private func finish(_ identity: UUID, _ failure: FilaFailure, skipped: Int64 = 0) {
        guard let index = operations.firstIndex(where: { $0.id == identity }),
              operations[index].isRunning else { return }
        let handledByDaemon = daemonTasks.removeValue(forKey: identity) != nil
        minimizedOperations.remove(identity)
        operations[index].state = .finished(failure)
        operations[index].skippedItems = skipped
        operations[index].control = nil
        if failure.code != .success {
            operations[index].undo = nil
        }
        // The verdict, on the same timeline as the line that started it. A
        // daemon job also reports its own; this one is here because work the
        // app runs itself — compress, extract, download, an undo — has no
        // daemon to report anything.
        FilaLog.log(
            FilaLog.level(for: failure.code),
            "\(operations[index].kind.rawValue) \(operations[index].logged) \(FilaLog.describe(failure))",
        )
        var finished = operations[index]
        // Taken off the row that goes back in the list: it fires exactly once,
        // and a spent continuation has no business sitting in the receipts.
        let completion = finished.whenFinished
        finished.whenFinished = nil
        operations.remove(at: index)
        place(finished)
        trimFinished()
        if !finished.affectedRecentPaths.isEmpty {
            let destination = failure.code == .success ? [failure.path].compactMap { $0 } : []
            RecentDirectoryCache.shared.invalidate(finished.affectedRecentPaths + destination)
        }
        // The browsers learn through their directory subscriptions; the
        // notification stays for the screens that are not browsers — the
        // save panel, the File Provider signal, the sidebar's trash probe.
        session.local.invalidate(finished.affected)
        NotificationCenter.default.post(
            name: .filaJobFinished,
            object: finished.affected,
            userInfo: ["kind": finished.kind.rawValue],
        )
        if !handledByDaemon { TaskNotifications.shared.notifyCompletion(of: finished) }
        announce(finished)
        changed()
        writeBreadcrumb()
        // Last, and exactly once. It resumes a continuation, so a second call
        // is a crash rather than a duplicate notification — and the waiter
        // should wake to a list that has already settled.
        completion?(failure)
    }

    /// A row for something that failed before it could start.
    private func record(kind: Kind, subtitle: String, logSubject: String?, failure: FilaFailure) {
        let operation = Operation(
            kind: kind,
            title: kind.runningTitle,
            subtitle: subtitle,
            logSubject: logSubject,
            state: .finished(failure),
            affected: [],
            control: nil,
            undo: nil,
        )
        append(operation)
        announce(operation)
    }

    private func append(_ operation: Operation) {
        // Every filesystem change the user asked for enters the app here,
        // whichever of the three shapes it took, so this is where it gets said
        // once. The daemon writes its own line for the same work; this is the
        // side that knows it was a user's tap rather than a job identifier.
        switch operation.state {
        case .running, .waitingForConflict:
            FilaLog.info("\(operation.kind.rawValue) \(operation.logged)")
        case let .finished(failure):
            // Never started. `finish` is not coming, so the verdict is here.
            FilaLog.log(
                FilaLog.level(for: failure.code),
                "\(operation.kind.rawValue) \(operation.logged) \(FilaLog.describe(failure))",
            )
        case .interrupted:
            break
        }
        place(operation)
        trimFinished()
        changed()
        writeBreadcrumb()
    }

    /// Running rows stay at the top, newest first; everything else sits below
    /// them, also newest first. One rule, so a job that failed before it could
    /// start cannot jump over three transfers that are still copying.
    private func place(_ operation: Operation) {
        let index = operation.isRunning ? 0 : operations.prefix(while: \.isRunning).count
        operations.insert(operation, at: index)
    }

    private func trimFinished() {
        var kept = 0
        operations.removeAll { operation in
            guard !operation.isRunning else { return false }
            kept += 1
            return kept > Self.finishedLimit
        }
    }

    private func changed() {
        let active = operations.contains { $0.showsInPanel }
        if active, backgroundTime == .invalid {
            backgroundTime = UIApplication.shared.beginBackgroundTask(withName: "\(Bundle.main.bundleIdentifier ?? "Fila").tasks") { [weak self] in
                self?.endBackgroundTime()
            }
        } else if !active {
            endBackgroundTime()
        }
        NotificationCenter.default.post(name: .filaOperationsChanged, object: nil)
    }

    // MARK: - Announcing

    /// Feedback for operations whose caller has not taken ownership of it:
    ///
    /// - Every failure is an alert with its reason and a Close button.
    /// - A cancellation says nothing. The user cancelled it; they know.
    /// - A success that can be undone is a toast saying so, and the undo itself
    ///   is the button on its task row — a toast has no room for one.
    /// - `.successOnly`, instant and archive successes get a toast; the archive progress card
    ///   dismisses without announcing the same completion again.
    /// - An extraction that left members out is a card with the count, never a
    ///   toast: it is not the success a toast would say it was.
    /// - Everything else already said it, in the transfers list, while it ran.
    private func announce(_ operation: Operation) {
        guard operation.feedback != .silent else { return }
        if let failure = operation.failure {
            guard operation.feedback == .automatic else { return }
            FeedbackAlert.show(FailureText.title(for: failure), message: FailureText.summary(for: failure))
            return
        }
        guard operation.succeeded else { return }
        // Otherwise the person would find out from the folder, one missing
        // file at a time.
        if operation.skippedItems > 0 {
            FeedbackAlert.show(
                String(localized: "Some Items Were Not Extracted"),
                message: String(localized: "Items not extracted: \(operation.skippedItems). Settings › Log lists each one and why."),
            )
            return
        }
        guard operation.undo != nil
            || operation.feedback == .successOnly
            || operation.kind.isInstant
            || operation.kind == .compress
            || operation.kind == .extract
        else { return }
        Toast.show(operation.kind.completionTitle)
    }

    private func endBackgroundTime() {
        guard backgroundTime != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTime)
        backgroundTime = .invalid
    }

    var hasDaemonTasks: Bool { !daemonTasks.isEmpty }

    private func writeBreadcrumb() {
        let local = operations.compactMap { row -> Breadcrumb? in
            guard row.isRunning, !row.kind.isInstant, daemonTasks[row.id] == nil else { return nil }
            return Breadcrumb(id: row.id, kind: row.kind.rawValue, title: row.title, subtitle: row.subtitle, taskID: nil)
        }
        let entries = local + Array(daemonTasks.values)
        if entries.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.breadcrumbKey)
        } else if let data = try? PropertyListEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: Self.breadcrumbKey)
        }
    }

    private func restoreOperations() {
        guard let data = UserDefaults.standard.data(forKey: Self.breadcrumbKey),
              let saved = try? PropertyListDecoder().decode([Breadcrumb].self, from: data) else { return }
        var seen = Set<UUID>()
        var tasks = Set<UUID>()
        for row in saved {
            guard let kind = Kind(rawValue: row.kind), seen.insert(row.id).inserted else { continue }
            if let key = row.taskID {
                guard tasks.insert(key).inserted else { continue }
                daemonTasks[row.id] = row
            }
            place(Operation(
                id: row.id, kind: kind, title: row.title, subtitle: row.subtitle,
                state: row.taskID == nil ? .interrupted : .running(nil), affected: [], control: nil,
            ))
        }
        writeBreadcrumb()
        for id in daemonTasks.keys { reconnect(id, handler: nil) }
        if operations.contains(where: { !$0.isRunning }) {
            Task {
                FeedbackAlert.show(
                    String(localized: "Task Stopped"),
                    message: String(localized: "Fila closed before the task finished. Start it again."),
                )
            }
        }
    }

    func restoreNotifiedJob(id: UUID, taskID: UUID, kind: Kind) async {
        guard !operations.contains(where: { $0.id == id }),
              let (job, snapshot) = try? await lookup(taskID, kind: kind),
              snapshot.identifier == job.number,
              case let .completed(result, skipped) = snapshot.status,
              !operations.contains(where: { $0.id == id }) else { return }
        place(Operation(
            id: id, kind: kind, title: kind.runningTitle,
            subtitle: Self.describe(snapshot.sources, destination: snapshot.destination),
            state: .finished(result), affected: [], control: nil, skippedItems: skipped,
        ))
        trimFinished()
        changed()
    }

    private func lookup(_ taskID: UUID, kind: Kind) async throws -> (LocalJobID, JobSnapshot) {
        let pair = try await session.perform(retryOnDisconnect: true) { try await $0.lookupJob(taskID) }
        let snapshot = pair.1
        guard snapshot.taskID == taskID else { throw FilaFailure(code: .invalidRequest) }
        switch (kind, snapshot.kind) {
        case (.copy, .copy), (.move, .move), (.compress, .compress), (.extract, .extract): return pair
        default: throw FilaFailure(code: .invalidRequest)
        }
    }

    private func disconnectHandler(_ identity: UUID) -> JobTracker.Disconnect {
        { [weak self] handler in
            self?.reconnect(identity, handler: handler)
        }
    }

    private func reconnect(_ identity: UUID, handler: JobTracker.Handler?) {
        guard let row = daemonTasks[identity], let key = row.taskID, let kind = Kind(rawValue: row.kind) else { return }
        if let index = operations.firstIndex(where: { $0.id == identity }), case .job = operations[index].control {
            operations[index].control = nil
        }
        childJobs[identity] = nil
        Task { [self] in
            while daemonTasks[identity]?.taskID == key {
                do {
                    try await jobs.reattach(key, lookup: { try await self.lookup(key, kind: kind) },
                                            onDisconnect: disconnectHandler(identity)) { identifier, snapshot in
                        guard let index = operations.firstIndex(where: { $0.id == identity && $0.isRunning }) else { return { _ in } }
                        let request = JobRequest(kind: snapshot.kind, sources: snapshot.sources, destination: snapshot.destination)
                        if case .task = operations[index].control {
                            childJobs[identity] = identifier
                            if parentIsCancelled(identity) { Task { await self.stopChildJob(identity) } }
                        } else {
                            operations[index].control = identifier.map(Control.job)
                        }
                        if let handler { return handler }
                        operations[index].affected = Self.affectedDirectories(for: request)
                        operations[index].affectedRecentPaths = Self.affectedRecentPaths(for: request)
                        let tags = taggedSources(for: request)
                        return { [weak self] event in
                            switch event {
                            case let .progress(progress):
                                self?.report(identity, progress: progress)
                            case let .completed(result, skipped):
                                self?.indexDelivery(request, outcome: result, tagged: tags)
                                self?.finish(identity, result, skipped: skipped)
                            }
                        }
                    }
                    return
                } catch let failure as FilaFailure where failure.systemError == ECONNRESET {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                } catch {
                    let failure = (error as? FilaFailure) ?? FilaFailure(errno: EIO)
                    if let handler { handler(.completed(failure, skipped: 0)) }
                    else { finish(identity, failure) }
                    return
                }
            }
        }
    }
}
