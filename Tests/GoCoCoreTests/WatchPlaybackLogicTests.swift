import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import GoCoMusicKit

@Suite("Watch Playback Pure Logic")
struct WatchPlaybackLogicTests {

    // MARK: - Helpers

    private func makeTrack(
        id: Int,
        name: String,
        artist: String,
        album: String = "Test Album",
        durationMS: Int = 210_000,
        fee: Int = 0,
        provider: MusicProvider = .netease
    ) -> Track {
        if provider == .netease {
            let json: [String: Any] = [
                "id": id,
                "name": name,
                "ar": [["id": 1, "name": artist]],
                "al": ["id": 1, "name": album, "picUrl": "https://example.invalid/cover.jpg"],
                "dt": durationMS,
                "fee": fee
            ]
            let data = try! JSONSerialization.data(withJSONObject: json)
            return try! JSONDecoder().decode(Track.self, from: data)
        }
        let source = ProviderSongSource(rawValue: provider.rawValue)!
        let song = ProviderSong(
            id: abs(id),
            name: name,
            artists: artist,
            album: album,
            coverURL: URL(string: "https://example.invalid/cover.jpg"),
            duration: TimeInterval(durationMS) / 1000,
            source: source,
            fee: fee
        )
        return Track(
            id: id,
            song: song,
            artists: [ArtistRef(id: 1, name: artist)],
            album: AlbumRef(id: 1, name: album, picUrl: "https://example.invalid/cover.jpg")
        )
    }

    private func makeSolidCGImage(width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8) -> CGImage {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for idx in stride(from: 0, to: pixels.count, by: 4) {
            pixels[idx] = r
            pixels[idx + 1] = g
            pixels[idx + 2] = b
            pixels[idx + 3] = 255
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )!
    }

    private func encodePNG(_ image: CGImage) -> Data {
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
        return data as Data
    }

    // MARK: - 1. Daily Mix Deduplication & Interleaving

    @Test("Daily recommendations interleave across platforms and deduplicate same recording preferring playable track")
    func dailyMixDeduplicationPrefersPlayable() {
        let neteaseVIP = makeTrack(id: 1001, name: "晴天", artist: "周杰伦", album: "叶惠美", durationMS: 269_000, fee: 1, provider: .netease)
        let qqFree = makeTrack(id: -2001, name: "晴天", artist: "周杰伦", album: "葉惠美", durationMS: 269_500, fee: 0, provider: .qq)
        let neteaseSecond = makeTrack(id: 1002, name: "夜曲", artist: "周杰伦", album: "十一月的萧邦", durationMS: 226_000, fee: 0, provider: .netease)
        let kugouUnique = makeTrack(id: -3001, name: "七里香", artist: "周杰伦", album: "七里香", durationMS: 299_000, fee: 0, provider: .kugou)

        // Verify SearchIdentity recognises the same song across NetEase & QQ.
        let idA = SearchIdentity.song(neteaseVIP)
        let idB = SearchIdentity.song(qqFree)
        #expect(idA != nil)
        #expect(idB != nil)
        #expect(idA?.matches(idB!) == true)

        // Mirror WatchCatalogDeduplicator.mergeRecommendations algorithm.
        let lists: [MusicProvider: [Track]] = [
            .netease: [neteaseVIP, neteaseSecond],
            .qq: [qqFree],
            .kugou: [kugouUnique]
        ]
        let order: [MusicProvider] = [.netease, .qq, .kugou]
        let orderedLists = order.compactMap { lists[$0] }
        let maxCount = orderedLists.map(\.count).max() ?? 0

        var merged: [Track] = []
        var seenIDs = Set<Int>()
        var identities: [SearchIdentity?] = []
        var buckets: [String: [Int]] = [:]

        for row in 0..<maxCount {
            for list in orderedLists where list.indices.contains(row) {
                let candidate = list[row]
                guard seenIDs.insert(candidate.id).inserted else { continue }
                let identity = SearchIdentity.song(candidate)
                if let identity {
                    let existing = Set(identity.buckets.flatMap { buckets[$0] ?? [] })
                        .sorted()
                        .first { identities[$0]?.matches(identity) == true }
                    if let existing {
                        if merged[existing].fee != 0 && candidate.fee == 0 {
                            merged[existing] = candidate
                        }
                        continue
                    }
                }
                let idx = merged.count
                merged.append(candidate)
                identities.append(identity)
                for key in identity?.buckets ?? [] {
                    buckets[key, default: []].append(idx)
                }
            }
        }

        // Result should have 3 unique songs: qqFree (upgraded from neteaseVIP), kugouUnique, neteaseSecond.
        #expect(merged.count == 3)
        #expect(merged[0].id == qqFree.id)
        #expect(merged[1].id == kugouUnique.id)
        #expect(merged[2].id == neteaseSecond.id)
    }

