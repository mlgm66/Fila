import Foundation

public struct JobNotification: Sendable, Hashable, Codable {
    public let operationID: UUID
    public let subject: String
    public let completedTitle: String
    public let failedTitle: String
    public let skippedTitle: String
    public let isDelivery: Bool

    public init(operationID: UUID, subject: String, completedTitle: String, failedTitle: String, skippedTitle: String, isDelivery: Bool) {
        self.operationID = operationID
        self.subject = subject
        self.completedTitle = completedTitle
        self.failedTitle = failedTitle
        self.skippedTitle = skippedTitle
        self.isDelivery = isDelivery
    }
}

public struct JobNotificationTarget: Sendable {
    public let operationID: UUID
    public let taskID: UUID
    public let kind: String

    fileprivate init(operationID: UUID, taskID: UUID, kind: String) {
        self.operationID = operationID
        self.taskID = taskID
        self.kind = kind
    }

    public init?(userInfo: [AnyHashable: Any]) {
        guard userInfo["openTasks"] as? Bool == true,
              let operation = userInfo["operationID"] as? String, let operationID = UUID(uuidString: operation),
              let task = userInfo["taskID"] as? String, let taskID = UUID(uuidString: task),
              let kind = userInfo["kind"] as? String, ["copy", "move", "compress", "extract"].contains(kind)
        else { return nil }
        self.init(operationID: operationID, taskID: taskID, kind: kind)
    }
}

public struct JobCompletionNotice: Sendable {
    public let title: String
    public let body: String
    let target: JobNotificationTarget

    public var userInfo: [AnyHashable: Any] {
        ["openTasks": true, "operationID": target.operationID.uuidString, "taskID": target.taskID.uuidString, "kind": target.kind]
    }

    public func identifier(bundleID: String) -> String {
        "\(bundleID).task.\(target.operationID.uuidString)"
    }
}

public extension JobRequest {
    func needsConflictChoice(_ failure: FilaFailure) -> Bool {
        guard kind == .copy || kind == .move, failure.code != .success else { return false }
        if folderConflict == .merge {
            return failure.reason == .differentItemKinds && failure.path != nil
        }
        guard !overwrite, !keepBoth, folderConflict == nil, sources.count > 1 || failure.path != nil else { return false }
        switch failure.reason {
        case .destinationExists, .differentItemKinds: return true
        case .sameLocation, .sameItem: return kind == .copy
        default: return sources.count == 1 && failure.systemError == EEXIST
        }
    }

    func completionNotice(_ outcome: FilaFailure, skipped: Int64, foreground: Bool) -> JobCompletionNotice? {
        guard !foreground, outcome.code != .cancelled, kind.persistsAcrossDisconnect,
              let taskID, let notification, !notification.isDelivery || !needsConflictChoice(outcome)
        else { return nil }
        let target = JobNotificationTarget(operationID: notification.operationID, taskID: taskID, kind: String(describing: kind))
        if outcome.code != .success {
            return JobCompletionNotice(title: notification.failedTitle, body: notification.subject, target: target)
        }
        if skipped > 0 {
            return JobCompletionNotice(title: notification.skippedTitle, body: "\(notification.subject) (\(skipped))", target: target)
        }
        return JobCompletionNotice(title: notification.completedTitle, body: notification.subject, target: target)
    }
}
