import Foundation
import Testing
@testable import GoCoCore
@testable import GoCoMusicKit

@Suite("Watch Sync, Contracts & Offline Storage", .serialized)
struct WatchSyncAndOfflineTests {
    private func makeTrack(id: Int, name: String = "Track", provider: MusicProvider = .netease) -> Track {
        if provider == .netease {
            let json: [String: Any] = [
                "id": id,
                "name": name,
                "ar": [["id": 1, "name": "Artist"]],
                "al": ["id": 10, "name": "Album", "picUrl": "https://example.com/cover.jpg"],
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
            coverURL: URL(string: "https://example.com/cover.jpg"),
            duration: 180,
            source: source,
            fee: 0
        )
        return Track(
            id: id,
            song: song,
            artists: [ArtistRef(id: 1, name: "Artist")],
            album: AlbumRef(id: 10, name: "Album", picUrl: "https://example.com/cover.jpg")
        )
    }

    // MARK: - WatchWireEnvelope & v1 Fallback

    @Test("WatchWireEnvelope round-trips v2 messages and decodes legacy v1 WatchAccountTransfer")
    func wireEnvelopeRoundTripAndV1Fallback() throws {
        let track = makeTrack(id: 1001, name: "Test Song")

        // 1. Legacy v1 WatchAccountTransfer fallback
        let legacyTransfer = WatchAccountTransfer(
            accounts: [
                WatchAccount(provider: .netease, userID: "12345", nickname: "Alice", credentials: ["MUSIC_U": "token-abc"]),
            ],
            qishuiSignerURL: URL(string: "https://signer.example.com/sign")
        )
        let legacyData = try legacyTransfer.encoded()
        let decodedLegacy = try WatchWireEnvelope.decode(legacyData)
        #expect(decodedLegacy == .accountTransfer(legacyTransfer))

        // 2. Legacy v1 WatchAccountTransferReply fallback
        let legacyReply = WatchAccountTransferReply(accountCount: 1, saved: true)
        let replyData = try JSONEncoder().encode(legacyReply)
        #expect(try WatchWireEnvelope.decode(replyData) == .ack(legacyReply))

        // 3. v2 remoteCommand round-trip
        let commandEnvelope = WatchWireEnvelope.remoteCommand(.playTracks([track], startIndex: 0))
        let encodedCommand = try commandEnvelope.encoded()
        #expect(try WatchWireEnvelope.decode(encodedCommand) == commandEnvelope)

        // 4. v2 customUnblockRequest / Response round-trip
        let reqID = UUID()
        let unblockReq = WatchWireEnvelope.customUnblockRequest(.init(requestID: reqID, track: track, quality: .higher))
        #expect(try WatchWireEnvelope.decode(try unblockReq.encoded()) == unblockReq)

        let unblockResp = WatchWireEnvelope.customUnblockResponse(
            .init(requestID: reqID, streamURL: URL(string: "https://cdn.example.com/song.m4a"), quality: .higher, bitrate: 192_000, sourceName: "Custom")
        )
        #expect(try WatchWireEnvelope.decode(try unblockResp.encoded()) == unblockResp)

        // 5. v2 offlineSyncConfig round-trip
        var config = WatchOfflineSyncConfig()
        config.storageLimit = .fourGB
        config.pinList.pinnedPlaylists = [WatchPinnedPlaylist(id: 99, provider: .qq, name: "Workout", trackCount: 25)]
        let configEnvelope = WatchWireEnvelope.offlineSyncConfig(config)
        #expect(try WatchWireEnvelope.decode(try configEnvelope.encoded()) == configEnvelope)

        // 6. v2 syncRequest round-trip
        #expect(try WatchWireEnvelope.decode(try WatchWireEnvelope.syncRequest.encoded()) == .syncRequest)
    }

    @Test("WatchRemotePlaybackState caps large queues to <= 40 tracks and stays under 60 KB")
    func remotePlaybackStateCapping() throws {
        let largeQueue = (1...200).map { makeTrack(id: $0, name: "Track \($0) with a reasonably descriptive title") }
        let capped = WatchRemotePlaybackState.cappedWindow(queue: largeQueue, currentIndex: 100)
        #expect(capped.tracks.count == 40)
        #expect(capped.offset == 80)
        #expect(capped.relativeIndex == 20)
        #expect(capped.tracks[capped.relativeIndex].id == 101)

        let state = WatchRemotePlaybackState(
            currentTrack: largeQueue[100],
            queue: largeQueue,
            currentIndex: 100,
            isPlaying: true,
            isBuffering: false,
            elapsed: 42.5,
            duration: 180,
            volume: 0.75,
            isFavorite: true,
            repeatMode: .all,
            isShuffled: false
        )
        let data = try WatchWireEnvelope.remoteState(state).encoded()
        #expect(data.count <= WatchWireEnvelope.maxPayloadBytes)

        let decoded = try WatchWireEnvelope.decode(data)
        guard case .remoteState(let decodedState) = decoded else {
            Issue.record("Expected .remoteState")
            return
        }
        #expect(decodedState.queue.count <= 40)
        #expect(decodedState.currentTrack?.id == 101)
    }

    @Test("Watch plugin envelopes round-trip catalog, search, state and lyrics")
    func pluginEnvelopeRoundTrip() throws {
        let provider = try #require(MusicProvider(rawValue: "fixture.plugin"))
        let track = makeTrack(id: 701, name: "Plugin Song", provider: provider)
        let catalog = WatchPluginCatalog(
            sources: [
                WatchPluginSource(
                    id: provider.rawValue,
                    pluginID: "fixture.plugin.host",
                    pluginName: "Fixture",
                    name: "测试源",
                    shortName: "测试",
                    state: "enabled",
                    features: ["searchSongs", "playback", "lyrics"],
                    glyph: "♫",
                    palette: ["#112233", "#445566"]
                ),
                WatchPluginSource(
                    id: "fixture.match-only",
                    pluginID: "fixture.plugin.host",
                    pluginName: "Fixture",
                    name: "只匹配",
                    shortName: "匹配",
                    state: "matchOnly",
                    features: ["searchSongs"]
                ),
                WatchPluginSource(
                    id: "fixture.audio-only",
                    pluginID: "fixture.plugin.host",
                    pluginName: "Fixture",
                    name: "仅音源",
                    shortName: "音源",
                    state: "enabled",
                    features: ["playback"]
                ),
            ],
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        #expect(catalog.allowsSearch(sourceID: provider.rawValue))
        #expect(!catalog.allowsSearch(sourceID: "fixture.match-only"))
        #expect(!catalog.allowsSearch(sourceID: "fixture.audio-only"))

        let lyric = try JSONDecoder().decode(
            LyricResponse.self,
            from: Data(#"{"lrc":{"lyric":"[00:01]Hello"},"ttml":{"lyric":"<tt>Hello</tt>"}}"#.utf8)
        )
        let searchRequest = WatchPluginSearchRequest(
            sourceID: provider.rawValue,
            keyword: "hello",
            limit: 30
        )
        let envelopes: [WatchWireEnvelope] = [
            .pluginCatalog(catalog),
            .pluginStateChange(.init(sourceID: provider.rawValue, state: "matchOnly")),
            .pluginSearchRequest(searchRequest),
            .pluginSearchResponse(.init(
                requestID: searchRequest.requestID,
                tracks: [track.projectedForWatch()]
            )),
            .pluginLyricsRequest(.init(track: track.projectedForWatch())),
            .pluginLyricsResponse(.init(requestID: UUID(), lyric: lyric)),
        ]
        for envelope in envelopes {
            #expect(try WatchWireEnvelope.decode(try envelope.encoded()) == envelope)
        }
    }

    @Test("Built-in plugin feed constants and Watch install envelopes round-trip")
    func builtInPluginFeedAndInstallEnvelopeRoundTrip() throws {
        #expect(PluginIndex.builtInURLString == "https://plugins.iodevo.com/index.json")
        #expect(PluginIndex.builtInDefaultName == "GoCo 插件源")

        let legacySource = try JSONDecoder().decode(
            WatchPluginSource.self,
            from: Data(#"{"id":"fixture.legacy","pluginID":"fixture.legacy","pluginName":"Legacy","name":"Legacy","shortName":"L","state":"enabled","features":[],"palette":[]}"#.utf8)
        )
        #expect(legacySource.pluginVersion == nil)

        let source = WatchPluginSource(
            id: "fixture.plugin",
            pluginID: "fixture.plugin.host",
            pluginName: "Fixture",
            name: "测试源",
            shortName: "测试",
            state: "enabled",
            features: ["searchSongs"],
            pluginVersion: "1.2.3"
        )
        let catalog = WatchPluginCatalog(
            sources: [source],
            updatedAt: Date(timeIntervalSince1970: 1_700_000_001)
        )
        let request = WatchPluginInstallRequest(pluginID: "fixture.plugin.host")
        let envelopes: [WatchWireEnvelope] = [
            .pluginInstallRequest(request),
            .pluginInstallResponse(.init(requestID: request.requestID, installed: true, catalog: catalog)),
            .pluginInstallResponse(.init(requestID: request.requestID, installed: false, errorMessage: "失败")),
        ]
        for envelope in envelopes {
            #expect(try WatchWireEnvelope.decode(try envelope.encoded()) == envelope)
        }
    }

    @Test("Oversized plugin search replies stay bounded by the Watch envelope limit")
    func oversizedPluginSearchReplyIsRejected() throws {
        let provider = try #require(MusicProvider(rawValue: "fixture.plugin"))
        let tracks = (0..<40).map {
            makeTrack(
                id: 800 + $0,
                name: String(repeating: "x", count: 2_000),
                provider: provider
            )
        }
        let response = WatchWireEnvelope.pluginSearchResponse(
            .init(requestID: UUID(), tracks: tracks)
        )
        #expect(throws: WatchWireEnvelope.EnvelopeError.self) {
            _ = try response.encoded()
        }
    }

    // MARK: - QQ Refresh-Token Stripping

    @Test("WatchAccountCloudPayload always strips QQ refresh_token and refresh_key while preserving other credentials")
    func qqRefreshTokenStripping() {
        let payload = WatchAccountCloudPayload(
            accounts: [
                WatchAccount(
                    provider: .qq,
                    userID: "88888",
                    nickname: "QQUser",
                    credentials: [
                        "uin": "88888",
                        "qm_keyst": "live-key",
                        "refresh_token": "secret-refresh-token",
                        "refresh_key": "secret-refresh-key",
                    ]
                ),
                WatchAccount(
                    provider: .netease,
                    userID: "12345",
                    nickname: "NeteaseUser",
                    credentials: [
                        "MUSIC_U": "netease-token",
                        "refresh_token": "should-stay-for-non-qq",
                    ]
                ),
            ],
            providerOrder: [.qq, .netease],
            qishuiSignerURL: URL(string: "https://signer.example.com")
        )

        let sanitized = payload.sanitizedForWatch()
        let qq = sanitized.accounts.first { $0.provider == .qq }
        let netease = sanitized.accounts.first { $0.provider == .netease }

        #expect(qq?.credentials["refresh_token"] == nil)
        #expect(qq?.credentials["refresh_key"] == nil)
        #expect(qq?.credentials["qm_keyst"] == "live-key")
        #expect(qq?.credentials["uin"] == "88888")

        #expect(netease?.credentials["MUSIC_U"] == "netease-token")
        #expect(netease?.credentials["refresh_token"] == "should-stay-for-non-qq")

        // Provider order preserves legacy/installed providers with user preferences first.
        #expect(sanitized.providerOrder == [.qq, .netease])
    }

    @Test("WatchAccountCloudPayload.normalizedOrder drops unbacked legacy providers and keeps saved accounts or plugins")
    func normalizedOrderDropsUnbackedLegacyProviders() {
        let legacyOrder: [MusicProvider] = [.netease, .qq, .kugou, .qishui, .bilibili]

        let emptyPayload = WatchAccountCloudPayload(accounts: [], providerOrder: legacyOrder)
        for provider in legacyOrder {
            #expect(!emptyPayload.providerOrder.contains(provider))
        }

        let singleAccountPayload = WatchAccountCloudPayload(
            accounts: [
                WatchAccount(
                    provider: .netease,
                    userID: "12345",
                    nickname: "NeteaseUser",
                    credentials: ["MUSIC_U": "token"]
                ),
            ],
            providerOrder: legacyOrder
        )
        #expect(singleAccountPayload.providerOrder.contains(.netease))
        for provider in legacyOrder where provider != .netease {
            #expect(!singleAccountPayload.providerOrder.contains(provider))
        }

        let pluginProvider = MusicProvider(rawValue: "test-watch-order-plugin")!
        PluginSourceDirectory.shared.register(PluginProviderDescriptor(
            provider: pluginProvider,
            name: "Test Watch Plugin",
            shortName: "TWP",
            features: [.searchSongs],
            pluginID: "test.watch.order"
        ))
        defer { PluginSourceDirectory.shared.remove(pluginProvider) }

        let pluginPayload = WatchAccountCloudPayload(
            accounts: [],
            providerOrder: legacyOrder + [pluginProvider]
        )
        #expect(pluginPayload.providerOrder.contains(pluginProvider))
        for provider in legacyOrder {
            #expect(!pluginPayload.providerOrder.contains(provider))
        }
    }

    // MARK: - App Group Now Playing & Quick Play Codec

    @Test("GoCoAppGroup atomically writes and reads NowPlaying, QuickPlay, and artwork thumbnail")
    func appGroupSnapshotCodec() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("goco-appgroup-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let nowPlaying = WatchNowPlayingSnapshot(
            trackID: 42,
            provider: .qishui,
            title: "Midnight City",
            artist: "M83",
            album: "Hurry Up",
            artworkFilename: GoCoAppGroup.artworkThumbFilename,
            artworkRGB: [0.25, 0.5, 0.85],
            isPlaying: true,
            isFavorite: true,
            isOffline: true,
            elapsed: 61.5,
            duration: 243.0,
            route: .local,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        #expect(GoCoAppGroup.writeNowPlaying(nowPlaying, to: tempDir))
        let readBack = GoCoAppGroup.readNowPlaying(from: tempDir)
        #expect(readBack == nowPlaying)

        let quickPlay = WatchQuickPlaySnapshot(
            items: [
                WatchQuickPlayItem(
                    id: "daily",
                    title: "每日推荐",
                    subtitle: "5 平台聚合",
                    systemImage: "sparkles",
                    deepLink: WatchDeepLinks.url("daily")
                ),
            ],
            offlineTrackCount: 12,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        #expect(GoCoAppGroup.writeQuickPlay(quickPlay, to: tempDir))
        #expect(GoCoAppGroup.readQuickPlay(from: tempDir) == quickPlay)

        let thumbData = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02])
        #expect(GoCoAppGroup.writeArtworkThumbnail(thumbData, to: tempDir))
        let thumbURL = GoCoAppGroup.artworkThumbnailURL(in: tempDir)
        #expect(thumbURL != nil)
        #expect(try thumbURL.map { try Data(contentsOf: $0) } == thumbData)
    }

    // MARK: - 5-Provider Offline Validation

    @Test("OfflineAudioDescriptor.validateForWatch accepts all 5 providers with optional MD5 while strict validate remains intact")
    func fiveProviderOfflineValidation() throws {
        for provider in MusicProvider.allCases {
            let desc = OfflineAudioDescriptor(
                identity: OfflineAudioIdentity(
                    accountScope: "watch:\(provider.rawValue)",
                    trackID: provider == .netease ? 42 : -42,
                    source: provider.rawValue,
                    quality: AudioQuality.standard.rawValue,
                    format: .m4a,
                    contentMD5: ""
                ),
                byteCount: 1024,
                duration: 180
            )
            try desc.validateForWatch()
        }

        // Strict existing validation still rejects NetEase without 32-hex MD5.
        let strictNetease = OfflineAudioDescriptor(
            identity: OfflineAudioIdentity(
                accountScope: "netease:1",
                trackID: 42,
                source: "netease",
                quality: "exhigh",
                format: .mp3,
                contentMD5: ""
            ),
            byteCount: 1024,
            duration: 180
        )
        #expect(throws: OfflineAudioError.invalidResource) {
            try strictNetease.validate()
        }
    }

    // MARK: - WatchOfflineStore: 5-Provider Import, Qishui CoW, Safe Lease & LRU Quota Eviction

    @Test("WatchOfflineStore supports all 5 providers, Qishui copy-on-write import, lyrics, and safe lease release")
    func offlineStoreImportLeaseAndQishuiSafety() async throws {
        let fixture = try OfflineAudioFixture(.mp3)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("goco-watch-offline-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = WatchOfflineStore(directory: root, minimumFreeBytes: 0)

        // Simulate a Qishui prepared decrypted file in temp that gets discarded right after offline save.
        let qishuiTemp = FileManager.default.temporaryDirectory
            .appendingPathComponent("qishui-temp-\(UUID().uuidString).mp3")
        try fixture.data.write(to: qishuiTemp)
        defer { try? FileManager.default.removeItem(at: qishuiTemp) }

        let qishuiTrack = makeTrack(id: -7001, name: "Qishui Song", provider: .qishui)
        let lyrics = LyricResponse(
            lrc: .init(lyric: "[00:00.00]Hello Watch"),
            tlyric: nil, romalrc: nil, yrc: nil, ytlrc: nil, yromalrc: nil,
            lyricUser: nil, transUser: nil, nolyric: false, uncollected: false, pureMusic: false
        )

        let saved = try await store.importAudio(
            from: qishuiTemp,
            track: qishuiTrack,
            provider: .qishui,
            quality: AudioQuality.standard.rawValue,
            format: .mp3,
            duration: 3,
            lyrics: lyrics,
            playlistID: 500,
            isPinned: true,
            copySource: true,
            storageLimit: .unlimited
        )

        // Original Qishui temp file still exists before discardWatchPreparation, and discarding it
        // does NOT affect WatchOffline storage!
        #expect(FileManager.default.fileExists(atPath: qishuiTemp.path))
        try FileManager.default.removeItem(at: qishuiTemp)

        let storedURL = await store.audioFileURL(for: saved)
        #expect(FileManager.default.fileExists(atPath: storedURL.path))
        #expect(try storedURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #expect(await store.lyrics(for: qishuiTrack.id)?.lrc?.lyric == "[00:00.00]Hello Watch")

        // Acquiring and releasing an offline playback lease NEVER deletes the offline file.
        let lease = try await store.acquirePlaybackLease(trackID: qishuiTrack.id)
        #expect(lease?.url == storedURL)
        if let lease {
            try await store.releasePlaybackLease(lease)
        }
        #expect(FileManager.default.fileExists(atPath: storedURL.path))
        #expect(try await store.item(trackID: qishuiTrack.id)?.lastPlayedAt != nil)
    }

    @Test("WatchOfflineStore LRU eviction removes oldest unpinned tracks while protecting pinned & leased tracks")
    func offlineStoreQuotaAndLRUEviction() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("goco-watch-lru-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // Bypass AVAudioFile decode in this quota unit test so we can control exact byte sizes deterministically.
        let store = WatchOfflineStore(
            directory: root,
            minimumFreeBytes: 0,
            validateAudio: { _, _ in }
        )

        func seed(id: Int, bytes: Int, pinned: Bool, addedAt: Date, playlistID: Int? = nil) async throws {
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent("seed-\(UUID().uuidString).m4a")
            try Data(repeating: 0xAB, count: bytes).write(to: temp)
            defer { try? FileManager.default.removeItem(at: temp) }
            _ = try await store.importAudio(
                from: temp,
                track: makeTrack(id: id, name: "Song \(id)"),
                provider: .netease,
                quality: AudioQuality.standard.rawValue,
                format: .m4a,
                duration: 180,
                playlistID: playlistID,
                isPinned: pinned,
                copySource: false,
                storageLimit: .unlimited,
                now: addedAt
            )
        }

        let t0 = Date(timeIntervalSince1970: 1_000)
        try await seed(id: 1, bytes: 400, pinned: true, addedAt: t0, playlistID: 10)              // Pinned — must survive
        try await seed(id: 2, bytes: 400, pinned: false, addedAt: t0.addingTimeInterval(10))     // Played recently — survives over #3
        try await seed(id: 3, bytes: 400, pinned: false, addedAt: t0.addingTimeInterval(20))     // Never played — oldest LRU -> evicted first
        try await seed(id: 4, bytes: 400, pinned: false, addedAt: t0.addingTimeInterval(30))     // Active lease -> protected!

        // Play track #2 at t0 + 100 so its lastPlayedAt becomes newer than track #3's addedAt.
        let lease2 = try await store.acquirePlaybackLease(trackID: 2, now: t0.addingTimeInterval(100))
        if let lease2 { try await store.releasePlaybackLease(lease2) }

        // Hold an active lease on track #4 during quota enforcement.
        let activeLease4 = try await store.acquirePlaybackLease(trackID: 4, now: t0.addingTimeInterval(15))
        #expect(activeLease4 != nil)

        // Total is 1600 bytes; enforce 1200-byte cap -> must evict track #3 (400 bytes).
        let evictedFirst = try await store.enforceQuota(maxBytes: 1200)
        #expect(evictedFirst == [3])
        #expect(try await store.totalUsedBytes() == 1200)

        // Enforce 800-byte cap -> #1 is pinned, #4 has active lease, so only #2 can be evicted!
        let evictedSecond = try await store.enforceQuota(maxBytes: 800)
        #expect(evictedSecond == [2])
        #expect(try await store.item(trackID: 1) != nil)
        #expect(try await store.item(trackID: 4) != nil)

        // Release #4's lease and remove playlist 10 -> pinned track #1 removed when its only playlist is removed.
        if let activeLease4 { try await store.releasePlaybackLease(activeLease4) }
        try await store.removePlaylist(playlistID: 10)
        #expect(try await store.item(trackID: 1) == nil)
    }

    @Test("Transient resume protection survives quota and unpinned cleanup without becoming a permanent pin")
    func offlineStoreTransientProtection() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("goco-watch-protection-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = WatchOfflineStore(
            directory: root,
            minimumFreeBytes: 0,
            validateAudio: { _, _ in }
        )

        func seed(id: Int, addedAt: Date) async throws {
            let temp = FileManager.default.temporaryDirectory
                .appendingPathComponent("seed-\(UUID().uuidString).m4a")
            try Data(repeating: 0xCD, count: 400).write(to: temp)
            defer { try? FileManager.default.removeItem(at: temp) }
            _ = try await store.importAudio(
                from: temp,
                track: makeTrack(id: id, name: "Song \(id)"),
                provider: .netease,
                quality: AudioQuality.standard.rawValue,
                format: .m4a,
                duration: 180,
                isPinned: false,
                copySource: false,
                storageLimit: .unlimited,
                now: addedAt
            )
        }

        let t0 = Date(timeIntervalSince1970: 2_000)
        try await seed(id: 1, addedAt: t0)
        try await seed(id: 2, addedAt: t0.addingTimeInterval(10))
        try await seed(id: 3, addedAt: t0.addingTimeInterval(20))

        let evicted = try await store.enforceQuota(maxBytes: 800, protectedTrackIDs: [1])
        #expect(evicted == [2])
        #expect(try await store.item(trackID: 1) != nil)
        #expect(try await store.item(trackID: 2) == nil)

        let cleared = try await store.clearUnpinned(protectedTrackIDs: [1])
        #expect(cleared == 1)
        #expect(try await store.item(trackID: 1) != nil)
        #expect(try await store.item(trackID: 3) == nil)
        #expect(try await store.item(trackID: 1)?.isPinned == false)
    }

    // MARK: - CloudSyncEngine Graceful Fallback

    @Test("CloudSyncEngine degrades gracefully when CloudKit and KVS are unavailable")
    @MainActor
    func cloudSyncGracefulFallback() async throws {
        let engine = CloudSyncEngine(
            containerIdentifier: "iCloud.com.iodevo.goco.test",
            cloudKitEnabled: false,
            useKVS: false,
            keychainService: "com.iodevo.goco.test.\(UUID().uuidString)"
        )
        let available = await engine.checkAvailability()
        #expect(!available)
        #expect(try await engine.pullPlaybackCheckpoint() == nil)
        #expect(try await engine.pullPinList() == nil)
        #expect(try await engine.pullOfflineSyncConfig() == nil)
    }

    @Test("A product with cloud sync off never touches iCloud Keychain, CloudKit, or KVS")
    @MainActor
    func disabledCloudSyncIsInert() async throws {
        let engine = CloudSyncEngine(
            containerIdentifier: "iCloud.com.iodevo.goco.test",
            cloudKitEnabled: true,
            useKVS: true,
            keychainService: "com.iodevo.goco.test.\(UUID().uuidString)",
            isEnabled: false
        )
        #expect(!engine.isEnabled)
        let available = await engine.checkAvailability()
        #expect(!available)
        #expect(!engine.isCloudAvailable)
        // Every entry point is a no-op: pulls return nil, pushes do not throw.
        #expect(try await engine.pullAccounts() == nil)
        #expect(try await engine.pullPlaybackCheckpoint() == nil)
        #expect(try await engine.pullPinList() == nil)
        #expect(try await engine.pullOfflineSyncConfig() == nil)
        let checkpoint = WatchPlaybackCheckpoint(
            currentTrack: makeTrack(id: 1, name: "Fixture"),
            queue: [makeTrack(id: 1, name: "Fixture")],
            currentIndex: 0,
            progress: 0,
            repeatMode: .all,
            isShuffled: false,
            sourceDeviceName: "Test",
            updatedAt: Date()
        )
        try await engine.pushPlaybackCheckpoint(checkpoint)
        try await engine.clearSyncedAccounts()
        let notificationHandled = await engine.handleRemoteNotification([:])
        #expect(!notificationHandled)
    }

    // MARK: - 64-bit PlaylistID Folding, Track Projection & Plugin Catalog Proxy

    @Test("PlatformMusicAPI.watchPlaylistIdentifier preserves 32-bit IDs and deterministically folds 64-bit plugin playlist IDs")
    func watchPlaylistIdentifierFolding() {
        #expect(PlatformMusicAPI.watchPlaylistIdentifier(42) == 42)
        #expect(PlatformMusicAPI.watchPlaylistIdentifier(-1) == -1)
        #expect(PlatformMusicAPI.watchPlaylistIdentifier(0) == 0)

        let rawID: Int64 = -10_474_781_649_455_682
        let folded = PlatformMusicAPI.watchPlaylistIdentifier(rawID)
        let foldedAgain = PlatformMusicAPI.watchPlaylistIdentifier(rawID)
        #expect(folded == foldedAgain)
        #expect(folded < -1_073_741_823) // -0x4000_0000 range, never collides with GoCoPlaylist small negative IDs
        #expect(Int32(exactly: folded) != nil)
    }

    @Test("Watch wire contracts decode 64-bit negative playlistIDs without overflowing 32-bit Int")
    func sixtyFourBitPlaylistIDDecoding() throws {
        let rawID: Int64 = -10_474_781_649_455_682
        let expectedWatchID = PlatformMusicAPI.watchPlaylistIdentifier(rawID)
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        // 1. WatchPinnedPlaylist preserves rawPlaylistID while exposing 32-bit safe id
        let pinnedJSON = try JSONSerialization.data(withJSONObject: [
            "id": rawID,
            "provider": "netease",
            "name": "Plugin Playlist",
            "trackCount": 12
        ] as [String: Any])
        let pinned = try JSONDecoder().decode(WatchPinnedPlaylist.self, from: pinnedJSON)
        #expect(pinned.rawPlaylistID == rawID)
        #expect(pinned.id == expectedWatchID)
        let pinnedRoundTrip = try JSONDecoder().decode(
            WatchPinnedPlaylist.self,
            from: JSONEncoder().encode(pinned)
        )
        #expect(pinnedRoundTrip.rawPlaylistID == rawID)

        // 2. WatchOfflineTransferManifest folds 64-bit playlistID
        let track = makeTrack(id: 254_039, name: "Wide Playlist Song")
        let manifest = WatchOfflineTransferManifest(
            track: track,
            format: .m4a,
            byteCount: 1024,
            duration: 180,
            playlistID: -1,
            sentAt: now
        )
        var manifestDict = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(manifest)) as? [String: Any]
        )
        manifestDict["playlistID"] = rawID
        let decodedManifest = try WatchOfflineTransferManifest.decodeTransferMetadata([
            WatchOfflineTransferManifest.metadataKey: try JSONSerialization.data(withJSONObject: manifestDict)
        ])
        #expect(decodedManifest.playlistID == expectedWatchID)

