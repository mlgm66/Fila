import Darwin
import FilaProtocol
import Foundation

public struct LocalJobID: Hashable, Sendable {
    public let number: UInt64
    public let generation: UInt64

    public init(_ number: UInt64, generation: UInt64) {
        self.number = number
        self.generation = generation
    }
}

public enum JobUpdate: Sendable {
    case event(LocalJobID, JobEvent)
    case disconnected(UInt64)
}

@MainActor
public final class JobTracker {
    public typealias Handler = @MainActor (JobEvent) -> Void

    public typealias Disconnect = @MainActor (@escaping Handler) -> Void

    private struct Attachment {
        let handle: Handler
        let disconnect: Disconnect?

        @MainActor func detached() {
            if let disconnect { disconnect(handle) }
            else { handle(JobTracker.interrupted) }
        }
    }

    private var active: [LocalJobID: Attachment] = [:]
    private var early: [LocalJobID: JobEvent] = [:]
    private var starting = 0
    private var lastDisconnect: UInt64 = 0

    public init() {}

    /// 先登记调用方，再交付早到的结果。最后一个启动请求结束时清理未认领的事件。
    @discardableResult
    public func start(
        _ submit: @MainActor () async throws -> LocalJobID,
        recover: (@MainActor () async throws -> (LocalJobID, JobSnapshot))? = nil,
        onDisconnect: Disconnect? = nil,
        register: (LocalJobID) -> Handler,
    ) async throws -> LocalJobID {
        starting += 1
        defer { endRegistration() }
        let id: LocalJobID
        var initial: JobProgress?
        do {
            id = try await submit()
        } catch let failure as FilaFailure where failure.systemError == ECONNRESET {
            guard let recover else { throw failure }
            let (current, snapshot) = try await recover()
            guard snapshot.identifier == current.number else { throw FilaFailure(code: .invalidRequest) }
            id = current
            switch snapshot.status {
            case let .running(progress): initial = progress
            case let .completed(outcome, skipped):
                register(current)(.completed(outcome, skipped: skipped))
                return current
            }
        }
        guard active[id] == nil else { throw FilaFailure(errno: EBUSY) }
        bind(id, handle: register(id), onDisconnect: onDisconnect, initial: initial)
        return id
    }

    public func reattach(
        _ taskID: UUID,
        lookup: @MainActor () async throws -> (LocalJobID, JobSnapshot),
        onDisconnect: Disconnect? = nil,
        register: (LocalJobID?, JobSnapshot) -> Handler,
    ) async throws {
        starting += 1
        defer { endRegistration() }
        let (id, snapshot) = try await lookup()
        guard snapshot.taskID == taskID, snapshot.identifier == id.number, snapshot.kind.persistsAcrossDisconnect else {
            throw FilaFailure(code: .invalidRequest)
        }
        switch snapshot.status {
        case let .completed(outcome, skipped):
            register(nil, snapshot)(.completed(outcome, skipped: skipped))
        case let .running(progress):
            guard active[id] == nil else { throw FilaFailure(errno: EBUSY) }
            bind(id, handle: register(id, snapshot), onDisconnect: onDisconnect, initial: progress)
        }
    }

    private func endRegistration() {
        starting -= 1
        if starting == 0 { early.removeAll() }
    }

    private func bind(_ id: LocalJobID, handle: @escaping Handler, onDisconnect: Disconnect?, initial: JobProgress? = nil) {
        let attachment = Attachment(handle: handle, disconnect: onDisconnect)
        let pending = early.removeValue(forKey: id)
        if let pending, pending.isFinal {
            handle(pending)
        } else if retired(id) {
            attachment.detached()
        } else {
            active[id] = attachment
            if let event = pending ?? initial.map(JobEvent.progress) { handle(event) }
        }
    }

    public func receive(_ update: JobUpdate) {
        switch update {
        case let .disconnected(generation):
            guard generation > lastDisconnect else { return }
            lastDisconnect = generation
            for id in active.keys.filter(retired) {
                active.removeValue(forKey: id)?.detached()
            }
        case let .event(id, event):
            guard !retired(id) else { return }
            if let handle = active[id]?.handle {
                if event.isFinal { active[id] = nil }
                handle(event)
            } else if starting > 0, early[id]?.isFinal != true {
                early[id] = event
            }
        }
    }

    private func retired(_ id: LocalJobID) -> Bool {
        id.generation != 0 && id.generation <= lastDisconnect
    }

    private static let interrupted = JobEvent.completed(
        FilaFailure(code: .operationFailed, systemError: ECONNRESET), skipped: 0,
    )
}
