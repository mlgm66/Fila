import AlertController
import FilaBackendKit
import FilaBackendUI
import FilaLog
import FilaTerminal
import UIKit

final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _: UIApplication,
        didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]?,
    ) -> Bool {
        // First thing, so the launch itself is the log's first line. The level
        // is whatever the log screen was last set to; verbose does not survive
        // a relaunch, which is the right default for something that writes a
        // line per XPC call.
        do { try TerminalTemporaryFiles.cleanup() }
        catch { FilaLog.error("Terminal configuration cleanup failed: \(error)") }
        // Windows connecting in the moments after this are the ones iOS
        // restored; the tab store tells them from windows opened later.
        TaskNotifications.shared.configure()
        BrowserTabStore.launchedAt = Date()
        DeviceIcons.prewarm()
        ExecutableWatch.start { [weak self] in self?.offerRelaunch() }
        AlertControllerConfiguration.accentColor = UIColor(named: "AccentColor") ?? .systemBlue
        // The app icon, light and dark, rendered by Scripts/make-app-mark.swift.
        AlertControllerConfiguration.alertImage = UIImage(named: "AppIconMark")
        // Module screens borrow the app's browsers, pickers and feedback from
        // here; assigned before any scene can make one.
        BackendScreens.shell = AppBackendShell()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        FilaLog.info("Fila \(version)")
        Task {
            do { try await FileSession.shared.prepareTemporaryFiles() }
            catch { FilaLog.error("Temporary workspace preparation failed: \(error)") }
        }
        return true
    }

    func application(
        _: UIApplication,
        configurationForConnecting session: UISceneSession,
        options _: UIScene.ConnectionOptions,
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }

    func application(_: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        RootSplitViewController.orientationMask(for: window)
    }

    /// 单窗口设备重新启动时仍需保留上次标签，由新场景接管。
    func application(_ application: UIApplication, didDiscardSceneSessions sessions: Set<UISceneSession>) {
        guard application.supportsMultipleScenes else { return }
        FilaLog.info("\(sessions.count) scene session(s) discarded")
        BrowserTabStore.forget(sessions.map(\.persistentIdentifier))
    }

    /// A listing of a directory with a hundred thousand entries is the app's
    /// largest allocation by a wide margin, and jetsam gives no other notice.
    /// A screen that went blank right after one of these lines is explained.
    func applicationDidReceiveMemoryWarning(_: UIApplication) {
        FilaLog.warning("memory warning")
    }

    /// No directory polling while nothing is on screen; coming back hints
    /// every open browser once, because anything may have happened.
    func applicationDidEnterBackground(_: UIApplication) {
        for backend in BackendComposition.fileBackends {
            backend.setObservationPaused(true)
        }
    }

    func applicationWillEnterForeground(_: UIApplication) {
        for backend in BackendComposition.fileBackends {
            backend.setObservationPaused(false)
        }
    }

    /// An update replaced the running copy (`ExecutableWatch`). Quitting runs
    /// the same cleanup as a normal termination.
    private func offerRelaunch() {
        FilaLog.info("executable replaced by an update")
        TopPresenter.whenReady { top in
            let alert = AlertViewController(
                title: String.LocalizationValue("Fila Was Updated"),
                message: String.LocalizationValue("This is still the old version. Quit Fila and open it again to use the new one."),
            ) { context in
                context.addAction(title: String.LocalizationValue("Later")) {
                    context.dispose()
                }
                context.addAction(title: String.LocalizationValue("Quit Fila"), attribute: .accent) {
                    context.dispose {
                        QuietExit.run { self.applicationWillTerminate(.shared) }
                    }
                }
            }.withFilledAlertButtons()
            top.present(alert, animated: true)
        }
    }

    func applicationWillTerminate(_: UIApplication) {
        FilaLog.info("terminating")
        do { try TerminalTemporaryFiles.cleanup() }
        catch { FilaLog.error("Terminal configuration cleanup failed: \(error)") }
        FileSession.shared.cleanupTemporaryFiles()
        FileSession.shared.link.invalidate()
    }
}