        // 3. WatchPlaylistManifest folds 64-bit playlistID
        let playlistManifest = WatchPlaylistManifest(
            playlistID: 1,
            kind: .platform,
            name: "Wide",
            version: 1,
            members: [],
            isTruncated: false,
            updatedAt: now
        )
        var pmDict = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(playlistManifest)) as? [String: Any]
        )
        pmDict["playlistID"] = rawID
        let decodedPM = try JSONDecoder().decode(
            WatchPlaylistManifest.self,
            from: try JSONSerialization.data(withJSONObject: pmDict)
        )
        #expect(decodedPM.playlistID == expectedWatchID)

        // 4. WatchPlaylistDeletion folds 64-bit playlistID
        let deletion = WatchPlaylistDeletion(playlistID: 1, deletedAt: now)
        var delDict = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(deletion)) as? [String: Any]
        )
        delDict["playlistID"] = rawID
        let decodedDel = try JSONDecoder().decode(
            WatchPlaylistDeletion.self,
            from: try JSONSerialization.data(withJSONObject: delDict)
        )
        #expect(decodedDel.playlistID == expectedWatchID)

        // 5. WatchPlaylistFileEnvelope folds 64-bit playlistID
        let fileEnv = WatchPlaylistFileEnvelope(playlistID: 1, version: 2, sentAt: now)
        var envDict = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(fileEnv)) as? [String: Any]
        )
        envDict["playlistID"] = rawID
        let decodedEnv = try JSONDecoder().decode(
            WatchPlaylistFileEnvelope.self,
            from: try JSONSerialization.data(withJSONObject: envDict)
        )
        #expect(decodedEnv.playlistID == expectedWatchID)
    }

    @Test("Remote favorite carries the projected track identity so iPhone can resolve the canonical ID")
    func remoteFavoriteCarriesCanonicalIdentity() throws {
        let canonical = makeTrack(id: 42, name: "QQ Song", provider: .qq)
        let projected = canonical.projectedForWatch()
        let command = WatchRemoteCommand.setFavorite(track: projected, desired: true)

        let data = try JSONEncoder().encode(command)
        guard case .setFavorite(let sent, let desired) =
            try JSONDecoder().decode(WatchRemoteCommand.self, from: data) else {
            Issue.record("not a favorite command")
            return
        }
        #expect(desired)
        #expect(sent.id != canonical.id)
        #expect(sent.watchIdentityKey == canonical.platformIdentityKey)
        #expect(sent.resolvedForCurrentDevice().id == PlatformMusicAPI.deviceIdentifier(
            key: try #require(sent.platformIdentityKey)
        ))
        #expect(sent.resolvedForCurrentDevice().provider == .qq)
    }

    @Test("Track.projectedForWatch trims pluginData and projects ProviderSong.id while keeping native handles")
    func trackProjectedForWatchPreservesNativeHandles() {
        let song = ProviderSong(
            id: 9_999_999_999,
            name: "QQ Plugin Song",
            artists: "Singer",
            album: "Album",
            coverURL: URL(string: "https://example.com/qq.jpg"),
            duration: 210,
            source: .qq,
            qqMid: "001abcMID",
            qqMediaMid: "002mediaMID",
            fee: 0,
            pluginData: [
                "_id": .string("001abcMID"),
                "_kind": .string("song"),
                "hugeBlob": .string(String(repeating: "z", count: 4000))
            ]
        )
        let track = Track(
            id: -10_000_000_000,
            song: song,
            artists: [ArtistRef(id: 1, name: "Singer")],
            album: AlbumRef(id: 2, name: "Album", picUrl: "https://example.com/qq.jpg")
        )
        let projected = track.projectedForWatch()
        #expect(Int32(exactly: projected.id) != nil)
        #expect(projected.platformSong?.id == projected.id)
        #expect(projected.platformSong?.qqMid == "001abcMID")
        #expect(projected.platformSong?.qqMediaMid == "002mediaMID")
        #expect(projected.platformSong?.pluginData?["_id"] == .string("001abcMID"))
        #expect(projected.platformSong?.pluginData?["hugeBlob"] == nil)
    }

    @Test("WatchWireEnvelope round-trips pluginCatalogRequest and pluginCatalogResponse")
    func pluginCatalogEnvelopeRoundTrip() throws {
        let track = makeTrack(id: 501, name: "Catalog Song")
        let rawPlaylistID: Int64 = -37_773_552_267_618_551
        let actions: [WatchPluginCatalogRequest.Action] = [
            .userPlaylists,
            .playlistTracks(rawPlaylistID: rawPlaylistID),
            .dailySongs,
            .personalFM,
            .likedTrackIDs,
            .setFavorite(track: track, desired: true)
        ]
        for action in actions {
            let req = WatchWireEnvelope.pluginCatalogRequest(.init(sourceID: "netease", action: action))
            #expect(try WatchWireEnvelope.decode(try req.encoded()) == req)
        }
        let summary = WatchPluginPlaylistSummary(
            watchID: PlatformMusicAPI.watchPlaylistIdentifier(rawPlaylistID),
            rawID: rawPlaylistID,
            name: "Plugin List",
            coverURL: "https://example.com/cover.jpg",
            trackCount: 42,
            isLikedSongsList: false,
            subscribed: true
        )
        let resp = WatchWireEnvelope.pluginCatalogResponse(.init(
            requestID: UUID(),
            playlists: [summary],
            tracks: [track],
            likedTrackIDs: [track.id],
            saved: true
        ))
        #expect(try WatchWireEnvelope.decode(try resp.encoded()) == resp)
    }

    @Test("WatchAccountTransfer validates more than 6 plugin accounts")
    func watchAccountTransferSupportsManyPluginAccounts() throws {
        let accounts = (1...8).map { index in
            WatchAccount(
                provider: MusicProvider(rawValue: "plugin.\(index)")!,
                userID: "user-\(index)",
                nickname: "User \(index)",
                credentials: ["userid": "user-\(index)", "token": "tok-\(index)"]
            )
        }
        let transfer = WatchAccountTransfer(accounts: accounts, qishuiSignerURL: nil)
        let decoded = try WatchAccountTransfer.decode(try transfer.encoded())
        #expect(decoded.accounts.count == 8)
    }
}
