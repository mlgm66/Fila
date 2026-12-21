import FilaBackendKit
import FilaClient
import FilaLog
import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    private static var hasConnectedBrowserScene = false
    private static var foregroundScenes = ForegroundScenes()

    static var isForeground: Bool { foregroundScenes.isForeground }
    var window: UIWindow?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions,
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        FilaLog.info("scene connected: \(session.persistentIdentifier)")
        let window = UIWindow(windowScene: windowScene)
        // The session names the window's tabs: each window keeps its own
        // list, under the identifier iOS restores the window by.
        let root = RootSplitViewController(sessionIdentifier: session.persistentIdentifier)
        let appliesLaunchLocation = !Self.hasConnectedBrowserScene
            && !connectionOptions.urlContexts.contains(where: { RootSplitViewController.hasExplicitDestination($0.url) })
        Self.hasConnectedBrowserScene = true
        if !appliesLaunchLocation {
            root.content.skipLaunchLocation()
        }
        window.rootViewController = root
        window.makeKeyAndVisible()
        self.window = window

        // A `fila://` link that launched the app arrives here, and one handed
        // to an app that is already running arrives below. Both, always: a
        // scheme wired to only the warm path fails exactly when someone taps
        // the link with the app not running, which is most of the time.
        root.follow(connectionOptions.urlContexts)
        if let response = connectionOptions.notificationResponse {
            TaskNotifications.shared.open(response)
        }
    }

    func scene(_: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        shell?.follow(contexts)
    }

    @available(iOS 27.0, *)
    func supportedInterfaceOrientations(for _: UIWindowScene) -> UIInterfaceOrientationMask {
        RootSplitViewController.orientationMask(for: window)
    }

    /// 在窗口退出活动状态时保存活动标签的滚动位置。
    func sceneWillResignActive(_: UIScene) {
        shell?.fileImports.isActive = false
        shell?.rememberState()
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        updateVisibility(scene, foreground: true)
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        updateVisibility(scene, foreground: true)
        shell?.fileImports.isActive = true
        BackendComposition.host.refreshInbox()
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        updateVisibility(scene, foreground: false)
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        updateVisibility(scene, foreground: false)
        FilaLog.info("scene backgrounded")
    }

    private func updateVisibility(_ scene: UIScene, foreground: Bool) {
        guard let visible = Self.foregroundScenes.update(scene.session.persistentIdentifier, foreground: foreground) else { return }
        if let link = FileSession.shared.link as? any PrivilegedFileAccess {
            if visible {
                link.setAppForeground(true) {}
            } else {
                let update = BackgroundUpdate()
                link.setAppForeground(false) { Task { @MainActor in update.end() } }
            }
        }
        for backend in BackendComposition.fileBackends {
            backend.setObservationPaused(!visible)
        }
    }

    @MainActor
    private final class BackgroundUpdate {
        private var identifier: UIBackgroundTaskIdentifier = .invalid

        init() {
            identifier = UIApplication.shared.beginBackgroundTask(withName: "TaskVisibility") { [weak self] in self?.end() }
        }

        func end() {
            guard identifier != .invalid else { return }
            UIApplication.shared.endBackgroundTask(identifier)
            identifier = .invalid
        }
    }

    private var shell: RootSplitViewController? {
        window?.rootViewController as? RootSplitViewController
    }
}
