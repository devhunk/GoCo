#if canImport(JavaScriptCore)
import Foundation

/// A plugin source taking part in GoCo's unblock/alternative audio resolver.
struct PluginAudioSource: UnblockSource, @unchecked Sendable {
    let adapter: PluginPlatformAdapter
    let id: AudioSourceID

    @MainActor
    init(adapter: PluginPlatformAdapter) {
        self.adapter = adapter
        id = AudioSourceID(rawValue: adapter.provider.rawValue)!
    }

    func isAvailable() async -> Bool {
        await adapter.isAudioAvailable()
    }

    func isSignedIn() async -> Bool {
        await adapter.hasSession
    }

    func resolve(_ query: UnblockQuery, quality: AudioQuality) async throws -> UnblockStream? {
        try await adapter.resolveUnblock(query, quality: quality)
    }

    func qualityOptions(_ query: UnblockQuery) async throws -> [AudioQualityOption] {
        try await adapter.unblockQualityOptions(query)
    }
}
#endif
