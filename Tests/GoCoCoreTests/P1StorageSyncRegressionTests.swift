import Foundation
import Testing
@testable import GoCoCore
@testable import GoCoMusicKit

@Suite("P1 storage and sync regressions", .serialized)
struct P1StorageSyncRegressionTests {
    private func makeTrack(
        id: Int,
        name: String = "Track",
        provider: MusicProvider = .netease,
        watchIdentityKey: String? = nil
    ) -> Track {
        if let watchIdentityKey {
            return Track(
                id: id,
                localTitle: name,
                artists: [ArtistRef(id: 1, name: "Artist")],
                album: AlbumRef(id: 10, name: "Album", picUrl: nil),
                duration: 180,
                watchIdentityKey: watchIdentityKey
            )
        }
        if provider == .netease {
            let json: [String: Any] = [
                "id": id,
                "name": name,
                "ar": [["id": 1, "name": "Artist"]],
                "al": ["id": 10, "name": "Album"],
                "dt": 180_000,
            ]
            let data = try! JSONSerialization.data(withJSONObject: json)
            return try! JSONDecoder().decode(Track.self, from: data)
        }
        let source = ProviderSongSource(rawValue: provider.rawValue) ?? .qq
        let song = ProviderSong(
            id: abs(id),
            name: name,
            artists: "Artist",
            album: "Album",
            coverURL: nil,
            duration: 180,
            source: source,
            fee: 0
        )
        return Track(
            id: id,
            song: song,
            artists: [ArtistRef(id: 1, name: "Artist")],
            album: AlbumRef(id: 10, name: "Album", picUrl: nil)
        )
    }

    private func makeWatchStore(at root: URL) -> WatchOfflineStore {
        WatchOfflineStore(directory: root, minimumFreeBytes: 0, validateAudio: { _, _ in })
    }

    private func writeTempFile(_ data: Data, ext: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("p1-test-\(UUID().uuidString).\(ext)")
        try data.write(to: url)
        return url
    }

    // MARK: - Item 5: adoptedItem source/identity & placeholder replacement

    @Test("collectOrphans derives sourceName, non-local flag, and watchIdentityKey for adopted items")
    func adoptedItemIdentityAndReplacement() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("p1-adopted-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = makeWatchStore(at: root)
        let audioDir = root.appendingPathComponent("audio", isDirectory: true)
        try FileManager.default.createDirectory(at: audioDir, withIntermediateDirectories: true)

        let manifest = WatchPlaylistManifest(
            playlistID: 99,
            kind: .goCo,
            name: "Mixed",
            version: 1,
            members: [
                WatchPlaylistMember(
                    trackID: 42,
                    provider: .netease,
                    assetHash: "h-42",
                    title: "NE Song",
                    artistNames: "A",
                    position: 0,
                    stableKey: "netease:song:42"
                ),
                WatchPlaylistMember(
                    trackID: -88,
                    provider: .qq,
                    assetHash: "h-88",
                    title: "QQ Song",
                    artistNames: "B",
                    position: 1,
                    stableKey: nil
                ),
            ],
            isTruncated: false,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        _ = try await store.applyPlaylistManifest(manifest)

        for name in ["42-orphan.m4a", "-88-orphan.m4a", "77-orphan.m4a", "-55-orphan.m4a"] {
            try Data(repeating: 0x2A, count: 512).write(to: audioDir.appendingPathComponent(name))
        }

        let report = try await store.collectOrphans(keepingTrackIDs: [42, -88, 77, -55])
        #expect(Set(report.adoptedTrackIDs) == [42, -88, 77, -55])

        let adoptedNE = try #require(try await store.item(trackID: 42))
        #expect(adoptedNE.sourceName == MusicProvider.netease.rawValue)
        #expect(adoptedNE.provider == .netease)
        #expect(!adoptedNE.track.isGoCoLocal)
        #expect(adoptedNE.track.watchIdentityKey == "netease:song:42")
        #expect(adoptedNE.assetHash == nil)

        let adoptedQQ = try #require(try await store.item(trackID: -88))
        #expect(adoptedQQ.sourceName == MusicProvider.qq.rawValue)
        #expect(adoptedQQ.provider == .qq)
        #expect(!adoptedQQ.track.isGoCoLocal)
        #expect(adoptedQQ.assetHash == nil)

        let adoptedPositiveFallback = try #require(try await store.item(trackID: 77))
        #expect(adoptedPositiveFallback.sourceName == MusicProvider.netease.rawValue)
        #expect(adoptedPositiveFallback.provider == .netease)
        #expect(!adoptedPositiveFallback.track.isGoCoLocal)

        let adoptedLocalFallback = try #require(try await store.item(trackID: -55))
        #expect(adoptedLocalFallback.sourceName == LocalTrackSource.sourceName)
        #expect(adoptedLocalFallback.track.isGoCoLocal)

        // importAudio replaces an adopted placeholder (assetHash == nil) even when identity differs.
        let replacementURL = try writeTempFile(Data(repeating: 0x3C, count: 768), ext: "m4a")
        defer { try? FileManager.default.removeItem(at: replacementURL) }
        let replaced = try await store.importAudio(
            from: replacementURL,
            track: makeTrack(id: -88, name: "Real QQ", provider: .qq, watchIdentityKey: "qq:song:real-mid"),
            provider: .qq,
            sourceName: MusicProvider.qq.rawValue,
            quality: AudioQuality.standard.rawValue,
            format: .m4a,
            duration: 180,
            assetHash: "qq-real-hash",
            copySource: true,
            storageLimit: .unlimited
        )
        #expect(replaced.assetHash == "qq-real-hash")
        #expect(replaced.track.watchIdentityKey == "qq:song:real-mid")

        // Once assetHash is populated, genuine identity conflicts are still rejected.
        await #expect(throws: OfflineAudioError.self) {
            _ = try await store.importAudio(
                from: replacementURL,
                track: makeTrack(id: -88, name: "Conflicting Local", watchIdentityKey: "local:other"),
                provider: nil,
                sourceName: LocalTrackSource.sourceName,
                quality: AudioQuality.standard.rawValue,
                format: .m4a,
                duration: 180,
                assetHash: "local-hash",
                copySource: true,
                storageLimit: .unlimited
            )
        }
    }

