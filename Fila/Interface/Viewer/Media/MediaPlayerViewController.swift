import AVFoundation
import AVKit
import FilaBackendUI
import FilaFormats
import FilaLog
import FilaMedia
import FilaProtocol
import SnapKit
import UIKit

final class MediaPlayerViewController: TabContentViewController {
    private enum RepeatMode: Int {
        case off, queue, track
    }

    private var trackPath: String
    private let file: DescriptorFile
    private let includeFolder: Bool
    private let isVideo: Bool

    private var music: MusicPlaybackView?
    private var video: VideoPlaybackView?
    private var videoController: AVPlayerViewController?
    private var fullscreen: AVPlayerViewController?
    private weak var rotationHost: UIViewController?

    private var media: DescriptorAsset?
    private var player: AVPlayer?
    private var coreAudio: AVAudioPlayer?
    private var audioLoad: Task<Void, Never>?
    private var audioTick: Task<Void, Never>?
    private var nowPlaying: AudioNowPlayingSession?
    private var observations: [NSKeyValueObservation] = []
    private var notifications: [NSObjectProtocol] = []
    private var timeObserver: Any?
    private var startsOnAppearance = true
    private var pendingStart: UUID?
    private var pendingSeek: (id: UUID, position: Double)?
    private var videoEnded = false
    private var fullscreenSeekCheck: Task<Void, Never>?
    private var failureView: StatusView?

    private var folderTracks: [String]
    private var queue: [String]
    private var queueTask: Task<Void, Never>?
    private var trackEndedWhileLoadingQueue = false
    private var trackTask: (path: String, task: Task<Void, Never>)?
    private weak var queueView: MusicPlaybackQueueViewController?
    private var repeatMode = RepeatMode.off
    private var shuffles = false

    private var container: ViewerContainerViewController? {
        parent as? ViewerContainerViewController
    }

    private var fileName: String {
        (trackPath as NSString).lastPathComponent
    }

