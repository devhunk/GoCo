import GoCoMusicKit
import Foundation
import Testing

@Suite("Watch Widgets & Live Activity State")
struct WatchWidgetsAndLiveActivityTests {

    @Test("GoCoPlaybackActivityState timerInterval computes live start...end while playing")
    func timerIntervalPlayingAndPaused() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let playing = GoCoPlaybackActivityState(
            mode: .playback,
            trackID: 42,
            title: "晴天",
            artist: "周杰伦",
            album: "叶惠美",
            providerName: "网易云音乐",
            isPlaying: true,
            isFavorite: true,
            isBuffering: false,
            elapsed: 60,
            duration: 240,
            updatedAt: now,
            artworkFilename: GoCoAppGroup.liveActivityArtworkFilename,
            artworkRGB: [0.3, 0.5, 0.8]
        )

        let interval = playing.timerInterval(referenceDate: now)
        #expect(interval != nil)
        #expect(interval?.lowerBound == now.addingTimeInterval(-60))
        #expect(interval?.upperBound == now.addingTimeInterval(180))
        #expect(playing.shouldKeepAlive == true)

        let paused = GoCoPlaybackActivityState(
            mode: .playback,
            trackID: 42,
            title: "晴天",
            artist: "周杰伦",
            isPlaying: false,
            elapsed: 60,
            duration: 240,
            updatedAt: now
        )
        #expect(paused.timerInterval(referenceDate: now) == nil)
        #expect(paused.shouldKeepAlive == false)
        #expect(abs(paused.clampedProgress - 0.25) < 0.001)
    }

    @Test("Seek discontinuity detection ignores normal playback ticks and catches scrubs")
    func seekSyncDetection() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let state = GoCoPlaybackActivityState(
            trackID: 100,
            title: "稻香",
            artist: "周杰伦",
            isPlaying: true,
            elapsed: 30,
            duration: 220,
            updatedAt: t0
        )

        // 10s later at ~40s elapsed -> normal progression, no ActivityKit push needed.
        #expect(
            GoCoPlaybackActivityState.needsSeekSync(
                lastState: state,
                currentElapsed: 40.3,
                now: t0.addingTimeInterval(10)
            ) == false
        )

        // 10s later jumped to 95s -> user scrubbed, re-anchor timerInterval.
        #expect(
            GoCoPlaybackActivityState.needsSeekSync(
                lastState: state,
                currentElapsed: 95,
                now: t0.addingTimeInterval(10)
            ) == true
        )
    }

    @Test("Structural equality ignores elapsed ticks and buckets offline transfer progress to 5%")
    func structuralEqualityAndTransferBucketing() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let a = GoCoPlaybackActivityState(
            mode: .playback,
            trackID: 7,
            title: "七里香",
            artist: "周杰伦",
            isPlaying: true,
            isFavorite: false,
            elapsed: 12,
            duration: 299,
            updatedAt: t0,
            transferActiveCount: 2,
            transferTotalCount: 4,
            transferCompletedCount: 2,
            transferProgress: 0.51,
            transferTrackTitle: "七里香"
        )
        let b = GoCoPlaybackActivityState(
            mode: .playback,
            trackID: 7,
            title: "七里香",
            artist: "周杰伦",
            isPlaying: true,
            isFavorite: false,
            elapsed: 48,
            duration: 299,
            updatedAt: t0.addingTimeInterval(36),
            transferActiveCount: 2,
            transferTotalCount: 4,
            transferCompletedCount: 2,
            transferProgress: 0.53,
            transferTrackTitle: "七里香"
        )
        #expect(a.matchesStructurally(b) == true)

        // Crossing a 5% transfer bucket (0.51 -> 0.56) or toggling favorite triggers an update.
        let c = GoCoPlaybackActivityState(
            mode: .playback,
            trackID: 7,
            title: "七里香",
            artist: "周杰伦",
            isPlaying: true,
            isFavorite: true,
            elapsed: 48,
            duration: 299,
            updatedAt: t0.addingTimeInterval(36),
            transferActiveCount: 2,
            transferTotalCount: 4,
            transferCompletedCount: 2,
            transferProgress: 0.56,
            transferTrackTitle: "七里香"
        )
        #expect(a.matchesStructurally(c) == false)
        #expect(c.shouldKeepAlive == true)
    }

    @Test("GoCoPlaybackActivityState Codable payload stays compact (< 4KB ActivityKit limit)")
    func codableRoundTripAndPayloadBudget() throws {
        let state = GoCoPlaybackActivityState(
            mode: .offlineTransfer,
            trackID: 999_001,
            title: "兰亭序",
            artist: "周杰伦",
            album: "魔杰座",
            providerName: "网易云音乐",
            isPlaying: false,
            isFavorite: true,
            isBuffering: false,
            elapsed: 120,
            duration: 253,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_500),
            artworkFilename: GoCoAppGroup.liveActivityArtworkFilename,
            artworkRGB: [0.42, 0.61, 0.77],
            transferActiveCount: 3,
            transferTotalCount: 10,
            transferCompletedCount: 7,
            transferProgress: 0.74,
            transferTrackTitle: "花海"
        )

        let data = try JSONEncoder().encode(state)
        #expect(data.count < 2048)

        let decoded = try JSONDecoder().decode(GoCoPlaybackActivityState.self, from: data)
        #expect(decoded == state)
        #expect(decoded.hasActiveTransfer == true)
        #expect(decoded.shouldKeepAlive == true)
    }

    @Test("App Group Live Activity thumbnail writes and removes atomically without touching Watch thumbnail")
    func liveActivityArtworkThumbnailIsolation() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("goco-live-activity-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let watchBytes = Data([0xFF, 0xD8, 0xFF, 0x01])
        let iosBytes = Data([0xFF, 0xD8, 0xFF, 0x02, 0x03])

        #expect(GoCoAppGroup.writeArtworkThumbnail(watchBytes, to: tempDir) == true)
        #expect(GoCoAppGroup.writeLiveActivityArtworkThumbnail(iosBytes, to: tempDir) == true)

        let watchURL = try #require(GoCoAppGroup.artworkThumbnailURL(in: tempDir))
        let iosURL = try #require(GoCoAppGroup.liveActivityArtworkThumbnailURL(in: tempDir))
        #expect(watchURL != iosURL)
        #expect(try Data(contentsOf: watchURL) == watchBytes)
        #expect(try Data(contentsOf: iosURL) == iosBytes)

        #expect(GoCoAppGroup.writeLiveActivityArtworkThumbnail(nil, to: tempDir) == true)
        #expect(GoCoAppGroup.liveActivityArtworkThumbnailURL(in: tempDir) == nil)
        #expect(GoCoAppGroup.artworkThumbnailURL(in: tempDir) != nil)
    }
}
