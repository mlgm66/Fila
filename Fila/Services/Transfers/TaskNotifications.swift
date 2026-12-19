import FilaLog
import Foundation
import UIKit
import UserNotifications

@MainActor
final class TaskNotifications: NSObject {
    static let shared = TaskNotifications()

    private nonisolated static let openTasksKey = "openTasks"
    private var requestedAuthorization = false

    override private init() {
        super.init()
    }

    func configure() {
        UNUserNotificationCenter.current().delegate = self
    }

    func requestAuthorizationIfNeeded() {
        guard !requestedAuthorization else { return }
        requestedAuthorization = true
        Task {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus == .notDetermined else { return }
            do {
                _ = try await center.requestAuthorization(options: [.alert, .sound])
            } catch {
                FilaLog.warning("notification authorization failed: \(error.localizedDescription)")
            }
        }
    }

    func notifyCompletion(of operation: OperationCenter.Operation, taskID: UUID?) {
        guard operation.kind.canReopen, operation.feedback != .silent || operation.isDelivery else { return }
        guard UIApplication.shared.applicationState == .background else { return }
        guard operation.succeeded || operation.failure != nil else { return }

        let content = UNMutableNotificationContent()
        let subject = String(localized: "Tasks")
        if operation.succeeded {
            if operation.skippedItems > 0 {
                content.title = String(localized: "Some Items Were Not Extracted")
                content.body = String(localized: "Items not extracted: \(operation.skippedItems). Settings › Log lists each one and why.")
            } else {
                content.title = operation.kind.completionTitle
                content.body = subject
            }
        } else if let failure = operation.failure {
            content.title = FailureText.title(for: failure)
            content.body = subject
        }
        content.sound = .default
        content.userInfo = [Self.openTasksKey: true]
        if let taskID {
            content.userInfo["taskID"] = taskID.uuidString
            content.userInfo["operationID"] = operation.id.uuidString
            content.userInfo["kind"] = operation.kind.rawValue
        }

        let request = UNNotificationRequest(
            identifier: "com.mlgm.fila.task.\(operation.id.uuidString)",
            content: content,
            trigger: nil,
        )
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                FilaLog.warning("failed to schedule task notification: \(error.localizedDescription)")
            }
        }
    }
}

extension TaskNotifications: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter,
        willPresent _: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void,
    ) {
        Task { @MainActor in
            if UIApplication.shared.applicationState == .active {
                completionHandler([])
            } else {
                completionHandler([.banner, .list, .sound])
            }
        }
    }

    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void,
    ) {
        let info = response.notification.request.content.userInfo
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier, info[Self.openTasksKey] as? Bool == true else {
            completionHandler()
            return
        }
        let taskID = (info["taskID"] as? String).flatMap(UUID.init(uuidString:))
        let operationID = (info["operationID"] as? String).flatMap(UUID.init(uuidString:))
        let kindName = info["kind"] as? String
        Task { @MainActor in
            TransfersViewController.presentAsSheet()
            completionHandler()
            if let taskID, let operationID, let kindName, let kind = OperationCenter.Kind(rawValue: kindName) {
                await FileSession.shared.operations.restoreNotifiedJob(id: operationID, taskID: taskID, kind: kind)
            }
        }
    }
}
