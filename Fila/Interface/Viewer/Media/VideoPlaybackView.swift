import FilaBackendUI
import SnapKit
import Then
import UIKit

final class VideoPlaybackView: UIView {
    let surface = UIView()
    let timeline = PlaybackTimeline(color: .tintColor, trackColor: .tertiaryLabel, textColor: .secondaryLabel)
    var onPlay: (() -> Void)?
    var onFullscreen: (() -> Void)?

    private(set) lazy var play = UIButton.playbackButton(
        "play.fill", label: String(localized: "Play"), tint: .tintColor,
    ) { [weak self] in self?.onPlay?() }
    private lazy var fullscreen = UIButton.playbackButton(
        "arrow.up.left.and.arrow.down.right", label: String(localized: "Full Screen"), tint: .tintColor,
    ) { [weak self] in self?.onFullscreen?() }
    private lazy var controls = UIStackView(arrangedSubviews: [play, timeline, fullscreen]).then {
        $0.alignment = .center
        $0.spacing = FilaUI.Spacing.medium
    }

    init() {
        super.init(frame: .zero)
        backgroundColor = .systemBackground
        if #available(iOS 26.0, *) {
            play.usePlaybackGlass()
            fullscreen.usePlaybackGlass()
        }
        fullscreen.isEnabled = false
        addSubview(surface)
        addSubview(controls)
        surface.snp.makeConstraints { make in
            make.top.equalTo(safeAreaLayoutGuide)
            make.leading.trailing.equalToSuperview()
            make.bottom.equalTo(controls.snp.top)
        }
        controls.snp.makeConstraints { make in
            make.leading.trailing.equalTo(safeAreaLayoutGuide).inset(FilaUI.Spacing.medium)
            make.bottom.equalTo(safeAreaLayoutGuide)
            make.height.equalTo(FilaUI.minimumTapTarget + FilaUI.Spacing.compact)
        }
        for button in [play, fullscreen] {
            button.snp.makeConstraints { make in make.width.height.equalTo(FilaUI.minimumTapTarget) }
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not used") }

    func setFullscreenAvailable(_ available: Bool) {
        fullscreen.isEnabled = available
    }

    func showFailure(_ status: UIView) {
        controls.isHidden = true
        addSubview(status)
        status.snp.makeConstraints { make in make.edges.equalTo(safeAreaLayoutGuide) }
    }
}
