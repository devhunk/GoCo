import Foundation

/// Controls how GoCo selects the watchOS `AVAudioSession` policy when no
/// Bluetooth / AirPlay output is connected.
public enum WatchSpeakerPlaybackMode: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    /// Automatically uses compatible speaker playback on older watches,
    /// watchOS 10, or while charging, and upgrades to native `.longFormAudio`
    /// whenever Bluetooth / AirPlay output is connected.
    case auto
    /// Always bypasses `.longFormAudio` when playing through the built-in
    /// speaker so the Bluetooth route picker never interrupts playback.
    case forceCompat
    /// Always uses system `.longFormAudio` policy (older watches require
    /// Bluetooth headphones for playback).
    case systemOnly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "自动"
        case .forceCompat: return "始终使用扬声器"
        case .systemOnly: return "仅系统默认"
        }
    }

    public var summary: String {
        switch self {
        case .auto: return "较早型号的 Apple Watch 自动使用扬声器兼容模式，连接蓝牙耳机时切换至系统默认模式。"
        case .forceCompat: return "未连接蓝牙耳机时，始终通过 Apple Watch 扬声器播放。"
        case .systemOnly: return "始终使用系统默认策略（较早型号的 Apple Watch 需连接蓝牙耳机）。"
        }
    }
}

/// Logical `AVAudioSession` policy currently active on watchOS local playback.
public enum WatchAudioSessionPolicyKind: String, Equatable, Sendable {
    case longFormAudio
    case speakerCompat
}

/// Selected `AVAudioSession` activation strategy and whether a failed native
/// activation should fall back to compatible speaker playback.
public struct WatchAudioSessionActivationPlan: Equatable, Sendable {
    public let primary: WatchAudioSessionPolicyKind
    public let fallbackToSpeakerCompat: Bool

    public init(primary: WatchAudioSessionPolicyKind, fallbackToSpeakerCompat: Bool) {
        self.primary = primary
        self.fallbackToSpeakerCompat = fallbackToSpeakerCompat
    }
}

/// Pure, testable routing policy for Apple Watch built-in speaker playback.
///
/// Apple restricts `.longFormAudio` playback through the built-in speaker to
/// Series 10 (`Watch7,8`–`Watch7,11`), Ultra 2 (`Watch7,5`), and newer models
/// running watchOS 11+ while not charging. Older watches, watchOS 10, and
/// charging watches prompt the Bluetooth route picker unless activated with
/// `policy: .default` + synchronous `setActive(true)`.
public enum WatchSpeakerPlaybackPolicy {
    public static func supportsNativeLongFormSpeaker(
        machineIdentifier: String,
        osMajorVersion: Int
    ) -> Bool {
        guard osMajorVersion >= 11 else { return false }
        guard machineIdentifier.hasPrefix("Watch") else {
            // Non-"Watch" identifiers (e.g. simulator arm64 / x86_64) follow OS capability.
            return true
        }
        let suffix = machineIdentifier.dropFirst("Watch".count)
        let parts = suffix.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let major = Int(parts[0]),
              let minor = Int(parts[1]) else {
            return false
        }
        if major > 7 { return true }
        return major == 7 && (minor == 5 || minor >= 8)
    }

    public static func activationPlan(
        mode: WatchSpeakerPlaybackMode,
        hasExternalOutput: Bool,
        supportsNativeSpeaker: Bool,
        isCharging: Bool
    ) -> WatchAudioSessionActivationPlan {
        if hasExternalOutput {
            return WatchAudioSessionActivationPlan(
                primary: .longFormAudio,
                fallbackToSpeakerCompat: false
            )
        }
        switch mode {
        case .systemOnly:
            return WatchAudioSessionActivationPlan(
                primary: .longFormAudio,
                fallbackToSpeakerCompat: false
            )
        case .forceCompat:
            return WatchAudioSessionActivationPlan(
                primary: .speakerCompat,
                fallbackToSpeakerCompat: false
            )
        case .auto:
            if supportsNativeSpeaker && !isCharging {
                return WatchAudioSessionActivationPlan(
                    primary: .longFormAudio,
                    fallbackToSpeakerCompat: true
                )
            }
            return WatchAudioSessionActivationPlan(
                primary: .speakerCompat,
                fallbackToSpeakerCompat: false
            )
        }
    }
}
