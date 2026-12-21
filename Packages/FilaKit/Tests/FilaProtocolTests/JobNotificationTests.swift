import FilaProtocol
import Foundation
import Testing
import XPC

@Suite("任务通知与回执")
struct JobNotificationTests {
    private let taskID = UUID()
    private let operationID = UUID()
    private let success = FilaFailure(code: .success)
    private let conflict = FilaFailure(code: .operationFailed, systemError: EEXIST, path: "/private/out")

    private func job(_ kind: FilaJobKind = .copy, delivery: Bool = false) -> JobRequest {
        var request = JobRequest(kind: kind, sources: ["/private/source"], destination: "/private/out", taskID: taskID)
        request.notification = JobNotification(
            operationID: operationID, subject: "任务", completedTitle: "完成", failedTitle: "失败",
            skippedTitle: "有条目未解压", isDelivery: delivery,
        )
        return request
    }

    @Test(arguments: [FilaJobKind.copy, .move, .compress, .extract])
    func daemonRoundTrip(_ kind: FilaJobKind) throws {
        let request = job(kind)
        let wire = xpc_dictionary_create(nil, nil, 0)
        request.encode(into: wire)
        let decoded = try #require(JobRequest(decoding: wire))
        #expect(request == decoded)
        let notice = try #require(decoded.completionNotice(success, skipped: 0, foreground: false))
        #expect(notice.title == "完成")
        #expect(notice.body == "任务")
        #expect(notice.userInfo["openTasks"] as? Bool == true)
        #expect(Set(notice.userInfo.keys) == ["openTasks", "operationID", "taskID", "kind"])
        let target = try #require(JobNotificationTarget(userInfo: notice.userInfo))
        #expect(target.operationID == operationID)
        #expect(target.taskID == taskID)
        #expect(target.kind == String(describing: kind))
        #expect(notice.identifier(bundleID: "test.app") == "test.app.task.\(operationID.uuidString)")
        #expect(notice.identifier(bundleID: "test.app") != notice.identifier(bundleID: "test.other"))
    }

    @Test func rejectsUntrackedOrInvalidMetadata() {
        for var request in [job(.delete), job(.search), job(.restore), job()] {
            if request.kind == .copy { request.taskID = nil }
            let wire = xpc_dictionary_create(nil, nil, 0)
            request.encode(into: wire)
            #expect(JobRequest(decoding: wire) == nil)
            #expect(request.completionNotice(success, skipped: 0, foreground: false) == nil)
        }
        let wire = xpc_dictionary_create(nil, nil, 0)
        job().encode(into: wire)
        xpc_dictionary_set_bool(wire, FilaWireKey.notification, true)
        #expect(JobRequest(decoding: wire) == nil)
        #expect(FilaOperation.lookupJob.rawValue == 23)
        #expect(FilaOperation.setAppForeground.rawValue == 24)
    }

    @Test func invalidTapCannotRestoreJob() throws {
        let notice = try #require(job().completionNotice(success, skipped: 0, foreground: false))
        for field in ["taskID", "operationID", "kind", "openTasks"] {
            var info = notice.userInfo
            info[field] = "unknown"
            #expect(JobNotificationTarget(userInfo: info) == nil)
        }
    }

    @Test func silentEventsAndFinalOutcomes() throws {
        var request = job(.extract)
        #expect(request.completionNotice(success, skipped: 0, foreground: true) == nil)
        #expect(request.completionNotice(.init(code: .cancelled), skipped: 0, foreground: false) == nil)
        let partial = try #require(request.completionNotice(success, skipped: 12, foreground: false))
        #expect(partial.title == "有条目未解压")
        #expect(partial.body.contains("12"))
        let failed = try #require(request.completionNotice(conflict, skipped: 12, foreground: false))
        #expect(failed.title == "失败")
        #expect(failed.body == "任务")
        request.notification = nil
        #expect(request.completionNotice(success, skipped: 0, foreground: false) == nil)
    }

    @Test func deliveryOnlyNotifiesAfterDecision() {
        var request = job(delivery: true)
        #expect(request.completionNotice(conflict, skipped: 0, foreground: false) == nil)
        #expect(request.completionNotice(success, skipped: 0, foreground: false) != nil)
        request.sources.append("/other")
        #expect(request.completionNotice(conflict, skipped: 0, foreground: false) != nil)
        let different = FilaFailure(code: .operationFailed, path: "/out", reason: .differentItemKinds)
        #expect(request.completionNotice(different, skipped: 0, foreground: false) == nil)
        request.sources.removeLast()
        request.folderConflict = .merge
        #expect(request.completionNotice(different, skipped: 0, foreground: false) == nil)
        request.folderConflict = .replace
        #expect(request.completionNotice(different, skipped: 0, foreground: false)?.title == "失败")
        let same = FilaFailure(code: .operationFailed, path: "/out", reason: .sameLocation)
        #expect(job(.copy, delivery: true).completionNotice(same, skipped: 0, foreground: false) == nil)
        #expect(job(.move, delivery: true).completionNotice(same, skipped: 0, foreground: false) != nil)
    }
}
