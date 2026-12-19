import AVFoundation
import AVKit
import FilaMedia
import ImageIO
import MediaPlayer
import UIKit

/// One music document owns the system controls at a time. Retained hidden tabs
/// keep their player and position, but cannot publish metadata or clear a newer
/// document's controls. Ownership follows playback, not view appearance.
@MainActor
final class AudioNowPlayingSession {
    private weak static var owner: AudioNowPlayingSession?
    private static var ownerID: UUID?
    private weak static var videoController: AVPlayerViewController?
    private static var commands: [(MPRemoteCommand, Any, Bool)] = []
    private static var skipIntervals: ([NSNumber], [NSNumber])?

    private let id = UUID()
    private let player: AVPlayer?
    private let audio: AVAudioPlayer?
    private let onAudioChange: (() -> Void)?
    private var elapsed: Double { audio?.currentTime ?? player?.currentTime().seconds ?? 0 }
    private var rate: Float { audio.map { $0.isPlaying ? 1 : 0 } ?? player?.rate ?? 0 }
    private var info: [String: Any]
    private var observations: [NSKeyValueObservation] = []
    private var notifications: [NSObjectProtocol] = []
    private var metadataTask: Task<Void, Never>?
    /// A resume waiting on the audio session. Playback starts only while this
    /// is still the token it was given: a pause, a stop or a second toggle in
    /// the meantime clears it, and the late activation then plays nothing.
    private var pendingResume: UUID?

    init(audio: AVAudioPlayer, fileName: String, onChange: @escaping () -> Void) {
        player = nil
        self.audio = audio
        onAudioChange = onChange
        info = Self.initialInfo(fileName)
        observeAudioSession()
    }

