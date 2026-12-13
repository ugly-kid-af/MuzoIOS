import SwiftUI

struct ContentView: View {
    @EnvironmentObject var player: AudioPlayerManager
    @EnvironmentObject var library: LibraryStore

    @State private var selectedTab = 0
    @State private var showNowPlaying = false

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $selectedTab) {
                DiscoverView()
                    .tabItem { Label("Discover", systemImage: "sparkles") }
                    .tag(0)

                ChartsView()
                    .tabItem { Label("Charts", systemImage: "chart.line.uptrend.xyaxis") }
                    .tag(1)

                LibraryTabView()
                    .tabItem { Label("Library", systemImage: "music.note.list") }
                    .tag(2)
            }
            .tint(Color(red: 0.35, green: 0.33, blue: 0.90))

            if let track = player.currentTrack {
                MiniPlayerBar(track: track) {
                    showNowPlaying = true
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 88)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .sheet(isPresented: $showNowPlaying) {
            NowPlayingSheet()
                .environmentObject(player)
                .environmentObject(library)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
    }
}

struct DiscoverView: View {
    @EnvironmentObject var player: AudioPlayerManager
    @EnvironmentObject var library: LibraryStore

    @State private var query = ""
    @State private var results: [Track] = []
    @State private var isLoading = false

    let quickChips = ["Top India 2026", "Lo-Fi Chill", "Arijit Singh", "Bollywood Hits", "Punjabi Beats", "Indie"]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(quickChips, id: \.self) { chip in
                                Button(chip) {
                                    query = chip
                                    runSearch(chip)
                                }
                                .font(.subheadline.weight(.medium))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(
                                    query == chip
                                        ? Color(red: 0.35, green: 0.33, blue: 0.90).opacity(0.18)
                                        : Color(.secondarySystemGroupedBackground),
                                    in: Capsule()
                                )
                            }
                        }
                        .padding(.horizontal, 16)
                    }

                    if isLoading {
                        ProgressView("Loading tracks...")
                            .frame(maxWidth: .infinity)
                            .padding(.top, 40)
                    } else if results.isEmpty {
                        ContentUnavailableView(
                            "Search or pick a mood",
                            systemImage: "waveform.circle",
                            description: Text("Tap a chip or search any song or artist.")
                        )
                        .padding(.top, 48)
                    } else {
                        LazyVStack(spacing: 10) {
                            ForEach(results) { track in
                                TrackRow(track: track, isFav: library.isFavorite(track)) {
                                    library.recordRecent(track)
                                    player.play(track: track, in: results)
                                } onToggleFav: {
                                    library.toggleFavorite(track)
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 172)
                    }
                }
                .padding(.top, 8)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Muzo")
            .searchable(text: $query, prompt: "Search songs or artists")
            .onSubmit(of: .search) { runSearch(query) }
            .task {
                if results.isEmpty {
                    query = "Top India 2026"
                    runSearch("Top India 2026")
                }
            }
        }
    }

    private func runSearch(_ q: String) {
        let trimmed = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isLoading = true
        Task {
            let items = (try? await InnerTubeService.shared.searchSongs(query: trimmed)) ?? []
            await MainActor.run {
                results = items
                isLoading = false
            }
        }
    }
}

struct ChartsView: View {
    @EnvironmentObject var player: AudioPlayerManager
    @EnvironmentObject var library: LibraryStore

