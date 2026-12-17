#if canImport(JavaScriptCore)
import CryptoKit
import Foundation
import Testing
@testable import GoCoMusicKit

@Suite("Plugin CloudKit transport")
struct PluginCloudTransportTests {
    @Test(arguments: [false, true])
    @MainActor func unavailableCloudCannotMasqueradeAsAnEmptyCatalog(productEnabled: Bool) async {
        let engine = CloudSyncEngine(cloudKitEnabled: !productEnabled, useKVS: false, isEnabled: productEnabled)
        let data = Data("fixture".utf8)
        let digest = Data(SHA256.hash(data: data)).hexString
        let unavailable = CloudSyncEngine.CloudSyncError.unavailable
        await #expect(throws: unavailable) { _ = try await engine.pluginCloudAccount() }
        await #expect(throws: unavailable) { _ = try await engine.fetchPluginCatalog() }
        await #expect(throws: unavailable) { try await engine.savePluginCatalog(data, replacing: nil) }
        await #expect(throws: unavailable) { _ = try await engine.fetchPluginPackage(digest) }
        await #expect(throws: unavailable) { try await engine.storePluginPackage(data, digest: digest) }
        await #expect(throws: unavailable) { try await engine.deletePluginPackage(digest) }
        #expect(!engine.isCloudAvailable)
        #expect(engine.lastSyncDate == nil)
    }

    @Test func verifiesAssetBytesBeforeUse() async throws {
        let data = Data("fixture".utf8)
        let digest = Data(SHA256.hash(data: data)).hexString
        try await CloudSyncEngine.validatePluginPackage(data, digest: digest)
        await #expect(throws: CloudSyncEngine.CloudSyncError.self) {
            try await CloudSyncEngine.validatePluginPackage(Data("changed".utf8), digest: digest)
        }
        await #expect(throws: CloudSyncEngine.CloudSyncError.self) {
            try await CloudSyncEngine.validatePluginPackage(Data(), digest: Data(SHA256.hash(data: Data())).hexString)
        }
    }
}
#endif
