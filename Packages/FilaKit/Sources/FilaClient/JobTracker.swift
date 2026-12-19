import Darwin
import FilaProtocol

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

    private var active: [LocalJobID: Handler] = [:]
    private var early: [LocalJobID: JobEvent] = [:]
    private var starting = 0
    private var lastDisconnect: UInt64 = 0

    public init() {}

    /// 先登记调用方，再交付早到的结果。最后一个启动请求结束时清理未认领的事件。
    @discardableResult
    public func start(
        _ submit: @MainActor () async throws -> LocalJobID,
        register: (LocalJobID) -> Handler,
    ) async throws -> LocalJobID {
        starting += 1
        defer {
            starting -= 1
            if starting == 0 { early.removeAll() }
        }
        let id = try await submit()
        guard active[id] == nil else { throw FilaFailure(errno: EBUSY) }
        let handle = register(id)
        let pending = early.removeValue(forKey: id)
        if let pending, pending.isFinal {
            handle(pending)
        } else if retired(id) {
            handle(Self.interrupted)
        } else {
            active[id] = handle
            if let pending { handle(pending) }
        }
        return id
    }

    public func receive(_ update: JobUpdate) {
        switch update {
        case let .disconnected(generation):
            guard generation > lastDisconnect else { return }
            lastDisconnect = generation
            for id in active.keys.filter(retired) {
                active.removeValue(forKey: id)?(Self.interrupted)
            }
        case let .event(id, event):
            guard !retired(id) else { return }
            if let handle = active[id] {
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