    // MARK: - Item 6: pending artwork staging without leaks

    @Test("saveArtwork stages covers before audio arrives and avoids artwork directory leaks")
    func saveArtworkStagingAndCleanup() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("p1-artwork-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = makeWatchStore(at: root)
        let artworkDir = root.appendingPathComponent("artwork", isDirectory: true)
        let stagingDir = root.appendingPathComponent("staging", isDirectory: true)

        let firstCover = Data(repeating: 0x11, count: 120)
        let secondCover = Data(repeating: 0x22, count: 180)
        let firstURL = try writeTempFile(firstCover, ext: "jpg")
        let secondURL = try writeTempFile(secondCover, ext: "jpg")
        defer {
            try? FileManager.default.removeItem(at: firstURL)
            try? FileManager.default.removeItem(at: secondURL)
        }

        // Audio has not arrived yet: nothing written into artwork/, only staged.
        try await store.saveArtwork(from: firstURL, trackID: 101, fileName: "101-a.jpg", expectedAssetHash: "h1")
        let artworkAfterFirst = (try? FileManager.default.contentsOfDirectory(atPath: artworkDir.path)) ?? []
        #expect(artworkAfterFirst.isEmpty)
        let stagingAfterFirst = try FileManager.default.contentsOfDirectory(atPath: stagingDir.path)
        #expect(stagingAfterFirst.count == 1)

        // Newer sidecar replaces the earlier staged file without leaking.
        try await store.saveArtwork(from: secondURL, trackID: 101, fileName: "101-b.jpg", expectedAssetHash: "h2")
        let stagingAfterSecond = try FileManager.default.contentsOfDirectory(atPath: stagingDir.path)
        #expect(stagingAfterSecond.count == 1)

        // Matching importAudio attaches the staged cover and removes the staging file.
        let audioURL = try writeTempFile(Data(repeating: 0x44, count: 512), ext: "m4a")
        defer { try? FileManager.default.removeItem(at: audioURL) }
        let item = try await store.importAudio(
            from: audioURL,
            track: makeTrack(id: 101, name: "Cover Track"),
            provider: .netease,
            quality: AudioQuality.standard.rawValue,
            format: .m4a,
            duration: 180,
            assetHash: "h2",
            copySource: true,
            storageLimit: .unlimited
        )
        let attachedURL = try #require(await store.artworkFileURL(for: item))
        #expect(try Data(contentsOf: attachedURL) == secondCover)
        let stagingAfterImport = (try? FileManager.default.contentsOfDirectory(atPath: stagingDir.path)) ?? []
        #expect(stagingAfterImport.isEmpty)

        // Mismatched sidecar keeps existing cover, stages under staging/, and is dropped on non-matching import.
        try await store.saveArtwork(from: firstURL, trackID: 101, fileName: "101-other.jpg", expectedAssetHash: "h-other")
        let storedItem = try #require(try await store.item(trackID: 101))
        let currentURL = try #require(await store.artworkFileURL(for: storedItem))
        #expect(try Data(contentsOf: currentURL) == secondCover)
        let artworkFilesAfterMismatch = try FileManager.default.contentsOfDirectory(atPath: artworkDir.path)
        #expect(artworkFilesAfterMismatch.count == 1)

        let updatedItem = try await store.importAudio(
            from: audioURL,
            track: makeTrack(id: 101, name: "Cover Track"),
            provider: .netease,
            quality: AudioQuality.standard.rawValue,
            format: .m4a,
            duration: 180,
            assetHash: "h3",
            copySource: true,
            storageLimit: .unlimited
        )
        let keptURL = try #require(await store.artworkFileURL(for: updatedItem))
        #expect(try Data(contentsOf: keptURL) == secondCover)
        let stagingAfterMismatchImport = (try? FileManager.default.contentsOfDirectory(atPath: stagingDir.path)) ?? []
        #expect(stagingAfterMismatchImport.isEmpty)
    }

