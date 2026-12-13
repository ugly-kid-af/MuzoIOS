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
    @Published var activeSourceLabel: String = ""
    @Published var errorMessage: String?

    let progress = PlaybackProgressState()

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var loadGeneration: Int = 0

    private init() {
        configureAudioSession()
        configureRemoteCommands()
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.allowAirPlay, .allowBluetoothA2DP])
        try? session.setActive(true)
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
            player.rate = playbackRate
            player.play()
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
        activeSourceLabel = "Resolving stream..."
        progress.currentTime = 0
        progress.duration = 1
        configureAudioSession()

        do {
            let resolved = try await InnerTubeService.shared.resolveStream(track: track)
            guard gen == loadGeneration else { return }
            cleanupPlayer()

            let headers = [
                "User-Agent": resolved.userAgent,
                "Referer": "https://music.youtube.com/"
            ]
            let asset = AVURLAsset(url: resolved.url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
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
                        let reason = observedItem.error?.localizedDescription ?? "Stream failed to decode"
                        self.errorMessage = reason
                    case .readyToPlay:
                        self.isBuffering = false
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

            avPlayer.play()
            avPlayer.rate = playbackRate
            isPlaying = true
            isBuffering = false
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
        timeObserver = nil
        endObserver = nil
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
        var info: [String: Any] = [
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
