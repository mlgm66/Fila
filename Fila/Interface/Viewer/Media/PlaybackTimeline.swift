import AVFoundation
import FilaBackendUI
import SnapKit
import Then
import UIKit

final class PlaybackTimeline: UIView {
    private final class Slider: UISlider {
        override func trackRect(forBounds bounds: CGRect) -> CGRect {
            let track = super.trackRect(forBounds: bounds)
            return CGRect(x: track.minX, y: track.midY - 7, width: track.width, height: 4)
        }
    }

    private static let clock = DateComponentsFormatter().then {
        $0.allowedUnits = [.minute, .second]
        $0.zeroFormattingBehavior = .pad
        $0.unitsStyle = .positional
    }

    private let slider = Slider().then {
        $0.isEnabled = false
        $0.accessibilityLabel = String(localized: "Playback Position")
    }
    private let elapsed = makeTimeLabel()
    private let total = makeTimeLabel()
    var onSeek: ((Double) -> Void)?

    init(color: UIColor, trackColor: UIColor, textColor: UIColor) {
        super.init(frame: .zero)
        let thumb = UIGraphicsImageRenderer(size: CGSize(width: 12, height: 12)).image { context in
            UIColor.white.setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 0, y: 0, width: 12, height: 12))
        }.withRenderingMode(.alwaysTemplate)
        slider.do {
            $0.tintColor = color
            $0.minimumTrackTintColor = color
            $0.maximumTrackTintColor = trackColor
            $0.setThumbImage(thumb, for: .normal)
            $0.addTarget(self, action: #selector(changePosition), for: .valueChanged)
            $0.addTarget(self, action: #selector(commitPosition), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        }
        addSubview(slider)
        slider.snp.makeConstraints { make in
            make.edges.equalToSuperview()
            make.height.equalTo(FilaUI.minimumTapTarget)
        }
        elapsed.textColor = textColor
        total.textColor = textColor
        addSubview(elapsed)
        addSubview(total)
        elapsed.snp.makeConstraints { make in
            make.leading.equalToSuperview()
            make.bottom.equalToSuperview().inset(3)
        }
        total.snp.makeConstraints { make in
            make.trailing.equalToSuperview()
            make.bottom.equalTo(elapsed)
        }
        update(position: 0, duration: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    func update(position: Double, duration: Double?) {
        guard !slider.isTracking else { return }
        slider.isEnabled = duration != nil
        slider.maximumValue = Float(duration ?? 1)
        slider.value = Float(position)
        total.text = duration.map(Self.label) ?? "–:––"
        updatePosition()
    }

    private static func label(_ seconds: Double) -> String {
        let value = seconds.rounded(.down)
        if value >= 3600 {
            clock.allowedUnits = [.hour, .minute, .second]
        } else {
            clock.allowedUnits = [.minute, .second]
        }
        return clock.string(from: value) ?? "0:00"
    }

    private static func makeTimeLabel() -> UILabel {
        UILabel().then {
            $0.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            $0.isAccessibilityElement = false
        }
    }

    private func updatePosition() {
        elapsed.text = Self.label(Double(slider.value))
        slider.accessibilityValue = [elapsed.text, total.text].compactMap { $0 }.joined(separator: " / ")
    }

    @objc private func changePosition() {
        updatePosition()
        if !slider.isTracking { commitPosition() }
    }

    @objc private func commitPosition() {
        onSeek?(Double(slider.value))
    }
}

extension UIButton {
    static func playbackButton(
        _ symbol: String,
        label: String,
        tint: UIColor = .label,
        size: CGFloat = 20,
        action: @escaping () -> Void,
    ) -> UIButton {
        UIButton(type: .system).then {
            $0.tintColor = tint
            $0.setPreferredSymbolConfiguration(.init(pointSize: size, weight: .medium), forImageIn: .normal)
            $0.setPlaybackSymbol(symbol, label: label)
            $0.addAction(UIAction { _ in action() }, for: .touchUpInside)
        }
    }

    @available(iOS 26.0, *)
    func usePlaybackGlass(prominent: Bool = false) {
        var style: UIButton.Configuration = prominent ? .prominentGlass() : .glass()
        style.image = image(for: .normal)
        style.preferredSymbolConfigurationForImage = preferredSymbolConfigurationForImage(in: .normal)
        style.contentInsets = .zero
        style.baseForegroundColor = prominent ? .white : tintColor
        if prominent { style.baseBackgroundColor = .systemBlue }
        configuration = style
    }

    func setPlaybackSymbol(_ symbol: String, label: String) {
        let image = UIImage(systemName: symbol)
        if configuration != nil {
            configuration?.image = image
        } else {
            setImage(image, for: .normal)
        }
        accessibilityLabel = label
    }
}
