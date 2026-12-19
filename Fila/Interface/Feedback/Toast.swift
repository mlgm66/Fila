import FilaBackendUI
import SnapKit
import SPIndicator
import Then
import UIKit

/// 跨页面显示任务反馈。等待处理的提示可点进任务列表。
@MainActor
enum Toast {
    static func show(_ title: String, open: (() -> Void)? = nil) {
        presenter.enqueue(title, open: open)
    }

    private static let presenter = Presenter()
}

@MainActor
private final class Presenter {
    private static let sceneAttempts = 10
    private var queue: [(title: String, open: (() -> Void)?)] = []
    private var window: PassthroughWindow?
    private var indicator: LinkedToast?
    private var waiting: Task<Void, Never>?
    private var dismissal: Task<Void, Never>?

    func enqueue(_ title: String, open: (() -> Void)?) {
        queue.append((title, open))
        guard window == nil, waiting == nil else { return }
        showNext(attempt: 0)
    }

    private func showNext(attempt: Int) {
        waiting = nil
        guard window == nil, let entry = queue.first else { return }
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })
        else {
            guard attempt < Self.sceneAttempts else {
                queue.removeAll()
                return
            }
            waiting = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !Task.isCancelled else { return }
                self?.showNext(attempt: attempt + 1)
            }
            return
        }
        queue.removeFirst()

        let contentWindow = scene.keyWindow
        let host = PassthroughWindow(windowScene: scene).then {
            $0.windowLevel = .alert + 1
            $0.backgroundColor = .clear
        }
        let root = UIViewController()
        root.view.backgroundColor = .clear
        host.rootViewController = root
        host.isHidden = false
        host.layoutIfNeeded()
        window = host

        let preset: SPIndicatorIconPreset = entry.open == nil
            ? .done : .custom(UIImage(systemName: "exclamationmark.circle.fill") ?? UIImage())
        let indicator = LinkedToast(title: entry.title, message: nil, preset: preset).then {
            $0.gestureRecognizers = nil
            $0.titleLabel?.adjustsFontForContentSizeCategory = true
            $0.titleLabel?.numberOfLines = 1
            $0.isAccessibilityElement = true
            $0.accessibilityLabel = entry.title
            if let open = entry.open {
                $0.link(open)
            } else {
                $0.enableSwipeDismissal()
            }
        }
        root.view.addSubview(indicator)
        let safeArea = root.view.safeAreaLayoutGuide
        let inset = contentWindow?.safeAreaInsets.top ?? 0
        let size = indicator.sizeThatFits(root.view.bounds.size)
        indicator.snp.makeConstraints { make in
            make.top.greaterThanOrEqualTo(root.view.snp.top).offset(inset)
            make.top.equalTo(safeArea).priority(.high)
            make.centerX.equalTo(safeArea)
            make.width.equalTo(size.width).priority(.high)
            make.width.lessThanOrEqualTo(safeArea).offset(-2 * FilaUI.Spacing.medium)
            make.height.equalTo(size.height)
        }
        root.view.layoutIfNeeded()
        self.indicator = indicator
        indicator.onDismiss = { [weak self, weak indicator] in
            guard let indicator else { return }
            self?.dismiss(indicator)
        }
        indicator.alpha = 0
        UIView.animate(withDuration: 0.2) { indicator.alpha = 1 }
        (indicator.iconView as? SPIndicatorIconAnimatable)?.animate()
        dismissal = Task { [weak indicator] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            indicator?.dismiss()
        }
        UIAccessibility.post(notification: .announcement, argument: entry.title)
    }

    private func dismiss(_ indicator: LinkedToast) {
        guard self.indicator === indicator, let host = window else { return }
        dismissal?.cancel()
        dismissal = nil
        self.indicator = nil
        UIView.animate(withDuration: 0.2, animations: {
            indicator.alpha = 0
        }) { [weak self] _ in
            host.isHidden = true
            self?.window = nil
            self?.showNext(attempt: 0)
        }
    }
}

private final class LinkedToast: SPIndicatorView {
    var onDismiss: (() -> Void)?
    private var open: (() -> Void)?

    func enableSwipeDismissal() {
        let swipe = UISwipeGestureRecognizer(target: self, action: #selector(dismiss))
        swipe.direction = .up
        addGestureRecognizer(swipe)
    }

    override func dismiss() { onDismiss?() }

    func link(_ open: @escaping () -> Void) {
        self.open = open
        accessibilityTraits.insert(.button)
        accessibilityHint = String(localized: "Opens Tasks")
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
    }

    @objc private func tapped() { _ = accessibilityActivate() }

    override func accessibilityActivate() -> Bool {
        guard let open else { return super.accessibilityActivate() }
        self.open = nil
        dismiss()
        open()
        return true
    }
}

private final class PassthroughWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        if hit === self || hit === rootViewController?.view {
            return nil
        }
        return hit
    }
}
