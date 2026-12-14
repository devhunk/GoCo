import Foundation

 public struct AccountSnapshot: Codable {
     public let authenticationFingerprint: String
     public let profile: UserProfile
     public let likedTrackIDs: Set<Int>
     public let playlists: [PlaylistSummary]
     public let savedAt: Date

     public init(authenticationFingerprint: String, profile: UserProfile, likedTrackIDs: Set<Int>, playlists: [PlaylistSummary], savedAt: Date) {
        self.authenticationFingerprint = authenticationFingerprint
        self.profile = profile
        self.likedTrackIDs = likedTrackIDs
        self.playlists = playlists
        self.savedAt = savedAt
    }

     public func matches(fingerprint: String?) -> Bool { fingerprint != nil && fingerprint == authenticationFingerprint }
}

 public struct AccountSnapshotStorage {
     public static let shared = AccountSnapshotStorage(url: GoCoPaths.applicationSupport.appendingPathComponent("account-snapshot.json"))
     public let url: URL

     public func load(fingerprint: String?) -> AccountSnapshot? {
        guard let data = try? Data(contentsOf: url), let snapshot = try? JSONDecoder().decode(AccountSnapshot.self, from: data),
              snapshot.matches(fingerprint: fingerprint) else { return nil }
        return snapshot
    }

     public func save(_ snapshot: AccountSnapshot) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
    }

     public func clear() { try? FileManager.default.removeItem(at: url) }
}