    // MARK: - Item 7: OfflineStore descriptor replacement for missing / unleased custom source

    @Test("OfflineStore.importDownload replaces descriptors for missing and unleased custom-source records")
    func offlineStoreReplacesCustomAndMissingDescriptors() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("p1-offline-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OfflineStore(directory: root, minimumFreeBytes: 0, validateAudio: { _, _ in })

        let customID = OfflineAudioIdentity(
            accountScope: "test-account",
            trackID: 200,
            source: OfflineAudioIdentity.customSource,
            quality: "lossless",
            format: .flac,
            contentMD5: ""
        )
        let firstDesc = OfflineAudioDescriptor(identity: customID, byteCount: 1000, duration: 180)
        let secondDesc = OfflineAudioDescriptor(identity: customID, byteCount: 1200, duration: 185)

        let firstFile = try writeTempFile(Data(repeating: 0x01, count: 1000), ext: "flac")
        let secondFile = try writeTempFile(Data(repeating: 0x02, count: 1200), ext: "flac")
        defer {
            try? FileManager.default.removeItem(at: firstFile)
            try? FileManager.default.removeItem(at: secondFile)
        }

        try await store.importDownload(at: firstFile, descriptor: firstDesc)
        try await store.retain(id: customID.id, owner: "download:200")
        try await store.importDownload(at: secondFile, descriptor: secondDesc)
        let replaced = try #require(try await store.record(id: customID.id))
        #expect(replaced.state == .complete)
        #expect(replaced.descriptor == secondDesc)
        #expect(replaced.retainedBy == ["download:200"])

        // While leased, replacing a custom-source descriptor is rejected.
        let lease = try #require(try await store.acquire(accountScope: "test-account", trackID: 200, preferredQuality: "lossless"))
        let thirdFile = try writeTempFile(Data(repeating: 0x03, count: 1300), ext: "flac")
        defer { try? FileManager.default.removeItem(at: thirdFile) }
        await #expect(throws: OfflineAudioError.changedResource) {
            try await store.importDownload(
                at: thirdFile,
                descriptor: OfflineAudioDescriptor(identity: customID, byteCount: 1300, duration: 190)
            )
        }
        try await store.release(lease)

