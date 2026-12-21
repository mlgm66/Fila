import Darwin
import Dispatch
import FilaLog
import FilaProtocol
import Foundation

enum DaemonNotificationPoster {
    private static let bundleIdentifier = "com.mlgm.fila"
    private static let frameworkPath = "/System/Library/Frameworks/UserNotifications.framework/UserNotifications"
    private static let queue = DispatchQueue(label: bundleIdentifier + ".notifications", qos: .utility, autoreleaseFrequency: .workItem)
    private static let frameworkLoaded = dlopen(frameworkPath, RTLD_LAZY) != nil

    static func post(_ notice: JobCompletionNotice, completion: @escaping @Sendable () -> Void) {
        let pending = Pending(completion)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .seconds(10)) {
            if pending.finish() { FilaLog.warning("通知发送超时") }
        }
        queue.async {
            send(notice, pending: pending)
        }
    }

    private static func send(_ notice: JobCompletionNotice, pending: Pending) {
        let selector = NSSelectorFromString("addNotificationRequest:withCompletionHandler:")
        guard frameworkLoaded, let center = makeNotificationCenter() as? NSObject,
              center.responds(to: selector), let implementation = center.method(for: selector),
              let content = makeContent(notice),
              let request = makeRequest(identifier: notice.identifier(bundleID: bundleIdentifier), content: content)
        else {
            FilaLog.warning("无法构建后台任务通知")
            pending.finish()
            return
        }
        guard pending.retainCenter(center) else { return }
        typealias AddRequestIMP = @convention(c) (AnyObject, Selector, AnyObject, @escaping @convention(block) (NSError?) -> Void) -> Void
        let addRequest = unsafeBitCast(implementation, to: AddRequestIMP.self)
        addRequest(center, selector, request) { error in
            if let error { FilaLog.warning("任务通知发送失败 \(error.code)") }
            pending.finish()
        }
    }

    private static func makeNotificationCenter() -> AnyObject? {
        guard let centerClass = NSClassFromString("UNUserNotificationCenter") else { return nil }
        let allocSelector = NSSelectorFromString("alloc")
        let initSelector = NSSelectorFromString("initWithBundleIdentifier:")
        guard let allocMethod = class_getClassMethod(centerClass, allocSelector),
              let initMethod = class_getInstanceMethod(centerClass, initSelector)
        else { return nil }

        typealias AllocIMP = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>?
        typealias InitIMP = @convention(c) (UnsafeMutableRawPointer, Selector, NSString) -> Unmanaged<AnyObject>?

        let alloc = unsafeBitCast(method_getImplementation(allocMethod), to: AllocIMP.self)
        let initWithBundleID = unsafeBitCast(method_getImplementation(initMethod), to: InitIMP.self)

        guard let allocated = alloc(centerClass, allocSelector) else { return nil }
        guard let initialized = initWithBundleID(allocated.toOpaque(), initSelector, bundleIdentifier as NSString) else {
            return nil
        }
        return initialized.takeRetainedValue()
    }

    private static func makeContent(_ notice: JobCompletionNotice) -> AnyObject? {
        guard let contentClass = NSClassFromString("UNMutableNotificationContent") else { return nil }
        let newSelector = NSSelectorFromString("new")
        guard let newMethod = class_getClassMethod(contentClass, newSelector) else { return nil }

        typealias NewIMP = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>?
        let create = unsafeBitCast(method_getImplementation(newMethod), to: NewIMP.self)
        guard let content = create(contentClass, newSelector)?.takeRetainedValue() else { return nil }

        setObjectProperty(on: content, selectorName: "setTitle:", value: notice.title as NSString)
        setObjectProperty(on: content, selectorName: "setBody:", value: notice.body as NSString)
        setObjectProperty(on: content, selectorName: "setUserInfo:", value: notice.userInfo as NSDictionary)
        if let sound = defaultSound() {
            setObjectProperty(on: content, selectorName: "setSound:", value: sound)
        }
        return content
    }

    private static func defaultSound() -> AnyObject? {
        guard let soundClass = NSClassFromString("UNNotificationSound") else { return nil }
        let selector = NSSelectorFromString("defaultSound")
        guard let method = class_getClassMethod(soundClass, selector) else { return nil }

        typealias SoundIMP = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>?
        let getDefaultSound = unsafeBitCast(method_getImplementation(method), to: SoundIMP.self)
        return getDefaultSound(soundClass, selector)?.takeUnretainedValue()
    }

    private static func makeRequest(identifier: String, content: AnyObject) -> AnyObject? {
        guard let requestClass = NSClassFromString("UNNotificationRequest") else { return nil }
        let selector = NSSelectorFromString("requestWithIdentifier:content:trigger:")
        guard let method = class_getClassMethod(requestClass, selector) else { return nil }

        typealias RequestIMP = @convention(c) (AnyClass, Selector, NSString, AnyObject, AnyObject?) -> Unmanaged<AnyObject>?
        let create = unsafeBitCast(method_getImplementation(method), to: RequestIMP.self)
        return create(requestClass, selector, identifier as NSString, content, nil)?.takeUnretainedValue()
    }

    private static func setObjectProperty(on object: AnyObject, selectorName: String, value: AnyObject?) {
        let selector = NSSelectorFromString(selectorName)
        guard let nsObject = object as? NSObject,
              nsObject.responds(to: selector),
              let cls: AnyClass = object_getClass(nsObject),
              let method = class_getInstanceMethod(cls, selector)
        else { return }

        typealias SetterIMP = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
        let setter = unsafeBitCast(method_getImplementation(method), to: SetterIMP.self)
        setter(nsObject, selector, value)
    }

    private final class Pending: @unchecked Sendable {
        private let lock = NSLock()
        private var handler: (@Sendable () -> Void)?
        private var center: NSObject?

        init(_ handler: @escaping @Sendable () -> Void) {
            self.handler = handler
        }

        func retainCenter(_ center: NSObject) -> Bool {
            lock.withLock {
                guard handler != nil else { return false }
                self.center = center
                return true
            }
        }

        @discardableResult
        func finish() -> Bool {
            let call = lock.withLock {
                defer { handler = nil; center = nil }
                return handler
            }
            guard let call else { return false }
            call()
            return true
        }
    }
}
