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
    @Published var errorMessage: String?

    // Isolated progress object so 2x/sec seekbar ticks never re-render lists or sheets
    let progress = PlaybackProgressState()

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?

    private init() {
        configureAudioSession()
        configureRemoteCommands()
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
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
        guard let player else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            isPlaying = true
        }
        updateNowPlayingInfo()
    }

    func playNext() {
        guard !queue.isEmpty, currentIndex + 1 < queue.count else { return }
        currentIndex += 1
        let next = queue[currentIndex]
        Task { await loadAndPlay(next) }
    }

    func playPrevious() {
        if progress.currentTime > 3.0 {
            seek(to: 0)
            return
        }
        guard !queue.isEmpty, currentIndex - 1 >= 0 else { return }
        currentIndex -= 1
        let prev = queue[currentIndex]
        Task { await loadAndPlay(prev) }
    }

    func seek(to seconds: Double) {
        let target = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        player?.seek(to: target)
        progress.currentTime = seconds
        updateNowPlayingInfo()
    }

    private func loadAndPlay(_ track: Track) async {
        currentTrack = track
        isBuffering = true
        errorMessage = nil
        progress.currentTime = 0
        progress.duration = 1

        do {
            let resolved = try await InnerTubeService.shared.resolveStream(videoId: track.id)
            cleanupPlayer()

            let headers = ["User-Agent": resolved.userAgent]
            let asset = AVURLAsset(url: resolved.url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
            let item = AVPlayerItem(asset: asset)
            let avPlayer = AVPlayer(playerItem: item)
            avPlayer.automaticallyWaitsToMinimizeStalling = true
            player = avPlayer

            let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
            timeObserver = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
                Task { @MainActor [weak self] in
                    guard let self else { return }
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
                    self?.playNext()
                }
            }

            avPlayer.play()
            isPlaying = true
            isBuffering = false
            updateNowPlayingInfo()
        } catch {
            isBuffering = false
            isPlaying = false
            errorMessage = "Stream unavailable. Try another track."
        }
    }

    private func cleanupPlayer() {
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
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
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
