// Feed protocol reference: SodaM f43a22b and libresoda 5edd2ff.
import Foundation

 public struct QishuiListeningScene: Identifiable, Codable, Hashable {
     public let title: String
     public let mode: String
     public let sceneID: Int?

     public var id: String { mode }

     public static let defaultRecommendation = Self(title: String(localized: "默认推荐"), mode: "default", sceneID: nil)

     public static let preferences = [
        defaultRecommendation,
        Self(title: String(localized: "熟悉模式"), mode: "familiar", sceneID: nil),
        Self(title: String(localized: "新鲜模式"), mode: "fresh", sceneID: nil)
    ]
}

/// The last known modes, shown at once while fresh ones load.
 public enum QishuiSceneCache {
    private static func key(_ userID: String) -> String { "qishui.scenes.v1.\(userID)" }

     public static func load(userID: String, defaults: UserDefaults = .standard) -> [QishuiListeningScene] {
        guard let data = defaults.data(forKey: key(userID)) else { return [] }
        return (try? JSONDecoder().decode([QishuiListeningScene].self, from: data)) ?? []
    }

     public static func save(_ scenes: [QishuiListeningScene], userID: String, defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(scenes) else { return }
        defaults.set(data, forKey: key(userID))
    }
}

 public struct QishuiFeedState: Codable, Hashable {
     public enum Kind: Codable, Hashable {
        case scene(QishuiListeningScene)
        case radio(id: String, QishuiRadioReference)
    }

     public var provider: MusicProvider = .qishui
     public let kind: Kind
     public let startedAt: Int64
     public var requestCount = 0
     public var cursor = ""
     public var hasMore = true

     private enum CodingKeys: String, CodingKey {
         case provider, kind, startedAt, requestCount, cursor, hasMore
     }

     public init(provider: MusicProvider = .qishui, kind: Kind, startedAt: Int64, requestCount: Int = 0, cursor: String = "", hasMore: Bool = true) {
         self.provider = provider
         self.kind = kind
         self.startedAt = startedAt
         self.requestCount = requestCount
         self.cursor = cursor
         self.hasMore = hasMore
     }

     public init(from decoder: Decoder) throws {
         let c = try decoder.container(keyedBy: CodingKeys.self)
         provider = try c.decodeIfPresent(MusicProvider.self, forKey: .provider) ?? .qishui
         kind = try c.decode(Kind.self, forKey: .kind)
         startedAt = try c.decode(Int64.self, forKey: .startedAt)
         requestCount = try c.decodeIfPresent(Int.self, forKey: .requestCount) ?? 0
         cursor = try c.decodeIfPresent(String.self, forKey: .cursor) ?? ""
         hasMore = try c.decodeIfPresent(Bool.self, forKey: .hasMore) ?? true
     }
}

 public struct QishuiFeedPage {
     public let songs: [ProviderSong]
     public let state: QishuiFeedState
}

 public struct QishuiPlayedMedia {
     public let id: String
     public let duration: Int
     public let milliseconds: Int

     public init?(track: Track?, position: TimeInterval) {
        guard let track, track.duration.isFinite, position.isFinite, position > 0 else { return nil }
        let trackID: String?
        if let qishuiID = track.platformSong?.qishui?.trackID, !qishuiID.isEmpty {
            trackID = qishuiID
        } else {
            #if canImport(JavaScriptCore)
            if !track.provider.isBuiltIn, let song = track.platformSong {
                trackID = PluginModels.platformHandle(song)
            } else {
                trackID = nil
            }
            #else
            trackID = nil
            #endif
        }
        guard let id = trackID, !id.isEmpty else { return nil }
        self.id = id
        let safeDuration = track.duration.isFinite ? max(0, track.duration) : 0
        let safePosition = position.isFinite ? min(position, safeDuration) : 0
        duration = SafeNumericConversion.nonNegativeInt(safeDuration)
        milliseconds = SafeNumericConversion.milliseconds(fromSeconds: safePosition)
    }

     public var payload: [String: Any] {
        ["media_id": id, "type": "track", "duration": duration, "played_mills": milliseconds]
    }
}

@MainActor
 public final class QishuiQueueContinuation {
    private var task: Task<Void, Never>?
    private var history: [QishuiPlayedMedia] = []

     public init() {}

     public func cancel() {
        task?.cancel()
        task = nil
    }

     public func reset() {
        cancel()
        history.removeAll()
    }

     public func record(_ track: Track?, position: TimeInterval) {
        guard let media = QishuiPlayedMedia(track: track, position: position) else { return }
        history.removeAll { $0.id == media.id }
        history.insert(media, at: 0)
        if history.count > 20 { history.removeLast() }
    }

     public func load(_ state: QishuiFeedState, excluding tracks: [Track], played: [QishuiPlayedMedia]? = nil,
              completion: @escaping (Result<(tracks: [Track], state: QishuiFeedState), Error>) -> Void) {
        let context = MusicProviderContext.shared
        guard task == nil else { return }
        let ticket = context.ticket
        let ids: Set<String>
        if state.provider == .qishui {
            ids = Set(tracks.compactMap { $0.platformSong?.qishui?.trackID })
        } else {
            #if canImport(JavaScriptCore)
            ids = Set(tracks.compactMap { $0.platformSong.map(PluginModels.platformHandle) })
            #else
            ids = []
            #endif
        }
        let played = played ?? history
        task = Task {
            defer { if !Task.isCancelled { task = nil } }
            do {
                let page: QishuiFeedPage
                if state.provider == .qishui {
                    page = try await QishuiMusicAPI.shared.continueFeed(state, excluding: ids, played: played)
                } else {
                    #if canImport(JavaScriptCore)
                    page = try await MusicProviderContext.scope(state.provider) {
                        guard let adapter = PluginManager.shared.adapter(for: state.provider) else {
                            throw MusicProviderError.unsupported
                        }
                        return try await adapter.sceneFeed(state: state, excluding: ids, played: played)
                    }
                    #else
                    throw MusicProviderError.unsupported
                    #endif
                }
                try context.check(ticket)
                let resolvedTracks = try await MusicProviderContext.scope(state.provider) {
                    try PlatformMusicAPI.shared.tracks(page.songs)
                }
                completion(.success((resolvedTracks, page.state)))
            } catch {
                guard !Task.isCancelled, context.ticket == ticket else { return }
                completion(.failure(error))
            }
        }
    }
}