    @State private var chartTracks: [Track] = []
    @State private var isLoading = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if isLoading {
                        ProgressView("Loading top charts...")
                            .frame(maxWidth: .infinity)
                            .padding(.top, 50)
                    } else {
                        LazyVStack(spacing: 10) {
                            ForEach(Array(chartTracks.enumerated()), id: \.element.id) { index, track in
                                HStack(spacing: 10) {
                                    Text("\(index + 1)")
                                        .font(.headline.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .frame(width: 26)
                                    TrackRow(track: track, isFav: library.isFavorite(track)) {
                                        library.recordRecent(track)
                                        player.play(track: track, in: chartTracks)
                                    } onToggleFav: {
                                        library.toggleFavorite(track)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 172)
                    }
                }
                .padding(.top, 8)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Top Charts")
            .task {
                if chartTracks.isEmpty {
                    isLoading = true
                    let items = (try? await InnerTubeService.shared.searchSongs(query: "India Top 50 Songs")) ?? []
                    await MainActor.run {
                        chartTracks = items
                        isLoading = false
                    }
                }
            }
        }
    }
}

struct LibraryTabView: View {
    @EnvironmentObject var player: AudioPlayerManager
    @EnvironmentObject var library: LibraryStore

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !library.favorites.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Favorites")
                                .font(.headline)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4)
                            LazyVStack(spacing: 10) {
                                ForEach(library.favorites) { track in
                                    TrackRow(track: track, isFav: true) {
                                        player.play(track: track, in: library.favorites)
                                    } onToggleFav: {
                                        library.toggleFavorite(track)
                                    }
                                }
                            }
                        }
                    }

                    if !library.recents.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Recently Played")
                                .font(.headline)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4)
                            LazyVStack(spacing: 10) {
                                ForEach(library.recents) { track in
                                    TrackRow(track: track, isFav: library.isFavorite(track)) {
                                        player.play(track: track, in: library.recents)
                                    } onToggleFav: {
                                        library.toggleFavorite(track)
                                    }
                                }
                            }
                        }
                    }

                    if library.favorites.isEmpty && library.recents.isEmpty {
                        ContentUnavailableView(
                            "Your Library is empty",
                            systemImage: "heart.circle",
                            description: Text("Tracks you play or heart will show up here.")
                        )
                        .padding(.top, 60)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 172)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Library")
        }
    }
}

