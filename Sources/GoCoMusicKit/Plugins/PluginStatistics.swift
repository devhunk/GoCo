#if canImport(JavaScriptCore)
import Foundation

public struct PluginRankingPeriod: Equatable, Sendable {
    public let title: String
    public let value: Int
}

extension PluginPlatformAdapter {
    static func rankingPeriods(of registration: PluginSourceRegistration) -> [PluginRankingPeriod] {
        guard registration.has("coda.stats@1", "getListeningRank") else { return [] }
        var seen = Set<Int>()
        return (registration.value("coda.stats@1", "periods")?.array ?? []).compactMap { period in
            guard let title = period["title"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty, let value = period["value"]?.int, seen.insert(value).inserted else { return nil }
            return PluginRankingPeriod(title: title, value: value)
        }
    }

    public var rankingPeriods: [PluginRankingPeriod] { Self.rankingPeriods(of: registration) }

    // AccountStore uses a stable numeric identifier even for opaque plugin user IDs.
    private func isSessionUser(_ uid: Int) -> Bool {
        guard let sessionUserID else { return uid == 0 }
        return uid == 0 || String(uid) == sessionUserID ||
            uid == PlatformMusicAPI.identifier(provider: provider, kind: "account", value: sessionUserID)
    }

    func profileStatistics(uid: Int) async throws -> NeteaseAPI.UserDetailResponse {
        let user = isSessionUser(uid) ? sessionUserID ?? String(uid) : String(uid)
        let value = try await call("coda.stats@1", "getProfileStatistics", [.string(user)])
        return .init(level: value["level"]?.int, listenSongs: value["listenSongs"]?.int,
                     profile: .init(follows: value["follows"]?.int, followeds: value["followeds"]?.int,
                                    playlistCount: value["playlistCount"]?.int))
    }

    func playRanking(uid: Int, week: Bool) async throws -> [PlayRecordItem] {
        if !has("coda.stats@1", "getPlayRanking"), isSessionUser(uid), let period = rankingPeriods.first {
            return try await listeningRank(period: period.value)
        }
        let user: JSONValue = isSessionUser(uid) ? .null : .string(String(uid))
        return try records(try await call("coda.stats@1", "getPlayRanking", [user, .bool(week)]))
    }

    public func listeningRank(period: Int) async throws -> [PlayRecordItem] {
        guard rankingPeriods.contains(where: { $0.value == period }) else { throw MusicProviderError.unsupported }
        return try records(try await call("coda.stats@1", "getListeningRank", [.number(Double(period))]))
    }

    private func records(_ value: JSONValue) throws -> [PlayRecordItem] {
        try PluginModels.items(value).compactMap { item in
            guard let song = PluginModels.song(item["song"] ?? item, provider: provider) else { return nil }
            return PlayRecordItem(song: try PlatformMusicAPI.shared.register(song), playCount: item["playCount"]?.int ?? 0)
        }
    }
}
#endif