    private static func initialInfo(_ fileName: String) -> [String: Any] {
        [
            MPMediaItemPropertyTitle: fileName,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyIsLiveStream: false,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
    }

    init(player: AVPlayer, asset: AVAsset, fileName: String, metadataLoaded: @escaping (AudioMetadata, UIImage?) -> Void) {
        self.player = player
        audio = nil
        onAudioChange = nil
        info = Self.initialInfo(fileName)
        observations = [
            player.observe(\.rate, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.playbackChanged() }
            },
            player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.playbackChanged() }
            },
        ]
        if let item = player.currentItem {
            observations.append(item.observe(\.duration, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.publish() }
            })
            for name in [AVPlayerItem.timeJumpedNotification, AVPlayerItem.didPlayToEndTimeNotification,
                         AVPlayerItem.failedToPlayToEndTimeNotification]
            {
                notifications.append(NotificationCenter.default.addObserver(
                    forName: name,
                    object: item,
                    queue: .main,
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.publish() }
                })
            }
        }
        observeAudioSession()
        metadataTask = Task { [weak self] in
            let metadata = await AudioMetadata.load(from: asset)
            guard !Task.isCancelled, let self else { return }
            let cover = apply(metadata)
            metadataLoaded(metadata, cover)
            publish()
        }
    }

    private func observeAudioSession() {
        for name in [AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification] {
            notifications.append(NotificationCenter.default.addObserver(
                forName: name,
                object: AVAudioSession.sharedInstance(),
                queue: .main,
            ) { [weak self] notification in
                Task { @MainActor [weak self] in self?.audioSessionChanged(notification) }
            })
        }
    }

    deinit {
        metadataTask?.cancel()
        observations.forEach { $0.invalidate() }
        notifications.forEach { NotificationCenter.default.removeObserver($0) }
        player?.pause()
        audio?.pause()
        let token = id
        Task { @MainActor in Self.release(token, deactivateAudio: true) }
    }

    func stop() {
        pause()
        Self.release(id, deactivateAudio: true)
    }

    var ownsPlayback: Bool { Self.ownerID == id }

    private func pause() {
        pendingResume = nil
        player?.pause()
        audio?.pause()
        onAudioChange?()
    }

    /// Native video playback keeps AVKit's own Now Playing integration. Yield
    /// before it starts so a late music metadata load cannot overwrite it.
    static func videoBeganPlayback(_ controller: AVPlayerViewController) {
        owner?.pause()
        if let ownerID {
            release(ownerID)
        }
        if videoController !== controller {
            videoController?.updatesNowPlayingInfoCenter = false
            if videoController?.player !== controller.player {
                videoController?.player?.pause()
            }
        }
        videoController = controller
        controller.updatesNowPlayingInfoCenter = true
    }

    func playbackChanged() {
        onAudioChange?()
        if rate > 0 {
            claim()
        }
        publish()
    }

    private func claim() {
        guard Self.ownerID != id else { return }
        Self.owner?.pause()
        Self.videoController?.updatesNowPlayingInfoCenter = false
        Self.videoController?.player?.pause()
        Self.videoController = nil
        if let previous = Self.ownerID {
            Self.release(previous)
        }
        Self.owner = self
        Self.ownerID = id
        AudioSessionActivation.activate()
        installCommands()
    }

    private static func release(_ token: UUID, deactivateAudio: Bool = false) {
        guard ownerID == token else { return }
        owner = nil
        ownerID = nil
        for (command, target, wasEnabled) in commands {
            command.removeTarget(target)
            command.isEnabled = wasEnabled
        }
        commands.removeAll()
        if let skipIntervals {
            let center = MPRemoteCommandCenter.shared()
            center.skipForwardCommand.preferredIntervals = skipIntervals.0
            center.skipBackwardCommand.preferredIntervals = skipIntervals.1
            Self.skipIntervals = nil
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        if deactivateAudio {
            AudioSessionActivation.deactivate()
        }
    }

    private func audioSessionChanged(_ notification: Notification) {
        guard Self.ownerID == id else { return }
        if notification.name == AVAudioSession.interruptionNotification,
           let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
           AVAudioSession.InterruptionType(rawValue: raw) == .began
        {
            // Resume stays an explicit user action: a delayed interruption-end
            // callback must not restart a document the user paused meanwhile.
            pause()
        } else if notification.name == AVAudioSession.routeChangeNotification,
                  let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable
        {
            pause()
        }
        publish()
    }

    private func apply(_ metadata: AudioMetadata) -> UIImage? {
        let strings: [(String, String?)] = [
            (MPMediaItemPropertyTitle, metadata.title), (MPMediaItemPropertyArtist, metadata.artist),
            (MPMediaItemPropertyAlbumTitle, metadata.album), (MPMediaItemPropertyAlbumArtist, metadata.albumArtist),
            (MPMediaItemPropertyComposer, metadata.composer), (MPMediaItemPropertyGenre, metadata.genre),
        ]
        for (key, value) in strings {
            if let value {
                info[key] = value
            }
        }
        let numbers: [(String, Int?)] = [
            (MPMediaItemPropertyAlbumTrackNumber, metadata.trackNumber),
            (MPMediaItemPropertyAlbumTrackCount, metadata.trackCount),
            (MPMediaItemPropertyDiscNumber, metadata.discNumber), (MPMediaItemPropertyDiscCount, metadata.discCount),
        ]
        for (key, value) in numbers {
            if let value {
                info[key] = value
            }
        }
        if let data = metadata.artwork,
           let source = CGImageSourceCreateWithData(data as CFData, nil),
           let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
               kCGImageSourceCreateThumbnailFromImageAlways: true,
               kCGImageSourceThumbnailMaxPixelSize: 1024,
               kCGImageSourceCreateThumbnailWithTransform: true,
           ] as CFDictionary)
        {
            let artwork = UIImage(cgImage: image)
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: artwork.size) { _ in artwork }
            return artwork
        }
        return nil
    }

    private var duration: Double? {
        guard let seconds = audio?.duration ?? player?.currentItem?.duration.seconds, seconds.isFinite, seconds > 0 else { return nil }
        return seconds
    }

    private func publish() {
        guard Self.ownerID == id else { return }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed.isFinite ? max(0, elapsed) : 0
        info[MPNowPlayingInfoPropertyPlaybackRate] = player?.timeControlStatus == .waitingToPlayAtSpecifiedRate ? 0 : rate
        info[MPMediaItemPropertyPlaybackDuration] = duration
        let center = MPRemoteCommandCenter.shared()
        center.changePlaybackPositionCommand.isEnabled = duration != nil
        center.skipForwardCommand.isEnabled = duration != nil
        center.skipBackwardCommand.isEnabled = duration != nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private enum Action {
        case play, pause, toggle, stop, seek(Double), skip(Double)
    }

    private func installCommands() {
        let center = MPRemoteCommandCenter.shared()
        add(center.playCommand) { _ in .play }
        add(center.pauseCommand) { _ in .pause }
        add(center.togglePlayPauseCommand) { _ in .toggle }
        add(center.stopCommand) { _ in .stop }
        add(center.changePlaybackPositionCommand) { event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent,
                  event.positionTime.isFinite else { return nil }
            return .seek(event.positionTime)
        }
        Self.skipIntervals = (
            center.skipForwardCommand.preferredIntervals,
            center.skipBackwardCommand.preferredIntervals,
        )
        center.skipForwardCommand.preferredIntervals = [15]
        center.skipBackwardCommand.preferredIntervals = [15]
        add(center.skipForwardCommand) { event in
            guard let event = event as? MPSkipIntervalCommandEvent, event.interval.isFinite else { return nil }
            return .skip(event.interval)
        }
        add(center.skipBackwardCommand) { event in
            guard let event = event as? MPSkipIntervalCommandEvent, event.interval.isFinite else { return nil }
            return .skip(-event.interval)
        }
    }

    private func add(_ command: MPRemoteCommand, action: @escaping (MPRemoteCommandEvent) -> Action?) {
        let wasEnabled = command.isEnabled
        let target = command.addTarget { [weak self] event in
            guard let self else { return .noSuchContent }
            guard let action = action(event) else { return .commandFailed }
            Task { @MainActor [weak self] in
                guard let self, Self.ownerID == self.id else { return }
                perform(action)
            }
            return .success
        }
        command.isEnabled = true
        Self.commands.append((command, target, wasEnabled))
    }

    private func perform(_ action: Action) {
        switch action {
        case .play: resume()
        case .pause: pause()
        case .toggle:
            // A resume still waiting on the session counts as playing, so the
            // second press of a quick double toggle cancels it.
            if rate == 0, pendingResume == nil {
                resume()
            } else {
                pause()
            }
        case .stop: stop()
        case let .seek(seconds): seek(to: seconds)
        case let .skip(seconds): seek(to: elapsed + seconds)
        }
        publish()
    }

    private func resume() {
        guard pendingResume == nil else { return }
        if let duration, elapsed >= duration {
            seek(to: 0)
        }
        let token = UUID()
        pendingResume = token
        AudioSessionActivation.activate { [weak self] in
            guard let self, pendingResume == token else { return }
            pendingResume = nil
            guard Self.ownerID == id else { return }
            if let audio {
                audio.play()
                playbackChanged()
            } else {
                player?.play()
            }
        }
    }

    private func seek(to seconds: Double) {
        guard seconds.isFinite, let duration else { return }
        let target = min(max(seconds, 0), duration)
        if let audio {
            audio.currentTime = target
            playbackChanged()
            return
        }
        player?.seek(to: CMTime(seconds: target, preferredTimescale: 600)) { [weak self] _ in
            Task { @MainActor [weak self] in self?.publish() }
        }
    }
}
