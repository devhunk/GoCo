import Foundation
import GoCoMusicKit

/// A followed artist paired with the platform it came from.
struct WatchLibraryArtist: Identifiable, Hashable {
    let provider: MusicProvider
    let summary: ArtistSummary

    var id: Int { summary.id }
    var name: String { summary.name }
    var coverURL: String? { summary.picUrl }
}

/// A collected album paired with the platform it came from.
struct WatchLibraryAlbum: Identifiable, Hashable {
    let provider: MusicProvider
    let summary: AlbumSummary

    var id: Int { summary.id }
    var name: String { summary.name }
    var coverURL: String? { summary.picUrl }
    var artistName: String { summary.artistName }
}

// MARK: - Artists & Albums

extension WatchMusicCatalogService {
    /// Followed artists across every signed-in platform, merged in platform
    /// order and deduplicated by ID. A platform that fails is skipped.
    func fetchFollowedArtists() async -> [WatchLibraryArtist] {
        var result: [WatchLibraryArtist] = []
        var seen = Set<Int>()

        for provider in signedInProviders {
            let artists = (try? await MusicProviderContext.scope(provider) {
                try await NeteaseAPI.likedArtists(limit: 100)
            }) ?? []
            for summary in artists where seen.insert(summary.id).inserted {
                result.append(WatchLibraryArtist(provider: provider, summary: summary))
            }
        }
        return result
    }

    /// Collected albums across every signed-in platform, merged in platform
    /// order and deduplicated by ID. A platform that fails is skipped.
    func fetchCollectedAlbums() async -> [WatchLibraryAlbum] {
        var result: [WatchLibraryAlbum] = []
        var seen = Set<Int>()

        for provider in signedInProviders {
            let albums = (try? await MusicProviderContext.scope(provider) {
                try await NeteaseAPI.likedAlbums(limit: 100)
            }) ?? []
            for summary in albums where seen.insert(summary.id).inserted {
                result.append(WatchLibraryAlbum(provider: provider, summary: summary))
            }
        }
        return result
    }

    /// Artist header plus hot songs. The ID routes to its owning platform.
    func fetchArtistDetail(id: Int) async throws -> NeteaseAPI.ArtistResponse {
        let response = try await NeteaseAPI.artist(id: id)
        response.hotSongs.forEach { PlatformMusicAPI.shared.restore($0) }
        return response
    }

    /// Albums released by an artist. A platform that does not expose an
    /// artist album list surfaces as an error the caller can ignore.
    func fetchArtistAlbums(id: Int) async throws -> [AlbumSummary] {
        try await NeteaseAPI.artistAlbums(id: id, limit: 50).hotAlbums
    }

    /// Album header plus its songs. The ID routes to its owning platform.
    func fetchAlbumDetail(id: Int) async throws -> AlbumDetailResponse {
        let response = try await NeteaseAPI.album(id: id)
        response.songs.forEach { PlatformMusicAPI.shared.restore($0) }
        return response
    }
}
