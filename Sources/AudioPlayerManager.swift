import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit

@MainActor
final class PlaybackProgressState: ObservableObject {
    @Published var currentTime: Double = 0
    @Published var duration: Double = 1
}

@MainActor
final class AudioPlayerManager: ObservableObject {
    static let shared = AudioPlayerManager()

    @Published var currentTrack: Track?
    @Published var queue: [Track] = []
    @Published var currentIndex: Int = -1
    @Published var isPlaying: Bool = false
    @Published var isBuffering: Bool = false
    @Published var shuffleEnabled: Bool = false
    @Published var repeatOne: Bool = false
    @Published var playbackRate: Float = 1.0
    @Published var sleepTimerMinutes: Int? = nil
    @Published var activeSourceLabel: String = ""
    @Published var errorMessage: String?

    let progress = PlaybackProgressState()

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var errorEndObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var sleepTask: Task<Void, Never>?
    private var loadGeneration: Int = 0

    private init() {
        configureAudioSession()
        configureRemoteCommands()
        observeAudioInterruptions()
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.allowAirPlay, .allowBluetoothA2DP])
            try session.setActive(true, options: [])
        } catch {
            errorMessage = "Audio session error: \(error.localizedDescription)"
        }
    }

    private func observeAudioInterruptions() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            guard let info = note.userInfo,
                  let typeVal = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeVal) else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if type == .began {
                    self.isPlaying = false
                } else if type == .ended {
                    let optsVal = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                    let opts = AVAudioSession.InterruptionOptions(rawValue: optsVal)
                    if opts.contains(.shouldResume) {
                        self.configureAudioSession()
                        self.player?.play()
                        self.player?.rate = self.playbackRate
                        self.isPlaying = true
                    }
                }
            }
        }
    }

    func play(track: Track, in list: [Track] = []) {
        if !list.isEmpty {
            queue = list
            currentIndex = list.firstIndex(where: { $0.id == track.id }) ?? 0
        } else {
            queue = [track]
            currentIndex = 0
        }
        Task { await loadAndPlay(track) }
    }

    func togglePlayPause() {
        guard let player else {
            if let currentTrack { play(track: currentTrack, in: queue) }
            return
        }
        configureAudioSession()
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            player.rate = playbackRate
            isPlaying = true
        }
        updateNowPlayingInfo()
    }

    func cyclePlaybackRate() {
        let rates: [Float] = [1.0, 1.25, 1.5, 0.85]
        let idx = rates.firstIndex(of: playbackRate) ?? 0
        playbackRate = rates[(idx + 1) % rates.count]
        if isPlaying {
            player?.rate = playbackRate
        }
        updateNowPlayingInfo()
    }

    func cycleSleepTimer() {
        let options: [Int?] = [nil, 15, 30, 60]
        let idx = options.firstIndex(where: { $0 == sleepTimerMinutes }) ?? 0
        sleepTimerMinutes = options[(idx + 1) % options.count]
        sleepTask?.cancel()
        if let mins = sleepTimerMinutes {
            sleepTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(mins) * 60 * 1_000_000_000)
                guard !Task.isCancelled, let self else { return }
                self.player?.pause()
                self.isPlaying = false
                self.sleepTimerMinutes = nil
                self.updateNowPlayingInfo()
            }
        }
    }

    func playNext() {
        guard !queue.isEmpty else { return }
        if repeatOne, let currentTrack {
            Task { await loadAndPlay(currentTrack) }
            return
        }
        if shuffleEnabled && queue.count > 1 {
            currentIndex = Int.random(in: 0..<queue.count)
        } else if currentIndex + 1 < queue.count {
            currentIndex += 1
        } else {
            currentIndex = 0
        }
        Task { await loadAndPlay(queue[currentIndex]) }
    }

    func playPrevious() {
        if progress.currentTime > 3.0 {
            seek(to: 0)
            return
        }
        guard !queue.isEmpty else { return }
        if currentIndex - 1 >= 0 {
            currentIndex -= 1
        } else {
            currentIndex = max(0, queue.count - 1)
        }
        Task { await loadAndPlay(queue[currentIndex]) }
    }

    func seek(to seconds: Double) {
        let target = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        player?.seek(to: target)
        progress.currentTime = seconds
        updateNowPlayingInfo()
    }

    private func loadAndPlay(_ track: Track) async {
        loadGeneration += 1
        let gen = loadGeneration
        currentTrack = track
        isBuffering = true
        isPlaying = false
        errorMessage = nil
        activeSourceLabel = "Connecting..."
        progress.currentTime = 0
        progress.duration = 1
        configureAudioSession()

        do {
            let resolved: ResolvedStream
            if track.id.hasPrefix("audius_"),
               let rawId = track.id.split(separator: "_").last,
               let url = URL(string: "https://discoveryprovider.audius.co/v1/tracks/\(rawId)/stream?app_name=MuzoIOS") {
                resolved = ResolvedStream(url: url, headers: ["User-Agent": "MuzoIOS/1.0"], durationSeconds: 0, sourceLabel: "Audius")
            } else {
                resolved = try await InnerTubeService.shared.resolveStream(track: track)
            }

            guard gen == loadGeneration else { return }
            cleanupPlayer()

            let asset = AVURLAsset(url: resolved.url, options: ["AVURLAssetHTTPHeaderFieldsKey": resolved.headers])
            let item = AVPlayerItem(asset: asset)
            let avPlayer = AVPlayer(playerItem: item)
            avPlayer.automaticallyWaitsToMinimizeStalling = true
            avPlayer.volume = 1.0
            player = avPlayer

            statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] observedItem, _ in
                Task { @MainActor [weak self] in
                    guard let self, gen == self.loadGeneration else { return }
                    switch observedItem.status {
                    case .failed:
                        self.isBuffering = false
                        self.isPlaying = false
                        self.errorMessage = observedItem.error?.localizedDescription ?? "Stream failed to load"
                    case .readyToPlay:
                        self.isBuffering = false
                        self.isPlaying = true
                        avPlayer.play()
                        avPlayer.rate = self.playbackRate
                    default:
                        break
                    }
                }
            }

            let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
            timeObserver = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
                Task { @MainActor [weak self] in
                    guard let self, gen == self.loadGeneration else { return }
                    self.progress.currentTime = time.seconds.isFinite ? time.seconds : 0
                    if let d = avPlayer.currentItem?.duration.seconds, d.isFinite, d > 0 {
                        self.progress.duration = d
                    } else if resolved.durationSeconds > 0 {
                        self.progress.duration = resolved.durationSeconds
                    }
                }
            }

            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, gen == self.loadGeneration else { return }
                    self.playNext()
                }
            }

            errorEndObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemFailedToPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] note in
                Task { @MainActor [weak self] in
                    guard let self, gen == self.loadGeneration else { return }
                    let err = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription ?? "Playback interrupted"
                    self.errorMessage = err
                    self.isPlaying = false
                }
            }

            avPlayer.play()
            avPlayer.rate = playbackRate
            activeSourceLabel = resolved.sourceLabel
            updateNowPlayingInfo()
        } catch {
            guard gen == loadGeneration else { return }
            isBuffering = false
            isPlaying = false
            activeSourceLabel = ""
            errorMessage = error.localizedDescription
        }
    }

    private func cleanupPlayer() {
        statusObservation?.invalidate()
        statusObservation = nil
        if let obs = timeObserver, let p = player {
            p.removeTimeObserver(obs)
        }
        if let end = endObserver {
            NotificationCenter.default.removeObserver(end)
        }
        if let ferr = errorEndObserver {
            NotificationCenter.default.removeObserver(ferr)
        }
        timeObserver = nil
        endObserver = nil
        errorEndObserver = nil
        player?.pause()
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.playNext() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.playPrevious() }
            return .success
        }
    }

    private func updateNowPlayingInfo() {
        guard let track = currentTrack else { return }
        let info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: progress.currentTime,
            MPMediaItemPropertyPlaybackDuration: progress.duration,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(playbackRate) : 0.0
        ]
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info

        if let url = URL(string: track.artworkURL) {
            Task.detached {
                if let (data, _) = try? await URLSession.shared.data(from: url),
                   let img = UIImage(data: data) {
                    let artwork = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
                    await MainActor.run {
                        var updated = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
                        updated[MPMediaItemPropertyArtwork] = artwork
                        MPNowPlayingInfoCenter.default().nowPlayingInfo = updated
                    }
                }
            }
        }
    }
}
