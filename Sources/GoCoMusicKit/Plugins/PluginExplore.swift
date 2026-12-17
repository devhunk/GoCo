#if canImport(JavaScriptCore)
import Foundation

public struct PluginExploreShelf: Equatable, Sendable {
    public enum Tier: String, Sendable { case recommended, popular, curated, styles }
    public let id: String
    public let title: String
    public let tier: Tier

    static func parse(_ value: JSONValue?) -> [Self] {
        var seen = Set<String>()
        return PluginModels.items(value).compactMap { entry in
            guard let id = entry["id"]?.string, !id.isEmpty,
                  let title = entry["title"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty, seen.insert(id).inserted else { return nil }
            return Self(id: id, title: title, tier: Tier(rawValue: entry["tier"]?.string ?? "") ?? .styles)
        }
    }
}

extension PluginPlatformAdapter {
    public var supportsExplore: Bool {
        has("explore@1", "getSectionItems") && (has("explore@1", "getShelves") || !exploreShelves.isEmpty)
    }

    public var exploreShelves: [PluginExploreShelf] {
        guard has("explore@1", "getSectionItems") else { return [] }
        return PluginExploreShelf.parse(registration.value("explore@1", "shelves"))
    }

    public func refreshExploreShelves() async throws -> [PluginExploreShelf] {
        guard has("explore@1", "getSectionItems"), has("explore@1", "getShelves") else { return [] }
        return PluginExploreShelf.parse(try await call("explore@1", "getShelves"))
    }

    public func explorePage(id: String, offset: Int, limit: Int) async throws -> (playlists: [PlaylistSummary], more: Bool) {
        let value = try await call("explore@1", "getSectionItems", [.string(id), .number(Double(offset)), .number(Double(limit))])
        let playlists = try PluginModels.playlists(value, provider: provider).map { try PlatformMusicAPI.shared.playlist($0) }
        let more = value["hasMore"]?.bool ?? (value["total"]?.int.map { offset + limit < $0 } ?? (playlists.count >= limit))
        return (playlists, more && !playlists.isEmpty)
    }
}
#endif
