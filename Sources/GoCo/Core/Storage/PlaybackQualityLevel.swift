import Foundation

/// One stop in the expected-quality preference. Existing enhanced and spatial
/// mix tiers are retained so upgrades do not silently discard stored choices.
enum PlaybackQualityLevel: String, CaseIterable, Identifiable, Sendable {
    case standard
    case higher
    case exhigh
    case lossless
    case hires
    case jyeffect
    case sky
    case master
    case highest

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: return String(localized: "标准")
        case .higher: return String(localized: "较高")
        case .exhigh: return String(localized: "极高")
        case .lossless: return String(localized: "无损")
        case .hires: return "Hi-Res"
        case .jyeffect: return String(localized: "高清臻音")
        case .sky: return String(localized: "沉浸环绕声")
        case .master: return String(localized: "母带")
        case .highest: return String(localized: "最高")
        }
    }

    var detail: String {
        switch self {
        case .standard: return String(localized: "约 128 kbps")
        case .higher: return String(localized: "约 192 kbps")
        case .exhigh: return String(localized: "约 320 kbps")
        case .lossless: return String(localized: "16 bit")
        case .hires: return String(localized: "24 bit 及以上")
        case .jyeffect: return String(localized: "平台臻音混音")
        case .sky: return String(localized: "沉浸环绕声混音")
        case .master: return String(localized: "优先使用母带音质，不可用时选择最高可用音质")
        case .highest: return String(localized: "使用音源提供的最高音质")
        }
    }

    /// Fixed requested tier, or nil when any available highest tier wins.
    var quality: AudioQuality? {
        switch self {
        case .standard: return .standard
        case .higher: return .higher
        case .exhigh: return .exhigh
        case .lossless: return .lossless
        case .hires: return .hires
        case .jyeffect: return .jyeffect
        case .sky: return .sky
        case .master: return .jymaster
        case .highest: return nil
        }
    }

    init(quality: AudioQuality, alwaysHighest: Bool) {
        if alwaysHighest {
            self = .highest
            return
        }
        switch quality {
        case .standard: self = .standard
        case .higher: self = .higher
        case .exhigh: self = .exhigh
        case .lossless: self = .lossless
        case .hires: self = .hires
        case .jyeffect: self = .jyeffect
        case .sky: self = .sky
        case .jymaster: self = .master
        }
    }
}

/// Pure migration helper so existing installs and older sync records keep the
/// same playback preference after per-network settings are introduced.
enum PlaybackQualityMigration {
    static func levels(
        legacyQuality: AudioQuality,
        alwaysHighest: Bool,
        storedWiFi: String?,
        storedCellular: String?
    ) -> (wifi: PlaybackQualityLevel, cellular: PlaybackQualityLevel) {
        let legacy = PlaybackQualityLevel(
            quality: legacyQuality,
            alwaysHighest: alwaysHighest
        )
        return (
            storedWiFi.flatMap(PlaybackQualityLevel.init(rawValue:)) ?? legacy,
            storedCellular.flatMap(PlaybackQualityLevel.init(rawValue:)) ?? legacy
        )
    }
}

/// Resolves old and new quality fields by their per-field revision. An old
/// client may rewrite the legacy field while preserving unknown newer fields,
/// so simply checking whether the new field exists would discard its edit.
enum PlaybackQualitySyncResolver {
    static func merge(
        currentWiFi: PlaybackQualityLevel,
        currentCellular: PlaybackQualityLevel,
        currentLegacyQuality: AudioQuality,
        currentAlwaysHighest: Bool,
        legacyQualityEdit: PreferenceEdit?,
        legacyHighestEdit: PreferenceEdit?,
        wifiEdit: PreferenceEdit?,
        cellularEdit: PreferenceEdit?
    ) -> (wifi: PlaybackQualityLevel, cellular: PlaybackQualityLevel) {
        let legacyRevision = [legacyQualityEdit, legacyHighestEdit]
            .compactMap { $0?.revision }
            .max()
        let legacyLevel = PlaybackQualityLevel(
            quality: legacyQualityEdit?.value.audioQualityValue ?? currentLegacyQuality,
            alwaysHighest: legacyHighestEdit?.value.boolValue ?? currentAlwaysHighest
        )
        var wifi = currentWiFi
        var cellular = currentCellular

        let legacyOverridesBoth: Bool
        if let legacyRevision {
            let wifiNewerOrEqual = wifiEdit.map { $0.revision >= legacyRevision } ?? false
            let cellularNewerOrEqual = cellularEdit.map { $0.revision >= legacyRevision } ?? false
            legacyOverridesBoth = !wifiNewerOrEqual && !cellularNewerOrEqual
        } else {
            legacyOverridesBoth = false
        }

        if legacyOverridesBoth {
            wifi = legacyLevel
            cellular = legacyLevel
        } else {
            if let value = wifiEdit?.value.playbackQualityValue {
                wifi = value
            }
            if let value = cellularEdit?.value.playbackQualityValue {
                cellular = value
            }
        }
        return (wifi, cellular)
    }
}

private extension PreferenceValue {
    var audioQualityValue: AudioQuality? {
        guard case .string(let value) = self else { return nil }
        return AudioQuality(rawValue: value)
    }

    var playbackQualityValue: PlaybackQualityLevel? {
        guard case .string(let value) = self else { return nil }
        return PlaybackQualityLevel(rawValue: value)
    }

    var boolValue: Bool? {
        guard case .boolean(let value) = self else { return nil }
        return value
    }
}
