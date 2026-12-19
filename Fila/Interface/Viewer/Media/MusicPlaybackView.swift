import FilaBackendUI
import SnapKit
import Then
import UIKit

final class MusicPlaybackView: UIView {
    let timeline = PlaybackTimeline(color: .systemBlue, trackColor: .systemFill, textColor: .secondaryLabel)

    private let artwork = UIImageView().then {
        $0.contentMode = .scaleAspectFill
        $0.clipsToBounds = true
    }
    private let track = UILabel().then {
        $0.font = UIFontMetrics(forTextStyle: .title2).scaledFont(for: .systemFont(ofSize: 24, weight: .semibold))
        $0.adjustsFontForContentSizeCategory = true
        $0.numberOfLines = 2
    }
    private let artist = UILabel().then {
        $0.font = .preferredFont(forTextStyle: .subheadline)
        $0.adjustsFontForContentSizeCategory = true
        $0.textColor = .secondaryLabel
        $0.numberOfLines = 2
        $0.isHidden = true
    }

    let queue: UIButton
    let shuffle: UIButton
    let previous: UIButton
    let play: UIButton
    let nextButton: UIButton
    let repeatButton: UIButton

    init(onQueue: @escaping () -> Void, onShuffle: @escaping () -> Void,
         onPrevious: @escaping () -> Void, onPlay: @escaping () -> Void,
         onNext: @escaping () -> Void, onRepeat: @escaping () -> Void)
    {
        queue = .playbackButton("list.bullet", label: String(localized: "Playback Queue"), tint: .systemBlue, action: onQueue)
        shuffle = .playbackButton("shuffle", label: String(localized: "Shuffle"), tint: .secondaryLabel, size: 17, action: onShuffle)
        previous = .playbackButton("backward.end.fill", label: String(localized: "Previous Track"), action: onPrevious)
        play = .playbackButton("play.fill", label: String(localized: "Play"), tint: .systemBackground, size: 24, action: onPlay)
        nextButton = .playbackButton("forward.end.fill", label: String(localized: "Next Track"), action: onNext)
        repeatButton = .playbackButton("repeat", label: String(localized: "Repeat Off"), tint: .secondaryLabel, size: 17, action: onRepeat)
        super.init(frame: .zero)

        if #available(iOS 26.0, *) {
            queue.usePlaybackGlass()
            play.usePlaybackGlass(prominent: true)
        } else {
            queue.backgroundColor = .tertiarySystemFill
            queue.layer.cornerRadius = 13
            play.backgroundColor = .label
            play.layer.cornerRadius = 28
        }

        let scroll = UIScrollView().then { $0.alwaysBounceVertical = false }
        let page = UIView()
        let content = UIStackView(arrangedSubviews: [makeCover(), makeTrackRow(), timeline, makeTransport()]).then {
            $0.axis = .vertical
            $0.spacing = 7
            $0.setCustomSpacing(20, after: $0.arrangedSubviews[0])
            $0.setCustomSpacing(14, after: timeline)
        }
        addSubview(scroll)
        scroll.addSubview(page)
        page.addSubview(content)
        scroll.snp.makeConstraints { make in
            make.edges.equalTo(safeAreaLayoutGuide)
        }
        let frame = scroll.frameLayoutGuide
        page.snp.makeConstraints { make in
            make.edges.equalTo(scroll.contentLayoutGuide)
            make.width.equalTo(frame)
            make.height.greaterThanOrEqualTo(frame)
            make.height.equalTo(frame).priority(.medium)
        }
        content.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.top.greaterThanOrEqualToSuperview().offset(20)
            make.bottom.lessThanOrEqualToSuperview().inset(20)
            make.width.equalTo(frame.snp.width).multipliedBy(0.78).priority(.high)
            make.width.lessThanOrEqualTo(320)
            make.width.lessThanOrEqualTo(frame.snp.width).offset(-32)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    func show(title: String, artist artistName: String?, cover: UIImage?) {
        track.text = title
        artist.text = artistName
        artist.isHidden = artistName == nil
        artwork.image = cover
        artwork.isHidden = cover == nil
    }

    private func makeCover() -> UIView {
        let cover = UIView().then {
            $0.backgroundColor = .secondarySystemBackground
            $0.clipsToBounds = true
            $0.layer.cornerRadius = 16
        }
        let note = UIImageView(image: UIImage(systemName: "music.note")).then {
            $0.preferredSymbolConfiguration = .init(pointSize: 42, weight: .light)
            $0.tintColor = .systemBlue
            $0.contentMode = .center
        }
        let disc = UIImageView(image: UIImage(systemName: "circle.fill")).then {
            $0.tintColor = UIColor.systemBlue.withAlphaComponent(0.10)
            $0.contentMode = .scaleAspectFit
        }
        cover.addSubview(disc)
        cover.addSubview(note)
        cover.addSubview(artwork)
        cover.snp.makeConstraints { make in make.height.equalTo(cover.snp.width) }
        disc.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.width.height.equalTo(cover.snp.width).multipliedBy(0.43)
        }
        note.snp.makeConstraints { make in make.center.equalToSuperview() }
        artwork.snp.makeConstraints { make in make.edges.equalToSuperview() }
        return cover
    }

    private func makeTrackRow() -> UIStackView {
        let names = UIStackView(arrangedSubviews: [track, artist]).then {
            $0.axis = .vertical
            $0.spacing = 4
        }
        let row = UIStackView(arrangedSubviews: [names, queue]).then {
            $0.alignment = .center
            $0.spacing = 8
        }
        row.snp.makeConstraints { make in make.height.greaterThanOrEqualTo(52) }
        queue.snp.makeConstraints { make in make.width.height.equalTo(FilaUI.minimumTapTarget) }
        return row
    }

    private func makeTransport() -> UIStackView {
        let leading = UIStackView(arrangedSubviews: [shuffle, previous]).then { $0.distribution = .fillEqually }
        let trailing = UIStackView(arrangedSubviews: [nextButton, repeatButton]).then { $0.distribution = .fillEqually }
        let row = UIStackView(arrangedSubviews: [leading, play, trailing]).then { $0.alignment = .center }
        play.snp.makeConstraints { make in make.width.height.equalTo(56) }
        leading.snp.makeConstraints { make in
            make.width.equalTo(trailing)
            make.height.equalTo(FilaUI.minimumTapTarget)
        }
        trailing.snp.makeConstraints { make in make.height.equalTo(FilaUI.minimumTapTarget) }
        return row
    }
}