struct TrackRow: View {
    let track: Track
    let isFav: Bool
    let onTap: () -> Void
    let onToggleFav: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onTap) {
                HStack(spacing: 12) {
                    AsyncImage(url: URL(string: track.artworkURL)) { img in
                        img.resizable().scaledToFill()
                    } placeholder: {
                        RoundedRectangle(cornerRadius: 12).fill(Color.indigo.opacity(0.12))
                    }
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.title)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(track.artist)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    if !track.durationText.isEmpty {
                        Text(track.durationText)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .buttonStyle(.plain)

            Button(action: onToggleFav) {
                Image(systemName: isFav ? "heart.fill" : "heart")
                    .foregroundStyle(isFav ? .pink : .secondary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

struct MiniPlayerBar: View {
    @EnvironmentObject var player: AudioPlayerManager
    let track: Track
    let onExpand: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            AsyncImage(url: URL(string: track.artworkURL)) { img in
                img.resizable().scaledToFill()
            } placeholder: {
                RoundedRectangle(cornerRadius: 10).fill(Color.indigo.opacity(0.18))
            }
            .frame(width: 42, height: 42)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(player.errorMessage ?? track.artist)
                    .font(.caption)
                    .foregroundStyle(player.errorMessage != nil ? .red : .secondary)
                    .lineLimit(1)
            }
            Spacer()
            if player.isBuffering {
                ProgressView().scaleEffect(0.85)
            } else {
                Button { player.togglePlayPause() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .frame(width: 36, height: 36)
                }
            }
            Button { player.playNext() } label: {
                Image(systemName: "forward.fill")
                    .font(.body)
                    .frame(width: 32, height: 36)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .shadow(color: .black.opacity(0.10), radius: 12, y: 4)
        .onTapGesture(perform: onExpand)
    }
}

struct IsolatedSeekBar: View {
    @ObservedObject var progress: PlaybackProgressState
    let onSeek: (Double) -> Void

    var body: some View {
        VStack(spacing: 4) {
            Slider(
                value: Binding(
                    get: { min(progress.currentTime, max(progress.duration, 1)) },
                    set: { onSeek($0) }
                ),
                in: 0...max(progress.duration, 1)
            )
            .tint(Color(red: 0.35, green: 0.33, blue: 0.90))

            HStack {
                Text(formatTime(progress.currentTime))
                Spacer()
                Text(formatTime(progress.duration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private func formatTime(_ secs: Double) -> String {
        guard secs.isFinite, secs >= 0 else { return "0:00" }
        let total = Int(secs)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

struct NowPlayingSheet: View {
    @EnvironmentObject var player: AudioPlayerManager
    @EnvironmentObject var library: LibraryStore
    @Environment(\.colorScheme) private var colorScheme
    @State private var showQueue = false

    var body: some View {
        ZStack {
            LinearGradient(
                colors: colorScheme == .dark
                    ? [Color(red: 0.10, green: 0.10, blue: 0.16), Color(red: 0.05, green: 0.05, blue: 0.09)]
                    : [Color(red: 0.97, green: 0.97, blue: 1.0), Color(red: 0.90, green: 0.91, blue: 0.99)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            if let track = player.currentTrack {
                GeometryReader { geo in
                    let artSize = min(geo.size.width - 64, geo.size.height * 0.34, 265)
                    VStack(spacing: 14) {
                        HStack {
                            if !player.activeSourceLabel.isEmpty {
                                Label(player.activeSourceLabel, systemImage: "antenna.radiowaves.left.and.right")
                                    .font(.caption.weight(.medium))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(.ultraThinMaterial, in: Capsule())
                            }
                            Spacer()
                            Button {
                                showQueue.toggle()
                            } label: {
                                Label("Queue (\(player.queue.count))", systemImage: "list.bullet")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(.ultraThinMaterial, in: Capsule())
                            }
                        }
                        .padding(.top, 8)

                        Spacer(minLength: 2)

                        AsyncImage(url: URL(string: track.artworkURL)) { img in
                            img.resizable().scaledToFill()
                        } placeholder: {
                            RoundedRectangle(cornerRadius: 26).fill(Color.indigo.opacity(0.15))
                        }
                        .frame(width: artSize, height: artSize)
                        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                        .shadow(color: Color.indigo.opacity(0.22), radius: 22, y: 10)

                        HStack(alignment: .center) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(track.title)
                                    .font(.title3.bold())
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(track.artist)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button { library.toggleFavorite(track) } label: {
                                Image(systemName: library.isFavorite(track) ? "heart.fill" : "heart")
                                    .font(.title2)
                                    .foregroundStyle(library.isFavorite(track) ? .pink : .secondary)
                            }
                        }

                        IsolatedSeekBar(progress: player.progress) { secs in
                            player.seek(to: secs)
                        }

                        HStack(spacing: 34) {
                            Button { player.shuffleEnabled.toggle() } label: {
                                Image(systemName: "shuffle")
                                    .font(.body)
                                    .foregroundStyle(player.shuffleEnabled ? Color.indigo : .secondary)
                            }
                            Button { player.playPrevious() } label: {
                                Image(systemName: "backward.fill").font(.title2)
                            }
                            Button { player.togglePlayPause() } label: {
                                Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                    .font(.system(size: 62))
                                    .foregroundStyle(Color(red: 0.35, green: 0.33, blue: 0.90))
                            }
                            Button { player.playNext() } label: {
                                Image(systemName: "forward.fill").font(.title2)
                            }
                            Button { player.repeatOne.toggle() } label: {
                                Image(systemName: "repeat.1")
                                    .font(.body)
                                    .foregroundStyle(player.repeatOne ? Color.indigo : .secondary)
                            }
                        }
                        .foregroundStyle(.primary)

                        HStack(spacing: 10) {
                            Button { player.cyclePlaybackRate() } label: {
                                Text("Speed \(String(format: "%.2gx", player.playbackRate))")
                                    .font(.caption.monospacedDigit().weight(.semibold))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(.ultraThinMaterial, in: Capsule())
                            }

                            Button { player.cycleSleepTimer() } label: {
                                Text(player.sleepTimerMinutes.map { "Sleep \($0)m" } ?? "Sleep Off")
                                    .font(.caption.monospacedDigit().weight(.semibold))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(.ultraThinMaterial, in: Capsule())
                            }
                        }

                        if let err = player.errorMessage {
                            Text(err)
                                .font(.caption2)
                                .foregroundStyle(.red)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                        }

                        Spacer(minLength: 12)
                    }
                    .padding(.horizontal, 24)
                    .frame(width: geo.size.width, height: geo.size.height)
                }
            }
        }
        .sheet(isPresented: $showQueue) {
            NavigationStack {
                List(player.queue) { qTrack in
                    Button {
                        player.play(track: qTrack, in: player.queue)
                        showQueue = false
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(qTrack.title).font(.body.weight(.semibold))
                                Text(qTrack.artist).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if qTrack.id == player.currentTrack?.id {
                                Image(systemName: "speaker.wave.2.fill").foregroundStyle(.indigo)
                            }
                        }
                    }
                }
                .navigationTitle("Up Next")
            }
            .presentationDetents([.medium, .large])
        }
    }
}
