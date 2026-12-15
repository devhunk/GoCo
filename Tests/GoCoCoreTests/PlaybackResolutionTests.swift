import Foundation
import Testing
@testable import GoCoCore
@testable import GoCoMusicKit

private struct StubSource: UnblockSource {
    let id: AudioSourceID
    var delay: TimeInterval = 0
    let answer: @Sendable () throws -> UnblockStream?

    func isAvailable() async -> Bool { true }
    func isSignedIn() async -> Bool { false }
    func qualityOptions(_ query: UnblockQuery) async throws -> [AudioQualityOption] { [] }
    func resolve(_ query: UnblockQuery, quality: AudioQuality) async throws -> UnblockStream? {
        if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
        return try answer()
    }
}

@Suite("Playback resolution")
struct PlaybackResolutionTests {
    private static func query(_ title: String) -> UnblockQuery {
        UnblockQuery(origin: .bodian, title: title, artists: ["歌手"], album: "", durationMS: 200_000)
    }
    private static func stream(_ host: String) -> UnblockStream {
        UnblockStream(url: URL(string: "https://\(host)/a.mp3")!, quality: .exhigh)
    }

    @Test func fasterSourceMeetingTargetWins() async {
        let (winner, _) = await UnblockResolver.race([
            StubSource(id: .custom, delay: 0.2) { Self.stream("custom") },
            StubSource(id: .netease, delay: 0.02) { Self.stream("netease") },
        ], query: Self.query("优先"), quality: .exhigh)
        #expect(winner?.id == .netease)
    }

    @Test func aReadySourceIsNotLostWhenThePreferredOneStalls() async {
        let started = Date()
        let (winner, _) = await UnblockResolver.race([
            StubSource(id: .custom, delay: 60) { Self.stream("custom") },
            StubSource(id: .netease) { Self.stream("netease") },
        ], query: Self.query("停滞"), quality: .exhigh, preferenceWindow: 0.3)
        #expect(winner?.id == .netease)
        #expect(Date().timeIntervalSince(started) < 25)
    }

    @Test func everyFailureKeepsItsReasonAndImportedOnesAreNotRemembered() async {
        let query = Self.query("原因-\(UUID().uuidString)")
        let sources = [
            StubSource(id: .custom) { throw UnblockMiss.noStream("脚本错误") },
            StubSource(id: .netease) { nil },
            StubSource(id: .qq) { throw URLError(.timedOut) },
        ]
        let (winner, failures) = await UnblockResolver.race(sources, query: query, quality: .exhigh)
        #expect(winner == nil)
        #expect(failures.map(\.source) == [.custom, .netease, .qq])
        #expect(failures[0].reason == "脚本错误")
        #expect(failures[2].reason == PlaybackFailure.describe(URLError(.timedOut)))
        #expect(await UnblockFailureMemory.shared.reason(.netease, query) != nil)
        #expect(await UnblockFailureMemory.shared.reason(.custom, query) == nil)
        #expect(await UnblockFailureMemory.shared.reason(.qq, query) == nil)
    }

    @Test func theDeadlineHoldsForWorkThatIgnoresCancellation() async {
        let started = Date()
        await #expect(throws: UnblockResolver.TimeoutError.self) {
            try await UnblockResolver.withTimeout(0.2) { () -> Int in
                await withCheckedContinuation { continuation in
                    DispatchQueue.global().asyncAfter(deadline: .now() + 40) { continuation.resume() }
                }
                return 1
            }
        }
        #expect(Date().timeIntervalSince(started) < 25)
    }

    @Test func theMessageNamesEverySourceOnce() throws {
        let failure = PlaybackFailure(platform: "QQ音乐", official: "登录已失效", sources: [
            .init(source: .netease, reason: "没有找到同一首歌"),
            .init(source: .custom, reason: "「甲」请求超时"),
            .init(source: .kugou, reason: "没有找到同一首歌"),
        ])
        #expect(failure.lines == [
            "QQ音乐：登录已失效",
            "\(AudioSourceID.custom.displayName)：「甲」请求超时",
            "\(AudioSourceID.netease.displayName)、\(AudioSourceID.kugou.displayName)：没有找到同一首歌",
        ])
    }

    @Test func kugouRefusalsAreReadFromTheResponse() {
        #expect(KugouPlaybackError.from(["error_code": 20018], signedIn: true) == .loginExpired)
        #expect(KugouPlaybackError.from(["status": 2, "fail_process": ["pkg", "vip"]], signedIn: true) == .needsMembership)
        #expect(KugouPlaybackError.from(["status": 3], signedIn: true) == .noRights)
        #expect(KugouPlaybackError.from(["status": 0, "error_code": 30020], signedIn: false) == .refused(30020))
    }
}
