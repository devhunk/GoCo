import Foundation

/// Logical revisions make concurrent edits deterministic without trusting device clocks.
 public struct SyncRevision: Codable, Comparable, Hashable {
     public let counter: UInt64
     public let deviceID: UUID

     public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.counter == rhs.counter
            ? lhs.deviceID.uuidString < rhs.deviceID.uuidString
            : lhs.counter < rhs.counter
    }
}

/// Transport metadata is shared; validation and merge policies belong to each domain.
 public struct SyncRecord<Payload: Codable>: Codable, Identifiable {
     public let schemaVersion: Int
     public let revision: SyncRevision
     public let deviceName: String
     public let updatedAt: Date
     public let payload: Payload?

     public var id: UUID { revision.deviceID }

     public init(revision: SyncRevision, deviceName: String, updatedAt: Date = Date(), payload: Payload?) {
        schemaVersion = 1
        self.revision = revision
        self.deviceName = deviceName
        self.updatedAt = updatedAt
        self.payload = payload
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, revision, deviceName, updatedAt, payload
    }

     public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        guard schemaVersion == 1 else { throw SyncError.newerVersion }
        revision = try c.decode(SyncRevision.self, forKey: .revision)
        deviceName = try c.decode(String.self, forKey: .deviceName)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        payload = try c.decodeIfPresent(Payload.self, forKey: .payload)
    }
}

 public enum SyncError: LocalizedError {
    case unavailable, downloading, identityChanged, invalidRecord, newerVersion, accountMismatch

     public var errorDescription: String? {
        switch self {
        case .unavailable: return String(localized: "同步目录不可用")
        case .downloading: return String(localized: "等待 iCloud 下载")
        case .identityChanged: return String(localized: "iCloud 账户已更改")
        case .invalidRecord: return String(localized: "同步数据损坏")
        case .newerVersion: return String(localized: "同步数据需要更新版本的 GoCo")
        case .accountMismatch: return String(localized: "接续播放需要登录同一网易云音乐账户")
        }
    }
}
