import CryptoKit
import Foundation
import Testing
@testable import GoCoCore
@testable import GoCoMusicKit

@Suite struct BilibiliMusicTests {
    @Test func wbiMixinKeyAndSignAreDeterministic() throws {
        let img = "https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png"
        let sub = "https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png"
        let key = try #require(BilibiliWBI.mixinKey(imgURL: img, subURL: sub))
        #expect(key == "ea1db124af3c7062474693fa704f4ff8")

        let signed = BilibiliWBI.sign(
            params: ["foo": "114", "bar": "514!", "baz": "1919810"],
            mixinKey: key,
            timestamp: 1_702_204_169
        )
        let dict = Dictionary(uniqueKeysWithValues: signed)
        #expect(dict["bar"] == "514")
        #expect(dict["wts"] == "1702204169")
        #expect(dict["w_rid"]?.count == 32)
        // Re-signing the same inputs produces identical signature
        let signedAgain = BilibiliWBI.sign(
            params: ["baz": "1919810", "bar": "514!", "foo": "114"],
            mixinKey: key,
            timestamp: 1_702_204_169
        )
        #expect(signedAgain.map(\.0) == signed.map(\.0))
        #expect(signedAgain.map(\.1) == signed.map(\.1))
    }

    @Test func parseSearchVideosStripsHTMLAndNormalizesURLsAndDurations() throws {
        let payload: [String: Any] = [
            "code": 0,
            "data": [
                "numResults": 42,
                "result": [
                    [
                        "type": "video",
                        "aid": 123456,
                        "bvid": "BV1xx411c7mD",
                        "title": #"<em class="keyword">稻香</em> - 周杰伦 &amp; 吉他版"#,
                        "author": "测试UP主",
                        "mid": 98765,
                        "pic": "//i0.hdslb.com/bfs/archive/cover.jpg",
                        "duration": "3:45",
                        "typename": "翻唱",
                    ],
                    [
                        "type": "video",
                        "aid": 654321,
                        "bvid": "BV1yy411c7mE",
                        "title": "长视频合集",
                        "author": "合集UP",
                        "mid": "112233",
                        "pic": "http://i1.hdslb.com/bfs/archive/long.jpg",
                        "duration": "1:02:03",
                    ],
                    [
                        "type": "live_room",
                        "bvid": "",
                        "title": "应该被过滤的条目",
                    ],
                ],
            ],
        ]

        let parsed = BilibiliMusicAPI.parseSearchVideos(payload)
        #expect(parsed.total == 42)
        #expect(parsed.songs.count == 2)

        let first = try #require(parsed.songs.first)
        #expect(first.source == .bilibili)
        #expect(first.name == "稻香 - 周杰伦 & 吉他版")
        #expect(first.artists == "测试UP主")
        #expect(first.coverURL?.absoluteString == "https://i0.hdslb.com/bfs/archive/cover.jpg")
        #expect(first.duration == 225)
        #expect(first.bilibili?.bvid == "BV1xx411c7mD")
        #expect(first.bilibili?.aid == 123456)
        #expect(first.bilibili?.authorMid == "98765")

        let second = parsed.songs[1]
        #expect(second.coverURL?.absoluteString == "https://i1.hdslb.com/bfs/archive/long.jpg")
        #expect(second.duration == 3723)
    }

    @Test func selectStreamMatchesQualityTiers() throws {
        let s64 = BilibiliMusicAPI.AudioStream(
            id: 30216,
            urls: [try #require(URL(string: "https://example.com/64.m4a"))],
            bitrate: 64_000,
            quality: .standard,
            format: "m4a"
        )
        let s128 = BilibiliMusicAPI.AudioStream(
            id: 30232,
            urls: [try #require(URL(string: "https://example.com/128.m4a"))],
            bitrate: 132_000,
            quality: .standard,
            format: "m4a"
        )
        let s192 = BilibiliMusicAPI.AudioStream(
            id: 30280,
            urls: [try #require(URL(string: "https://example.com/192.m4a"))],
            bitrate: 192_000,
            quality: .exhigh,
            format: "m4a"
        )
        let sFlac = BilibiliMusicAPI.AudioStream(
            id: 30251,
            urls: [try #require(URL(string: "https://example.com/lossless.flac"))],
            bitrate: 900_000,
            mimeType: "audio/flac",
            quality: .lossless,
            format: "flac"
        )
        let streams = [s64, s128, s192, sFlac]

        #expect(BilibiliMusicAPI.selectStream(from: streams, quality: .standard)?.id == 30232)
        #expect(BilibiliMusicAPI.selectStream(from: streams, quality: .higher)?.id == 30232)
        #expect(BilibiliMusicAPI.selectStream(from: streams, quality: .exhigh)?.id == 30280)
        #expect(BilibiliMusicAPI.selectStream(from: streams, quality: .lossless)?.id == 30251)
        #expect(BilibiliMusicAPI.selectStream(from: [s64], quality: .exhigh)?.id == 30216)
    }

    @Test func bilibiliAudioLocalURLValidation() throws {
        try FileManager.default.createDirectory(at: BilibiliAudio.directory, withIntermediateDirectories: true)
        let validStem = String(repeating: "a", count: 64)
        let validFile = BilibiliAudio.directory.appendingPathComponent(validStem).appendingPathExtension("m4a")
        let invalidNameFile = BilibiliAudio.directory.appendingPathComponent("short").appendingPathExtension("m4a")
        defer {
            try? FileManager.default.removeItem(at: validFile)
            try? FileManager.default.removeItem(at: invalidNameFile)
        }

        try Data([0x00, 0x01, 0x02]).write(to: validFile)
        try Data([0x00, 0x01, 0x02]).write(to: invalidNameFile)

        #expect(BilibiliAudio.localURL(validFile)?.path == validFile.standardizedFileURL.path)
        #expect(BilibiliAudio.localURL(invalidNameFile) == nil)
        #expect(BilibiliAudio.localURL(URL(string: "https://example.com/audio.m4a")!) == nil)
        #expect(BilibiliAudio.localURL(BilibiliAudio.directory.appendingPathComponent(validStem).appendingPathExtension("mp3")) == nil)
    }

    @Test func watchNetworkQualityPolicyDefaultsToStandard() throws {
        let policy = WatchNetworkQualityPolicy()
        #expect(policy.wifiQuality == .standard)
        #expect(policy.cellularQuality == .standard)
        #expect(policy.offlineDownloadQuality == .standard)

        let decoded = try JSONDecoder().decode(WatchNetworkQualityPolicy.self, from: Data("{}".utf8))
        #expect(decoded.wifiQuality == .standard)
        #expect(decoded.cellularQuality == .standard)
        #expect(decoded.offlineDownloadQuality == .standard)
    }

    #if canImport(JavaScriptCore)
    @Test func pluginModelsAcceptNumericIDsAndProtocolRelativeCovers() throws {
        let songValue: JSONValue = [
            "id": 12345,
            "title": "Test Song",
            "artists": [["id": 678, "name": "Test Artist"]],
            "album": ["id": 910, "name": "Test Album"],
            "coverUrl": "//i0.hdslb.com/bfs/archive/pic.jpg",
            "durationMs": 180_000,
        ]
        let song = try #require(PluginModels.song(songValue, provider: MusicProvider(rawValue: "fixture.plugin")!))
        #expect(song.name == "Test Song")
        #expect(song.artists == "Test Artist")
        #expect(song.album == "Test Album")
        #expect(song.coverURL?.absoluteString == "https://i0.hdslb.com/bfs/archive/pic.jpg")
        #expect(PluginModels.platformHandle(song) == "12345")
    }
    #endif
}
