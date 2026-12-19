import AlertController
import Combine
import FilaBackendUI
import FilaProtocol
import SnapKit
import Then
import UIKit

/// AlertController 承载任务进度；有任务记录时可以收起并找回。
final class OperationCoverViewController: FilaCardContentViewController {
    /// What the card shows and how it stops the work. The card renders
    /// nothing else, so both kinds of work look and behave the same.
    struct Source {
        struct Snapshot {
            var title: String
            var subtitle: String
            var progress: JobProgress?
            var isCancellable: Bool
        }

        /// Nil once the work is over; the card then closes itself.
        let snapshot: @MainActor () -> Snapshot?
        let changes: AnyPublisher<Void, Never>
        let cancel: @MainActor () -> Void
        var minimize: (@MainActor () -> Void)?

        /// A job's row in `center`.
        @MainActor
        static func operation(_ id: UUID, in center: OperationCenter) -> Source {
            let running: @MainActor () -> OperationCenter.Operation? = {
                center.operations.first {
                    guard $0.id == id, case .running = $0.state else { return false }
                    return true
                }
            }
            var source = Source(
                snapshot: {
                    running().map { Snapshot(title: $0.title, subtitle: $0.subtitle, progress: $0.progress, isCancellable: $0.isCancellable) }
                },
                changes: center.$operations.map { _ in }.eraseToAnyPublisher(),
                cancel: {
                    guard let operation = running(), operation.isCancellable else { return }
                    center.cancel(operation)
                },
            )
            if running()?.kind.canReopen == true { source.minimize = { center.minimize(id) } }
            return source
        }
    }

    private let source: Source
    private var observation: AnyCancellable?
    private var isClosing = false
    /// Fires when this card has finished leaving the screen, exactly once.
    private var onDismiss: (() -> Void)?
    private var progressAnimation: (from: Float, to: Float, started: CFTimeInterval, link: CADisplayLink)?

    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let bar = UIProgressView(progressViewStyle: .default)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let separator = UIView()
    private var separatorHeight: Constraint?
    private let countLabel = UILabel()
    private var cancelButton: UIButton!

    /// `shown` runs once the card is on its way onto the screen and `dismissed`
    /// once it is off again — neither runs at all where the job finished inside
    /// the reveal delay and no card was ever presented. A caller with an alert
    /// of its own needs both: one presented into this card's presentation or
    /// dismissal never appears.
    static func present(
        _ source: Source,
        from presenter: UIViewController,
        delayed: Bool = true,
        shown: @escaping () -> Void = {},
        dismissed: @escaping () -> Void = {},
    ) {
        Task { @MainActor [weak presenter] in
            if delayed { try? await Task.sleep(nanoseconds: UInt64(StatusView.revealDelay * 1_000_000_000)) }
            guard let presenter, presenter.viewIfLoaded?.window != nil,
                  presenter.presentedViewController == nil, !presenter.isBeingDismissed,
                  source.snapshot() != nil else { return }
            let content = OperationCoverViewController(source: source)
            content.onDismiss = dismissed
            let alert = AlertViewController(contentViewController: content)
            presenter.present(alert, animated: true) { content.update() }
            // At the start, not in the completion: a job that ends mid-animation
            // closes the card the moment it lands, and whatever waits on it must
            // not be presented in between. A refused presentation sets nothing.
            if alert.presentingViewController != nil {
                shown()
            }
        }
    }

