import Foundation
import Testing
@testable import GoCoCore
@testable import GoCoMusicKit

@Suite("Shared music interface contract")
@MainActor
struct MusicServiceCatalogTests {
    @Test func everyOperationHasAnExplicitMapping() {
        #expect(Set(MusicServiceCatalog.mappings.keys) == Set(MusicServiceFeature.allCases))
        for feature in MusicServiceFeature.allCases {
            #expect(MusicServiceCatalog.mappings[feature]?.endpoint(for: .netease) != nil)
            #expect(!MusicProvider.netease.supports(feature))
        }
    }

    @Test func qqDoesNotAdvertiseNetEaseOnlyFeatures() {
        #expect(MusicServiceCatalog.mappings[.recommendedPlaylists]?.endpoint(for: .qq) != nil)
        #expect(MusicServiceCatalog.mappings[.dailySongs]?.endpoint(for: .qq) != nil)
        #expect(MusicServiceCatalog.mappings[.toplists]?.endpoint(for: .qq) != nil)
        for feature: MusicServiceFeature in [.personalizedSuggestions, .personalFM, .cloud, .playlistChanges] {
            #expect(MusicServiceCatalog.mappings[feature]?.endpoint(for: .qq) != nil)
            #expect(!MusicProvider.qq.supports(feature))
        }
        for feature: MusicServiceFeature in [.radarPlaylists, .regionalSongs, .highQualityPlaylists,
                                             .intelligenceList, .profileStatistics, .cloudChanges, .accountSync] {
            #expect(MusicServiceCatalog.mappings[feature]?.endpoint(for: .qq) == nil)
        }
        #expect(MusicProvider.qq.dailySongsTitle == "每日推荐")
        #expect(ExploreCategory.all(of: [.qq]).isEmpty)
        #expect(ExploreCategory.all(of: [.kugou]).isEmpty)

        let suffix = UUID().uuidString.lowercased()
        let pluginProvider = MusicProvider(rawValue: "catalog-test-\(suffix)")!
        PluginSourceDirectory.shared.register(PluginProviderDescriptor(
            provider: pluginProvider,
            name: "Catalog Fixture",
            shortName: "Fixture",
            features: [.recommendedPlaylists],
            pluginID: "test.catalog.\(suffix)"
        ))
        defer { PluginSourceDirectory.shared.remove(pluginProvider) }
        #expect(pluginProvider.supports(.recommendedPlaylists))
        #expect(!pluginProvider.supports(.cloud))
        #expect(ExploreCategory.all(of: [pluginProvider]).map(\.title) == ["精选播放列表"])
    }

    @Test func externalHomeShelvesDoNotRequestUnavailableRegionalAPIs() async throws {
        var requestedAreas: [Int] = []
        let track = try PlatformMusicAPI.decode(Track.self, ["id": -123, "name": "External fixture"])
        let model = HomeDiscoveryModel(fetchHome: { _ in [.playlists: .playlists([])] },
                                       fetchPlaylists: { _ in Issue.record("Existing playlist shelf should be reused"); return [] },
                                       fetchSongs: { area in requestedAreas.append(area); return [track] },
                                       availableSlots: { [.playlists, .trending] })
        await model.load(loggedIn: false, force: true)
        #expect(requestedAreas == [0])
        #expect(model.failedSlots.isEmpty)
        #expect(model.contents[.regional] == nil)
        guard case .songs(let tracks) = model.contents[.trending] else {
            Issue.record("External songs did not populate the existing song shelf"); return
        }
        #expect(tracks.map(\.id) == [-123])
    }

    @Test func kugouRetainsItsSupportedRadioAndWritableFavorites() {
        #expect(MusicServiceCatalog.mappings[.personalFM]?.endpoint(for: .kugou) != nil)
        #expect(MusicServiceCatalog.mappings[.likedSongs]?.endpoint(for: .kugou) != nil)
        #expect(MusicServiceCatalog.mappings[.favoriteChanges]?.endpoint(for: .kugou) != nil)
        #expect(!MusicProvider.kugou.supports(.personalFM))
        #expect(!MusicProvider.kugou.supports(.likedSongs))
        #expect(!MusicProvider.kugou.supports(.favoriteChanges))
        #expect(MusicProvider.kugou.homeDiscoverySlots.isEmpty)
    }
}
