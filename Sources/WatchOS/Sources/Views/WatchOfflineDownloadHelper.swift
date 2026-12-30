import GoCoMusicKit
import Foundation

/// Resolves playable streams and enqueues offline downloads into `WatchOfflineManager`
/// across all 5 platforms, preserving the Qishui APFS CoW offline invariant.
@MainActor
final class WatchOfflineDownloadCoordinator: ObservableObject {
    static let shared = WatchOfflineDownloadCoordinator()

    @Published private(set) var resolvingTrackIDs: Set<Int> = []
    @Published private(set) var activePlaylistDownloads: [Int: (completed: Int, total: Int)] = [:]
    @Published var lastStatusMessage: String?

    private init() {}

    func isBusy(trackID: Int) -> Bool {
        resolvingTrackIDs.contains(trackID) || WatchOfflineManager.shared.activeDownloads[trackID] != nil
    }

    func downloadTrack(_ track: Track, playlistID: Int? = nil) async {
        let offline = WatchOfflineManager.shared
        if offline.isOffline(track) {
            lastStatusMessage = "“\(track.name)”已在“已下载”中"
            return
        }
        guard !resolvingTrackIDs.contains(track.id), offline.activeDownloads[track.id] == nil else {
            return
        }

        resolvingTrackIDs.insert(track.id)
        defer { resolvingTrackIDs.remove(track.id) }

        let quality = offline.config.qualityPolicy.offlineDownloadQuality
        let lyrics = try? await WatchMusicCatalogService.shared.fetchLyrics(for: track)

        do {
            try await resolveAndEnqueue(
                track: track,
                quality: quality,
                lyrics: lyrics,
                playlistID: playlistID
            )
            lastStatusMessage = "已加入下载队列：\(track.name)"
        } catch {
            lastStatusMessage = "无法下载：\(error.localizedDescription)"
        }
    }

    func downloadPlaylist(_ tracks: [Track], playlistID: Int) async {
        guard !tracks.isEmpty else { return }
        guard activePlaylistDownloads[playlistID] == nil else { return }

        let offline = WatchOfflineManager.shared
        let pending = tracks.filter { !offline.isOffline($0) }
        guard !pending.isEmpty else {
            lastStatusMessage = "此播放列表中的歌曲已全部下载"
            return
        }

        activePlaylistDownloads[playlistID] = (0, pending.count)
        defer { activePlaylistDownloads.removeValue(forKey: playlistID) }

        var succeeded = 0
        for (index, track) in pending.enumerated() {
            if Task.isCancelled { break }
            await downloadTrack(track, playlistID: playlistID)
            if offline.isOffline(track) || offline.activeDownloads[track.id] != nil {
                succeeded += 1
            }
            activePlaylistDownloads[playlistID] = (index + 1, pending.count)
        }

        lastStatusMessage = succeeded > 0
            ? "已将播放列表中的 \(succeeded) 首歌曲加入下载队列"
            : "未在播放列表中找到可下载的音源"
    }