    init(details: FileDetails, file: DescriptorFile, isVideo: Bool, includeFolder: Bool = false) {
        trackPath = details.path
        self.file = file
        self.isVideo = isVideo
        self.includeFolder = includeFolder
        folderTracks = [details.path]
        queue = [details.path]
        super.init(nibName: nil, bundle: nil)
        title = isVideo ? fileName : String(localized: "Music")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    deinit {
        audioLoad?.cancel()
        audioTick?.cancel()
        queueTask?.cancel()
        trackTask?.task.cancel()
        fullscreenSeekCheck?.cancel()
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        notifications.forEach(NotificationCenter.default.removeObserver)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        if isVideo {
            makeVideo()
        } else {
            makeMusic()
        }

        container?.confirmReplacement = { [weak self] _, perform in
            self?.trackTask?.task.cancel()
            self?.trackTask = nil
            self?.pause()
            self?.nowPlaying?.stop()
            perform()
        }

        do {
            try configurePlayer(file)
        } catch {
            showFailure(error)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if rotationHost == nil { restoreVideoPreview() }
        guard startsOnAppearance else { return }
        startsOnAppearance = false
        startPlayback()
        loadFolderTracks()
    }

    private func makeMusic() {
        let music = MusicPlaybackView(
            onQueue: { [weak self] in self?.showQueue() },
            onShuffle: { [weak self] in self?.toggleShuffle() },
            onPrevious: { [weak self] in self?.stepTrack(-1) },
            onPlay: { [weak self] in self?.togglePlayback() },
            onNext: { [weak self] in self?.stepTrack(1) },
            onRepeat: { [weak self] in self?.cycleRepeat() },
        )
        music.timeline.onSeek = { [weak self] in self?.seek(to: $0) }
        music.show(title: (fileName as NSString).deletingPathExtension, artist: nil, cover: nil)
        self.music = music
        view.addSubview(music)
        music.snp.makeConstraints { make in make.edges.equalToSuperview() }
        updateQueueControls()
    }

    private func makeVideo() {
        let video = VideoPlaybackView()
        video.onPlay = { [weak self] in self?.togglePlayback() }
        video.onFullscreen = { [weak self] in self?.enterFullscreen() }
        video.timeline.onSeek = { [weak self] in self?.seek(to: $0) }
        self.video = video
        view.addSubview(video)
        video.snp.makeConstraints { make in make.edges.equalToSuperview() }

        let controller = AVPlayerViewController()
        controller.showsPlaybackControls = false
        controller.videoGravity = .resizeAspect
        controller.updatesNowPlayingInfoCenter = false
        addChild(controller)
        controller.view.backgroundColor = .clear
        controller.view.clipsToBounds = true
        video.surface.addSubview(controller.view)
        controller.view.snp.makeConstraints { make in make.edges.equalToSuperview() }
        controller.didMove(toParent: self)
        videoController = controller
    }

    private func enterFullscreen() {
        guard fullscreen == nil, presentedViewController == nil,
              view.window != nil,
              navigationController?.transitionCoordinator == nil,
              let player, player.currentItem?.status == .readyToPlay else { return }
        let controller = AVPlayerViewController()
        let time = player.currentTime()
        let paused = player.timeControlStatus == .paused
        controller.player = player
        if paused, time.isNumeric, player.currentTime() != time {
            player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        controller.videoGravity = .resizeAspect
        controller.modalPresentationStyle = .fullScreen
        controller.exitsFullScreenWhenPlaybackEnds = false
        controller.updatesNowPlayingInfoCenter = false
        fullscreen = controller
        let size = player.currentItem?.presentationSize ?? .zero
        if #available(iOS 16.0, *), traitCollection.userInterfaceIdiom == .phone,
           size.width > size.height, let videoController, let scene = view.window?.windowScene {
            let host = VideoRotationViewController(native: controller, preview: videoController, original: scene.effectiveGeometry.interfaceOrientation) { [weak self] in
                self?.restoreVideoPreview()
            }
            rotationHost = host
            present(host, animated: false)
        } else {
            present(controller, animated: true)
        }
        if player.rate > 0 { AudioNowPlayingSession.videoBeganPlayback(controller) }
    }

    private func restoreVideoPreview() {
        guard let fullscreen, fullscreen.isBeingDismissed || fullscreen.presentingViewController == nil else { return }
        fullscreenSeekCheck?.cancel()
        if let videoController, let player, player.rate > 0 {
            AudioNowPlayingSession.videoBeganPlayback(videoController)
        }
        fullscreen.updatesNowPlayingInfoCenter = false
        fullscreen.player = nil
        self.fullscreen = nil
        if videoEnded, let player, let end = player.currentItem?.duration, end.isNumeric {
            player.seek(to: end, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        updateControls()
    }

    private func configurePlayer(_ source: DescriptorFile) throws {
        clearPlayer()
        if !isVideo, source.byteCount <= PreviewLimits.fileByteCount,
           FileFormat.isCoreAudio(head: try source.read(at: 0, count: 8), name: fileName)
        {
            loadCoreAudio(try DescriptorFile(descriptor: source.duplicate()))
            return
        }
        let media = DescriptorAsset(descriptor: try source.duplicate(), name: fileName)
        let item = AVPlayerItem(asset: media.asset)
        let player = AVPlayer(playerItem: item)
        self.media = media
        self.player = player

        if isVideo {
            videoController?.player = player
        } else {
            let name = fileName
            music?.show(title: (name as NSString).deletingPathExtension, artist: nil, cover: nil)
            nowPlaying = AudioNowPlayingSession(player: player, asset: media.asset, fileName: name) { [weak self, weak player] metadata, cover in
                guard let self, let player, self.player === player else { return }
                music?.show(title: metadata.title ?? (name as NSString).deletingPathExtension, artist: metadata.artist, cover: cover)
            }
        }

        observations = [
            item.observe(\.status, options: [.initial, .new]) { [weak self, weak player] item, _ in
                let error = item.error
                let failed = item.status == .failed
                Task { @MainActor [weak self, weak player] in
                    guard let self, let player, self.player === player else { return }
                    if failed { showFailure(error) } else { updateControls() }
                }
            },
            player.observe(\.status, options: [.new]) { [weak self] player, _ in
                guard player.status == .failed else { return }
                let error = player.error
                Task { @MainActor [weak self, weak player] in
                    guard let self, let player, self.player === player else { return }
                    showFailure(error)
                }
            },
            player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
                Task { @MainActor [weak self, weak player] in
                    guard let self, let player, self.player === player else { return }
                    if player.timeControlStatus == .playing { videoEnded = false }
                    if let video = fullscreen ?? videoController, player.rate > 0 {
                        AudioNowPlayingSession.videoBeganPlayback(video)
                    }
                    updateControls()
                }
            },
        ]

        let center = NotificationCenter.default
        notifications = [
            center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self, weak player] notification in
                let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                Task { @MainActor [weak self, weak player] in
                    guard let self, let player, self.player === player else { return }
                    showFailure(error)
                }
            },
            center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self, weak player] _ in
                Task { @MainActor [weak self, weak player] in
                    guard let self, let player, self.player === player else { return }
                    reachedEnd()
                }
            },
            center.addObserver(forName: AVPlayerItem.timeJumpedNotification, object: item, queue: .main) { [weak self, weak player] _ in
                Task { @MainActor [weak self, weak player] in
                    guard let self, let player, self.player === player else { return }
                    checkFullscreenSeek(player)
                }
            },
        ]
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateControls() }
        }
        updateControls()
    }

    private func loadCoreAudio(_ source: DescriptorFile) {
        music?.show(title: (fileName as NSString).deletingPathExtension, artist: nil, cover: nil)
        audioLoad = Task { [weak self] in
            do {
                let bytes = try await Task.detached(priority: .userInitiated) {
                    try source.readAll(limit: PreviewLimits.fileByteCount)
                }.value
                guard let self, !Task.isCancelled else { return }
                let audio = try AVAudioPlayer(data: bytes, fileTypeHint: AVFileType.caf.rawValue)
                audio.delegate = self
                guard audio.prepareToPlay() else { showFailure(nil); return }
                coreAudio = audio
                nowPlaying = AudioNowPlayingSession(audio: audio, fileName: fileName) { [weak self] in
                    self?.refreshAudio()
                }
                audioLoad = nil
                if pendingStart != nil {
                    pendingStart = nil
                    startPlayback()
                }
                updateControls()
            } catch {
                guard !Task.isCancelled else { return }
                self?.showFailure(error)
            }
        }
    }

    private func refreshAudio() {
        audioTick?.cancel()
        audioTick = nil
        updateControls()
        guard coreAudio?.isPlaying == true else { return }
        audioTick = Task { [weak self] in
            while !Task.isCancelled, self?.coreAudio?.isPlaying == true {
                do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
                self?.updateControls()
            }
        }
    }

    private func clearPlayer() {
        audioLoad?.cancel()
        audioLoad = nil
        pause()
        coreAudio?.delegate = nil
        coreAudio = nil
        audioTick?.cancel()
        audioTick = nil
        pendingSeek = nil
        videoEnded = false
        fullscreenSeekCheck?.cancel()
        observations.removeAll()
        notifications.forEach(NotificationCenter.default.removeObserver)
        notifications.removeAll()
        if let timeObserver {
            player?.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        nowPlaying?.stop()
        nowPlaying = nil
        videoController?.updatesNowPlayingInfoCenter = false
        videoController?.player = nil
        fullscreen?.updatesNowPlayingInfoCenter = false
        fullscreen?.player = nil
        player = nil
        media = nil
    }

    private func startPlayback() {
        guard pendingStart == nil, player != nil || coreAudio != nil || audioLoad != nil else { return }
        trackEndedWhileLoadingQueue = false
        if let duration, position >= duration {
            seek(to: 0)
        }
        let token = UUID()
        pendingStart = token
        updateControls()
        guard audioLoad == nil else { return }
        AudioSessionActivation.activate { [weak self] in
            guard let self, pendingStart == token else { return }
            pendingStart = nil
            if let video = fullscreen ?? videoController {
                AudioNowPlayingSession.videoBeganPlayback(video)
            }
            if let coreAudio {
                guard coreAudio.play() else { showFailure(nil); return }
                nowPlaying?.playbackChanged()
            } else {
                player?.play()
            }
            updateControls()
        }
    }

    private func pause() {
        pendingStart = nil
        player?.pause()
        if let coreAudio {
            coreAudio.pause()
            nowPlaying?.playbackChanged()
        }
    }

    private func togglePlayback() {
        if isPlaying {
            pause()
            updateControls()
        } else {
            startPlayback()
        }
    }

    private var isPlaying: Bool {
        pendingStart != nil || coreAudio?.isPlaying == true || (player?.timeControlStatus ?? .paused) != .paused
    }

    private var duration: Double? {
        guard let value = coreAudio?.duration ?? player?.currentItem?.duration.seconds, value.isFinite, value > 0 else { return nil }
        return value
    }

    private var position: Double {
        if let pendingSeek { return pendingSeek.position }
        if videoEnded, let duration { return duration }
        guard let value = coreAudio?.currentTime ?? player?.currentTime().seconds, value.isFinite else { return 0 }
        return max(0, value)
    }

    private func seek(to seconds: Double) {
        guard let duration, seconds.isFinite else { return }
        trackEndedWhileLoadingQueue = false
        videoEnded = false
        let target = min(max(seconds, 0), duration)
        if let coreAudio {
            coreAudio.currentTime = target
            nowPlaying?.playbackChanged()
            return
        }
        guard let player else { return }
        let id = UUID()
        pendingSeek = (id, target)
        updateControls()
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600)) { [weak self, weak player] _ in
            Task { @MainActor [weak self, weak player] in
                guard let self, let player, self.player === player, pendingSeek?.id == id else { return }
                pendingSeek = nil
                updateControls()
            }
        }
    }

    private func updateControls() {
        let playing = isPlaying
        let symbol = playing ? "pause.fill" : "play.fill"
        let label = playing ? String(localized: "Pause") : String(localized: "Play")
        music?.play.setPlaybackSymbol(symbol, label: label)
        video?.play.setPlaybackSymbol(symbol, label: label)
        video?.setFullscreenAvailable(player?.currentItem?.status == .readyToPlay)
        let position = position
        let duration = duration
        music?.timeline.update(position: position, duration: duration)
        video?.timeline.update(position: position, duration: duration)
    }

    private func reachedEnd() {
        if isVideo { videoEnded = true }
        updateControls()
        guard nowPlaying?.ownsPlayback == true, trackTask == nil else { return }
        if repeatMode == .track {
            startPlayback()
        } else if queueTask != nil {
            trackEndedWhileLoadingQueue = true
        } else if repeatMode == .queue, queue.count == 1 {
            startPlayback()
        } else if let index = queue.firstIndex(of: trackPath) {
            if index + 1 < queue.count {
                selectTrack(queue[index + 1], automatically: true)
            } else if repeatMode == .queue, let first = queue.first {
                selectTrack(first, automatically: true)
            }
        }
    }

    private func checkFullscreenSeek(_ player: AVPlayer) {
        guard videoEnded, let fullscreen, let duration, player.currentTime().seconds < duration - 0.1 else { return }
        fullscreenSeekCheck?.cancel()
        fullscreenSeekCheck = Task { [weak self, weak fullscreen, weak player] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard let self, let fullscreen, let player, !Task.isCancelled, self.fullscreen === fullscreen,
                  videoEnded, fullscreen.presentingViewController != nil, !fullscreen.isBeingDismissed,
                  fullscreen.transitionCoordinator == nil
            else { return }
            if #available(iOS 16.0, *), (rotationHost as? VideoRotationViewController)?.isReturningToPreview == true { return }
            guard player.currentTime().seconds < duration - 0.1 else { return }
            videoEnded = false
            updateControls()
        }
    }

    private func loadFolderTracks() {
        guard includeFolder else { return }
        let directory = (trackPath as NSString).deletingLastPathComponent
        queueTask = Task { [weak self] in
            defer {
                if let self, !Task.isCancelled {
                    queueTask = nil
                    if trackEndedWhileLoadingQueue {
                        trackEndedWhileLoadingQueue = false
                        reachedEnd()
                    }
                }
            }
            do {
                let entries = try await DirectoryReader.entries(in: directory, session: .shared)
                try Task.checkCancellation()
                guard let self else { return }
                var paths = Set(entries.compactMap { node -> String? in
                    let kind = node.kind == .symbolicLink ? node.link?.resolvedKind : node.kind
                    guard kind == .regular,
                          (AppPreferences.shared.associatedFormat(for: node.name) ?? FileFormat.detect(name: node.name)) == .audio
                    else { return nil }
                    return (directory as NSString).appendingPathComponent(node.name)
                })
                paths.insert(trackPath)
                folderTracks = paths.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                rebuildQueue()
            } catch {
                guard !Task.isCancelled else { return }
                self?.queueView?.showListFailure(FailureMessage.text(for: error))
            }
        }
    }

    private func rebuildQueue() {
        let current = trackPath
        queue = shuffles ? [current] + folderTracks.filter { $0 != current }.shuffled() : folderTracks
        updateQueueControls()
    }

    private func updateQueueControls() {
        let hasTracks = queue.count > 1
        music?.previous.isEnabled = hasTracks
        music?.nextButton.isEnabled = hasTracks
        music?.shuffle.isEnabled = hasTracks
        music?.shuffle.tintColor = shuffles ? .systemBlue : .secondaryLabel
        music?.shuffle.accessibilityTraits = shuffles ? [.button, .selected] : .button
        let label: String
        switch repeatMode {
        case .off: label = String(localized: "Repeat Off")
        case .queue: label = String(localized: "Repeat Queue")
        case .track: label = String(localized: "Repeat One")
        }
        music?.repeatButton.setPlaybackSymbol(repeatMode == .track ? "repeat.1" : "repeat", label: label)
        music?.repeatButton.tintColor = repeatMode == .off ? .secondaryLabel : .systemBlue
        queueView?.update(paths: queue, current: trackPath)
    }

    private func toggleShuffle() {
        shuffles.toggle()
        rebuildQueue()
    }

    private func cycleRepeat() {
        repeatMode = RepeatMode(rawValue: (repeatMode.rawValue + 1) % 3) ?? .off
        updateQueueControls()
    }

    private func stepTrack(_ direction: Int) {
        guard queue.count > 1, let index = queue.firstIndex(of: trackTask?.path ?? trackPath) else { return }
        selectTrack(queue[(index + direction + queue.count) % queue.count])
    }

    private func selectTrack(_ path: String, automatically: Bool = false) {
        if path == trackPath {
            trackTask?.task.cancel()
            trackTask = nil
            startPlayback()
            return
        }
        trackTask?.task.cancel()
        let task = Task { [weak self] in
            do {
                let (details, source) = try await FileSession.shared.perform(retryOnDisconnect: true) { link in
                    let details = try await link.details(of: path)
                    let file = try await DescriptorFile.open(path, link: link)
                    let head = try file.read(at: 0, count: FileFormat.detectionByteCount)
                    let name = (path as NSString).lastPathComponent
                    let format = AppPreferences.shared.associatedFormat(for: name) ?? FileFormat.detect(head: head, name: name)
                    guard format == .audio else {
                        throw ViewerFailure.unsupportedContent(String(localized: "The file is damaged or its media tracks are unsupported."))
                    }
                    return (details, file)
                }
                try Task.checkCancellation()
                guard let self else { return }
                trackTask = nil
                guard !automatically || nowPlaying?.ownsPlayback == true else { return }
                trackPath = path
                try configurePlayer(source)
                container?.followMusic(details)
                updateQueueControls()
                startPlayback()
            } catch {
                guard !Task.isCancelled, let self else { return }
                trackTask = nil
                Toast.show(FailureMessage.text(for: error))
            }
        }
        trackTask = (path, task)
    }

    private func showQueue() {
        guard presentedViewController == nil else { return }
        let sheet = MusicPlaybackQueueViewController(paths: queue, current: trackPath, onSelect: { [weak self] in self?.selectTrack($0) })
        queueView = sheet
        presentAsSheet(UINavigationController(rootViewController: sheet))
    }

    private func showFailure(_ error: Error?) {
        guard failureView == nil else { return }
        startsOnAppearance = false
        clearPlayer()
        let status = StatusView(content: .message(
            symbol: "exclamationmark.triangle",
            title: String(localized: "Unable to Play This File"),
            detail: error.map { FailureMessage.text(for: $0) }
                ?? String(localized: "The file is damaged or its media tracks are unsupported."),
        ))
        failureView = status
        if let video {
            video.showFailure(status)
            if fullscreen != nil { presentedViewController?.dismiss(animated: true) }
        } else {
            music?.removeFromSuperview()
            view.addSubview(status)
            status.snp.makeConstraints { make in make.edges.equalTo(view.safeAreaLayoutGuide) }
        }
    }
}

extension MediaPlayerViewController: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, coreAudio === player else { return }
            guard flag else { showFailure(nil); return }
            nowPlaying?.playbackChanged()
            reachedEnd()
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, coreAudio === player else { return }
            showFailure(error)
        }
    }
}
