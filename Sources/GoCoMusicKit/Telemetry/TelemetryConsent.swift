import Foundation

/// The onboarding screen and both telemetry clients use the same version.
public enum TelemetryConsent {
    public static let currentVersion = 4
    public static let acceptedVersionKey = "disclaimer.acceptedVersion"

    public static func isCurrent(in defaults: UserDefaults) -> Bool {
        defaults.integer(forKey: acceptedVersionKey) >= currentVersion
    }
}

/// Only a change to the privacy toggle advances changedAt. Neither launching
/// the phone app nor changing audio settings constitutes a new preference.
public struct WatchTelemetryPreference: Codable, Equatable, Sendable {
    public static let contextKey = "goco.watch.telemetryPreference.v1"
    public let acceptedVersion: Int
    public let enabled: Bool
    public let changedAt: Date?

    public init(acceptedVersion: Int, enabled: Bool, changedAt: Date?) {
        self.acceptedVersion = acceptedVersion
        self.enabled = enabled
        self.changedAt = changedAt
    }

    /// Older watches only read the media configuration. Deliver an opt-out
    /// through that channel as well, but never an unversioned opt-in.
    public func legacyConfig(_ config: WatchOfflineSyncConfig) -> WatchOfflineSyncConfig {
        var result = config.withoutTelemetry
        if !enabled {
            result.telemetryEnabled = false
            if let changedAt { result.updatedAt = max(changedAt, result.updatedAt) }
        }
        return result
    }
}
