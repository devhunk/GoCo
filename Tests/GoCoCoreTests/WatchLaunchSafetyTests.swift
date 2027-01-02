import Foundation
import Testing
@testable import GoCoMusicKit

@Suite("Watch Launch Numeric Safety")
struct WatchLaunchSafetyTests {

    // MARK: - SafeNumericConversion

    @Test("milliseconds(fromSeconds:) clamps non-finite, negative and oversized durations")
    func millisecondsClampsDurations() {
        #expect(SafeNumericConversion.milliseconds(fromSeconds: 180.5) == 180_500)
        #expect(SafeNumericConversion.milliseconds(fromSeconds: 0) == 0)
        #expect(SafeNumericConversion.milliseconds(fromSeconds: -3) == 0)
        #expect(SafeNumericConversion.milliseconds(fromSeconds: .nan) == 0)
        #expect(SafeNumericConversion.milliseconds(fromSeconds: .infinity) == 0)
        #expect(SafeNumericConversion.milliseconds(fromSeconds: -.infinity) == 0)
        #expect(SafeNumericConversion.milliseconds(fromSeconds: 1e12) == SafeNumericConversion.maxInt32CompatibleValue)
        #expect(SafeNumericConversion.milliseconds(fromSeconds: .greatestFiniteMagnitude) == SafeNumericConversion.maxInt32CompatibleValue)
        #expect(Int32(exactly: SafeNumericConversion.milliseconds(fromSeconds: 1e12)) != nil)
    }

    @Test("nonNegativeInt clamps non-finite, negative and oversized values")
    func nonNegativeIntClampsValues() {
        #expect(SafeNumericConversion.nonNegativeInt(42.9) == 42)
        #expect(SafeNumericConversion.nonNegativeInt(0) == 0)
        #expect(SafeNumericConversion.nonNegativeInt(-1) == 0)
        #expect(SafeNumericConversion.nonNegativeInt(.nan) == 0)
        #expect(SafeNumericConversion.nonNegativeInt(.infinity) == 0)
        #expect(SafeNumericConversion.nonNegativeInt(.greatestFiniteMagnitude) == SafeNumericConversion.maxInt32CompatibleValue)
    }

