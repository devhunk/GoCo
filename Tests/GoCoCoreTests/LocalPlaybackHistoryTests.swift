import Foundation
import Testing
@testable import GoCoCore
@testable import GoCoMusicKit

@MainActor @Suite struct LocalPlaybackHistoryTests {
    private func file() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("local-history-\(UUID())/history.json")
    }

    private func netease(_ id: Int) throws -> Track {
        try JSONDecoder().decode(Track.self, from: Data(#"{"id":\#(id),"name":"song \#(id)","dt":1000}"#.utf8))
    }

    private func platform(_ source: ProviderSongSource, id: Int) -> Track {
        let song = ProviderSong(id: id, name: "\(source.rawValue) \(id)", artists: "a", album: "b", coverURL: nil,
                                duration: 1, source: source)
        return Track(id: -id, song: song, artists: [], album: AlbumRef(id: 0, name: "", picUrl: nil))
    }

    @Test func playsFromEveryPlatformSurviveARelaunch() async throws {
        let file = file()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let history = LocalPlaybackHistory(file: file)
        await history.load()
        let start = Date(timeIntervalSince1970: 1_000)
        history.record(try netease(1), at: start)
        history.record(platform(.qq, id: 2), at: start + 1)
        history.record(platform(.kugou, id: 3), at: start + 2)
        history.record(try netease(1), at: start + 3)
        await history.waitForPendingWrites()

        let reopened = LocalPlaybackHistory(file: file)
        await reopened.load()
        #expect(reopened.records.map(\.song.id) == [1, -3, -2])
        #expect(reopened.records.map(\.song.provider) == [.netease, .kugou, .qq])
        #expect(reopened.records.first?.playedAt == start + 3)
    }

    @Test func playsBeforeLoadingAreKept() async throws {
        let file = file()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let first = LocalPlaybackHistory(file: file)
        await first.load()
        first.record(try netease(1))
        await first.waitForPendingWrites()

        let second = LocalPlaybackHistory(file: file)
        second.record(try netease(2))
        await second.load()
        #expect(second.records.map(\.song.id) == [2, 1])
        second.clear()
        await second.waitForPendingWrites()
        let third = LocalPlaybackHistory(file: file)
        await third.load()
        #expect(third.isLoaded && third.records.isEmpty)
    }

    @Test func anUnreadableFileIsNotReplaced() async throws {
        let file = file()
        // A directory in its place fails to read without being missing.
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let history = LocalPlaybackHistory(file: file)
        history.record(try netease(1))
        await history.load()
        #expect(!history.isLoaded)
        try FileManager.default.removeItem(at: file)
        await history.load()
        #expect(history.records.map(\.song.id) == [1])
        await history.waitForPendingWrites()
    }

    @Test func historyIsBounded() throws {
        var records: [RecentSongPlayRecord] = []
        for id in 1...(LocalPlaybackHistory.limit + 5) {
            records = LocalPlaybackHistory.inserting(.init(song: try netease(id), playedAt: .now), into: records)
        }
        #expect(records.count == LocalPlaybackHistory.limit)
        #expect(records.first?.song.id == LocalPlaybackHistory.limit + 5)
    }

    @Test func onlyAudiblePlaysAreRecordedOnce() async throws {
        let file = file()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let history = LocalPlaybackHistory(file: file)
        await history.load()
        var now: TimeInterval = 0
        let recorder = LocalHistoryRecorder(history: history, clock: { now })

        recorder.begin(try netease(1))
        for _ in 0..<5 { recorder.sample(position: 0, advancing: false); now += 0.2 }
        recorder.finish()
        #expect(history.records.isEmpty)

        recorder.begin(platform(.bodian, id: 2))
        var position: TimeInterval = 0
        for _ in 0..<10 { recorder.sample(position: position, advancing: true); now += 0.2; position += 0.2 }
        let played = history.records
        #expect(played.map(\.song.id) == [-2])
        recorder.begin(platform(.bodian, id: 2))
        recorder.sample(position: position, advancing: true)
        #expect(history.records == played)
        await history.waitForPendingWrites()
    }
}
