import AVKit
import FilaLog
import SnapKit
import UIKit

@available(iOS 16.0, *)
final class VideoRotationViewController: UIViewController, UIViewControllerTransitioningDelegate, UIViewControllerAnimatedTransitioning {
    private let entrySurface = UIView()
    private let preview: AVPlayerViewController
    private weak var previewParent: UIViewController?
    private weak var previewContainer: UIView?

    private let native: AVPlayerViewController
    private let original: UIInterfaceOrientation
    private var orientations: UIInterfaceOrientationMask
    private var afterRotation: (() -> Void)?
    private var exitSnapshot: UIImageView?
    private var didOpen = false
    private(set) var isReturningToPreview = false
    private let onPlayerClosed: () -> Void

    init(native: AVPlayerViewController, preview: AVPlayerViewController, original: UIInterfaceOrientation, onPlayerClosed: @escaping () -> Void) {
        self.native = native
        self.preview = preview
        previewParent = preview.parent
        previewContainer = preview.view.superview
        self.original = original
        self.onPlayerClosed = onPlayerClosed
        orientations = original.isLandscape ? .landscape : .portrait
        super.init(nibName: nil, bundle: nil)
        native.transitioningDelegate = self
        modalPresentationStyle = .overFullScreen
        modalPresentationCapturesStatusBarAppearance = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { original }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { orientations }
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }

    override func loadView() {
        view = UIView()
        view.backgroundColor = .clear
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard afterRotation == nil, !isBeingDismissed else { return }
        if didOpen {
            exitSnapshot?.removeFromSuperview()
            exitSnapshot = nil
            restorePreviewSurface()
            onPlayerClosed()
            dismiss(animated: false)
        } else {
            let frame = preview.view.convert(preview.view.bounds, to: view)
            native.loadViewIfNeeded()
            entrySurface.frame = frame
            view.addSubview(entrySurface)
            movePreview(to: self, container: entrySurface)
            entrySurface.layoutIfNeeded()
            rotate(to: .landscape) { [weak self] in
                guard let self, !isBeingDismissed, native.player != nil else { return }
                didOpen = true
                view.backgroundColor = .black
                present(native, animated: false)
            }
        }
    }

    private func restorePreviewSurface() {
        guard preview.parent === self, let previewParent, let previewContainer else { return }
        movePreview(to: previewParent, container: previewContainer)
        previewContainer.layoutIfNeeded()
        entrySurface.removeFromSuperview()
        view.backgroundColor = .clear
    }

    private func movePreview(to parent: UIViewController, container: UIView) {
        preview.willMove(toParent: nil)
        preview.view.snp.removeConstraints()
        preview.view.removeFromSuperview()
        preview.removeFromParent()
        parent.addChild(preview)
        container.addSubview(preview.view)
        preview.view.snp.makeConstraints { $0.edges.equalToSuperview() }
        preview.didMove(toParent: parent)
    }

    private func rotate(to target: UIInterfaceOrientationMask, then completion: @escaping () -> Void) {
        guard let scene = (native.viewIfLoaded?.window ?? view.window)?.windowScene else { return }
        orientations = target
        if scene.effectiveGeometry.interfaceOrientation.isLandscape == (target == .landscape) {
            completion()
            return
        }
        afterRotation = completion
        setNeedsUpdateOfSupportedInterfaceOrientations()
        presentingViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: target)) { [weak self] error in
            FilaLog.warning("video rotation: \(error)")
            self?.finishRotation()
        }
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        guard afterRotation != nil else { return }
        coordinator.animate(alongsideTransition: { [weak self] _ in
            guard let self else { return }
            if !didOpen { view.backgroundColor = .black }
            guard let surface = didOpen ? exitSnapshot : entrySurface else { return }
            let aspect = preview.player?.currentItem?.presentationSize ?? surface.bounds.size
            let source = AVMakeRect(aspectRatio: aspect, insideRect: surface.bounds)
            let dest = AVMakeRect(aspectRatio: aspect, insideRect: CGRect(origin: .zero, size: size))
            guard source.width.isFinite, source.width > 0, dest.width.isFinite else { return }
            let scale = dest.width / source.width
            surface.center = CGPoint(x: size.width / 2, y: size.height / 2)
            surface.transform = CGAffineTransform(scaleX: scale, y: scale)
        }) { [weak self] _ in self?.finishRotation() }
    }

    func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        guard dismissed === native else { return nil }
        guard !isReturningToPreview, exitSnapshot == nil, let window = native.view.window,
              let scene = window.windowScene,
              scene.effectiveGeometry.interfaceOrientation.isLandscape != original.isLandscape else { return self }
        let bounds = native.view.bounds
        guard let image = playbackControlsImage() else { return self }
        let surface = UIImageView(image: image)
        surface.frame = native.view.convert(bounds, to: window)
        surface.isUserInteractionEnabled = false
        window.addSubview(surface)
        exitSnapshot = surface
        return self
    }

    private func playbackControlsImage() -> UIImage? {
        guard let root = native.viewIfLoaded, var overlay = native.contentOverlayView else { return nil }
        var controls: [UIView] = []
        while overlay !== root {
            guard let parent = overlay.superview,
                  let index = parent.subviews.firstIndex(of: overlay) else { return nil }
            controls += parent.subviews.dropFirst(index + 1).filter { !$0.isHidden && $0.alpha > 0 }
            overlay = parent
        }
        return UIGraphicsImageRenderer(bounds: root.bounds).image { _ in
            for control in controls {
                control.drawHierarchy(in: control.convert(control.bounds, to: root), afterScreenUpdates: false)
            }
        }
    }

    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval { 0 }

    func animateTransition(using context: UIViewControllerContextTransitioning) {
        if context.transitionWasCancelled {
            exitSnapshot?.removeFromSuperview()
            exitSnapshot = nil
            context.completeTransition(false)
            return
        }
        let target: UIInterfaceOrientationMask = original.isLandscape ? .landscape : .portrait
        guard let scene = native.view.window?.windowScene, scene.effectiveGeometry.interfaceOrientation.isLandscape != original.isLandscape else {
            context.completeTransition(true)
            return
        }
        context.completeTransition(false)
        guard !isReturningToPreview else { return }
        isReturningToPreview = true
        native.view.isUserInteractionEnabled = false
        if let exitSnapshot {
            native.view.addSubview(exitSnapshot)
            exitSnapshot.center = CGPoint(x: native.view.bounds.midX, y: native.view.bounds.midY)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            rotate(to: target) { [weak self] in
                self?.restorePreviewSurface()
                self?.native.dismiss(animated: false)
            }
        }
    }

    private func finishRotation() {
        let completion = afterRotation
        afterRotation = nil
        completion?()
    }
}