    // MARK: - 2. Artwork Color & App Group Snapshot Persistence

    @Test("Artwork downsampling caps dimensions at 160px and App Group snapshots round-trip atomically")
    func artworkDownsampleAndSnapshotRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("watch-playback-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Create a 512x512 vivid coral image and downsample to <= 160px JPEG.
        let large = makeSolidCGImage(width: 512, height: 512, r: 220, g: 64, b: 80)
        let pngData = encodePNG(large)

        let source = try #require(CGImageSourceCreateWithData(pngData as CFData, nil))
        let thumb = try #require(CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 160
        ] as CFDictionary))
        #expect(thumb.width <= 160)
        #expect(thumb.height <= 160)

        let jpegOut = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(jpegOut, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, thumb, [kCGImageDestinationLossyCompressionQuality: 0.78] as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
        let jpegData = jpegOut as Data
        #expect(!jpegData.isEmpty)
        #expect(jpegData.count < 30_000)

        // Write artwork thumbnail & Now Playing snapshot atomically.
        #expect(GoCoAppGroup.writeArtworkThumbnail(jpegData, to: tempDir))
        let savedThumbURL = GoCoAppGroup.artworkThumbnailURL(in: tempDir)
        #expect(savedThumbURL != nil)

        let snapshot = WatchNowPlayingSnapshot(
            trackID: 42,
            provider: .netease,
            title: "晴天",
            artist: "周杰伦",
            album: "叶惠美",
            artworkFilename: GoCoAppGroup.artworkThumbFilename,
            artworkRGB: [220.0 / 255.0, 64.0 / 255.0, 80.0 / 255.0],
            isPlaying: true,
            isFavorite: true,
            isOffline: true,
            elapsed: 48.5,
            duration: 269.0,
            route: .local
        )
        #expect(GoCoAppGroup.writeNowPlaying(snapshot, to: tempDir))
        let decoded = try #require(GoCoAppGroup.readNowPlaying(from: tempDir))
        #expect(decoded.trackID == 42)
        #expect(decoded.provider == .netease)
        #expect(decoded.isPlaying == true)
        #expect(decoded.isFavorite == true)
        #expect(decoded.isOffline == true)
        #expect(decoded.route == .local)
        #expect(decoded.artworkRGB?.count == 3)
        #expect((decoded.artworkRGB?[0] ?? 0) > 0.8)

        let quickPlay = WatchQuickPlaySnapshot(
            items: [
                WatchQuickPlayItem(
                    id: "daily",
                    title: "每日推荐",
                    subtitle: "全平台聚合精选",
                    systemImage: "sparkles",
                    deepLink: WatchDeepLinks.url("daily")
                )
            ],
            offlineTrackCount: 12
        )
        #expect(GoCoAppGroup.writeQuickPlay(quickPlay, to: tempDir))
        let decodedQuick = try #require(GoCoAppGroup.readQuickPlay(from: tempDir))
        #expect(decodedQuick.offlineTrackCount == 12)
        #expect(decodedQuick.items.first?.id == "daily")
    }

    // MARK: - 3. Qishui Lease Safety Invariants

    @Test("Qishui temp lease predicate isolates temp watch leases from WatchOffline files")
    func qishuiLeaseSafetyNeverMatchesOfflineDirectory() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("qishui-lease-test-\(UUID().uuidString)", isDirectory: true)
        let qishuiTempDir = root.appendingPathComponent("GoCo-Qishui-Audio", isDirectory: true)
        let watchOfflineDir = root.appendingPathComponent("WatchOffline", isDirectory: true)
        try FileManager.default.createDirectory(at: qishuiTempDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: watchOfflineDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let leasePrefix = "watch-playback-"
        func isTempLease(_ url: URL, in dir: URL) -> Bool {
            let file = url.standardizedFileURL
            let name = file.deletingPathExtension().lastPathComponent
            return url.isFileURL
                && file.pathExtension == "m4a"
                && file.deletingLastPathComponent() == dir.standardizedFileURL
                && name.hasPrefix(leasePrefix)
                && UUID(uuidString: String(name.dropFirst(leasePrefix.count))) != nil
        }

        let validTempLease = qishuiTempDir.appendingPathComponent("\(leasePrefix)\(UUID().uuidString).m4a")
        let offlineImpostor = watchOfflineDir.appendingPathComponent("\(leasePrefix)\(UUID().uuidString).m4a")
        let offlineReal = watchOfflineDir.appendingPathComponent("abcd1234.m4a")
        let nonUUIDFile = qishuiTempDir.appendingPathComponent("watch-playback-not-a-uuid.m4a")

        try Data("temp".utf8).write(to: validTempLease)
        try Data("offline".utf8).write(to: offlineImpostor)
        try Data("offline-real".utf8).write(to: offlineReal)
        try Data("other".utf8).write(to: nonUUIDFile)

        #expect(isTempLease(validTempLease, in: qishuiTempDir) == true)
        #expect(isTempLease(offlineImpostor, in: qishuiTempDir) == false)
        #expect(isTempLease(offlineReal, in: qishuiTempDir) == false)
        #expect(isTempLease(nonUUIDFile, in: qishuiTempDir) == false)

        // Simulate launch cleanup of temp directory only.
        let entries = try FileManager.default.contentsOfDirectory(at: qishuiTempDir, includingPropertiesForKeys: nil)
        for entry in entries where isTempLease(entry, in: qishuiTempDir) {
            try FileManager.default.removeItem(at: entry)
        }

        #expect(!FileManager.default.fileExists(atPath: validTempLease.path))
        #expect(FileManager.default.fileExists(atPath: offlineImpostor.path))
        #expect(FileManager.default.fileExists(atPath: offlineReal.path))
    }

    // MARK: - 4. Remote URL Scheme Preservation (KuGou HTTP vs NetEase HTTPS)

    @Test("Track.remotePlaybackURL preserves KuGou HTTP CDN URLs and upgrades NetEase to HTTPS")
    func remotePlaybackURLPreservesKugouHTTP() {
        let neteaseTrack = makeTrack(id: 99, name: "Song", artist: "Artist", provider: .netease)
        let kugouTrack = makeTrack(id: -99, name: "Song", artist: "Artist", provider: .kugou)

        let neteaseURL = neteaseTrack.remotePlaybackURL("http://m801.music.126.net/track.mp3")
        let kugouURL = kugouTrack.remotePlaybackURL("http://fs.ios.kugou.com/signed/audio.mp3")

        #expect(neteaseURL?.scheme == "https")
        #expect(kugouURL?.scheme == "http")
    }

    // MARK: - 5. Word-by-Word Lyrics Timeline & Reveal Progress

    @Test("Word-by-word YRC lyrics parse, segment, track active line, and advance reveal progress smoothly")
    @MainActor
    func wordByWordLyricsProgression() throws {
        let yrc = """
        [1000,3000](1000,1000,0)Hello (2000,2000,0)World
        [5000,2500](5000,1200,0)Second (6200,1300,0)Line
        """
        let lrc = """
        [00:01.00]Hello World
        [00:05.00]Second Line
        """
        let tlyric = """
        [00:01.00]你好世界
        [00:05.00]第二行
        """
        let response = try #require(ProviderLyricText.response(lrc: lrc, translation: tlyric, yrc: yrc))
        let parsed = LyricsParser.parse(response, track: nil)
        let lines = parsed.synchronizedLines

        #expect(lines.count == 2)
        #expect(lines[0].isSyllableSynced == true)
        #expect(lines[0].translation == "你好世界")

        // Word segmentation & character timing attributes.
        let attributes = TimedLyricTextBuilder.attributes(from: lines[0].syllables)
        let joined = lines[0].syllables.map(\.text).joined()
        let blockRanges = LyricWordSegmenter.blockRanges(in: joined)
        #expect(!attributes.isEmpty)
        #expect(blockRanges.count >= 2)

        // Timeline highlights line 0 at 1.5s and transitions to line 1 at 5.2s.
        let pos1 = LyricPlaybackTimeline.position(at: 1.5, in: lines)
        #expect(pos1.highlightedLyricID == lines[0].id)
        #expect(pos1.activeLyricIDs.contains(lines[0].id))

        let pos2 = LyricPlaybackTimeline.position(at: 5.2, in: lines)
        #expect(pos2.highlightedLyricID == lines[1].id)
        #expect(pos2.activeLyricIDs.contains(lines[1].id))

        // Reveal progress for first character advances monotonically from 0 -> (0,1) -> 1.
        let firstAttr = try #require(attributes.first)
        let before = LyricHighlightRevealProgress.progress(
            playbackTime: 0.5,
            timing: firstAttr,
            detectionMode: .word,
            durationThreshold: 0.85
        )
        let mid = LyricHighlightRevealProgress.progress(
            playbackTime: (firstAttr.startTime + firstAttr.endTime) / 2,
            timing: firstAttr,
            detectionMode: .word,
            durationThreshold: 0.85
        )
        let after = LyricHighlightRevealProgress.progress(
            playbackTime: firstAttr.endTime + 0.5,
            timing: firstAttr,
            detectionMode: .word,
            durationThreshold: 0.85
        )
        #expect(before == 0)
        #expect(mid > 0 && mid < 1)
        #expect(after == 1)
    }

    // MARK: - 6. Remote State Window Capping & Wire Envelope Round-Trip

    @Test("WatchRemotePlaybackState caps large queues under 60KB and round-trips through WatchWireEnvelope")
    func remotePlaybackStatePayloadBounding() throws {
        let tracks = (1...120).map { i in
            makeTrack(id: i, name: "Track \(i)", artist: "Artist \(i)", album: "Album \(i)")
        }
        let capped = WatchRemotePlaybackState.cappedWindow(queue: tracks, currentIndex: 60, maxCount: 40)
        #expect(capped.tracks.count == 40)
        #expect(capped.tracks[capped.relativeIndex].id == 61)
        #expect(capped.offset + capped.relativeIndex == 60)

        let state = WatchRemotePlaybackState(
            currentTrack: tracks[60],
            queue: capped.tracks,
            currentIndex: capped.relativeIndex,
            queueWindowOffset: capped.offset,
            isPlaying: true,
            isBuffering: false,
            elapsed: 32.5,
            duration: 210,
            volume: 0.65,
            isFavorite: true,
            repeatMode: .all,
            isShuffled: true
        )
        let data = try WatchWireEnvelope.remoteState(state).encoded()
        #expect(data.count <= WatchWireEnvelope.maxPayloadBytes)

        let decoded = try WatchWireEnvelope.decode(data)
        guard case .remoteState(let roundTripped) = decoded else {
            Issue.record("Expected .remoteState envelope")
            return
        }
        #expect(roundTripped.currentTrack?.id == 61)
        #expect(roundTripped.repeatMode == .all)
        #expect(roundTripped.isShuffled == true)
    }

    // MARK: - 7. Speaker Playback Compatibility Policy

    @Test("Speaker compatibility policy detects native watchOS 11+ speaker support by model and OS")
    func speakerNativeCapabilityDetection() {
        let olderModels = [
            "Watch5,4",
            "Watch6,18", // Ultra 1
            "Watch7,1",  // Series 9
            "Watch7,2",
            "Watch7,3",
            "Watch7,4",
            "Watch7,6",
            "Watch7,7",
            "WatchUnknown",
            "Watch7"
        ]
        for model in olderModels {
            #expect(WatchSpeakerPlaybackPolicy.supportsNativeLongFormSpeaker(machineIdentifier: model, osMajorVersion: 11) == false)
            #expect(WatchSpeakerPlaybackPolicy.supportsNativeLongFormSpeaker(machineIdentifier: model, osMajorVersion: 26) == false)
        }

        let capableModels = [
            "Watch7,5",  // Ultra 2
            "Watch7,8",  // Series 10
            "Watch7,9",
            "Watch7,10",
            "Watch7,11",
            "Watch7,12", // Series 11 / Ultra 3 / SE 3
            "Watch8,1"
        ]
        for model in capableModels {
            #expect(WatchSpeakerPlaybackPolicy.supportsNativeLongFormSpeaker(machineIdentifier: model, osMajorVersion: 10) == false)
            #expect(WatchSpeakerPlaybackPolicy.supportsNativeLongFormSpeaker(machineIdentifier: model, osMajorVersion: 11) == true)
            #expect(WatchSpeakerPlaybackPolicy.supportsNativeLongFormSpeaker(machineIdentifier: model, osMajorVersion: 26) == true)
        }

        #expect(WatchSpeakerPlaybackPolicy.supportsNativeLongFormSpeaker(machineIdentifier: "arm64", osMajorVersion: 10) == false)
        #expect(WatchSpeakerPlaybackPolicy.supportsNativeLongFormSpeaker(machineIdentifier: "arm64", osMajorVersion: 11) == true)
    }

    @Test("Speaker compatibility activation plan preserves Bluetooth longFormAudio and falls back on older watches")
    func speakerActivationPlanMatrix() {
        // Connected Bluetooth / AirPlay always uses native .longFormAudio across all modes and hardware.
        for mode in WatchSpeakerPlaybackMode.allCases {
            for supportsNative in [false, true] {
                for charging in [false, true] {
                    let plan = WatchSpeakerPlaybackPolicy.activationPlan(
                        mode: mode,
                        hasExternalOutput: true,
                        supportsNativeSpeaker: supportsNative,
                        isCharging: charging
                    )
                    #expect(plan == WatchAudioSessionActivationPlan(primary: .longFormAudio, fallbackToSpeakerCompat: false))
                }
            }
        }

        // Auto mode on built-in speaker.
        #expect(
            WatchSpeakerPlaybackPolicy.activationPlan(
                mode: .auto,
                hasExternalOutput: false,
                supportsNativeSpeaker: false,
                isCharging: false
            ) == WatchAudioSessionActivationPlan(primary: .speakerCompat, fallbackToSpeakerCompat: false)
        )
        #expect(
            WatchSpeakerPlaybackPolicy.activationPlan(
                mode: .auto,
                hasExternalOutput: false,
                supportsNativeSpeaker: true,
                isCharging: false
            ) == WatchAudioSessionActivationPlan(primary: .longFormAudio, fallbackToSpeakerCompat: true)
        )
        #expect(
            WatchSpeakerPlaybackPolicy.activationPlan(
                mode: .auto,
                hasExternalOutput: false,
                supportsNativeSpeaker: true,
                isCharging: true
            ) == WatchAudioSessionActivationPlan(primary: .speakerCompat, fallbackToSpeakerCompat: false)
        )

        // Explicit modes on built-in speaker.
        #expect(
            WatchSpeakerPlaybackPolicy.activationPlan(
                mode: .forceCompat,
                hasExternalOutput: false,
                supportsNativeSpeaker: true,
                isCharging: false
            ) == WatchAudioSessionActivationPlan(primary: .speakerCompat, fallbackToSpeakerCompat: false)
        )
        #expect(
            WatchSpeakerPlaybackPolicy.activationPlan(
                mode: .systemOnly,
                hasExternalOutput: false,
                supportsNativeSpeaker: false,
                isCharging: true
            ) == WatchAudioSessionActivationPlan(primary: .longFormAudio, fallbackToSpeakerCompat: false)
        )
    }
}
