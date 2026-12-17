import Foundation

extension PlatformMusicAPI {
    /// The full artist shelf pages independently of the preview on the artist page.
    public func artistTracks(id: Int, limit: Int, offset: Int) async throws -> (name: String, tracks: [Track], hasMore: Bool) {
        if provider == .qishui {
            return try await qishuiArtistTracks(id: id, limit: limit, offset: offset)
        }
        #if canImport(JavaScriptCore)
        if let plugin = PluginManager.shared.adapter(for: provider), plugin.has("catalog@1", "getArtistTracks") {
            return try await plugin.artistTracks(id: id, limit: limit, offset: offset)
        }
        #endif
        let detail = try await NeteaseAPI.artist(id: id)
        return (detail.artist.name, offset == 0 ? detail.hotSongs : [], false)
    }
}

#if canImport(JavaScriptCore)
extension PluginPlatformAdapter {
    func artistTracks(id: Int, limit: Int, offset: Int) async throws -> (name: String, tracks: [Track], hasMore: Bool) {
        let item = try PlatformMusicAPI.shared.catalogArtist(id)
        let value = try await call("catalog@1", "getArtistTracks", [
            PluginModels.json(item), .number(Double(limit)), .number(Double(offset))
        ])
        let tracks = try PlatformMusicAPI.shared.tracks(PluginModels.songs(value, provider: provider))
        let more = value["hasMore"]?.bool ?? (tracks.count >= limit)
        return (value["name"]?.string ?? item.name, tracks, more && !tracks.isEmpty)
    }

    func artistPage(id: Int) async throws -> NeteaseAPI.ArtistResponse {
        let detail = has("catalog@1", "getArtistDetail") ? try await artist(id: id) : nil
        if let detail, !detail.hotSongs.isEmpty || !has("catalog@1", "getArtistTracks") { return detail }
        let page = try await artistTracks(id: id, limit: 50, offset: 0)
        if let detail { return .init(artist: detail.artist, hotSongs: page.tracks) }
        let item = try PlatformMusicAPI.shared.catalogArtist(id)
        let artist = try PlatformMusicAPI.decode(ArtistSummary.self, [
            "id": id, "name": page.name, "picUrl": item.coverURL?.absoluteString ?? ""
        ])
        return .init(artist: artist, hotSongs: page.tracks)
    }

    func artistAliases(id: Int) async throws -> [String] {
        guard has("catalog@1", "getArtistAliases") else { return [] }
        let artist = try PlatformMusicAPI.shared.catalogArtist(id)
        let value = try await call("catalog@1", "getArtistAliases", [PluginModels.json(artist)])
        return PluginModels.items(value).compactMap(\.string).filter { !$0.isEmpty }
    }

    func playlistCover(id: Int) async throws -> String? {
        if has("catalog@1", "getPlaylistCover") {
            let playlist = try PlatformMusicAPI.shared.catalogPlaylist(id)
            let value = try await call("catalog@1", "getPlaylistCover", [PluginModels.json(playlist)])
            if let url = PluginModels.url(value) { return url.absoluteString }
        }
        guard has("catalog@1", "getPlaylistDetail") else { return nil }
        let detail = try await playlistDetail(id: id).playlist
        return PlaylistCoverSource.firstValid([detail.coverURL, detail.tracks.first?.album.picUrl])
    }
}
#endif
