import Foundation
import Testing
@testable import GoCoCore
@testable import GoCoMusicKit

@Suite("Playback quality preferences")
struct PlaybackQualityLevelTests {
    @Test("Legacy quality migrates to both networks")
    func migratesBothNetworks() {
        let levels = PlaybackQualityMigration.levels(
            legacyQuality: .lossless,
            alwaysHighest: false,
            storedWiFi: nil,
            storedCellular: nil
        )
        #expect(levels.wifi == .lossless)
        #expect(levels.cellular == .lossless)
    }

    @Test("Always-highest legacy option migrates to highest")
    func migratesAlwaysHighest() {
        let levels = PlaybackQualityMigration.levels(
            legacyQuality: .standard,
            alwaysHighest: true,
            storedWiFi: nil,
            storedCellular: nil
        )
        #expect(levels.wifi == .highest)
        #expect(levels.cellular == .highest)
    }

    @Test("New network values survive migration independently")
    func preservesIndependentNetworks() {
        let levels = PlaybackQualityMigration.levels(
            legacyQuality: .standard,
            alwaysHighest: true,
            storedWiFi: PlaybackQualityLevel.lossless.rawValue,
            storedCellular: PlaybackQualityLevel.exhigh.rawValue
        )
        #expect(levels.wifi == .lossless)
        #expect(levels.cellular == .exhigh)
    }

    @Test("Quality tiers map to playback requests")
    func mapsRequestedQuality() {
        #expect(PlaybackQualityLevel.standard.quality == .standard)
        #expect(PlaybackQualityLevel.jyeffect.quality == .jyeffect)
        #expect(PlaybackQualityLevel.sky.quality == .sky)
        #expect(PlaybackQualityLevel.master.quality == .jymaster)
        #expect(PlaybackQualityLevel.highest.quality == nil)
        #expect(PlaybackQualityLevel(quality: .jymaster, alwaysHighest: true) == .highest)
    }

    @Test("Existing spatial and enhanced tiers survive migration")
    func preservesSpatialAndEnhancedTiers() {
        #expect(PlaybackQualityLevel(quality: .sky, alwaysHighest: false) == .sky)
        #expect(PlaybackQualityLevel(quality: .jyeffect, alwaysHighest: false) == .jyeffect)
    }

    @Test("A newer old-client quality wins over an older new field")
    func mergesNewerLegacyRevision() {
        let device = UUID()
        let legacy = PreferenceEdit(
            value: .string(AudioQuality.lossless.rawValue),
            revision: SyncRevision(counter: 4, deviceID: device)
        )
        let wifi = PreferenceEdit(
            value: .string(PlaybackQualityLevel.exhigh.rawValue),
            revision: SyncRevision(counter: 2, deviceID: device)
        )
        let merged = PlaybackQualitySyncResolver.merge(
            currentWiFi: .standard,
            currentCellular: .standard,
            currentLegacyQuality: .standard,
            currentAlwaysHighest: false,
            legacyQualityEdit: legacy,
            legacyHighestEdit: nil,
            wifiEdit: wifi,
            cellularEdit: nil
        )
        #expect(merged.wifi == .lossless)
        #expect(merged.cellular == .lossless)
    }

    @Test("Newer per-network fields win over an older legacy revision")
    func mergesNewerPerNetworkRevisions() {
        let device = UUID()
        let legacy = PreferenceEdit(
            value: .string(AudioQuality.standard.rawValue),
            revision: SyncRevision(counter: 1, deviceID: device)
        )
        let wifi = PreferenceEdit(
            value: .string(PlaybackQualityLevel.hires.rawValue),
            revision: SyncRevision(counter: 3, deviceID: device)
        )
        let cellular = PreferenceEdit(
            value: .string(PlaybackQualityLevel.exhigh.rawValue),
            revision: SyncRevision(counter: 3, deviceID: device)
        )
        let merged = PlaybackQualitySyncResolver.merge(
            currentWiFi: .standard,
            currentCellular: .standard,
            currentLegacyQuality: .standard,
            currentAlwaysHighest: false,
            legacyQualityEdit: legacy,
            legacyHighestEdit: nil,
            wifiEdit: wifi,
            cellularEdit: cellular
        )
        #expect(merged.wifi == .hires)
        #expect(merged.cellular == .exhigh)
    }
}
