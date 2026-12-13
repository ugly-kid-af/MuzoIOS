import Foundation

actor InnerTubeService {
    static let shared = InnerTubeService()

    private struct ClientProfile {
        let label: String
        let name: String
        let version: String
        let clientId: String
        let userAgent: String
        let baseURL: String
        let osName: String?
        let osVersion: String?
        let deviceMake: String?
        let deviceModel: String?
    }

    private let webRemix = ClientProfile(
        label: "WEB_REMIX",
        name: "WEB_REMIX",
        version: "1.20260901.01.00",
        clientId: "67",
        userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36",
        baseURL: "https://music.youtube.com/youtubei/v1",
        osName: nil, osVersion: nil, deviceMake: nil, deviceModel: nil
    )

    private let playerClients: [ClientProfile] = [
        ClientProfile(
            label: "visionOS",
            name: "VISIONOS",
            version: "1.02",
            clientId: "101",
            userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
            baseURL: "https://www.youtube.com/youtubei/v1",
            osName: "visionOS", osVersion: "2.0", deviceMake: "Apple", deviceModel: "RealityDevice14,1"
        ),
        ClientProfile(
            label: "iOS",
            name: "IOS",
            version: "20.10.4",
            clientId: "5",
            userAgent: "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
            baseURL: "https://www.youtube.com/youtubei/v1",
            osName: "iOS", osVersion: "18.3.2.22D82", deviceMake: "Apple", deviceModel: "iPhone16,2"
        ),
        ClientProfile(
            label: "TVHTML5",
            name: "TVHTML5",
            version: "5.20260707",
            clientId: "7",
            userAgent: "Mozilla/5.0 (SMART-TV; LINUX; Tizen 7.0) AppleWebKit/537.36 (KHTML, like Gecko) Version/7.0 TV Safari/537.36",
            baseURL: "https://www.youtube.com/youtubei/v1",
            osName: nil, osVersion: nil, deviceMake: "Samsung", deviceModel: "SmartTV"
        )
    ]

    private var streamCache: [String: (stream: ResolvedStream, expiresAt: Date)] = [:]

    func searchSongs(query: String) async throws -> [Track] {
        guard let url = URL(string: "\(webRemix.baseURL)/search?prettyPrint=false") else { return [] }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(webRemix.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(webRemix.clientId, forHTTPHeaderField: "X-YouTube-Client-Name")
        req.setValue(webRemix.version, forHTTPHeaderField: "X-YouTube-Client-Version")
        req.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")

        let payload: [String: Any] = [
            "context": [
                "client": [
                    "clientName": webRemix.name,
                    "clientVersion": webRemix.version,
                    "hl": "en",
                    "gl": "IN"
                ]
            ],
            "query": query,
            "params": "EgWKAQIIAWoKEAMQBBAJEAoQBQ%3D%3D"
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, _) = try await URLSession.shared.data(for: req)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        var found: [Track] = []
        var seen = Set<String>()
        extractTracks(from: root, into: &found, seen: &seen)
        return found
    }

    func resolveStream(track: Track) async throws -> ResolvedStream {
        if let cached = streamCache[track.id], cached.expiresAt > Date() {
            return cached.stream
        }

        // 1. Try YouTube InnerTube player clients
        for client in playerClients {
            if let resolved = try? await resolveWithClient(videoId: track.id, client: client) {
                streamCache[track.id] = (resolved, Date().addingTimeInterval(2 * 3600))
                return resolved
            }
        }

        // 2. Fallback to Audius public stream API so playback still works when InnerTube blocks direct URLs
        if let audiusStream = try? await resolveFromAudius(query: "\(track.title) \(track.artist)") {
            streamCache[track.id] = (audiusStream, Date().addingTimeInterval(3600))
            return audiusStream
        }

        throw NSError(domain: "MuzoPlayer", code: -1001, userInfo: [
            NSLocalizedDescriptionKey: "No playable audio stream returned for \(track.title)."
        ])
    }

    private func resolveWithClient(videoId: String, client: ClientProfile) async throws -> ResolvedStream? {
        guard let url = URL(string: "\(client.baseURL)/player?prettyPrint=false") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 12
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(client.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(client.clientId, forHTTPHeaderField: "X-YouTube-Client-Name")
        req.setValue(client.version, forHTTPHeaderField: "X-YouTube-Client-Version")

        var clientObj: [String: Any] = [
            "clientName": client.name,
            "clientVersion": client.version,
            "hl": "en",
            "gl": "IN"
        ]
        if let v = client.osName { clientObj["osName"] = v }
        if let v = client.osVersion { clientObj["osVersion"] = v }
        if let v = client.deviceMake { clientObj["deviceMake"] = v }
        if let v = client.deviceModel { clientObj["deviceModel"] = v }

        let payload: [String: Any] = [
            "context": ["client": clientObj],
            "videoId": videoId,
            "contentCheckOk": true,
            "racyCheckOk": true
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, _) = try await URLSession.shared.data(for: req)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }

        if let playability = json["playabilityStatus"] as? [String: Any],
           let status = playability["status"] as? String,
           status.uppercased() != "OK" {
            return nil
        }

        guard let streamingData = json["streamingData"] as? [String: Any] else { return nil }

        if let hls = streamingData["hlsManifestUrl"] as? String, let hlsURL = URL(string: hls) {
            return ResolvedStream(url: hlsURL, userAgent: client.userAgent, durationSeconds: 0, sourceLabel: "YT \(client.label) HLS")
        }

        let formats = (streamingData["adaptiveFormats"] as? [[String: Any]] ?? [])
        let audioOnly = formats.filter {
            let mime = ($0["mimeType"] as? String ?? "").lowercased()
            return (mime.hasPrefix("audio/mp4") || mime.hasPrefix("audio/webm")) && ($0["url"] as? String) != nil
        }
        let sorted = audioOnly.sorted {
            ($0["bitrate"] as? Int ?? 0) > ($1["bitrate"] as? Int ?? 0)
        }
        if let best = sorted.first, let rawUrl = best["url"] as? String, let streamURL = URL(string: rawUrl) {
            let durMs = Double(best["approxDurationMs"] as? String ?? "0") ?? 0
            return ResolvedStream(
                url: streamURL,
                userAgent: client.userAgent,
                durationSeconds: durMs / 1000.0,
                sourceLabel: "YT \(client.label)"
            )
        }
        return nil
    }

    private func resolveFromAudius(query: String) async throws -> ResolvedStream? {
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        guard let searchURL = URL(string: "https://discoveryprovider.audius.co/v1/tracks/search?query=\(encoded)&app_name=MuzoIOS") else {
            return nil
        }
        let (data, _) = try await URLSession.shared.data(from: searchURL)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tracks = root["data"] as? [[String: Any]],
              let first = tracks.first,
              let trackId = first["id"] as? String, !trackId.isEmpty,
              let streamURL = URL(string: "https://discoveryprovider.audius.co/v1/tracks/\(trackId)/stream?app_name=MuzoIOS") else {
            return nil
        }
        let dur = Double(first["duration"] as? Int ?? 0)
        return ResolvedStream(
            url: streamURL,
            userAgent: "MuzoIOS/1.0",
            durationSeconds: dur,
            sourceLabel: "Audius Stream"
        )
    }

    private func extractTracks(from node: Any, into list: inout [Track], seen: inout Set<String>) {
        if let dict = node as? [String: Any] {
            if let renderer = dict["musicResponsiveListItemRenderer"] as? [String: Any],
               let track = parseRenderer(renderer), !seen.contains(track.id) {
                seen.insert(track.id)
                list.append(track)
                return
            }
            for value in dict.values {
                extractTracks(from: value, into: &list, seen: &seen)
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                extractTracks(from: item, into: &list, seen: &seen)
            }
        }
    }

    private func parseRenderer(_ r: [String: Any]) -> Track? {
        guard let playlistItemData = r["playlistItemData"] as? [String: Any],
              let videoId = playlistItemData["videoId"] as? String,
              !videoId.isEmpty else { return nil }

        let flexCols = r["flexColumns"] as? [[String: Any]] ?? []
        let title = firstRunText(in: flexCols.first) ?? "Unknown Title"
        let subtitleRuns = allRunTexts(in: flexCols.dropFirst().first)
        let artist = subtitleRuns.first ?? "Unknown Artist"
        let duration = subtitleRuns.last(where: { $0.contains(":") }) ?? ""

        var thumbURL = "https://i.ytimg.com/vi/\(videoId)/hqdefault.jpg"
        if let thumbObj = r["thumbnail"] as? [String: Any],
           let musicThumb = thumbObj["musicThumbnailRenderer"] as? [String: Any],
           let inner = musicThumb["thumbnail"] as? [String: Any],
           let thumbs = inner["thumbnails"] as? [[String: Any]],
           let best = thumbs.last?["url"] as? String {
            thumbURL = best.replacingOccurrences(of: "w120-h120", with: "w544-h544")
        }

        return Track(id: videoId, title: title, artist: artist, artworkURL: thumbURL, durationText: duration)
    }

    private func firstRunText(in col: [String: Any]?) -> String? {
        guard let col,
              let inner = col["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any],
              let text = inner["text"] as? [String: Any],
              let runs = text["runs"] as? [[String: Any]] else { return nil }
        return runs.first?["text"] as? String
    }

    private func allRunTexts(in col: [String: Any]?) -> [String] {
        guard let col,
              let inner = col["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any],
              let text = inner["text"] as? [String: Any],
              let runs = text["runs"] as? [[String: Any]] else { return [] }
        return runs.compactMap { $0["text"] as? String }.filter { $0.trimmingCharacters(in: .whitespaces) != "•" }
    }
}
