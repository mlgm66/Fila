import FilaLog
import FilaProtocol
import Foundation
import UIKit
import UserNotifications

@MainActor
final class TaskNotifications: NSObject {
    static let shared = TaskNotifications()

    private var lastResponse: (id: String, date: Date)?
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

    func open(_ response: UNNotificationResponse) {
        let notification = response.notification
        let request = notification.request
        let info = request.content.userInfo
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier, info["openTasks"] as? Bool == true,
              lastResponse?.id != request.identifier || lastResponse?.date != notification.date else { return }
        lastResponse = (request.identifier, notification.date)
        TransfersViewController.presentAsSheet()
        guard let target = JobNotificationTarget(userInfo: info), let kind = OperationCenter.Kind(rawValue: target.kind) else { return }
        Task {
            await FileSession.shared.operations.restoreNotifiedJob(id: target.operationID, taskID: target.taskID, kind: kind)
        }
    }

    func notifyCompletion(of operation: OperationCenter.Operation) {
        guard operation.kind.canNotify, operation.feedback != .silent || operation.isDelivery else { return }
        guard !SceneDelegate.isForeground, UIApplication.shared.applicationState == .background,
              let bundleID = Bundle.main.bundleIdentifier else { return }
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
        content.userInfo = ["openTasks": true]

        let request = UNNotificationRequest(
            identifier: "\(bundleID).task.\(operation.id.uuidString)",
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
            if SceneDelegate.isForeground || UIApplication.shared.applicationState == .active {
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
        Task { @MainActor in
            self.open(response)
            completionHandler()
        }
    }
}
