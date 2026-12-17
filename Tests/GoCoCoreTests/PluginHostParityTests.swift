#if canImport(JavaScriptCore)
import Foundation
import Testing
@testable import GoCoMusicKit

@Suite("Plugin host parity")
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
}
#endif