    private init(source: Source) {
        self.source = source
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        build()
        update()
        observation = source.changes
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.update() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        update()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        observation = nil
        stopProgressAnimation()
        // 无论谁关闭进度卡，等待关闭的调用方只收到一次通知。
        let dismissed = onDismiss
        onDismiss = nil
        dismissed?()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            cancelButton?.setNeedsUpdateConfiguration()
        }
        if previousTraitCollection?.displayScale != traitCollection.displayScale {
            separatorHeight?.update(offset: Self.hairline(in: traitCollection))
        }
    }

    /// One pixel of the display the card is on, read from its traits rather
    /// than from a screen fixed in advance; a point until it has a display.
    private static func hairline(in traits: UITraitCollection) -> CGFloat {
        1 / max(traits.displayScale, 1)
    }

    private func build() {
        let artwork = UIImageView(image: AlertControllerConfiguration.alertImage).then {
            $0.contentMode = .scaleAspectFill
            $0.layer.cornerRadius = 12
            $0.layer.cornerCurve = .continuous
            $0.clipsToBounds = true
            $0.isAccessibilityElement = false
        }
        artwork.snp.makeConstraints { $0.size.equalTo(64) }
        titleLabel.do {
            $0.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 17, weight: .semibold))
            $0.adjustsFontForContentSizeCategory = true
            $0.textAlignment = .center
            $0.numberOfLines = 0
            $0.setContentCompressionResistancePriority(.required, for: .vertical)
        }
        for label in [subtitleLabel, countLabel] {
            label.do {
                $0.font = .preferredFont(forTextStyle: .footnote)
                $0.adjustsFontForContentSizeCategory = true
                $0.textAlignment = .center
                $0.textColor = .secondaryLabel
                $0.numberOfLines = 0
                $0.setContentCompressionResistancePriority(.required, for: .vertical)
            }
        }
        subtitleLabel.textColor = .label
        subtitleLabel.numberOfLines = 2
        subtitleLabel.lineBreakMode = .byTruncatingMiddle
        spinner.hidesWhenStopped = true
        bar.progressTintColor = AlertControllerConfiguration.accentColor
        let gauge = UIView()
        gauge.addSubview(bar)
        gauge.addSubview(spinner)
        gauge.snp.makeConstraints { $0.height.equalTo(24) }
        bar.snp.makeConstraints { $0.leading.trailing.centerY.equalToSuperview() }
        spinner.snp.makeConstraints { $0.center.equalToSuperview() }
        separator.backgroundColor = AlertControllerConfiguration.separatorColor
        separator.snp.makeConstraints { separatorHeight = $0.height.equalTo(Self.hairline(in: traitCollection)).constraint }

        let actions = FilaCardButtons()
        let cancelTitle = source.minimize == nil ? String(localized: "Cancel") : String(localized: "Cancel Task")
        cancelButton = actions.add(cancelTitle, role: .cancel) { [weak self] in
            guard let self, source.snapshot()?.isCancellable == true else { return }
            // Before the card leaves, not after: work that ends during the
            // dismissal was still cancelled, and the callers wait for the
            // card to be gone before presenting anything.
            source.cancel()
            close()
        }
        if let minimize = source.minimize {
            actions.add(String(localized: "Minimize"), role: .normal) { [weak self] in
                minimize()
                self?.close()
            }
        }

        let stack = UIStackView(arrangedSubviews: [
            artwork, titleLabel, subtitleLabel, separator, gauge, countLabel, actions,
        ]).then {
            $0.axis = .vertical
            $0.alignment = .center
            $0.spacing = 16
            $0.setCustomSpacing(8, after: gauge)
        }
        // Keep the same compact card at ordinary text sizes. The content can
        // scroll when accessibility text or a short window exceeds its height.
        let scroll = UIScrollView()
        view.addSubview(scroll)
        scroll.snp.makeConstraints { $0.edges.equalToSuperview() }
        scroll.addSubview(stack)
        stack.snp.makeConstraints {
            $0.edges.equalTo(scroll.contentLayoutGuide).inset(16)
            $0.width.equalTo(scroll.frameLayoutGuide).offset(-32)
        }
        view.snp.makeConstraints { $0.height.equalTo(stack).offset(32).priority(.high) }
        for child in stack.arrangedSubviews where child !== artwork {
            child.snp.makeConstraints { $0.width.equalTo(stack) }
        }
    }

    private func update() {
        guard !isClosing else { return }
        guard let snapshot = source.snapshot() else {
            // The first observation can arrive while the card is presenting.
            if parent?.presentingViewController != nil, parent?.isBeingPresented == false {
                close()
            }
            return
        }
        titleLabel.text = snapshot.title
        // One description, not two: the item being worked on now, falling back
        // to what the job is about before the first progress report names one.
        let current = snapshot.progress.map { ($0.currentPath as NSString).lastPathComponent } ?? ""
        let description = current.isEmpty ? snapshot.subtitle : current
        subtitleLabel.text = description.isEmpty ? String(localized: "Preparing…") : description
        if let fraction = snapshot.progress?.fraction {
            updateProgress(Float(fraction))
            bar.isHidden = false
            spinner.stopAnimating()
        } else {
            stopProgressAnimation()
            bar.isHidden = true
            spinner.startAnimating()
        }
        // A rule above a spinner divides the card into nothing. It earns its
        // place only when there is a bar under it.
        separator.isHidden = bar.isHidden
        countLabel.text = snapshot.progress.map(Self.count(for:))
        countLabel.isHidden = countLabel.text?.isEmpty != false
        cancelButton.isEnabled = snapshot.isCancellable
    }

    private func close(completion: @escaping () -> Void = {}) {
        guard !isClosing, let alert = parent else { return }
        isClosing = true
        observation = nil
        stopProgressAnimation()
        cancelButton.isEnabled = false
        alert.dismiss(animated: true, completion: completion)
    }

    private func updateProgress(_ target: Float) {
        let previousTarget = progressAnimation?.to ?? bar.progress
        guard target > 0, target >= previousTarget, !bar.isHidden,
              view.window != nil, !UIAccessibility.isReduceMotionEnabled
        else {
            stopProgressAnimation()
            bar.setProgress(target, animated: false)
            return
        }
        guard target != previousTarget else { return }
        // Continue from the displayed value, without finishing the old spring.
        progressAnimation?.link.invalidate()
        let link = CADisplayLink(target: ProgressTick(owner: self), selector: #selector(ProgressTick.advance(_:)))
        progressAnimation = (bar.progress, target, CACurrentMediaTime(), link)
        link.add(to: .main, forMode: .common)
    }

    private func advanceProgress(_ link: CADisplayLink) {
        guard let animation = progressAnimation else { return }
        let elapsed = max(0, link.timestamp - animation.started)
        guard elapsed < 0.35, view.window != nil, !UIAccessibility.isReduceMotionEnabled else {
            stopProgressAnimation()
            return
        }
        // Unit-step response of a spring with damping ratio 0.9. Drive the
        // native bar directly: its built-in animation has no spring control.
        let damping = 0.9
        let frequency = 24.0
        let root = sqrt(1 - damping * damping)
        let phase = frequency * root * elapsed
        let response = 1 - exp(-damping * frequency * elapsed) * (cos(phase) + damping / root * sin(phase))
        let fraction = Float(min(1, max(0, response)))
        bar.setProgress(animation.from + (animation.to - animation.from) * fraction, animated: false)
    }

    private func stopProgressAnimation() {
        guard let animation = progressAnimation else { return }
        animation.link.invalidate()
        progressAnimation = nil
        bar.setProgress(animation.to, animated: false)
    }

    /// CADisplayLink retains its target; this proxy never retains the card.
    @MainActor
    private final class ProgressTick: NSObject {
        private weak var owner: OperationCoverViewController?

        init(owner: OperationCoverViewController) {
            self.owner = owner
        }

        @objc func advance(_ link: CADisplayLink) {
            guard let owner else { link.invalidate(); return }
            owner.advanceProgress(link)
        }
    }

    private static func count(for progress: JobProgress) -> String {
        var parts: [String] = []
        if progress.itemsTotal > 0 {
            parts.append(String(format: String(localized: "%lld of %lld"), progress.itemsDone, progress.itemsTotal))
        }
        if progress.bytesTotal > 0 {
            parts.append(String(
                format: String(localized: "%@ of %@"),
                FilePresentation.byteLabel(progress.bytesDone),
                FilePresentation.byteLabel(progress.bytesTotal),
            ))
        } else if progress.bytesDone > 0 {
            parts.append(FilePresentation.byteLabel(progress.bytesDone))
        }
        return parts.joined(separator: " · ")
    }
}
