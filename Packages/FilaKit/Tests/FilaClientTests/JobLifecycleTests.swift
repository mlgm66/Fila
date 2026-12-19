@testable import FilaClient
import FilaProtocol
import Foundation
import Testing

@Suite("Job lifecycle")
struct JobLifecycleTests {
    @Test
    func stalledReaderReceivesEveryCompletion() async {
        let streams = FileEventStreams()
        for id in 1 ... 300 {
            let progress = JobProgress(bytesDone: 1, bytesTotal: 2, itemsDone: 0, itemsTotal: 1, currentPath: "file")
            streams.yield(.event(LocalJobID(UInt64(id), generation: 0), .progress(progress)))
            streams.yield(.event(LocalJobID(UInt64(id), generation: 0), .completed(FilaFailure(code: .success), skipped: Int64(id))))
        }
        streams.finish()
        var completed: [Int64] = []
        for await update in streams.jobEvents {
            if case let .event(_, .completed(_, skipped)) = update { completed.append(skipped) }
        }
        #expect(completed.count == 300)
        #expect(completed.first == 1)
        #expect(completed.last == 300)
    }

    @Test @MainActor
    func parallelStartsCompleteInReverseOrder() async throws {
        let tracker = JobTracker()
        var waiting: [Int: CheckedContinuation<LocalJobID, Never>] = [:]
        var results: [Int: [Int64]] = [:]
        let tasks = (1 ... 32).map { number in
            Task { @MainActor in
                try await tracker.start {
                    await withCheckedContinuation { waiting[number] = $0 }
                } register: { _ in
                    { event in
                        if case let .completed(_, skipped) = event { results[number, default: []].append(skipped) }
                    }
                }
            }
        }
        while waiting.count < tasks.count { await Task.yield() }
        for number in waiting.keys {
            let id = LocalJobID(UInt64(number), generation: 1)
            tracker.receive(.event(id, .completed(FilaFailure(code: .success), skipped: Int64(number))))
            tracker.receive(.event(id, .completed(FilaFailure(code: .cancelled), skipped: 0)))
        }
        for number in (1 ... tasks.count).reversed() {
            waiting[number]?.resume(returning: LocalJobID(UInt64(number), generation: 1))
            _ = try await tasks[number - 1].value
        }
        for number in 1 ... tasks.count { #expect(results[number] == [Int64(number)]) }
    }

    @Test @MainActor
    func disconnectAndLateReplyCannotFinishTheNewJob() async throws {
        let tracker = JobTracker()
        let old = LocalJobID(1, generation: 1)
        let fresh = LocalJobID(1, generation: 2)
        var failures: [FilaFailure] = []
        var completed: [JobEvent] = []
        let success = JobEvent.completed(FilaFailure(code: .success), skipped: 3)
        _ = try await tracker.start {
            tracker.receive(.disconnected(1))
            return old
        } register: { _ in
            { event in
                if case let .completed(failure, _) = event { failures.append(failure) }
            }
        }
        #expect(failures.count == 1)
        #expect(failures.first?.systemError == ECONNRESET)
        _ = try await tracker.start { fresh } register: { _ in { completed.append($0) } }
        tracker.receive(.event(old, success))
        tracker.receive(.disconnected(1))
        #expect(completed.isEmpty)
        tracker.receive(.event(fresh, success))
        tracker.receive(.event(fresh, success))
        tracker.receive(.disconnected(2))
        #expect(completed == [success])
        #expect(failures.count == 1)
    }

    @Test @MainActor
    func completedBeforeDisconnectKeepsItsReceipt() async throws {
        let tracker = JobTracker()
        let id = LocalJobID(7, generation: 1)
        let receipt = JobEvent.completed(FilaFailure(code: .success, path: "/file", recoveryPaths: ["/backup"]), skipped: 6)
        var events: [JobEvent] = []
        _ = try await tracker.start {
            tracker.receive(.event(id, receipt))
            tracker.receive(.disconnected(1))
            return id
        } register: { _ in { events.append($0) } }
        #expect(events == [receipt])
    }

    @Test @MainActor
    func failedStartClearsUnclaimedEvents() async throws {
        let tracker = JobTracker()
        let id = LocalJobID(1, generation: 1)
        let stopped = JobEvent.completed(FilaFailure(code: .cancelled), skipped: 0)
        var events: [JobEvent] = []
        do {
            _ = try await tracker.start {
                tracker.receive(.event(id, stopped))
                throw CancellationError()
            } register: { _ in
                Issue.record("失败请求不应创建任务")
                return { _ in }
            }
            Issue.record("未传递启动失败")
        } catch is CancellationError {}
        _ = try await tracker.start { id } register: { _ in { events.append($0) } }
        #expect(events.isEmpty)
        tracker.receive(.disconnected(1))
        tracker.receive(.disconnected(1))
        tracker.receive(.event(id, stopped))
        #expect(events.count == 1)
        guard case let .completed(failure, _) = events.first else {
            Issue.record("断线后未收到结果")
            return
        }
        #expect(failure.systemError == ECONNRESET)
    }

    @Test
    func pendingProgressIsCoalescedPerJob() async {
        let streams = FileEventStreams()
        let first = LocalJobID(1, generation: 3)
        let second = LocalJobID(2, generation: 3)
        for n in 1 ... 4096 {
            let progress = JobProgress(bytesDone: Int64(n), bytesTotal: 4096, itemsDone: 0, itemsTotal: 1,
                                       currentPath: "item", isCommitting: n == 4096)
            for id in [first, second] { streams.yield(.event(id, .progress(progress))) }
        }
        streams.yield(.event(first, .completed(FilaFailure(code: .success), skipped: 0)))
        streams.yield(.disconnected(3))
        streams.finish()
        var latest: [LocalJobID: JobProgress] = [:]
        var order: [String] = []
        for await update in streams.jobEvents {
            switch update {
            case let .event(id, .progress(progress)):
                latest[id] = progress
                order.append("progress")
            case .event(_, .completed): order.append("completed")
            case .disconnected: order.append("lost")
            }
        }
        #expect(order.count == 4)
        #expect(order.suffix(2) == ["completed", "lost"])
        #expect(latest[first]?.bytesDone == 4096)
        #expect(latest[second]?.isCommitting == true)
    }

    @Test @MainActor
    func commitAndReentrantFinalEvents() async throws {
        let tracker = JobTracker()
        let id = LocalJobID(9, generation: 4)
        let commit = JobEvent.progress(JobProgress(bytesDone: 100, bytesTotal: 100, itemsDone: 1, itemsTotal: 1,
                                                   currentPath: "item", isCommitting: true))
        let cancelled = JobEvent.completed(FilaFailure(code: .cancelled), skipped: 0)
        var received: [JobEvent] = []
        _ = try await tracker.start {
            tracker.receive(.event(id, commit))
            return id
        } register: { _ in
            { event in
                received.append(event)
                if event.isFinal, received.count == 2 { tracker.receive(.event(id, cancelled)) }
            }
        }
        #expect(received == [commit])
        let success = JobEvent.completed(FilaFailure(code: .success), skipped: 0)
        tracker.receive(.event(id, success))
        tracker.receive(.event(id, cancelled))
        #expect(received == [commit, success])
    }
}
