import Foundation
import Testing
@testable import GoCoCore
@testable import GoCoMusicKit

@Suite("Download source picker", .timeLimit(.minutes(1)))
@MainActor
struct DownloadSourceSearchTests {
    private static func script(_ name: String, tokens: [String], address: String?) -> String {
        let answer = address.map { "resolve('\($0)?q=' + info.type)" } ?? "reject(new Error('\(name) 没有这首歌'))"
        let list = tokens.map { "'\($0)'" }.joined(separator: ", ")
        return """
        /** @name \(name) */
        const { EVENT_NAMES, on, send } = globalThis.lx
        on(EVENT_NAMES.request, ({ info }) => new Promise((resolve, reject) => setTimeout(() => \(answer), 5)))
        send(EVENT_NAMES.inited, { sources: { wy: { type: 'music', actions: ['musicUrl'], qualitys: [\(list)] } } })
        """
    }

    private nonisolated static func localProbe(_ url: URL) async throws -> (header: Data, byteCount: Int64) {
        var request = URLRequest(url: url, timeoutInterval: 4)
        request.setValue("bytes=0-41", forHTTPHeaderField: "Range")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        let total: Int64
        if http.statusCode == 206,
           let range = http.value(forHTTPHeaderField: "Content-Range"),
           let size = range.split(separator: "/").last.flatMap({ Int64($0) }) {
            total = size
        } else if http.expectedContentLength > 0 {
            total = http.expectedContentLength
        } else {
            total = Int64(data.count)
        }
        return (Data(data.prefix(42)), total)
    }

    @Test func listsEveryTierOfEverySourceWithWhatItServes() async throws {
        let fixture = try OfflineAudioFixture()
        let server = try await AudioFixtureServer(fixture: fixture)
        defer { server.stop() }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("picker-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = CustomSourceStore(fileURL: file)
        try await store.importScript(Data(Self.script("甲", tokens: ["128k", "flac"], address: server.url.absoluteString).utf8),
                                     fileName: "a.js")
        try await store.importScript(Data(Self.script("乙", tokens: [], address: nil).utf8), fileName: "b.js")
        let track = try JSONDecoder().decode(Track.self, from: Data(#"{"id":7,"name":"歌","dt":3000,"ar":[{"id":1,"name":"人"}]}"#.utf8))
        let search = DownloadSourceSearch(track: track, store: store, probe: { try await Self.localProbe($0) })
        search.start()
        for _ in 0..<1000 where search.isSearching { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!search.isSearching)
        let first = try #require(search.sources.first { $0.name == "甲" })
        #expect(first.platforms.map(\.code) == ["wy"])
        let rows = try #require(first.platforms.first).rows
        #expect(rows.map(\.pin.token) == ["flac", "128k"])
        for row in rows {
            guard case .found(let found)? = row.result else { Issue.record("expected a result for \(row.pin.token), got \(String(describing: row.result))"); continue }
            #expect(found.format == .mp3 && found.byteCount == Int64(fixture.data.count))
        }
        #expect(search.bestPin?.sourceName == "甲")
        let second = try #require(search.sources.first { $0.name == "乙" })
        // A script that lists no tiers is asked for all four.
        #expect(second.platforms.first?.rows.map(\.pin.token) == ["flac24bit", "flac", "320k", "128k"])
        #expect(second.platforms.first?.rows.allSatisfy {
            if case .failed(let reason)? = $0.result { return reason.contains("没有这首歌") }
            return false
        } == true)
    }

    @Test func autoPreferenceAsksOnlyUntilEachPlatformAnswers() async throws {
        let fixture = try OfflineAudioFixture()
        let server = try await AudioFixtureServer(fixture: fixture)
        defer { server.stop() }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("picker-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = CustomSourceStore(fileURL: file)
        try await store.importScript(Data(Self.script("甲", tokens: ["128k", "320k", "flac"], address: server.url.absoluteString).utf8),
                                     fileName: "a.js")
        let track = try JSONDecoder().decode(Track.self, from: Data(#"{"id":7,"name":"歌","dt":3000,"ar":[{"id":1,"name":"人"}]}"#.utf8))
        let search = DownloadSourceSearch(track: track, store: store, firstFoundOnly: true, probe: { try await Self.localProbe($0) })
        await search.run()
        let rows = try #require(search.sources.first?.platforms.first?.rows)
        #expect(rows.map(\.pin.token) == ["flac", "320k", "128k"])
        guard case .found? = rows[0].result else { Issue.record("the highest tier should be checked, got \(String(describing: rows[0].result))"); return }
        #expect(rows.dropFirst().allSatisfy { if case .failed? = $0.result { return true }; return false })
        #expect(server.ranges.count <= 2)
        #expect(search.best?.pin.token == "flac")
    }

    @Test func officialStreamsRankAgainstCustomOnesByTier() {
        #expect(AutoSourcePreference.officialRank(served: "exhigh", trial: false) == DownloadSourceSearch.rank(.higher))
        #expect(AutoSourcePreference.officialRank(served: "lossless", trial: true) == -1)
        #expect(AutoSourcePreference.officialRank(served: nil, trial: false) == -1)
        #expect(DownloadSourceSearch.rank(.hires) > DownloadSourceSearch.rank(.lossless))
    }

    @Test func matchesTiersAndPlatformsTheWayTheScriptDeclaresThem() {
        #expect(DownloadSourceSearch.tokens(declared: ["320k", "128k", "flac24bit"]) == ["flac24bit", "320k", "128k"])
        #expect(CustomSourcePin.quality(token: "128k") == .standard)
        #expect(CustomSourcePin.quality(token: "flac24bit") == .hires)
        var query = UnblockQuery(origin: .qq, title: "歌", artists: [], album: "", durationMS: 1000, neteaseID: 1)
        #expect(DownloadSourceSearch.platforms(for: query, declared: ["wy": [], "tx": [], "kw": []]) == ["tx", "wy"])
        query.kuwoID = "9"
        #expect(DownloadSourceSearch.platforms(for: query, declared: ["wy": [], "tx": [], "kw": []]) == ["tx", "wy", "kw"])
    }
}