extension QishuiMusicAPI {
     public func listeningScenes() async throws -> [QishuiListeningScene] {
        let body = try await signedPCPost(path: "/luna/pc/feed/mode", payload: [:])
        guard let blocks = body["feed_mode_block"] as? [[String: Any]] else {
            throw QishuiError.invalidResponse
        }
        var seen = Set(QishuiListeningScene.preferences.map(\.id))
        let scenes = blocks.flatMap { $0["feed_mode"] as? [[String: Any]] ?? [] }.compactMap { entry -> QishuiListeningScene? in
            let entity = entry["entity"] as? [String: Any]
            let scene = entity?["feed_scene_mode"] as? [String: Any]
            let mode = Self.string(scene?["sub_queue_type"])
            let title = Self.string(entry["text"])
            guard let id = Int(Self.string(scene?["scene_mode_id"])), id >= 0,
                  !mode.isEmpty, !title.isEmpty, seen.insert(mode).inserted else { return nil }
            return .init(title: title, mode: mode, sceneID: id)
        }
        return QishuiListeningScene.preferences + scenes
    }

     public func feedState(_ kind: QishuiFeedState.Kind) -> QishuiFeedState {
        .init(kind: kind, startedAt: Int64(now().timeIntervalSince1970))
    }

     public func feedPage(_ state: QishuiFeedState, played: [QishuiPlayedMedia] = []) async throws -> QishuiFeedPage {
        var payload: [String: Any] = ["played_media": played.map(\.payload)]
        let path: String
        let first = state.requestCount == 0
        var next = state
        next.requestCount += 1
        switch state.kind {
        case .scene(let scene):
            path = "/luna/pc/feed/song-tab"
            payload["did_first_use_time"] = state.startedAt
            payload["is_first_request"] = first
            payload["is_did_first_request"] = first
            payload["feed_counts"] = ["mix_session_count": next.requestCount]
            if let id = scene.sceneID {
                payload["feed_preference"] = ["scene_mode_id": id]
            } else if scene.id != QishuiListeningScene.defaultRecommendation.id {
                payload["feed_preference"] = ["preference_mode": scene.mode]
            }
        case .radio(let id, let radio):
            path = "/luna/pc/feed/radio/tracks"
            payload["radio_id"] = id
            payload["cursor"] = state.cursor
            payload["flow_type"] = radio.flowType
            payload["trigger_info"] = radio.triggerInfo
        }
        let body = try await signedPCPost(path: path, payload: payload)
        next.hasMore = body["has_more"].map(Self.boolean) ?? true
        next.cursor = Self.string(body["next_cursor"] ?? body["cursor"])
        return .init(songs: try Self.feedSongs(body), state: next)
    }

    // A response may contain only tracks the listener already has. Move through
    // a few such pages, then leave the next request to an explicit retry.
     public func continueFeed(_ state: QishuiFeedState, excluding ids: Set<String>,
                      played: [QishuiPlayedMedia]) async throws -> QishuiFeedPage {
        var next = state
        for _ in 0..<3 where next.hasMore {
            try Task.checkCancellation()
            let page = try await feedPage(next, played: played)
            next = page.state
            let fresh = page.songs.filter { $0.qishui.map { !ids.contains($0.trackID) } ?? false }
            if !fresh.isEmpty { return .init(songs: fresh, state: next) }
        }
        return .init(songs: [], state: next)
    }

     public static func feedSongs(_ body: [String: Any]) throws -> [ProviderSong] {
        guard let items = body["items"] as? [[String: Any]] else { throw QishuiError.invalidResponse }
        var seen = Set<String>()
        return items.compactMap { Self.song(Self.trackEntity($0)) }
            .filter { $0.qishui.map { seen.insert($0.trackID).inserted } ?? false }
    }

     public static func radioCard(_ resource: [String: Any]?) -> ProviderPlaylist? {
        guard let resource, string(resource["type"]) == "radio",
              let style = resource["style"] as? [String: Any] else { return nil }
        let query = URLComponents(string: string(style["link"]))?.queryItems ?? []
        let resourceID = string(resource["resource_id"])
        let id = resourceID.isEmpty ? query.first { $0.name == "queue_id" }?.value ?? "" : resourceID
        let title = string(style["title"])
        guard !id.isEmpty, !title.isEmpty else { return nil }
        let flowType = (query.first { $0.name == "flow_type" }?.value).flatMap(Int.init) ?? 2
        let triggerInfo = query.first { $0.name == "trigger_info" }?.value ?? ""
        let cover = (style["cover_url_list"] as? [[String: Any]])?.first
        var playlist = ProviderPlaylist(
            id: legacyID(kind: "radio", rawID: id),
            name: title, coverURL: URL(string: imageURL(cover)), source: .qishui
        )
        playlist.qishui = .init(playlistID: id, type: 0, radio: .init(flowType: flowType, triggerInfo: triggerInfo))
        return playlist
    }
}
