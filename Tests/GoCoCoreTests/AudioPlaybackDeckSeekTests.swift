import AVFoundation
import Foundation
import Testing
@testable import GoCoCore
@testable import GoCoMusicKit

#if os(iOS) || GOCO_STREAMING_TESTS
/// The seek used to be unescapable: `seek(to:)` muted the player and moved to
/// `.loading`, and only a `.playing` callback could undo that. A player the
/// system stopped — an AirPlay route change, a lost audio session, a failed
/// seek — never sent one, so playback stayed muted with a frozen clock until
/// the app was relaunched. These tests drive the deck's state machine through a
/// player that behaves exactly that way, with no audio hardware involved.
@MainActor
@Suite struct AudioPlaybackDeckSeekTests {
    /// A player whose seek never completes. Everything the deck asks of it is
    /// recorded, so the assertions can see the mute and the unmute.
    private final class StalledPlayer: AudioPlaybackDeckPlayer {
        weak var delegate: AudioPlayerDelegate?
        var volume: Float = 0
        var rate: Float = 1
        var state: AudioPlayerState = .stopped
        var isSeeking = false
        var progress: Double = 0
        var exactDuration: Double = 240
        private(set) var pauses = 0
        private(set) var resumes = 0
        private(set) var seekTargets: [Double] = []
        private(set) var openedURL: URL?

        func play(url: URL) {
            openedURL = url
            progress = 0
            state = .playing
        }

        func resume() {
            resumes += 1
        }

        func pause() {
            pauses += 1
            state = .paused
        }

        /// Accepts the seek and never settles it — exactly the defect.
        func seek(to time: Double) {
            seekTargets.append(time)
            isSeeking = true
            state = .bufferring
        }

        func stopPlayback() {
            state = .stopped
        }

        func addSampleFilter(named name: String, filter: @escaping FilterCallback) {}
    }

    private var fixture: URL {
        Bundle.module.url(forResource: "offline", withExtension: "flac", subdirectory: "Fixtures")!
    }

    private func makeDeck(seekTimeout: Duration = .milliseconds(80))
        -> (AudioPlaybackDeck, StalledPlayer) {
        let player = StalledPlayer()
        let deck = AudioPlaybackDeck()
        deck.volume = 0.5
        deck.seekTimeout = seekTimeout
        deck.playerFactory = { _ in player }
        return (deck, player)
    }

    /// Loads through the fake and drives the two callbacks a working player
    /// sends, so the deck starts from the same place a successful load leaves
    /// it. `load` only returns once the deck settles, so it runs concurrently.
    private func loadSettled(_ deck: AudioPlaybackDeck, _ player: StalledPlayer) async -> Bool {
        var result: Bool?
        let loading = Task { result = await deck.load(fixture, autoplay: true) }
        let deadline = ContinuousClock.now + .seconds(3)
        while player.openedURL == nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        deck.handlePlayerStartedPlaying(entryId: AudioEntryId(id: "test"))
        player.state = .playing
        player.isSeeking = false
        deck.handlePlayerStateChange(to: .playing, playerIsSeeking: player.isSeeking, playerState: player.state)
        let deadline2 = ContinuousClock.now + .seconds(3)
        while result == nil, ContinuousClock.now < deadline2 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        if result == nil { deck.clear() }
        await loading.value
        return result == true
    }

    private func waitUntilSettled(_ deck: AudioPlaybackDeck) async {
        let deadline = ContinuousClock.now + .seconds(3)
        while deck.isSeekInFlight, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test func seekThatNeverPlaysLeavesLoadingAndRestoresVolume() async {
        let (deck, player) = makeDeck()
        defer { deck.clear() }
        let loaded = await loadSettled(deck, player)
        #expect(loaded)
        #expect(deck.state == .playing)

        var failures: [Error] = []
        deck.onFailure = { failures.append($0) }

        deck.seek(to: 20)
        #expect(deck.state == .loading)
        #expect(player.volume == 0)
        #expect(player.seekTargets.last == 20)
        // The clock reports nothing while a seek is in flight.
        #expect(deck.currentPlaybackTime == nil)

        // The player accepts the seek and then goes quiet the way a stopped
        // engine leaves it: no `.playing` ever arrives for the new position.
        await waitUntilSettled(deck)

        #expect(deck.state == .paused)
        #expect(player.volume == 0.5)
        #expect(deck.currentPlaybackTime != nil)
        #expect(failures.count == 1)
        #expect(failures.first as? AudioPlaybackDeckError == .seekTimedOut)
    }

    @Test func pauseDuringSeekEndsPausedAndUnmuted() async {
        let (deck, player) = makeDeck()
        defer { deck.clear() }
        let loaded = await loadSettled(deck, player)
        #expect(loaded)

        deck.seek(to: 30)
        #expect(deck.state == .loading)
        // A pause during a seek used to be a no-op, leaving the deck muted for
        // as long as the seek stayed stuck.
        deck.pause()

        // The seek a user pauses must end there and then: paused, not muted,
        // and not waiting for a `.playing` that the stopped player never sends.
        #expect(deck.state == .paused)
        #expect(player.volume == 0.5)
        #expect(player.pauses > 0)
        #expect(deck.rate == 0)
        #expect(!deck.isSeekInFlight)

        // Its timeout must not fire later and disturb the settled deck.
        try? await Task.sleep(for: .milliseconds(300))
        #expect(deck.state == .paused)
        #expect(player.volume == 0.5)
    }

    @Test func playerErrorDuringSeekEndsSeekAndReports() async {
        let (deck, player) = makeDeck()
        defer { deck.clear() }
        let loaded = await loadSettled(deck, player)
        #expect(loaded)

        var failures: [Error] = []
        deck.onFailure = { failures.append($0) }

        deck.seek(to: 40)
        #expect(deck.state == .loading)

        deck.handlePlayerError(AudioPlayerError.other)

        #expect(deck.state == .paused)
        #expect(player.volume == 0.5)
        #expect(failures.count == 1)
        #expect(failures.first as? AudioPlayerError == .other)
        // The failed seek must not resolve a second time when its timer fires.
        await waitUntilSettled(deck)
        #expect(failures.count == 1)
    }

    @Test func seekThatSettlesPausedDoesNotWaitForTheTimeout() async {
        let (deck, player) = makeDeck(seekTimeout: .seconds(30))
        defer { deck.clear() }
        let loaded = await loadSettled(deck, player)
        #expect(loaded)

        deck.seek(to: 50)
        #expect(deck.state == .loading)

        // A player that reports `.paused` will never reach `.playing`, so the
        // seek must settle now rather than after the (long) timeout.
        deck.handlePlayerStateChange(to: .paused, playerIsSeeking: false, playerState: .paused)

        #expect(deck.state == .paused)
        #expect(player.volume == 0.5)
        #expect(!deck.isSeekInFlight)
    }
}
#endif
