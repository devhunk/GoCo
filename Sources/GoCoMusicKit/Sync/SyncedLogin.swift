import Foundation
import os

/// A shared sign-in as it sits in the sync folder.
///
/// The folder is meant to be the user's own iCloud Drive, but a sideloaded build
/// cannot use iCloud and lets the user pick any directory instead — including a
/// shared or network volume — so this payload must not rely on the folder being
/// private. `cookies` therefore holds a live `MUSIC_U` session in plaintext and
/// is handled as a secret: written owner-only, deleted when sync is disabled or
/// the account signs out (`PublishedLoginFiles`), and never logged.
 public struct SyncedLogin: Codable, Equatable {
     public let accountID: Int
     public let nickname: String
     public let cookies: [String: String]

     public init(accountID: Int, nickname: String, cookies: [String: String]) {
        self.accountID = accountID
        self.nickname = nickname
        self.cookies = cookies
    }

    private enum CodingKeys: String, CodingKey { case accountID, nickname, cookies }

    /// Offers written by builds that sealed the cookies with a sync passphrase
    /// decode without cookies and are rejected by `validate`, not the folder.
     public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        accountID = try c.decode(Int.self, forKey: .accountID)
        nickname = try c.decode(String.self, forKey: .nickname)
        cookies = try c.decodeIfPresent([String: String].self, forKey: .cookies) ?? [:]
    }

     public func validate() throws {
        guard accountID > 0, cookies["MUSIC_U"]?.isEmpty == false else { throw SyncError.invalidRecord }
    }

    private static let log = Logger(subsystem: "com.iodevo.goco", category: "login-sync")

     public static func availableAccounts(in records: [SyncRecord<Self>], excluding deviceID: UUID) -> [SyncRecord<Self>] {
        // Resolve each device's deletion marker before collapsing duplicate accounts.
        let latest = Dictionary(grouping: records, by: \.id).values.compactMap {
            $0.max { $0.revision < $1.revision }
        }.filter { record in
            guard record.id != deviceID else { return false }
            do {
                guard let login = record.payload else { return false }
                try login.validate()
                return true
            } catch {
                // Never resurrect an older login when the latest record is invalid.
                log.error("Rejected login record for device \(record.id.uuidString, privacy: .public)")
                return false
            }
        }
        return Dictionary(grouping: latest, by: { $0.payload?.accountID }).values.compactMap {
            $0.max { $0.revision < $1.revision }
        }.sorted { $0.revision > $1.revision }
    }
}
