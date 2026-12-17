import Foundation
import os.log

/// Adds a single cloud history entry once the engine has played audible audio,
/// for platforms with cloud history. Plugin start and end events use the same playback session.
@MainActor
 public final class CloudHistoryReporter {
    private enum Target: Equatable {
        case qishui(trackID: String)
        case bodian(musicID: String)
    }

    private struct Session {
        let target: Target
        let ticket: UUID
        let credentials: [String: String]
        var listening = PlaybackListeningAccumulator()
        var submitted = false
    }

    private static let log = Logger(subsystem: "com.iodevo.goco", category: "cloud-history")
    private var active: Session?
    private var submission: Task<Void, Never>?

#if canImport(JavaScriptCore)
    private struct PluginSession {
        let adapter: PluginPlatformAdapter
        let revision: UUID
        let ticket: UUID
        let song: JSONValue
        var listening = PlaybackListeningAccumulator()
        var needsRecent: Bool

        @MainActor func submit(_ member: String, _ event: JSONValue) {
            guard adapter.has("reports@1", member) else { return }
            Task { @MainActor in
                guard adapter.revision == revision, MusicProviderContext.shared.ticket == ticket else { return }
                do {
                    _ = try await adapter.call("reports@1", member, [event])
                    if member == "recentPlay" { GoCoMusicKitHooks.notifyPlaybackChanged() }
                } catch { /* Reports never interrupt playback. */ }
            }
        }
    }
    private var plugin: PluginSession?

    func beginPlugin(_ adapter: PluginPlatformAdapter, song: ProviderSong, position: Double, quality: String?) {
        guard plugin == nil, let revision = adapter.revision, song.source.rawValue == adapter.provider.rawValue,
              adapter.has("reports@1", "reportPlayback") || (adapter.hasSession && adapter.has("reports@1", "recentPlay"))
        else { return }
        let session = PluginSession(adapter: adapter, revision: revision, ticket: MusicProviderContext.shared.ticket,
                                    song: PluginModels.json(song), needsRecent: adapter.hasSession && adapter.has("reports@1", "recentPlay"))
        plugin = session
        session.submit("reportPlayback", ["type": "start", "song": session.song, "position": .number(position),
                                          "quality": quality.map(JSONValue.string) ?? .null])
    }
#endif

     public init() {}

     public func begin(_ track: Track, position: TimeInterval = 0, quality: String? = nil) {
#if canImport(JavaScriptCore)
        if !track.provider.isBuiltIn, let adapter = PluginManager.shared.adapter(for: track.provider),
           let song = track.platformSong {
            beginPlugin(adapter, song: song, position: position, quality: quality)
            return
        }
#endif
        let context = MusicProviderContext.shared
        guard active == nil else { return }
        switch track.provider {
        case .qishui:
            let api = QishuiMusicAPI.shared
            guard api.isLoggedIn, let trackID = track.platformSong?.qishui?.trackID else { return }
            active = Session(target: .qishui(trackID: trackID), ticket: context.ticket, credentials: api.credentials)
        case .bodian:
            let api = BodianMusicAPI.shared
            guard api.isLoggedIn, let musicID = track.platformSong?.bodian?.musicID else { return }
            active = Session(target: .bodian(musicID: musicID), ticket: context.ticket, credentials: api.credentials)
        default:
            return
        }
    }

     public func sample(position: TimeInterval, advancing: Bool) {
#if canImport(JavaScriptCore)
        if var session = plugin, session.needsRecent {
            session.listening.sample(position: position, advancing: advancing, uptime: ProcessInfo.processInfo.systemUptime)
            if session.listening.seconds >= 0.25 {
                session.needsRecent = false
                session.submit("recentPlay", session.song)
            }
            plugin = session
        }
#endif
        guard var current = active, !current.submitted else { return }
        current.listening.sample(position: position, advancing: advancing, uptime: ProcessInfo.processInfo.systemUptime)
        if current.listening.seconds >= 0.25 {
            current.submitted = true
            submit(current)
        }
        active = current
    }

    public func discontinuity() {
        active?.listening.discontinuity()
#if canImport(JavaScriptCore)
        plugin?.listening.discontinuity()
#endif
    }

    public func finish(position: Double = 0, progress: Double = 0, duration: Double = 0, completed: Bool = false) {
        active = nil
#if canImport(JavaScriptCore)
        guard let session = plugin else { return }
        plugin = nil
        session.submit("reportPlayback", ["type": "end", "song": session.song, "position": .number(position),
                                           "progress": .number(progress), "duration": .number(duration), "completed": .bool(completed)])
#endif
    }

    private func submit(_ current: Session) {
        let previous = submission
        submission = Task {
            await previous?.value
            do {
                try MusicProviderContext.shared.check(current.ticket)
                switch current.target {
                case .qishui(let trackID):
                    let api = QishuiMusicAPI.shared
                    guard api.credentials == current.credentials else { return }
                    try await api.appendRecentPlay(trackID: trackID)
                case .bodian(let musicID):
                    // Sent as the account that started the song, even if it changes meanwhile.
                    try await BodianMusicAPI.shared.appendRecentPlay(musicID: musicID, account: current.credentials)
                }
                try MusicProviderContext.shared.check(current.ticket)
                GoCoMusicKitHooks.notifyPlaybackChanged()
            } catch is CancellationError {
                return
            } catch {
                Self.log.error("Recent play was not acknowledged")
            }
        }
    }
}
