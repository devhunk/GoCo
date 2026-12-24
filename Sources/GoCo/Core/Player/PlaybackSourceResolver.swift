import AVFoundation
import Foundation
import GoCoMusicKit

/// The one way every platform's track turns into something playable, on both
/// iOS and macOS: the track's own platform, then imported sources and the
/// other platforms, then the platform's preview. Every step that fails leaves
/// a reason.
@MainActor
enum PlaybackSourceResolver {
    struct Official {
        var data: SongURLData?
        var error: Error?

        var isConnectivityFailure: Bool { error.map(ConnectivityFailure.matches) ?? false }
    }

    struct Resolution {
        var url: URL?
        /// The platform's answer, when its stream is the one to play.
        var data: SongURLData?
        var unblock: ResolvedAudioSource?
        var attemptedSources: Set<AudioSourceID> = []
        var failure: PlaybackFailure

        var isTrial: Bool { unblock == nil && data?.freeTrialInfo != nil }
    }

    /// An imported file stands in for the platform's own answer.
    struct LocalFileError: LocalizedError {
        var errorDescription: String? { String(localized: "本地文件已不存在，请重新导入") }
    }

    static func official(_ track: Track) async -> Official {
        // An imported file is its own source and has no platform behind it.
        if track.isGoCoLocal {
            let url = await localFileURL(for: track)
            guard let url else { return Official(data: nil, error: LocalFileError()) }
            // Build the platform-shaped answer the player already understands.
            let payload: [String: Any] = [
                "id": track.id, "url": url.absoluteString, "type": url.pathExtension,
                "time": Int(track.duration * 1000),
            ]
            let data = (try? JSONSerialization.data(withJSONObject: payload))
                .flatMap { try? JSONDecoder().decode(SongURLData.self, from: $0) }
            return Official(data: data, error: nil)
        }
        let settings = SettingsManager.shared
        let startedAt = Date()
        do {
            let data = try await NeteaseAPI.preferredSongURL(
                id: track.id, quality: settings.preferredPlaybackQuality,
                alwaysHighest: settings.prefersHighestQuality)
            let elapsedMS = GoCoRunLog.elapsedMS(since: startedAt)
            GoCoRunLog.debug(
                .playback,
                "official trackID=\(track.id) provider=\(track.provider.rawValue) quality=\(settings.preferredPlaybackQuality.rawValue) hasURL=\(data?.url != nil) trial=\(data?.freeTrialInfo != nil) served=\(data?.resolvedAudioQuality?.rawValue ?? data?.level ?? "-") br=\(data?.br ?? 0) elapsedMs=\(elapsedMS)"
            )
            return Official(data: data, error: nil)
        } catch {
            if !(error is CancellationError) && (error as? URLError)?.code != .cancelled {
                GoCoRunLog.warning(
                    .playback,
                    "official-failed trackID=\(track.id) provider=\(track.provider.rawValue) quality=\(settings.preferredPlaybackQuality.rawValue) reason=\(GoCoRunLog.describe(error)) elapsedMs=\(GoCoRunLog.elapsedMS(since: startedAt))"
                )
            }
            return Official(error: error)
        }
    }

    /// - Parameter official: the platform's answer when the caller already has
    ///   it; pass a failed one to go straight to the other sources.
    static func resolve(_ track: Track, official known: Official? = nil,
                        excluding excluded: Set<AudioSourceID> = [],
                        purpose: UnblockResolver.Purpose = .playback) async -> Resolution {
        let official: Official
        if let known { official = known } else { official = await Self.official(track) }
        // An imported file never falls through to other platforms' streams.
        if track.isGoCoLocal {
            let url = official.data?.url.flatMap(URL.init(string:))
            return Resolution(
                url: url,
                data: official.data,
                failure: PlaybackFailure(platform: Self.platformName(track), official: official.error?.localizedDescription)
            )
        }
        let url = official.data?.url.flatMap { track.playbackURL($0) }
        var failure = PlaybackFailure(platform: platformName(track), official: reason(official, url: url, track: track))
        if let url, official.data?.freeTrialInfo == nil {
            GoCoRunLog.debug(
                .playback,
                "resolve trackID=\(track.id) provider=\(track.provider.rawValue) outcome=official served=\(official.data?.resolvedAudioQuality?.rawValue ?? official.data?.level ?? "-")"
            )
            return Resolution(url: url, data: official.data, failure: failure)
        }
        GoCoRunLog.debug(
            .unblock,
            "resolve-fallback trackID=\(track.id) provider=\(track.provider.rawValue) officialReason=\(failure.official ?? "none") excludedCount=\(excluded.count)"
        )
        let replacement = await UnblockResolver.resolve(
            track, quality: SettingsManager.shared.preferredPlaybackQuality,
            excluding: excluded, purpose: purpose)
        failure.sources = replacement.failures
        if let source = replacement.source {
            GoCoRunLog.debug(
                .playback,
                "resolve trackID=\(track.id) provider=\(track.provider.rawValue) outcome=unblock source=\(source.id.rawValue) quality=\(source.quality?.rawValue ?? "-") attempted=\(replacement.attemptedSources.count) failed=\(replacement.failures.count)"
            )
            return Resolution(url: source.url, unblock: source,
                              attemptedSources: replacement.attemptedSources, failure: failure)
        }
        GoCoRunLog.debug(
            .playback,
            "resolve trackID=\(track.id) provider=\(track.provider.rawValue) outcome=\(url == nil ? "none" : "trial-fallback") attempted=\(replacement.attemptedSources.count) failed=\(replacement.failures.count)"
        )
        return Resolution(url: url, data: url == nil ? nil : official.data,
                          attemptedSources: replacement.attemptedSources, failure: failure)
    }

    static func platformName(_ track: Track) -> String {
        if track.isGoCoLocal { return String(localized: "本地文件") }
        return (track.platformSong.flatMap { MusicProvider(rawValue: $0.source.rawValue) } ?? .netease).name
    }

    /// The library file behind an imported track, when it still exists.
    static func localFileURL(for track: Track) async -> URL? {
        guard let record = await LocalTrackLibrary.shared.record(for: track.id) else { return nil }
        let url = record.audioURL(in: LocalTrackLibrary.shared.directory)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    private static func reason(_ official: Official, url: URL?, track: Track) -> String? {
        if let error = official.error { return PlaybackFailure.describe(error) }
        if official.data?.freeTrialInfo != nil { return String(localized: "仅提供试听片段") }
        guard url == nil else { return nil }
        if let reason = track.playability(privilege: nil, isLoggedIn: AccountStore.shared.isLoggedIn,
                                          vipType: AccountStore.shared.vipType).reason { return reason }
        if track.platformSong == nil {
            return NeteaseRefusal.describe(code: official.data?.code, fee: official.data?.fee ?? 0)
        }
        return String(localized: "没有返回播放地址")
    }
}