        // Missing record (even non-custom) allows descriptor replacement while keeping retention.
        let neteaseID = OfflineAudioIdentity(
            accountScope: "test-account",
            trackID: 300,
            source: "netease",
            quality: "exhigh",
            format: .mp3,
            contentMD5: String(repeating: "a", count: 32)
        )
        let db = try OfflineAudioDatabase(url: root.appendingPathComponent("index.sqlite"))
        var missing = OfflineAudioRecord(
            descriptor: OfflineAudioDescriptor(identity: neteaseID, byteCount: 900, duration: 150)
        )
        missing.state = .missing
        missing.retainedBy = ["manual"]
        try db.save(missing)

        let repairedDesc = OfflineAudioDescriptor(identity: neteaseID, byteCount: 950, duration: 155)
        let repairedFile = try writeTempFile(Data(repeating: 0x04, count: 950), ext: "mp3")
        defer { try? FileManager.default.removeItem(at: repairedFile) }
        try await store.importDownload(at: repairedFile, descriptor: repairedDesc)
        let repaired = try #require(try await store.record(id: neteaseID.id))
        #expect(repaired.state == .complete)
        #expect(repaired.descriptor == repairedDesc)
        #expect(repaired.retainedBy == ["manual"])

        // Complete non-custom record still rejects descriptor changes.
        let mismatchFile = try writeTempFile(Data(repeating: 0x05, count: 980), ext: "mp3")
        defer { try? FileManager.default.removeItem(at: mismatchFile) }
        await #expect(throws: OfflineAudioError.changedResource) {
            try await store.importDownload(
                at: mismatchFile,
                descriptor: OfflineAudioDescriptor(identity: neteaseID, byteCount: 980, duration: 160)
            )
        }
    }

    // MARK: - Item 8: PlaybackQualitySyncResolver & PreferencesSync revision ordering

    @Test("PlaybackQualitySyncResolver only overrides both networks when legacyRevision is strictly newer than both")
    func legacyRevisionDoesNotClobberOtherNetwork() {
        let deviceA = UUID()
        let deviceB = UUID()

        // legacyRevision (3) is newer than cellular (2) but older than wifi (4) -> must NOT overwrite cellular.
        let partial = PlaybackQualitySyncResolver.merge(
            currentWiFi: .standard,
            currentCellular: .standard,
            currentLegacyQuality: .standard,
            currentAlwaysHighest: false,
            legacyQualityEdit: PreferenceEdit(value: .string(AudioQuality.lossless.rawValue), revision: SyncRevision(counter: 3, deviceID: deviceA)),
            legacyHighestEdit: nil,
            wifiEdit: PreferenceEdit(value: .string(PlaybackQualityLevel.lossless.rawValue), revision: SyncRevision(counter: 4, deviceID: deviceA)),
            cellularEdit: PreferenceEdit(value: .string(PlaybackQualityLevel.exhigh.rawValue), revision: SyncRevision(counter: 2, deviceID: deviceB))
        )
        #expect(partial.wifi == .lossless)
        #expect(partial.cellular == .exhigh)

        // legacyRevision (5) strictly newer than both wifi (4) and cellular (2) -> overrides both.
        let bothOverridden = PlaybackQualitySyncResolver.merge(
            currentWiFi: .hires,
            currentCellular: .exhigh,
            currentLegacyQuality: .standard,
            currentAlwaysHighest: false,
            legacyQualityEdit: PreferenceEdit(value: .string(AudioQuality.standard.rawValue), revision: SyncRevision(counter: 5, deviceID: deviceB)),
            legacyHighestEdit: nil,
            wifiEdit: PreferenceEdit(value: .string(PlaybackQualityLevel.hires.rawValue), revision: SyncRevision(counter: 4, deviceID: deviceA)),
            cellularEdit: PreferenceEdit(value: .string(PlaybackQualityLevel.exhigh.rawValue), revision: SyncRevision(counter: 2, deviceID: deviceB))
        )
        #expect(bothOverridden.wifi == .standard)
        #expect(bothOverridden.cellular == .standard)
    }

    @Test @MainActor
    func preferencesSyncStampsLegacyQualityBeforePerNetworkKeys() async throws {
        struct PersistedSnapshot: Decodable {
            let edits: SyncedPreferences
        }
        let suite = "p1-prefsync-defaults-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = SettingsManager.shared
        let origWiFi = settings.wifiPlaybackQuality
        let origCellular = settings.cellularPlaybackQuality
        let origQuality = settings.audioQuality
        let origHighest = settings.alwaysHighestAudioQuality
        defer {
            settings.wifiPlaybackQuality = origWiFi
            settings.cellularPlaybackQuality = origCellular
            settings.audioQuality = origQuality
            settings.alwaysHighestAudioQuality = origHighest
        }

        let device = UUID()
        let connection = UUID()
        let repository = SyncRepository()

        let sync = PreferencesSync(defaults: defaults, settings: settings)
        let clock = SyncRevisionClock(defaults: defaults, deviceID: device, deviceName: "Local")
        settings.wifiPlaybackQuality = .exhigh
        settings.cellularPlaybackQuality = .standard
        // Disconnected repository throws after captureLocalEdits + persistLocalEdits, avoiding NSFileCoordinator sandbox limits.
        try? await sync.synchronize(reading: false, repository: repository, connectionID: connection, clock: clock)

        // Update active network quality (mirrors to legacy audioQuality / alwaysHighestAudioQuality).
        settings.wifiPlaybackQuality = .highest
        try? await sync.synchronize(reading: false, repository: repository, connectionID: connection, clock: clock)

        let data = try #require(defaults.data(forKey: "sync.preferences"))
        let fields = try JSONDecoder().decode(PersistedSnapshot.self, from: data).edits.fields
        let wifiRev = try #require(fields[SettingsManager.Keys.wifiQuality]?.revision)
        if let legacyQualityRev = fields[SettingsManager.Keys.quality]?.revision {
            #expect(legacyQualityRev < wifiRev)
        }
        let legacyHighestRev = try #require(fields[SettingsManager.Keys.highestQuality]?.revision)
        #expect(legacyHighestRev < wifiRev)
    }

    // MARK: - Item 9: Watch account sanitization excludes non-legacy plugin credentials

    @Test("WatchAccountCloudPayload.sanitizedForWatch strips non-legacy plugin providers and QQ refresh tokens")
    func sanitizedForWatchExcludesThirdPartyPlugins() throws {
        let pluginProvider = try #require(MusicProvider(rawValue: "plugin.secret.provider"))
        let accounts: [WatchAccount] = [
            WatchAccount(
                provider: .qq,
                userID: "1001",
                nickname: "QQ",
                credentials: [
                    "uin": "1001",
                    "qm_keyst": "live-key",
                    "refresh_token": "secret-rt",
                    "refresh_key": "secret-rk",
                ]
            ),
            WatchAccount(
                provider: .netease,
                userID: "1002",
                nickname: "NE",
                credentials: ["MUSIC_U": "ne-tok"]
            ),
            WatchAccount(
                provider: .kugou,
                userID: "1003",
                nickname: "KG",
                credentials: ["token": "kg-tok"]
            ),
            WatchAccount(
                provider: .qishui,
                userID: "1004",
                nickname: "QS",
                credentials: ["sessionid": "qs-tok"]
            ),
            WatchAccount(
                provider: .bilibili,
                userID: "1005",
                nickname: "BL",
                credentials: ["SESSDATA": "bl-tok"]
            ),
            WatchAccount(
                provider: .bodian,
                userID: "1006",
                nickname: "BD",
                credentials: ["token": "bd-tok"]
            ),
            WatchAccount(
                provider: pluginProvider,
                userID: "9999",
                nickname: "ThirdParty",
                credentials: ["api_key": "plugin-secret"]
            ),
        ]

        let sanitized = WatchAccountCloudPayload(
            accounts: accounts,
            providerOrder: [.qq, pluginProvider, .netease],
            qishuiSignerURL: nil
        ).sanitizedForWatch()

        #expect(!sanitized.accounts.contains { $0.provider == pluginProvider })
        #expect(Set(sanitized.accounts.map(\.provider)) == Set(MusicProvider.legacy))
        let qq = try #require(sanitized.accounts.first { $0.provider == .qq })
        #expect(qq.credentials["refresh_token"] == nil)
        #expect(qq.credentials["refresh_key"] == nil)
        #expect(qq.credentials["qm_keyst"] == "live-key")
    }
}
