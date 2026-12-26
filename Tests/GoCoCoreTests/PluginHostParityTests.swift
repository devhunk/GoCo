#if canImport(JavaScriptCore)
import Foundation
import Testing
@testable import GoCoMusicKit

@Suite("Plugin host parity", .serialized)
struct PluginHostParityTests {
    @Test @MainActor func statisticsKeepPluginUserIDsAndPeriods() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manifest = try JSONDecoder().decode(PluginManifest.self, from: Data("""
        {"coda":1,"id":"stats-demo","name":"Stats","version":"1.0.0","main":"index.js",
         "sources":[{"id":"stats-demo","name":"Statistics","requires":["coda.stats@1"]}]}
        """.utf8))
        try """
        module.exports.activate = function(coda) {
          coda.sources.register({ id: 'stats-demo', capabilities: {
            'coda.stats@1': {
              periods: [{title:'Day',value:7},{title:'Duplicate',value:7},{title:' ',value:6},{title:'Season',value:10}],
              async getProfileStatistics(id) {
                if (id !== 'user:a') throw new Error('Expected original user ID');
                return {level:3, listenSongs:12, follows:2, followeds:5, playlistCount:4};
              },
              async getPlayRanking(id, week) {
                if (id !== (week ? null : '45')) throw new Error('Incorrect ranking user');
                return [];
              },
              async getListeningRank(period) {
                if (period !== 10) throw new Error('Incorrect period');
                return [];
              },
              timing() {
                const decode = coda.decrypt.lrcxTiming('[kuwo:13]');
                return [decode(4294967298, 4294967294), decode(NaN, 2), decode(1, Infinity), decode(1e25, 1)];
              }
            }
          } });
        };
        """.write(to: directory.appendingPathComponent("index.js"), atomically: true, encoding: .utf8)
        let runtime = PluginRuntime(manifest: manifest, directory: directory, dataDirectory: directory, legacyKeys: [])
        try await runtime.start()
        defer { runtime.stop() }
        let source = try #require(manifest.sources.first)
        let adapter = PluginPlatformAdapter(pluginID: manifest.id, runtime: runtime, source: source)
        let registration = try #require(runtime.sourceRegistrations[source.id])
        adapter.update(registration, source: source)
        try await adapter.activateSession([:], nickname: "Test", userID: "user:a")
        let uid = PlatformMusicAPI.identifier(provider: adapter.provider, kind: "account", value: "user:a")
        let profile = try await adapter.profileStatistics(uid: uid)
        #expect(profile.level == 3)
        #expect(profile.listenSongs == 12)
        #expect(profile.profile?.follows == 2)
        #expect(profile.profile?.followeds == 5)
        #expect(profile.profile?.playlistCount == 4)
        #expect(adapter.rankingPeriods.map(\.value) == [7, 10])
        #expect(try await adapter.listeningRank(period: 10).isEmpty)
        #expect(try await adapter.playRanking(uid: uid, week: true).isEmpty)
        #expect(try await adapter.playRanking(uid: 45, week: false).isEmpty)
        let timing = try await adapter.call("coda.stats@1", "timing")
        #expect(timing == [["start": 4_294_967_296, "duration": 2], .null, .null, .null])
    }

    @Test @MainActor func commentsWritePreservesStringIDsAndUserOwnership() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manifest = try JSONDecoder().decode(PluginManifest.self, from: Data("""
        {"coda":1,"id":"comments-demo","name":"Comments","version":"1.0.0","main":"index.js",
         "sources":[{"id":"comments-demo","name":"Comments","requires":["search@1","coda.comments@1"]}]}
        """.utf8))
        try """
        module.exports.activate = function(coda) {
          let lastAction = null;
          coda.sources.register({ id: 'comments-demo', capabilities: {
            'search@1': {
              async searchSongs() {
                return { items: [{ id: 'track-1', title: 'Song', artists: [{ name: 'Artist' }], durationMs: 180000 }] };
              }
            },
            'coda.comments@1': {
              async getComments(song, sort, offset, limit) {
                return {
                  hotComments: [{
                    id: 'cmt-str-9',
                    content: 'Great track',
                    time: 1700000000000,
                    likedCount: 3,
                    liked: false,
                    user: { id: 'author-42', nickname: 'Alice' }
                  }],
                  hasMore: false,
                  total: 1
                };
              },
              async postComment(song, content, replyTo) {
                lastAction = { op: 'post', songId: song.id, content, replyTo };
              },
              async likeComment(song, commentId, liked) {
                lastAction = { op: 'like', songId: song.id, commentId, liked };
              },
              async deleteComment(song, commentId) {
                lastAction = { op: 'delete', songId: song.id, commentId };
              },
              last() { return lastAction; }
            }
          } });
        };
        """.write(to: directory.appendingPathComponent("index.js"), atomically: true, encoding: .utf8)
        let runtime = PluginRuntime(manifest: manifest, directory: directory, dataDirectory: directory, legacyKeys: [])
        try await runtime.start()
        defer { runtime.stop() }
        let source = try #require(manifest.sources.first)
        let adapter = PluginPlatformAdapter(pluginID: manifest.id, runtime: runtime, source: source)
        let registration = try #require(runtime.sourceRegistrations[source.id])
        adapter.update(registration, source: source)
        #expect(adapter.supportsPostingComments)
        #expect(adapter.supportsLikingComments)
        #expect(adapter.supportsDeletingComments)

        try await MusicProviderContext.scope(adapter.provider) {
            let search = try await adapter.search("Song", type: .songs, limit: 10, offset: 0)
            let track = try #require(search.songs?.first)
            let page = try await adapter.comments(id: track.id, sort: .hot, offset: 0, limit: 20)
            let comment = try #require(page.hotComments.first)
            #expect(comment.user.userId == PlatformMusicAPI.identifier(provider: adapter.provider, kind: "account", value: "author-42"))

            try await adapter.likeComment(trackID: track.id, commentID: comment.id, liked: true)
            #expect((try await adapter.call("coda.comments@1", "last")) == [
                "op": "like", "songId": "track-1", "commentId": "cmt-str-9", "liked": true
            ])

            try await adapter.postComment(trackID: track.id, content: "Reply text", replyTo: comment.id)
            #expect((try await adapter.call("coda.comments@1", "last")) == [
                "op": "post", "songId": "track-1", "content": "Reply text", "replyTo": "cmt-str-9"
            ])

            try await adapter.deleteComment(trackID: track.id, commentID: comment.id)
            #expect((try await adapter.call("coda.comments@1", "last")) == [
                "op": "delete", "songId": "track-1", "commentId": "cmt-str-9"
            ])
        }
    }

    @Test @MainActor func authLifecycleMembershipRefreshAndRevoke() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manifest = try JSONDecoder().decode(PluginManifest.self, from: Data("""
        {"coda":1,"id":"auth-demo","name":"Auth","version":"1.0.0","main":"index.js",
         "sources":[{"id":"auth-demo","name":"Auth","requires":["auth@1"]}]}
        """.utf8))
        try """
        module.exports.activate = function(coda) {
          let revoked = null;
          coda.sources.register({ id: 'auth-demo', capabilities: {
            'auth@1': {
              async getMembership(creds) {
                return {
                  name: '黑胶VIP',
                  isMember: true,
                  profile: { userId: creds.userid, nickname: 'UpdatedName', avatarUrl: 'https://example.com/a.jpg' }
                };
              },
              async refreshSession(creds) {
                return {
                  credentials: { userid: creds.userid, token: 'fresh-token' },
                  nextCheckSeconds: 12
                };
              },
              async revoke(creds) {
                revoked = creds.token;
              },
              revokedToken() { return revoked; }
            }
          } });
        };
        """.write(to: directory.appendingPathComponent("index.js"), atomically: true, encoding: .utf8)
        let runtime = PluginRuntime(manifest: manifest, directory: directory, dataDirectory: directory, legacyKeys: [])
        try await runtime.start()
        defer { runtime.stop() }
        let source = try #require(manifest.sources.first)
        let adapter = PluginPlatformAdapter(pluginID: manifest.id, runtime: runtime, source: source)
        let registration = try #require(runtime.sourceRegistrations[source.id])
        adapter.update(registration, source: source)

        let member = try await adapter.membership(["userid": "u1", "token": "old-token"], userID: "u1")
        #expect(member.membership == .neteaseVIP)
        #expect(member.nickname == "UpdatedName")
        #expect(member.avatar == "https://example.com/a.jpg")

        let renewed = try await adapter.refreshSession(["userid": "u1", "token": "old-token"])
        #expect(renewed.credentials == ["userid": "u1", "token": "fresh-token"])
        #expect(renewed.nextCheckSeconds == 60)

        try await adapter.revokeSession(["userid": "u1", "token": "fresh-token"])
        #expect((try await adapter.call("auth@1", "revokedToken")).string == "fresh-token")
    }

    @Test @MainActor func homeBlocksScenesAndCatalogMetadataParity() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manifest = try JSONDecoder().decode(PluginManifest.self, from: Data("""
        {"coda":1,"id":"home-demo","name":"Home","version":"1.0.0","main":"index.js",
         "sources":[{"id":"home-demo","name":"Home","requires":["coda.home@1","coda.browse@1","catalog@1","recommendations@1","library@1","mutations@1"]}]}
        """.utf8))
        try """
        module.exports.activate = function(coda) {
          coda.sources.register({ id: 'home-demo', capabilities: {
            'coda.home@1': {
              dailyTitle: '今日精选',
              continuousMix: 'scenes',
              blocks: [
                { slot: 'customShelf', title: '定制歌单', layout: 'playlists', requiresLogin: false, optional: true },
                { slot: 'customPicks', title: '定制单曲', layout: 'songs', requiresLogin: true, optional: false }
              ],
              async getHomeFeed() {
                return {
                  customShelf: [{ id: 'pl-1', title: 'Fixed List', subscribable: false, isDaily: true, copywriter: 'Copy', playCount: 88, creatorName: 'Curator' }],
                  customPicks: [{ id: 's-1', title: 'Pick One', artists: [{ id: 'ar-1', name: 'Singer' }], album: { id: 'al-1', name: 'Record' }, durationMs: 200000 }]
                };
              },
              async getListeningScenes() {
                return [{ title: 'Focus', mode: 'focus', sceneId: 7 }];
              },
              async getSceneFeed(req) {
                return {
                  songs: [{ id: 's-2', title: 'Scene Track', artists: ['Singer'], durationMs: 210000 }],
                  state: { startedAt: req.state.startedAt, requestCount: req.state.requestCount + 1, cursor: 'c2', hasMore: false }
                };
              }
            },
            'coda.browse@1': {
              async getNewAlbums() { return []; },
              async getTopArtists() { return []; }
            },
            'recommendations@1': {
              dailyRefreshNote: '每小时更新'
            },
            'library@1': {
              likedSongsAlwaysAvailable: true,
              followsArtistsByName: true,
              recentPlaysLimit: 250
            },
            'catalog@1': {
              async getSimilarSongs() { return []; },
              async getPlaylistDetail(pl) {
                return { playlist: { id: pl.id, title: pl.title, description: 'Full intro', playCount: 99 }, songs: [] };
              },
              async getAlbumDetail(al) {
                return {
                  album: { id: al.id, title: al.title, artists: [{ id: 'ar-1', name: 'Singer' }], releaseDate: 1700000000000, releaseType: 'EP', description: 'Album desc', company: 'Indie Co' },
                  songs: []
                };
              },
              async getArtistDetail(ar) {
                return {
                  artist: { id: ar.id, name: ar.name, description: 'Bio', aliases: ['AliasOne'], songCount: 12, albumCount: 3 },
                  songs: []
                };
              }
            },
            'mutations@1': {
              async isArtistFollowed(ar) { return ar.id === 'ar-1'; }
            }
          } });
        };
        """.write(to: directory.appendingPathComponent("index.js"), atomically: true, encoding: .utf8)
        let runtime = PluginRuntime(manifest: manifest, directory: directory, dataDirectory: directory, legacyKeys: [])
        try await runtime.start()
        defer { runtime.stop() }
        let source = try #require(manifest.sources.first)
        let adapter = PluginPlatformAdapter(pluginID: manifest.id, runtime: runtime, source: source)
        let registration = try #require(runtime.sourceRegistrations[source.id])
        adapter.update(registration, source: source)
        adapter.publishDescriptor()
        defer { adapter.removeDescriptors() }

        let descriptor = try #require(PluginSourceDirectory.shared.descriptor(for: adapter.provider))
        #expect(descriptor.dailySongsTitle == "今日精选")
        #expect(descriptor.dailyRefreshNote == "每小时更新")
        #expect(descriptor.continuousMix == .scenes)
        #expect(descriptor.likedSongsAlwaysAvailable)
        #expect(descriptor.followsArtistsByName)
        #expect(descriptor.recentPlaysLimit == 250)
        #expect(descriptor.homeModules == [
            .similar,
            .discovery(.plugin("customShelf")),
            .discovery(.plugin("customPicks")),
            .scenes,
            .albums,
            .artists,
        ])
        #expect(HomeDiscoverySlot.slot(named: "customShelf").title(on: adapter.provider) == "定制歌单")
        #expect(HomeDiscoverySlot.slot(named: "customShelf").showsSongRows(on: adapter.provider) == false)
        #expect(HomeDiscoverySlot.slot(named: "customShelf").isOptional(on: adapter.provider) == true)
        #expect(HomeDiscoverySlot.slot(named: "customPicks").showsSongRows(on: adapter.provider) == true)
        #expect(HomeDiscoverySlot.slot(named: "customPicks").requiresLogin(on: adapter.provider) == true)

        let feed = try await adapter.homeDiscovery()
        guard case .playlists(let playlists) = feed[.plugin("customShelf")],
              let playlist = playlists.first else {
            Issue.record("Expected customShelf playlists")
            return
        }
        #expect(playlist.copywriter == "Copy")
        #expect(playlist.playCount == 88)
        #expect(playlist.creator?.nickname == "Curator")
        #expect(PlatformMusicAPI.shared.isPluginPlaylistSubscribable(playlist.id) == false)
        #expect(PlatformMusicAPI.shared.isPluginDailyPlaylist(playlist.id) == true)

        let detail = try await MusicProviderContext.scope(adapter.provider) {
            try await adapter.playlistDetail(id: playlist.id)
        }
        #expect(detail.playlist.description == "Full intro")
        #expect(detail.playlist.playCount == 99)

        let artistKey = PlatformMusicAPI.identifier(provider: adapter.provider, kind: "artist", value: "ar-1")
        let artistDetail = try await MusicProviderContext.scope(adapter.provider) {
            try await adapter.artist(id: artistKey)
        }
        #expect(artistDetail.artist.briefDesc == "Bio")
        #expect(artistDetail.artist.alias == ["AliasOne"])
        #expect(artistDetail.artist.musicSize == 12)
        #expect(artistDetail.artist.albumSize == 3)
        #expect(try await MusicProviderContext.scope(adapter.provider) {
            try await adapter.artistFollowed(id: artistKey)
        } == true)

        let albumKey = PlatformMusicAPI.identifier(provider: adapter.provider, kind: "album", value: "al-1")
        let albumDetail = try await MusicProviderContext.scope(adapter.provider) {
            try await adapter.album(id: albumKey)
        }
        #expect(albumDetail.album.description == "Album desc")
        #expect(albumDetail.album.company == "Indie Co")
        #expect(albumDetail.album.subType == "EP")
        #expect(albumDetail.album.publishTime == 1_700_000_000_000)
        #expect(albumDetail.album.artist?.id == artistKey)

        let scenes = try await adapter.listeningScenes()
        #expect(scenes == [QishuiListeningScene(title: "Focus", mode: "focus", sceneID: 7)])
        let initialState = QishuiFeedState(provider: adapter.provider, kind: .scene(scenes[0]), startedAt: 1234)
        let page = try await adapter.sceneFeed(state: initialState, excluding: ["s-1"], played: [])
        #expect(page.songs.first?.name == "Scene Track")
        #expect(page.state.provider == adapter.provider)
        #expect(page.state.requestCount == 1)
        #expect(page.state.cursor == "c2")
        #expect(page.state.hasMore == false)

        // Legacy persisted QishuiFeedState without `provider` defaults to `.qishui`.
        let legacyJSON = Data(#"{"kind":{"scene":{"_0":{"title":"默认推荐","mode":"default"}}},"startedAt":10}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(QishuiFeedState.self, from: legacyJSON)
        #expect(decodedLegacy.provider == .qishui)
    }

    @Test @MainActor func legacyIDsRouteThroughPluginSystem() {
        #expect(MusicProvider.builtIn.isEmpty)
        for provider in [MusicProvider.netease, .qq, .kugou, .qishui, .bilibili, .bodian] {
            #expect(!provider.isBuiltIn)
            #expect(!provider.isBuiltInNetease)
            #expect(MusicProvider.legacy.contains(provider))
        }
        let descriptor = PluginProviderDescriptor(
            provider: .netease,
            name: "NetEase Plugin",
            shortName: "网易云",
            features: [.searchSongs],
            pluginID: "fixture.netease"
        )
        PluginSourceDirectory.shared.register(descriptor)
        defer { PluginSourceDirectory.shared.remove(.netease) }
        #expect(MusicProvider.netease.supports(.searchSongs))
        #expect(!MusicProvider.netease.supports(.login))
        #expect(PluginSourceDirectory.shared.descriptor(for: .netease)?.pluginID == "fixture.netease")
    }
}
#endif
