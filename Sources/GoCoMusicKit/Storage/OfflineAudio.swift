import CryptoKit
import Foundation
import UniformTypeIdentifiers

 public enum OfflineAudioError: Error, Equatable, Sendable {
    case invalidResource, unavailable, incomplete, invalidResponse, changedResource
    case checksumMismatch, invalidAudio, busy, retained, insufficientSpace
    case database(String)
}

 public enum OfflineAudioFormat: String, Codable, CaseIterable, Sendable {
    case mp3, m4a, flac

     public var contentType: String {
        UTType(filenameExtension: rawValue)?.identifier ?? "public.audio"
    }

     public func accepts(mimeType: String?) -> Bool {
        guard let mimeType else { return false }
        switch mimeType.lowercased().split(separator: ";").first.map(String.init) {
        case "application/octet-stream": return true
        // NetEase's CDN also labels full FLAC responses as audio/mpeg.
        // This is only a transport hint: size, MD5 and decoding still have
        // to match the API descriptor before the file can be published.
        case "audio/mpeg": return self == .mp3 || self == .flac
        case "audio/mp3": return self == .mp3
        case "audio/mp4", "audio/x-m4a", "video/mp4": return self == .m4a
        case "audio/flac", "audio/x-flac": return self == .flac
        default: return false
        }
    }
}

/// Stable identity excludes signed/expiring CDN URLs. An MD5 from the source
/// identifies the expected representation; SHA256 is used for local filenames.
 public struct OfflineAudioIdentity: Codable, Hashable, Sendable {
     public let accountScope: String
     public let trackID: Int
     public let source: String
     public let quality: String
     public let format: OfflineAudioFormat
     public let contentMD5: String

     public init(accountScope: String, trackID: Int, source: String, quality: String, format: OfflineAudioFormat, contentMD5: String) {
        self.accountScope = accountScope
        self.trackID = trackID
        self.source = source
        self.quality = quality
        self.format = format
        self.contentMD5 = contentMD5
    }

     public var id: String {
        let fields = [accountScope, String(trackID), source, quality, format.rawValue, contentMD5]
        let data = Data(fields.map { "\($0.utf8.count):\($0)" }.joined().utf8)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static let customSource = "custom"

    /// Sources whose files count as downloads. NetEase and KuGou remain for
    /// files downloaded before downloads moved to custom sources.
    public static let downloadSources: Set<String> = ["netease", "kugou", customSource]

    /// All legacy platform providers, custom source and imported local files,
    /// supported for Apple Watch offline storage.
    public static let watchSources: Set<String> = Set(MusicProvider.legacy.map(\.rawValue))
        .union([customSource, "local"])

     public var scopeDirectory: String {
        SHA256.hash(data: Data(accountScope.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

 public struct OfflineAudioDescriptor: Codable, Equatable, Sendable {
     public let identity: OfflineAudioIdentity
     public let byteCount: Int64
     public let duration: TimeInterval

     public init(identity: OfflineAudioIdentity, byteCount: Int64, duration: TimeInterval) {
        self.identity = identity
        self.byteCount = byteCount
        self.duration = duration
    }

    /// The catalog and the SQLite index must derive the same ID even if the
    /// app exits between saving the two.
    public func adoptingScope(_ scope: String) -> Self {
        let next = OfflineAudioIdentity(accountScope: scope, trackID: identity.trackID,
                                        source: identity.source, quality: identity.quality,
                                        format: identity.format, contentMD5: identity.contentMD5)
        return Self(identity: next, byteCount: byteCount, duration: duration)
    }

     public func validate() throws {
        let validTrack = (identity.source == "netease" && identity.trackID > 0)
            || (identity.source == "kugou" && identity.trackID < 0 && identity.accountScope.hasPrefix("kugou:"))
            || (identity.source == OfflineAudioIdentity.customSource && identity.trackID != 0)
        // Custom sources report no checksum; size, decoding and duration still apply.
        let validChecksum = identity.source == OfflineAudioIdentity.customSource && identity.contentMD5.isEmpty
            || (identity.contentMD5.count == 32 && identity.contentMD5.allSatisfy({ $0.isASCII && $0.isHexDigit }))
        guard !identity.accountScope.isEmpty, validTrack, !identity.quality.isEmpty, validChecksum,
              byteCount > 0, byteCount <= 2_000_000_000,
              duration.isFinite, duration > 0 else { throw OfflineAudioError.invalidResource }
    }

    /// Validation for Apple Watch offline items: supports all 5 `MusicProvider` sources plus `custom`,
    /// with optional `contentMD5` (empty or 32-char lowercase/uppercase hex).
    public func validateForWatch() throws {
        let validSource = OfflineAudioIdentity.watchSources.contains(identity.source)
            || (identity.trackID < 0 && identity.accountScope == "watch:\(identity.source)"
                && !identity.source.hasPrefix(".") && MusicProvider(rawValue: identity.source) != nil)
        let validChecksum = identity.contentMD5.isEmpty
            || (identity.contentMD5.count == 32 && identity.contentMD5.allSatisfy({ $0.isASCII && $0.isHexDigit }))
        guard !identity.accountScope.isEmpty,
              validSource,
              identity.trackID != 0,
              !identity.quality.isEmpty,
              validChecksum,
              byteCount > 0, byteCount <= 2_000_000_000,
              duration.isFinite, duration > 0 else {
            throw OfflineAudioError.invalidResource
        }
    }
}

 public struct OfflineAudioResource: Sendable {
     public let descriptor: OfflineAudioDescriptor
     public let url: URL

     public init(descriptor: OfflineAudioDescriptor, url: URL) {
        self.descriptor = descriptor
        self.url = url
    }
}

 public struct OfflineAudioRecord: Codable, Sendable {
    /// `partial` only appears in indexes written by earlier builds, which
    /// streamed audio into the store; it is retired on the next launch.
     public enum State: String, Codable, Sendable { case partial, verifying, complete, missing, deleting }
     public let descriptor: OfflineAudioDescriptor
     public var state: State = .verifying
     public var retainedBy: Set<String> = []
    /// Orders the offline "recently played" list.
     public var lastPlayed: Date?
     public var verifiedModificationDate: Date?
     public var id: String { descriptor.identity.id }

     public init(descriptor: OfflineAudioDescriptor, state: State = .verifying, retainedBy: Set<String> = [], lastPlayed: Date? = nil, verifiedModificationDate: Date? = nil) {
        self.descriptor = descriptor
        self.state = state
        self.retainedBy = retainedBy
        self.lastPlayed = lastPlayed
        self.verifiedModificationDate = verifiedModificationDate
    }
}

 public struct OfflinePlaybackLease: Sendable {
     public let token: UUID
     public let descriptor: OfflineAudioDescriptor
     public let url: URL

     public init(token: UUID, descriptor: OfflineAudioDescriptor, url: URL) {
        self.token = token
        self.descriptor = descriptor
        self.url = url
    }
}
