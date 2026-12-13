import Foundation

struct Track: Identifiable, Codable, Hashable {
    let id: String
    let title: String
    let artist: String
    let artworkURL: String
    let durationText: String
}

struct ResolvedStream {
    let url: URL
    let headers: [String: String]
    let durationSeconds: Double
    let sourceLabel: String
}

@MainActor
final class LibraryStore: ObservableObject {
    @Published var favorites: [Track] = []
    @Published var recents: [Track] = []

    private let favKey = "muzo_ios_favorites_v1"
    private let recentKey = "muzo_ios_recents_v1"

    init() {
        load()
    }

    func toggleFavorite(_ track: Track) {
        if let idx = favorites.firstIndex(where: { $0.id == track.id }) {
            favorites.remove(at: idx)
        } else {
            favorites.insert(track, at: 0)
        }
        save()
    }

    func isFavorite(_ track: Track) -> Bool {
        favorites.contains(where: { $0.id == track.id })
    }

    func recordRecent(_ track: Track) {
        recents.removeAll(where: { $0.id == track.id })
        recents.insert(track, at: 0)
        if recents.count > 40 { recents = Array(recents.prefix(40)) }
        save()
    }

    private func save() {
        if let fData = try? JSONEncoder().encode(favorites) {
            UserDefaults.standard.set(fData, forKey: favKey)
        }
        if let rData = try? JSONEncoder().encode(recents) {
            UserDefaults.standard.set(rData, forKey: recentKey)
        }
    }

    private func load() {
        if let fData = UserDefaults.standard.data(forKey: favKey),
           let decoded = try? JSONDecoder().decode([Track].self, from: fData) {
            favorites = decoded
        }
        if let rData = UserDefaults.standard.data(forKey: recentKey),
           let decoded = try? JSONDecoder().decode([Track].self, from: rData) {
            recents = decoded
        }
    }
}