    @Test("int64Milliseconds(from:) stays inside Int64 for extreme dates")
    func int64MillisecondsClampsDates() {
        let normal = Date(timeIntervalSince1970: 1_767_320_000)
        #expect(SafeNumericConversion.int64Milliseconds(from: normal) == 1_767_320_000_000)
        #expect(SafeNumericConversion.int64Milliseconds(from: Date(timeIntervalSinceReferenceDate: .nan)) == 0)
        #expect(SafeNumericConversion.int64Milliseconds(from: Date(timeIntervalSinceReferenceDate: .infinity)) == 0)
        #expect(SafeNumericConversion.int64Milliseconds(from: Date(timeIntervalSinceReferenceDate: 1e30))
            == Int64(9_000_000_000_000_000_000))
        #expect(SafeNumericConversion.int64Milliseconds(from: Date(timeIntervalSinceReferenceDate: -1e30))
            == Int64(-9_000_000_000_000_000_000))
    }

    // MARK: - RecentSongPlayRecord

    private func decodeRecentRecord(playTime: Any) throws -> RecentSongPlayRecord {
        let track = Track(
            id: 42,
            localTitle: "测试曲目",
            artists: [ArtistRef(id: 1, name: "歌手")],
            album: AlbumRef(id: 2, name: "专辑", picUrl: nil),
            duration: 200
        )
        let trackObject = try JSONSerialization.jsonObject(with: JSONEncoder().encode(track)) as? [String: Any]
        let payload: [String: Any] = [
            "data": try #require(trackObject),
            "playTime": playTime,
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try JSONDecoder().decode(RecentSongPlayRecord.self, from: data)
    }

    @Test("RecentSongPlayRecord decodes normal millisecond and second timestamps")
    func decodesNormalPlayTime() throws {
        let msRecord = try decodeRecentRecord(playTime: 1_767_320_000_000.0)
        #expect(msRecord.playedAt.timeIntervalSince1970 == 1_767_320_000)
        #expect(msRecord.id.hasPrefix("42-"))

        let secondsRecord = try decodeRecentRecord(playTime: "1767320000")
        #expect(secondsRecord.playedAt.timeIntervalSince1970 == 1_767_320_000)
    }

    @Test("RecentSongPlayRecord falls back to zero for NaN, infinity and junk strings")
    func fallsBackForNonFinitePlayTime() throws {
        for junk in ["nan", "inf", "-inf", "abc", ""] as [Any] {
            let record = try decodeRecentRecord(playTime: junk)
            #expect(record.playedAt.timeIntervalSince1970 == 0)
            #expect(record.id == "42-0")
        }
    }

    @Test("RecentSongPlayRecord id does not trap on huge timestamps")
    func hugeTimestampsDoNotTrap() throws {
        let record = try decodeRecentRecord(playTime: "1e30")
        #expect(!record.id.isEmpty)
        #expect(record.id.hasPrefix("42-"))
    }

    // MARK: - Track duration

    @Test("Track durationMS clamps non-finite and oversized durations")
    func trackDurationClamps() {
        let nanTrack = Track(
            id: 1,
            localTitle: "NaN",
            artists: [],
            album: AlbumRef(id: 1, name: "", picUrl: nil),
            duration: .nan
        )
        #expect(nanTrack.durationMS == 0)

        let hugeTrack = Track(
            id: 2,
            localTitle: "Huge",
            artists: [],
            album: AlbumRef(id: 1, name: "", picUrl: nil),
            duration: 1e12
        )
        #expect(hugeTrack.durationMS == SafeNumericConversion.maxInt32CompatibleValue)
        #expect(Int32(exactly: hugeTrack.durationMS) != nil)
    }

    // MARK: - CloudKit and KVS entitlement checks

    private func makeProvisioningProfileData(entitlements: [String: Any]) throws -> Data {
        let plist = try PropertyListSerialization.data(
            fromPropertyList: ["Entitlements": entitlements],
            format: .xml,
            options: 0
        )
        return Data("CMS-HEADER".utf8) + plist + Data("CMS-SIGNATURE".utf8)
    }

    @Test("CloudKit container check requires both matching container and CloudKit service")
    func cloudKitContainerGrantedMatchesEntitlements() {
        let containerID = "iCloud.com.iodevo.goco"

        let valid: [String: Any] = [
            "com.apple.developer.icloud-container-identifiers": [containerID],
            "com.apple.developer.icloud-services": ["CloudKit"],
        ]
        #expect(CloudSyncEngine.cloudKitContainerGranted(in: valid, containerID: containerID))

        let wildcardBoth: [String: Any] = [
            "com.apple.developer.icloud-container-identifiers": ["iCloud.*"],
            "com.apple.developer.icloud-services": ["*"],
        ]
        #expect(CloudSyncEngine.cloudKitContainerGranted(in: wildcardBoth, containerID: containerID))

        let multipleServices: [String: Any] = [
            "com.apple.developer.icloud-container-identifiers": [containerID],
            "com.apple.developer.icloud-services": ["CloudDocuments", "CloudKit"],
        ]
        #expect(CloudSyncEngine.cloudKitContainerGranted(in: multipleServices, containerID: containerID))

        let missingServices: [String: Any] = [
            "com.apple.developer.icloud-container-identifiers": [containerID],
        ]
        #expect(!CloudSyncEngine.cloudKitContainerGranted(in: missingServices, containerID: containerID))

        let nonCloudKitService: [String: Any] = [
            "com.apple.developer.icloud-container-identifiers": [containerID],
            "com.apple.developer.icloud-services": ["CloudDocuments"],
        ]
        #expect(!CloudSyncEngine.cloudKitContainerGranted(in: nonCloudKitService, containerID: containerID))

        let emptyServices: [String: Any] = [
            "com.apple.developer.icloud-container-identifiers": [containerID],
            "com.apple.developer.icloud-services": [String](),
        ]
        #expect(!CloudSyncEngine.cloudKitContainerGranted(in: emptyServices, containerID: containerID))

        let wrongServiceType: [String: Any] = [
            "com.apple.developer.icloud-container-identifiers": [containerID],
            "com.apple.developer.icloud-services": "CloudKit",
        ]
        #expect(!CloudSyncEngine.cloudKitContainerGranted(in: wrongServiceType, containerID: containerID))

        let wrongContainer: [String: Any] = [
            "com.apple.developer.icloud-container-identifiers": ["iCloud.com.example.other"],
            "com.apple.developer.icloud-services": ["CloudKit"],
        ]
        #expect(!CloudSyncEngine.cloudKitContainerGranted(in: wrongContainer, containerID: containerID))

        let emptyContainers: [String: Any] = [
            "com.apple.developer.icloud-container-identifiers": [String](),
            "com.apple.developer.icloud-services": ["CloudKit"],
        ]
        #expect(!CloudSyncEngine.cloudKitContainerGranted(in: emptyContainers, containerID: containerID))
        #expect(!CloudSyncEngine.cloudKitContainerGranted(in: nil, containerID: containerID))
        #expect(!CloudSyncEngine.cloudKitContainerGranted(in: wildcardBoth, containerID: "   "))

        let wrongContainerType: [String: Any] = [
            "com.apple.developer.icloud-container-identifiers": containerID,
            "com.apple.developer.icloud-services": ["CloudKit"],
        ]
        #expect(!CloudSyncEngine.cloudKitContainerGranted(in: wrongContainerType, containerID: containerID))
    }

    @Test("KVS entitlement check requires a non-empty trimmed identifier string")
    func kvsEntitlementGrantedValidatesIdentifier() {
        #expect(CloudSyncEngine.kvsEntitlementGranted(in: [
            "com.apple.developer.ubiquity-kvstore-identifier": "TEAMID.com.iodevo.goco",
        ]))
        #expect(CloudSyncEngine.kvsEntitlementGranted(in: [
            "com.apple.developer.ubiquity-kvstore-identifier": "  TEAMID.com.iodevo.goco  ",
        ]))
        #expect(!CloudSyncEngine.kvsEntitlementGranted(in: nil))
        #expect(!CloudSyncEngine.kvsEntitlementGranted(in: [:]))
        #expect(!CloudSyncEngine.kvsEntitlementGranted(in: [
            "com.apple.developer.ubiquity-kvstore-identifier": "",
        ]))
        #expect(!CloudSyncEngine.kvsEntitlementGranted(in: [
            "com.apple.developer.ubiquity-kvstore-identifier": "  \n\t ",
        ]))
        #expect(!CloudSyncEngine.kvsEntitlementGranted(in: [
            "com.apple.developer.ubiquity-kvstore-identifier": ["TEAMID.com.iodevo.goco"],
        ]))
        #expect(!CloudSyncEngine.kvsEntitlementGranted(in: [
            "com.apple.developer.ubiquity-kvstore-identifier": 123,
        ]))
    }

    @Test("CloudKit and KVS profile validation parses embedded plist entitlements independently")
    func profileValidationChecksCloudKitAndKVS() throws {
        let containerID = "iCloud.com.iodevo.goco"
        let cloudKitOnly = try makeProvisioningProfileData(entitlements: [
            "com.apple.developer.icloud-container-identifiers": [containerID],
            "com.apple.developer.icloud-services": ["CloudKit"],
        ])
        #expect(CloudSyncEngine.canUseCloudKit(
            environment: [:],
            configuredContainerID: containerID,
            provisioningProfileData: cloudKitOnly,
            receiptURL: nil,
            allowsMissingProfileWithoutReceipt: false
        ))
        #expect(!CloudSyncEngine.canUseKVS(
            environment: [:],
            provisioningProfileData: cloudKitOnly,
            receiptURL: nil,
            allowsMissingProfileWithoutReceipt: false
        ))

        let kvsOnly = try makeProvisioningProfileData(entitlements: [
            "com.apple.developer.icloud-container-identifiers": [containerID],
            "com.apple.developer.ubiquity-kvstore-identifier": "TEAMID.com.iodevo.goco",
        ])
        #expect(!CloudSyncEngine.canUseCloudKit(
            environment: [:],
            configuredContainerID: containerID,
            provisioningProfileData: kvsOnly,
            receiptURL: nil,
            allowsMissingProfileWithoutReceipt: false
        ))
        #expect(CloudSyncEngine.canUseKVS(
            environment: [:],
            provisioningProfileData: kvsOnly,
            receiptURL: nil,
            allowsMissingProfileWithoutReceipt: false
        ))

        let both = try makeProvisioningProfileData(entitlements: [
            "com.apple.developer.icloud-container-identifiers": [containerID],
            "com.apple.developer.icloud-services": ["*"],
            "com.apple.developer.ubiquity-kvstore-identifier": "TEAMID.com.iodevo.goco",
        ])
        #expect(CloudSyncEngine.canUseCloudKit(
            environment: [:],
            configuredContainerID: containerID,
            provisioningProfileData: both,
            receiptURL: nil,
            allowsMissingProfileWithoutReceipt: false
        ))
        #expect(CloudSyncEngine.canUseKVS(
            environment: [:],
            provisioningProfileData: both,
            receiptURL: nil,
            allowsMissingProfileWithoutReceipt: false
        ))

        let corrupt = Data("not-a-plist".utf8)
        let appStoreReceipt = URL(fileURLWithPath: "/StoreKit/receipt")
        #expect(!CloudSyncEngine.canUseCloudKit(
            environment: [:],
            configuredContainerID: containerID,
            provisioningProfileData: corrupt,
            receiptURL: appStoreReceipt,
            receiptFileExists: { _ in true },
            allowsMissingProfileWithoutReceipt: false
        ))
        #expect(!CloudSyncEngine.canUseKVS(
            environment: [:],
            provisioningProfileData: corrupt,
            receiptURL: appStoreReceipt,
            receiptFileExists: { _ in true },
            allowsMissingProfileWithoutReceipt: false
        ))
        #expect(!CloudSyncEngine.canUseCloudKit(
            environment: [:],
            configuredContainerID: containerID,
            provisioningProfileData: Data(),
            receiptURL: appStoreReceipt,
            receiptFileExists: { _ in true },
            allowsMissingProfileWithoutReceipt: true
        ))
        #expect(!CloudSyncEngine.canUseKVS(
            environment: [:],
            provisioningProfileData: Data(),
            receiptURL: appStoreReceipt,
            receiptFileExists: { _ in true },
            allowsMissingProfileWithoutReceipt: true
        ))
    }

    @Test("Missing profile on device requires an existing App Store or TestFlight receipt")
    func missingProfileOnDeviceValidatesStoreReceipt() {
        let containerID = "iCloud.com.iodevo.goco"
        let appStoreReceipt = URL(fileURLWithPath: "/StoreKit/receipt")
        let uppercaseReceipt = URL(fileURLWithPath: "/StoreKit/Receipt")
        let testFlightReceipt = URL(fileURLWithPath: "/StoreKit/sandboxReceipt")
        let invalidReceipt = URL(fileURLWithPath: "/StoreKit/customReceipt")

        for validURL in [appStoreReceipt, uppercaseReceipt, testFlightReceipt] {
            #expect(CloudSyncEngine.canUseCloudKit(
                environment: [:],
                configuredContainerID: containerID,
                provisioningProfileData: nil,
                receiptURL: validURL,
                receiptFileExists: { $0 == validURL.path },
                allowsMissingProfileWithoutReceipt: false
            ))
            #expect(CloudSyncEngine.canUseKVS(
                environment: [:],
                provisioningProfileData: nil,
                receiptURL: validURL,
                receiptFileExists: { $0 == validURL.path },
                allowsMissingProfileWithoutReceipt: false
            ))
        }

        // Sideloaded / unsigned IPA: missing or non-store receipt must stay disabled.
        for url in [nil, appStoreReceipt, testFlightReceipt, invalidReceipt] as [URL?] {
            let exists: (String) -> Bool = { path in
                url == invalidReceipt && path == invalidReceipt.path
            }
            #expect(!CloudSyncEngine.canUseCloudKit(
                environment: [:],
                configuredContainerID: containerID,
                provisioningProfileData: nil,
                receiptURL: url,
                receiptFileExists: exists,
                allowsMissingProfileWithoutReceipt: false
            ))
            #expect(!CloudSyncEngine.canUseKVS(
                environment: [:],
                provisioningProfileData: nil,
                receiptURL: url,
                receiptFileExists: exists,
                allowsMissingProfileWithoutReceipt: false
            ))
        }
    }

    @Test("Simulator/macOS allows missing profile, while test hosts always stay disabled")
    func simulatorAndTestHostBehavior() throws {
        let containerID = "iCloud.com.iodevo.goco"
        let validProfile = try makeProvisioningProfileData(entitlements: [
            "com.apple.developer.icloud-container-identifiers": [containerID],
            "com.apple.developer.icloud-services": ["CloudKit"],
            "com.apple.developer.ubiquity-kvstore-identifier": "TEAMID.com.iodevo.goco",
        ])

        #expect(CloudSyncEngine.canUseCloudKit(
            environment: [:],
            configuredContainerID: containerID,
            provisioningProfileData: nil,
            receiptURL: nil,
            allowsMissingProfileWithoutReceipt: true
        ))
        #expect(!CloudSyncEngine.canUseCloudKit(
            environment: [:],
            configuredContainerID: "  ",
            provisioningProfileData: nil,
            receiptURL: nil,
            allowsMissingProfileWithoutReceipt: true
        ))
        #expect(CloudSyncEngine.canUseKVS(
            environment: [:],
            provisioningProfileData: nil,
            receiptURL: nil,
            allowsMissingProfileWithoutReceipt: true
        ))

        for testEnv in [["XCTestConfigurationFilePath": "/tmp/test.xctestconfiguration"], ["SWIFT_TESTING": "1"]] {
            #expect(!CloudSyncEngine.canUseCloudKit(
                environment: testEnv,
                configuredContainerID: containerID,
                provisioningProfileData: validProfile,
                receiptURL: URL(fileURLWithPath: "/StoreKit/receipt"),
                receiptFileExists: { _ in true },
                allowsMissingProfileWithoutReceipt: true
            ))
            #expect(!CloudSyncEngine.canUseKVS(
                environment: testEnv,
                provisioningProfileData: validProfile,
                receiptURL: URL(fileURLWithPath: "/StoreKit/receipt"),
                receiptFileExists: { _ in true },
                allowsMissingProfileWithoutReceipt: true
            ))
        }
    }
}