    private func resolveAndEnqueue(
        track: Track,
        quality: AudioQuality,
        lyrics: LyricResponse?,
        playlistID: Int?
    ) async throws {
        let offline = WatchOfflineManager.shared
        let duration = track.duration > 0 ? track.duration : 1

        if track.provider != .netease {
            PlatformMusicAPI.shared.restore(track)
        }

        // 1. Qishui encrypted track: save APFS CoW clone BEFORE discardWatchPreparation.
        if track.provider == .qishui,
           let trackID = track.platformSong?.qishui?.trackID,
           !trackID.isEmpty,
           QishuiMusicAPI.shared.isLoggedIn {
            let api = QishuiMusicAPI.shared
            defer { api.discardWatchPreparation(trackID: trackID, quality: quality) }
            let resource = try await api.playback(trackID: trackID, quality: quality)
            if let rawURL = URL(string: resource.url), let localFile = QishuiAudio.localURL(rawURL) {
                try await offline.saveQishuiDecryptedOffline(
                    track: track,
                    preparedFileURL: localFile,
                    quality: resource.level,
                    duration: duration,
                    lyrics: lyrics,
                    playlistID: playlistID,
                    isPinned: true
                )
                return
            }
            if let remoteURL = track.remotePlaybackURL(resource.url) {
                offline.enqueueDownload(
                    track,
                    from: remoteURL,
                    quality: resource.level,
                    format: inferredFormat(for: remoteURL),
                    duration: duration,
                    lyrics: lyrics,
                    playlistID: playlistID,
                    isPinned: true
                )
                return
            }
        }

        // 2. Official NetEase / QQ / KuGou / BoDian / Bilibili stream.
        if let official = try? await resolveOfficialRemoteURL(for: track, quality: quality) {
            if track.provider == .bilibili, let localFile = BilibiliAudio.localURL(official.url) {
                try await offline.saveLocalAudioOffline(
                    track: track,
                    localFileURL: localFile,
                    provider: .bilibili,
                    quality: official.quality,
                    format: inferredFormat(for: localFile),
                    duration: duration,
                    lyrics: lyrics,
                    playlistID: playlistID,
                    isPinned: true
                )
                return
            }
            if isAllowedDownloadURL(official.url) {
                offline.enqueueDownload(
                    track,
                    from: official.url,
                    quality: official.quality,
                    format: inferredFormat(for: official.url),
                    duration: duration,
                    lyrics: lyrics,
                    playlistID: playlistID,
                    isPinned: true
                )
                return
            }
        }

        // Plugin runtime, package files and credentials remain on iPhone.
        let attemptedPluginProxy = PluginSourceDirectory.shared.descriptor(for: track.provider) != nil
        if attemptedPluginProxy,
           let proxy = try? await WatchCompanionClient.shared.requestPluginStream(
                for: track,
                quality: quality
           ),
           let url = proxy.streamURL,
           isAllowedDownloadURL(url) {
            offline.enqueueDownload(
                track,
                from: url,
                quality: proxy.quality ?? quality,
                format: inferredFormat(for: url),
                duration: duration,
                lyrics: lyrics,
                playlistID: playlistID,
                isPinned: true
            )
            return
        }

        // 3. Cross-platform Unblock fallback.
        let resolution = await UnblockResolver.resolve(
            track,
            quality: quality,
            purpose: .playback,
            platformOrder: GoCoMusicKitHooks.platformOrderProvider()
        )
        if let source = resolution.source {
            if let localQishui = QishuiAudio.localURL(source.url) {
                try await offline.saveQishuiDecryptedOffline(
                    track: track,
                    preparedFileURL: localQishui,
                    quality: source.quality ?? quality,
                    duration: duration,
                    lyrics: lyrics,
                    playlistID: playlistID,
                    isPinned: true
                )
                return
            }
            if isAllowedDownloadURL(source.url) {
                offline.enqueueDownload(
                    track,
                    from: source.url,
                    quality: source.quality ?? quality,
                    format: inferredFormat(for: source.url),
                    duration: duration,
                    lyrics: lyrics,
                    playlistID: playlistID,
                    isPinned: true
                )
                return
            }
        }

        // 4. iPhone companion custom-unblock proxy when reachable.
        if !attemptedPluginProxy,
           WatchCompanionClient.shared.isReachable,
           let proxy = try? await WatchCompanionClient.shared.requestCustomUnblock(for: track, quality: quality),
           let url = proxy.streamURL,
           isAllowedDownloadURL(url) {
            offline.enqueueDownload(
                track,
                from: url,
                quality: proxy.quality ?? quality,
                format: inferredFormat(for: url),
                duration: duration,
                lyrics: lyrics,
                playlistID: playlistID,
                isPinned: true
            )
            return
        }

        throw WatchCatalogError.unavailable
    }

    private func resolveOfficialRemoteURL(
        for track: Track,
        quality: AudioQuality
    ) async throws -> (url: URL, quality: AudioQuality)? {
        let provider = track.provider
        guard MusicProvider.hasLiveSession(provider) || provider == .bodian || provider == .bilibili else { return nil }

        switch provider {
        case .netease:
            let data = try await MusicProviderContext.scope(.netease) {
                try await NeteaseAPI.preferredSongURL(id: track.id, quality: quality, alwaysHighest: false)
            }
            guard let data,
                  data.freeTrialInfo == nil,
                  data.code == nil || data.code == 200,
                  let address = data.url,
                  let url = track.remotePlaybackURL(address) else {
                return nil
            }
            return (url, data.resolvedAudioQuality ?? quality)

        case .qq, .kugou, .bodian:
            let data = try await MusicProviderContext.scope(provider) {
                try await PlatformMusicAPI.shared.songURLs(ids: [track.id], level: quality.rawValue).first
            }
            guard let data,
                  data.freeTrialInfo == nil,
                  data.code == nil || data.code == 200,
                  let address = data.url,
                  let url = track.remotePlaybackURL(address) else {
                return nil
            }
            return (url, data.resolvedAudioQuality ?? quality)

        case .bilibili:
            let data = try await MusicProviderContext.scope(.bilibili) {
                try await PlatformMusicAPI.shared.songURLs(ids: [track.id], level: quality.rawValue).first
            }
            guard let data,
                  data.freeTrialInfo == nil,
                  data.code == nil || data.code == 200,
                  let address = data.url else {
                return nil
            }
            if let rawURL = URL(string: address), let localURL = BilibiliAudio.localURL(rawURL) {
                return (localURL, data.resolvedAudioQuality ?? quality)
            }
            guard let url = track.remotePlaybackURL(address) else {
                return nil
            }
            return (url, data.resolvedAudioQuality ?? quality)

        case .qishui:
            return nil
        default:
            return nil
        }
    }

    private func isAllowedDownloadURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              url.host != nil else { return false }
        return true
    }

    private func inferredFormat(for url: URL) -> OfflineAudioFormat {
        switch url.pathExtension.lowercased() {
        case "flac": return .flac
        case "mp3": return .mp3
        default: return .m4a
        }
    }
}
