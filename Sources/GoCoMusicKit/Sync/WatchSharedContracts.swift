import Foundation

extension AudioQuality: Codable, @unchecked Sendable {}

extension LyricResponse.LyricBody: Equatable, @unchecked Sendable {
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.lyric == rhs.lyric
    }
}

extension LyricContributor: Equatable, @unchecked Sendable {
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.nickname == rhs.nickname
    }
}

extension LyricResponse: Equatable, @unchecked Sendable {
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.lrc == rhs.lrc
            && lhs.tlyric == rhs.tlyric
            && lhs.romalrc == rhs.romalrc
            && lhs.yrc == rhs.yrc
            && lhs.ytlrc == rhs.ytlrc
            && lhs.yromalrc == rhs.yromalrc
            && lhs.lyricUser == rhs.lyricUser
            && lhs.transUser == rhs.transUser
            && lhs.nolyric == rhs.nolyric
            && lhs.uncollected == rhs.uncollected
            && lhs.pureMusic == rhs.pureMusic
            && lhs.ttml == rhs.ttml
    }
}

extension Track: @unchecked Sendable {}

// MARK: - App Group & Cloud Identifiers

public enum GoCoAppGroup {
    /// Unconfigured processes (unit tests, previews) get the release product's
    /// group; a shipped product always carries its own `GoCoAppGroup` key.
    public static let defaultIdentifier = "group." + GoCoIdentity.releaseBundleIdentifier
    public static let defaultCloudContainerIdentifier = "iCloud.com.iodevo.goco"
    public static let defaultKeychainGroupSuffix = GoCoIdentity.releaseBundleIdentifier

    public static var identifier: String {
        if let configured = Bundle.main.object(forInfoDictionaryKey: "GoCoAppGroup") as? String {
            let trimmed = configured.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return defaultIdentifier
    }

    public static var cloudContainerIdentifier: String {
        if let configured = Bundle.main.object(forInfoDictionaryKey: "GoCoCloudContainerIdentifier") as? String {
            let trimmed = configured.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return defaultCloudContainerIdentifier
    }

    public static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }

    public static var defaults: UserDefaults? {
        UserDefaults(suiteName: identifier)
    }

    public static let nowPlayingFilename = "watch-now-playing.json"
    public static let artworkThumbFilename = "watch-artwork-thumb.jpg"
    public static let quickPlayFilename = "watch-quick-play.json"

    /// Atomically persists the Now Playing snapshot for Watch widgets / complications.
    /// Silently returns `false` if the App Group container is unavailable (e.g. unit tests without override).
    @discardableResult
    public static func writeNowPlaying(_ snapshot: WatchNowPlayingSnapshot, to directory: URL? = nil) -> Bool {
        guard let root = directory ?? containerURL else { return false }
        return writeJSONAtomically(snapshot, to: root.appendingPathComponent(nowPlayingFilename))
    }

    public static func readNowPlaying(from directory: URL? = nil) -> WatchNowPlayingSnapshot? {
        guard let root = directory ?? containerURL else { return nil }
        return readJSON(WatchNowPlayingSnapshot.self, from: root.appendingPathComponent(nowPlayingFilename))
    }

    @discardableResult
    public static func writeQuickPlay(_ snapshot: WatchQuickPlaySnapshot, to directory: URL? = nil) -> Bool {
        guard let root = directory ?? containerURL else { return false }
        return writeJSONAtomically(snapshot, to: root.appendingPathComponent(quickPlayFilename))
    }

    public static func readQuickPlay(from directory: URL? = nil) -> WatchQuickPlaySnapshot? {
        guard let root = directory ?? containerURL else { return nil }
        return readJSON(WatchQuickPlaySnapshot.self, from: root.appendingPathComponent(quickPlayFilename))
    }

    @discardableResult
    public static func writeArtworkThumbnail(_ jpegData: Data?, to directory: URL? = nil) -> Bool {
        guard let root = directory ?? containerURL else { return false }
        let target = root.appendingPathComponent(artworkThumbFilename)
        guard let jpegData else {
            try? FileManager.default.removeItem(at: target)
            return true
        }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try jpegData.write(to: target, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    public static func artworkThumbnailURL(in directory: URL? = nil) -> URL? {
        guard let root = directory ?? containerURL else { return nil }
        let url = root.appendingPathComponent(artworkThumbFilename)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private static func writeJSONAtomically<T: Encodable>(_ value: T, to url: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(value)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private static func readJSON<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(type, from: data)
    }
}

// MARK: - Playback Route, Mode & Quality Policies

public enum WatchPlaybackRoute: String, Codable, Hashable, Sendable {
    case local
    case remoteIPhone
}

public enum WatchPlaybackMode: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case auto
    case standalone
    case companionRemote

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "自动切换"
        case .standalone: return "仅在 Apple Watch 上播放"
        case .companionRemote: return "优先控制 iPhone"
        }
    }
}

public enum WatchStorageLimit: Int64, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case oneGB = 1_073_741_824
    case twoGB = 2_147_483_648
    case fourGB = 4_294_967_296
    case unlimited = 0

    public var id: Int64 { rawValue }

    public var maxBytes: Int64? {
        self == .unlimited ? nil : rawValue
    }

    public var displayName: String {
        switch self {
        case .oneGB: return "1 GB"
        case .twoGB: return "2 GB"
        case .fourGB: return "4 GB"
        case .unlimited: return "不限"
        }
    }
}

public struct WatchNetworkQualityPolicy: Codable, Equatable, Sendable {
    public var wifiQuality: AudioQuality
    public var cellularQuality: AudioQuality
    public var offlineDownloadQuality: AudioQuality
    public var allowCellularStreaming: Bool
    public var allowCellularDownloads: Bool
    /// How GoCo prepares audio for the watch: default AAC 256 kbps, lower
    /// optional 128 kbps, or the original file untouched.
    public var transferEncoding: WatchTransferEncoding

    /// Decodes older saved configs without the encoding field.
    private enum CodingKeys: String, CodingKey {
        case wifiQuality, cellularQuality, offlineDownloadQuality
        case allowCellularStreaming, allowCellularDownloads, transferEncoding
    }

    public init(
        wifiQuality: AudioQuality = .standard,
        cellularQuality: AudioQuality = .standard,
        offlineDownloadQuality: AudioQuality = .standard,
        allowCellularStreaming: Bool = true,
        allowCellularDownloads: Bool = false,
        transferEncoding: WatchTransferEncoding = .aac256
    ) {
        self.wifiQuality = wifiQuality
        self.cellularQuality = cellularQuality
        self.offlineDownloadQuality = offlineDownloadQuality
        self.allowCellularStreaming = allowCellularStreaming
        self.allowCellularDownloads = allowCellularDownloads
        self.transferEncoding = transferEncoding
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        wifiQuality = (try? c.decode(AudioQuality.self, forKey: .wifiQuality)) ?? .standard
        cellularQuality = (try? c.decode(AudioQuality.self, forKey: .cellularQuality)) ?? .standard
        offlineDownloadQuality = (try? c.decode(AudioQuality.self, forKey: .offlineDownloadQuality)) ?? .standard
        allowCellularStreaming = (try? c.decode(Bool.self, forKey: .allowCellularStreaming)) ?? true
        allowCellularDownloads = (try? c.decode(Bool.self, forKey: .allowCellularDownloads)) ?? false
        transferEncoding = (try? c.decode(WatchTransferEncoding.self, forKey: .transferEncoding)) ?? .aac256
    }
}

/// Preprocessing applied on the iPhone before a file is sent to the watch.
/// The watch only ever receives a lossy-or-plain audio file, so the option
/// shapes both transfer time and watch decode cost.
public enum WatchTransferEncoding: String, Codable, CaseIterable, Identifiable, Sendable, Equatable {
    case aac256
    case aac128
    case original

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .aac256: return String(localized: "AAC 256 kbps")
        case .aac128: return String(localized: "AAC 128 kbps")
        case .original: return String(localized: "原始文件")
        }
    }

    /// The `AVEncoderBitRateKey` value; `nil` means copy the source bytes.
    public var bitRate: Int? {
        switch self {
        case .aac256: return 256_000
        case .aac128: return 128_000
        case .original: return nil
        }
    }
}

// MARK: - Widget / Complication Shared Snapshots

public struct WatchNowPlayingSnapshot: Codable, Equatable, Sendable {
    public let trackID: Int
    public let provider: MusicProvider
    public let title: String
    public let artist: String
    public let album: String
    public let artworkFilename: String?
    /// Dominant artwork RGB color components in `0...1`: `[r, g, b]`.
    public let artworkRGB: [Double]?
    public let isPlaying: Bool
    public let isFavorite: Bool
    public let isOffline: Bool
    public let elapsed: TimeInterval
    public let duration: TimeInterval
    public let route: WatchPlaybackRoute
    public let updatedAt: Date

    public init(
        trackID: Int,
        provider: MusicProvider,
        title: String,
        artist: String,
        album: String,
        artworkFilename: String? = GoCoAppGroup.artworkThumbFilename,
        artworkRGB: [Double]? = nil,
        isPlaying: Bool,
        isFavorite: Bool,
        isOffline: Bool,
        elapsed: TimeInterval,
        duration: TimeInterval,
        route: WatchPlaybackRoute,
        updatedAt: Date = Date()
    ) {
        self.trackID = trackID
        self.provider = provider
        self.title = title
        self.artist = artist
        self.album = album
        self.artworkFilename = artworkFilename
        self.artworkRGB = artworkRGB
        self.isPlaying = isPlaying
        self.isFavorite = isFavorite
        self.isOffline = isOffline
        self.elapsed = elapsed
        self.duration = duration
        self.route = route
        self.updatedAt = updatedAt
    }
}

public struct WatchQuickPlayItem: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let systemImage: String
    public let deepLink: URL

    public init(id: String, title: String, subtitle: String, systemImage: String, deepLink: URL) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.deepLink = deepLink
    }
}

public struct WatchQuickPlaySnapshot: Codable, Equatable, Sendable {
    public let items: [WatchQuickPlayItem]
    public let offlineTrackCount: Int
    public let updatedAt: Date

    public init(items: [WatchQuickPlayItem], offlineTrackCount: Int, updatedAt: Date = Date()) {
        self.items = items
        self.offlineTrackCount = offlineTrackCount
        self.updatedAt = updatedAt
    }
}

// MARK: - Remote Control & Handoff Contracts

public enum WatchRemoteCommand: Codable, Equatable, Sendable {
    case play
    case pause
    case togglePlayPause
    case next
    case previous
    case seek(TimeInterval)
    case setVolume(Float)
    case toggleFavorite(trackID: Int, desired: Bool)
    case setFavorite(track: Track, desired: Bool)
    case jumpToQueueIndex(Int)
    case playTracks([Track], startIndex: Int)
    case setRepeatMode(RepeatMode)
    case setShuffle(Bool)
    case requestStateSnapshot
    /// Watch → iPhone: the watch app has no copy of these tracks, so play
    /// them on the iPhone instead of failing with "还没有传到手表".
    case handoffToIPhone(tracks: [Track], startIndex: Int)

    /// The payload some commands carry is capped to what one wire message
    /// can hold; a longer queue is trimmed around the current track.
    public func fittingPayload(maxBytes: Int = 55_000) -> WatchRemoteCommand {
        let initial: WatchRemoteCommand
        let builder: ([Track], Int) -> WatchRemoteCommand
        let rawTracks: [Track]
        let rawStart: Int
        switch self {
        case .handoffToIPhone(let tracks, let startIndex):
            rawTracks = tracks
            rawStart = startIndex
            builder = { .handoffToIPhone(tracks: $0, startIndex: $1) }
        case .playTracks(let tracks, let startIndex):
            rawTracks = tracks
            rawStart = startIndex
            builder = { .playTracks($0, startIndex: $1) }
        default:
            return self
        }

        var limit = min(rawTracks.count, WatchRemotePlaybackState.defaultMaxQueueWindow)
        if rawTracks.count > limit {
            let capped = WatchRemotePlaybackState.cappedWindow(
                queue: rawTracks, currentIndex: rawStart, maxCount: limit
            )
            initial = builder(capped.tracks, capped.relativeIndex)
        } else {
            initial = self
        }
        var candidate = initial
        let encoder = JSONEncoder()
        while limit > 1,
              let data = try? encoder.encode(candidate),
              data.count > max(1_024, maxBytes - 512) {
            limit = max(1, limit / 2)
            let capped = WatchRemotePlaybackState.cappedWindow(
                queue: rawTracks, currentIndex: rawStart, maxCount: limit
            )
            candidate = builder(capped.tracks, capped.relativeIndex)
        }
        return candidate
    }
}

public struct WatchRemotePlaybackState: Codable, Equatable, Sendable {
    public static let defaultMaxQueueWindow = 40

    public let currentTrack: Track?
    /// Capped queue window around `currentIndex` to keep WatchConnectivity payloads under 60 KB.
    public let queue: [Track]
    /// Index of `currentTrack` within `queue` (`-1` when absent).
    public let currentIndex: Int
    /// Offset of `queue[0]` in the full iPhone queue, used when translating `jumpToQueueIndex`.
    public let queueWindowOffset: Int
    public let isPlaying: Bool
    public let isBuffering: Bool
    public let elapsed: TimeInterval
    public let duration: TimeInterval
    public let volume: Float
    public let isFavorite: Bool
    public let repeatMode: RepeatMode
    public let isShuffled: Bool
    public let updatedAt: Date

    public init(
        currentTrack: Track?,
        queue: [Track],
        currentIndex: Int,
        queueWindowOffset: Int = 0,
        isPlaying: Bool,
        isBuffering: Bool,
        elapsed: TimeInterval,
        duration: TimeInterval,
        volume: Float,
        isFavorite: Bool,
        repeatMode: RepeatMode = .off,
        isShuffled: Bool = false,
        updatedAt: Date = Date()
    ) {
        self.currentTrack = currentTrack
        self.queue = queue
        self.currentIndex = currentIndex
        self.queueWindowOffset = queueWindowOffset
        self.isPlaying = isPlaying
        self.isBuffering = isBuffering
        self.elapsed = elapsed
        self.duration = duration
        self.volume = volume
        self.isFavorite = isFavorite
        self.repeatMode = repeatMode
        self.isShuffled = isShuffled
        self.updatedAt = updatedAt
    }

    /// Slices a full queue to at most `maxCount` tracks centered around `currentIndex`.
    public static func cappedWindow(
        queue: [Track],
        currentIndex: Int,
        maxCount: Int = defaultMaxQueueWindow
    ) -> (tracks: [Track], relativeIndex: Int, offset: Int) {
        guard !queue.isEmpty, maxCount > 0 else { return ([], -1, 0) }
        guard queue.count > maxCount else {
            let safeIndex = queue.indices.contains(currentIndex) ? currentIndex : -1
            return (queue, safeIndex, 0)
        }
        let anchor = queue.indices.contains(currentIndex) ? currentIndex : 0
        let half = maxCount / 2
        var start = max(0, anchor - half)
        let end = min(queue.count, start + maxCount)
        if end - start < maxCount {
            start = max(0, end - maxCount)
        }
        let slice = Array(queue[start..<end])
        let relative = queue.indices.contains(currentIndex) ? (currentIndex - start) : -1
        return (slice, relative, start)
    }

    /// Returns a copy whose queue window is capped to at most `defaultMaxQueueWindow` tracks
    /// and shrunk further until the JSON payload fits within `maxBytes`.
    public func fittingPayload(maxBytes: Int = 52_000) -> WatchRemotePlaybackState {
        var windowLimit = min(queue.count, Self.defaultMaxQueueWindow)
        var candidate: WatchRemotePlaybackState
        if queue.count > Self.defaultMaxQueueWindow {
            let sliced = Self.cappedWindow(queue: queue, currentIndex: currentIndex, maxCount: Self.defaultMaxQueueWindow)
            candidate = WatchRemotePlaybackState(
                currentTrack: currentTrack,
                queue: sliced.tracks,
                currentIndex: sliced.relativeIndex,
                queueWindowOffset: queueWindowOffset + sliced.offset,
                isPlaying: isPlaying,
                isBuffering: isBuffering,
                elapsed: elapsed,
                duration: duration,
                volume: volume,
                isFavorite: isFavorite,
                repeatMode: repeatMode,
                isShuffled: isShuffled,
                updatedAt: updatedAt
            )
        } else {
            candidate = self
        }
        while true {
            if let data = try? JSONEncoder().encode(candidate), data.count <= maxBytes {
                return candidate
            }
            if windowLimit <= 1 {
                return WatchRemotePlaybackState(
                    currentTrack: currentTrack,
                    queue: currentTrack.map { [$0] } ?? [],
                    currentIndex: currentTrack == nil ? -1 : 0,
                    queueWindowOffset: queueWindowOffset + max(0, currentIndex),
                    isPlaying: isPlaying,
                    isBuffering: isBuffering,
                    elapsed: elapsed,
                    duration: duration,
                    volume: volume,
                    isFavorite: isFavorite,
                    repeatMode: repeatMode,
                    isShuffled: isShuffled,
                    updatedAt: updatedAt
                )
            }
            windowLimit = max(1, windowLimit / 2)
            let sliced = Self.cappedWindow(queue: candidate.queue, currentIndex: candidate.currentIndex, maxCount: windowLimit)
            candidate = WatchRemotePlaybackState(
                currentTrack: currentTrack,
                queue: sliced.tracks,
                currentIndex: sliced.relativeIndex,
                queueWindowOffset: candidate.queueWindowOffset + sliced.offset,
                isPlaying: isPlaying,
                isBuffering: isBuffering,
                elapsed: elapsed,
                duration: duration,
                volume: volume,
                isFavorite: isFavorite,
                repeatMode: repeatMode,
                isShuffled: isShuffled,
                updatedAt: updatedAt
            )
        }
    }
}

// MARK: - Offline Transfer, Pin List & Sync Config

public struct WatchPinnedPlaylist: Codable, Equatable, Hashable, Identifiable, Sendable {
    private let rawID: Int64
    public var id: Int { PlatformMusicAPI.watchPlaylistIdentifier(rawID) }
    public var rawPlaylistID: Int64 { rawID }
    public let provider: MusicProvider
    public let name: String
    public let trackCount: Int
    public let coverURL: String?

    private enum CodingKeys: String, CodingKey {
        case id, provider, name, trackCount, coverURL
    }

    public init(id: Int, provider: MusicProvider, name: String, trackCount: Int = 0, coverURL: String? = nil) {
        self.rawID = Int64(id)
        self.provider = provider
        self.name = name
        self.trackCount = trackCount
        self.coverURL = coverURL
    }

    public init(rawID: Int64, provider: MusicProvider, name: String, trackCount: Int = 0, coverURL: String? = nil) {
        self.rawID = rawID
        self.provider = provider
        self.name = name
        self.trackCount = trackCount
        self.coverURL = coverURL
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rawID = try c.decode(Int64.self, forKey: .id)
        provider = try c.decode(MusicProvider.self, forKey: .provider)
        name = try c.decode(String.self, forKey: .name)
        trackCount = try c.decodeIfPresent(Int.self, forKey: .trackCount) ?? 0
        coverURL = try c.decodeIfPresent(String.self, forKey: .coverURL)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(rawID, forKey: .id)
        try c.encode(provider, forKey: .provider)
        try c.encode(name, forKey: .name)
        try c.encode(trackCount, forKey: .trackCount)
        try c.encodeIfPresent(coverURL, forKey: .coverURL)
    }
}

public struct WatchPinList: Codable, Equatable, Sendable {
    public var includeLiked: Bool
    public var includeRecentTop30: Bool
    public var pinnedPlaylists: [WatchPinnedPlaylist]
    public var updatedAt: Date

    public init(
        includeLiked: Bool = true,
        includeRecentTop30: Bool = true,
        pinnedPlaylists: [WatchPinnedPlaylist] = [],
        updatedAt: Date = Date()
    ) {
        self.includeLiked = includeLiked
        self.includeRecentTop30 = includeRecentTop30
        self.pinnedPlaylists = pinnedPlaylists
        self.updatedAt = updatedAt
    }

    public var pinnedPlaylistIDs: Set<Int> {
        Set(pinnedPlaylists.map(\.id))
    }
}

public struct WatchOfflineSyncConfig: Codable, Equatable, Sendable {
    public var iCloudAutoSyncEnabled: Bool
    public var storageLimit: WatchStorageLimit
    public var qualityPolicy: WatchNetworkQualityPolicy
    public var playbackMode: WatchPlaybackMode
    public var pinList: WatchPinList
    public var autoTransferOnCharger: Bool
    /// Legacy field. A storage or quality change must not re-publish a privacy edit.
    public var telemetryEnabled: Bool?
    public var updatedAt: Date

    public var withoutTelemetry: Self {
        var copy = self
        copy.telemetryEnabled = nil
        return copy
    }

    public init(
        iCloudAutoSyncEnabled: Bool = false,
        storageLimit: WatchStorageLimit = .twoGB,
        qualityPolicy: WatchNetworkQualityPolicy = WatchNetworkQualityPolicy(),
        playbackMode: WatchPlaybackMode = .auto,
        pinList: WatchPinList = WatchPinList(),
        autoTransferOnCharger: Bool = true,
        telemetryEnabled: Bool? = nil,
        updatedAt: Date = Date()
    ) {
        self.iCloudAutoSyncEnabled = iCloudAutoSyncEnabled
        self.storageLimit = storageLimit
        self.qualityPolicy = qualityPolicy
        self.playbackMode = playbackMode
        self.pinList = pinList
        self.autoTransferOnCharger = autoTransferOnCharger
        self.telemetryEnabled = telemetryEnabled
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case iCloudAutoSyncEnabled
        case storageLimit
        case qualityPolicy
        case playbackMode
        case pinList
        case autoTransferOnCharger
        case telemetryEnabled
        case updatedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        iCloudAutoSyncEnabled = try container.decode(Bool.self, forKey: .iCloudAutoSyncEnabled)
        storageLimit = try container.decode(WatchStorageLimit.self, forKey: .storageLimit)
        qualityPolicy = try container.decode(WatchNetworkQualityPolicy.self, forKey: .qualityPolicy)
        playbackMode = try container.decode(WatchPlaybackMode.self, forKey: .playbackMode)
        pinList = try container.decode(WatchPinList.self, forKey: .pinList)
        autoTransferOnCharger = try container.decode(Bool.self, forKey: .autoTransferOnCharger)
        telemetryEnabled = try container.decodeIfPresent(Bool.self, forKey: .telemetryEnabled)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    }
}

public struct WatchOfflineTransferManifest: Codable, Equatable, Sendable {
    public static let metadataKey = "watch_offline_manifest"

    public let track: Track
    public let provider: MusicProvider
    /// The source string stored beside the file; `local` for imported files.
    public let sourceName: String
    /// Content identity of the file being transferred (`nil` for older senders).
    public let assetHash: String?
    public let quality: String
    public let format: OfflineAudioFormat
    public let byteCount: Int64
    public let duration: TimeInterval
    public let lyrics: LyricResponse?
    public let artworkURL: String?
    /// Set when a 300×300 JPEG travels as a separate file right after this
    /// audio. The watch stores it only after the audio import succeeded.
    public let artworkName: String?
    public let playlistID: Int?
    public let playlistName: String?
    public let isPinned: Bool
    public let sentAt: Date

    public init(
        track: Track,
        provider: MusicProvider? = nil,
        sourceName: String? = nil,
        assetHash: String? = nil,
        quality: String = AudioQuality.standard.rawValue,
        format: OfflineAudioFormat,
        byteCount: Int64,
        duration: TimeInterval,
        lyrics: LyricResponse? = nil,
        artworkURL: String? = nil,
        artworkName: String? = nil,
        playlistID: Int? = nil,
        playlistName: String? = nil,
        isPinned: Bool = true,
        sentAt: Date = Date()
    ) {
        let resolvedProvider = provider ?? track.provider
        self.track = track
        self.provider = resolvedProvider
        self.sourceName = sourceName ?? resolvedProvider.rawValue
        self.assetHash = assetHash
        self.quality = quality
        self.format = format
        self.byteCount = byteCount
        self.duration = duration
        self.lyrics = lyrics
        self.artworkURL = artworkURL ?? (artworkName == nil ? track.album.picUrl : nil)
        self.artworkName = artworkName
        self.playlistID = playlistID
        self.playlistName = playlistName
        self.isPinned = isPinned
        self.sentAt = sentAt
    }

    private enum CodingKeys: String, CodingKey {
        case track, provider, sourceName, assetHash, quality, format, byteCount, duration
        case lyrics, artworkURL, artworkName, playlistID, playlistName, isPinned, sentAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        track = try c.decode(Track.self, forKey: .track)
        provider = try c.decode(MusicProvider.self, forKey: .provider)
        sourceName = try c.decode(String.self, forKey: .sourceName)
        assetHash = try c.decodeIfPresent(String.self, forKey: .assetHash)
        quality = try c.decode(String.self, forKey: .quality)
        format = try c.decode(OfflineAudioFormat.self, forKey: .format)
        byteCount = try c.decode(Int64.self, forKey: .byteCount)
        duration = try c.decode(TimeInterval.self, forKey: .duration)
        lyrics = try c.decodeIfPresent(LyricResponse.self, forKey: .lyrics)
        artworkURL = try c.decodeIfPresent(String.self, forKey: .artworkURL)
        artworkName = try c.decodeIfPresent(String.self, forKey: .artworkName)
        if let rawPlaylistID = try c.decodeIfPresent(Int64.self, forKey: .playlistID) {
            playlistID = PlatformMusicAPI.watchPlaylistIdentifier(rawPlaylistID)
        } else {
            playlistID = nil
        }
        playlistName = try c.decodeIfPresent(String.self, forKey: .playlistName)
        isPinned = try c.decode(Bool.self, forKey: .isPinned)
        sentAt = try c.decode(Date.self, forKey: .sentAt)
    }

    public func toTransferMetadata() throws -> [String: Any] {
        let data = try JSONEncoder().encode(self)
        return [Self.metadataKey: data]
    }

    public static func decodeTransferMetadata(_ metadata: [String: Any]?) throws -> WatchOfflineTransferManifest {
        guard let data = metadata?[metadataKey] as? Data else {
            throw WatchWireEnvelope.EnvelopeError.invalidPayload
        }
        return try JSONDecoder().decode(WatchOfflineTransferManifest.self, from: data)
    }

    public static func fromTransferMetadata(_ metadata: [String: Any]?) -> WatchOfflineTransferManifest? {
        try? decodeTransferMetadata(metadata)
    }

    /// An older receiver may not understand a field such as format, but can
    /// still identify the exact transfer for an unreadable-file receipt.
    public static func failureReceipt(from metadata: [String: Any]?, reason: String) -> WatchOfflineReceipt? {
        guard let data = metadata?[metadataKey] as? Data,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = (object["track"] as? [String: Any])?["id"] as? Int else { return nil }
        return WatchOfflineReceipt(trackID: id, sourceName: object["sourceName"] as? String ?? "unknown",
                                   assetHash: object["assetHash"] as? String, status: .failed,
                                   failureReason: reason, failureKind: .unreadable)
    }
}

// MARK: - Watch Storage Receipt

/// What the watch reports after it has actually stored a file, not merely
/// received it: the iPhone may only say "已在手表" once this arrives.
public struct WatchOfflineReceipt: Codable, Equatable, Sendable {
    /// `stored` is confirmed and readable; `failed` carries a reason.
    public enum Status: String, Codable, Sendable { case stored, failed }

    /// The machine-readable half of a failure. The human text stays in
    /// `failureReason`; this decides whether the iPhone offers "清理手表"
    /// (insufficient space) or "重试" (everything else).
    public enum FailureKind: String, Codable, Equatable, Sendable {
        case insufficientSpace
        case unreadable
        case other
    }

    public let trackID: Int
    public let sourceName: String
    public let assetHash: String?
    public let status: Status
    public let byteCount: Int64
    public let storedAt: Date
    public let failureReason: String?
    /// `nil` for older watch builds; the failure then reads as `.other`.
    public let failureKind: FailureKind?

    public init(
        trackID: Int,
        sourceName: String,
        assetHash: String?,
        status: Status,
        byteCount: Int64 = 0,
        storedAt: Date = Date(),
        failureReason: String? = nil,
        failureKind: FailureKind? = nil
    ) {
        self.trackID = trackID
        self.sourceName = sourceName
        self.assetHash = assetHash
        self.status = status
        self.byteCount = byteCount
        self.storedAt = storedAt
        self.failureReason = failureReason
        self.failureKind = failureKind
    }

    public init(
        manifest: WatchOfflineTransferManifest,
        status: Status,
        byteCount: Int64,
        failureReason: String? = nil,
        failureKind: FailureKind? = nil
    ) {
        self.init(
            trackID: manifest.track.id,
            sourceName: manifest.sourceName,
            assetHash: manifest.assetHash,
            status: status,
            byteCount: byteCount,
            failureReason: failureReason,
            failureKind: failureKind
        )
    }
}

/// Compact summary of one confirmed offline track stored on the watch.
public struct WatchStoredTrackSummary: Codable, Equatable, Identifiable, Sendable {
    public var id: Int { trackID }
    public let trackID: Int
    public let title: String
    public let artist: String
    public let sourceName: String
    public let byteCount: Int64
    public let stableKey: String?

    public init(
        trackID: Int,
        title: String,
        artist: String,
        sourceName: String,
        byteCount: Int64,
        stableKey: String? = nil
    ) {
        self.trackID = trackID
        self.title = title
        self.artist = artist
        self.sourceName = sourceName
        self.byteCount = byteCount
        self.stableKey = stableKey
    }
}

/// Inventory and capacity summary the watch reports back, so the iPhone can
/// show "已在手表" counts and pre-check free space before queuing transfers.
public struct WatchOfflineInventorySummary: Codable, Equatable, Sendable {
    /// `trackID -> assetHash` for every file the watch can currently play.
    /// A track stored without a hash (an older sender) maps to `""` here, so
    /// absence always means "not on the watch" rather than "unknown".
    public let storedHashes: [Int: String]
    public let usedBytes: Int64
    /// Free bytes reported by the watch. watchOS can report a negative
    /// `volumeAvailableCapacity` when the app is over quota; it is clamped to
    /// zero here so no device shows or pre-checks against a negative size.
    public let availableBytes: Int64?
    public let updatedAt: Date
    /// Optional metadata summaries for tracks currently stored on the watch.
    public let storedTracks: [WatchStoredTrackSummary]?

    public init(
        storedHashes: [Int: String],
        usedBytes: Int64,
        availableBytes: Int64?,
        updatedAt: Date = Date(),
        storedTracks: [WatchStoredTrackSummary]? = nil
    ) {
        self.storedHashes = storedHashes
        self.usedBytes = usedBytes
        self.availableBytes = availableBytes.map { max($0, 0) }
        self.updatedAt = updatedAt
        self.storedTracks = storedTracks
    }

    private enum CodingKeys: String, CodingKey {
        case storedHashes, usedBytes, availableBytes, updatedAt, storedTracks
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        storedHashes = try c.decode([Int: String].self, forKey: .storedHashes)
        usedBytes = try c.decode(Int64.self, forKey: .usedBytes)
        availableBytes = try c.decodeIfPresent(Int64.self, forKey: .availableBytes).map { max($0, 0) }
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        storedTracks = try c.decodeIfPresent([WatchStoredTrackSummary].self, forKey: .storedTracks)
    }

    /// Every playable track on the watch, hash included when known.
    public var storedTrackIDs: Set<Int> { Set(storedHashes.keys) }
}

// MARK: - iPhone Online Proxy Custom Unblock

public struct WatchCustomUnblockRequest: Codable, Equatable, Sendable {
    public let requestID: UUID
    public let track: Track
    public let quality: AudioQuality

    public init(requestID: UUID = UUID(), track: Track, quality: AudioQuality = .standard) {
        self.requestID = requestID
        self.track = track
        self.quality = quality
    }
}

public struct WatchCustomUnblockResponse: Codable, Equatable, Sendable {
    public let requestID: UUID
    public let streamURL: URL?
    public let quality: AudioQuality?
    public let bitrate: Int?
    public let sourceName: String?
    public let errorMessage: String?

    public init(
        requestID: UUID,
        streamURL: URL?,
        quality: AudioQuality? = nil,
        bitrate: Int? = nil,
        sourceName: String? = nil,
        errorMessage: String? = nil
    ) {
        self.requestID = requestID
        self.streamURL = streamURL
        self.quality = quality
        self.bitrate = bitrate
        self.sourceName = sourceName
        self.errorMessage = errorMessage
    }
}

// MARK: - Cloud Account Bundle & Sanitization

public struct WatchPlaybackCheckpoint: Codable, Equatable, Sendable {
    public let currentTrack: Track
    public let queue: [Track]
    public let currentIndex: Int
    public let progress: TimeInterval
    public let repeatMode: RepeatMode
    public let isShuffled: Bool
    public let sourceDeviceName: String
    public let updatedAt: Date

    public init(
        currentTrack: Track,
        queue: [Track],
        currentIndex: Int,
        progress: TimeInterval,
        repeatMode: RepeatMode = .off,
        isShuffled: Bool = false,
        sourceDeviceName: String = "",
        updatedAt: Date = Date()
    ) {
        self.currentTrack = currentTrack
        self.queue = queue
        self.currentIndex = currentIndex
        self.progress = max(0, progress.isFinite ? progress : 0)
        self.repeatMode = repeatMode
        self.isShuffled = isShuffled
        self.sourceDeviceName = sourceDeviceName
        self.updatedAt = updatedAt
    }
}

public struct WatchAccountCloudPayload: Codable, Equatable, Sendable {
    public let accounts: [WatchAccount]
    public let providerOrder: [MusicProvider]
    public let qishuiSignerURL: URL?
    public let updatedAt: Date

    public init(
        accounts: [WatchAccount],
        providerOrder: [MusicProvider] = MusicProvider.allCases,
        qishuiSignerURL: URL? = nil,
        updatedAt: Date = Date()
    ) {
        self.accounts = accounts
        self.providerOrder = Self.normalizedOrder(
            providerOrder,
            preservingAccountProviders: Set(accounts.map(\.provider))
        )
        self.qishuiSignerURL = qishuiSignerURL
        self.updatedAt = updatedAt
    }

    /// Always strips QQ Music `refresh_token` and `refresh_key`, and excludes
    /// credentials for non-native third-party plugin providers that watchOS
    /// cannot restore natively, before persisting or activating on watchOS.
    public static func sanitizedForWatch(_ accounts: [WatchAccount]) -> [WatchAccount] {
        accounts.compactMap { account in
            guard MusicProvider.legacy.contains(account.provider) else { return nil }
            guard account.provider == .qq else { return account }
            var cleaned = account.credentials
            cleaned.removeValue(forKey: "refresh_token")
            cleaned.removeValue(forKey: "refresh_key")
            return WatchAccount(
                provider: account.provider,
                userID: account.userID,
                nickname: account.nickname,
                credentials: cleaned
            )
        }
    }

    public func sanitizedForWatch() -> WatchAccountCloudPayload {
        WatchAccountCloudPayload(
            accounts: Self.sanitizedForWatch(accounts),
            providerOrder: providerOrder,
            qishuiSignerURL: qishuiSignerURL,
            updatedAt: updatedAt
        )
    }

    public static func normalizedOrder(
        _ order: [MusicProvider],
        preservingAccountProviders: Set<MusicProvider> = []
    ) -> [MusicProvider] {
        var result: [MusicProvider] = []
        for provider in order where !result.contains(provider)
            && (MusicProvider.activeBuiltIn.contains(provider)
                || PluginSourceDirectory.shared.descriptor(for: provider) != nil
                || preservingAccountProviders.contains(provider)) {
            result.append(provider)
        }
        for provider in MusicProvider.allCases where !result.contains(provider) {
            result.append(provider)
        }
        for provider in preservingAccountProviders where !result.contains(provider) {
            result.append(provider)
        }
        return result
    }
}

/// GoCo → watch: free space on the watch so a queued transfer that failed
/// with "空间不足" can be retried instead of staying a dead row.
/// GoCo → watch: a playlist was deleted on the iPhone. The watch drops its
/// copy of the membership; audio that only that playlist referenced is
/// reclaimed by the next cold-start sweep or quota pass, so deleting a
/// playlist never destroys bytes a player might still be reading.
public struct WatchPlaylistDeletion: Codable, Equatable, Sendable {
    public let playlistID: Int
    public let deletedAt: Date

    private enum CodingKeys: String, CodingKey {
        case playlistID, deletedAt
    }

    public init(playlistID: Int, deletedAt: Date = Date()) {
        self.playlistID = playlistID
        self.deletedAt = deletedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawID = try c.decode(Int64.self, forKey: .playlistID)
        playlistID = PlatformMusicAPI.watchPlaylistIdentifier(rawID)
        deletedAt = try c.decode(Date.self, forKey: .deletedAt)
    }
}

public struct WatchOfflineCleanupRequest: Codable, Equatable, Sendable {
    public enum Scope: String, Codable, Sendable {
        /// Drop files the user did not pin; the resume point is kept.
        case unpinned
    }

    public let scope: Scope
    public let requestedAt: Date

    public init(scope: Scope = .unpinned, requestedAt: Date = Date()) {
        self.scope = scope
        self.requestedAt = requestedAt
    }
}

// MARK: - Plugin catalog

/// Metadata for plugin-provided sources that is safe to mirror to watchOS.
/// The plugin package, JavaScript and credentials stay on iPhone.
public struct WatchPluginSource: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let pluginID: String
    public let pluginName: String
    public let name: String
    public let shortName: String
    public let state: String
    public let features: [String]
    public let glyph: String?
    public let palette: [String]
    public let pluginVersion: String?

    public init(
        id: String,
        pluginID: String,
        pluginName: String,
        name: String,
        shortName: String,
        state: String,
        features: [String] = [],
        glyph: String? = nil,
        palette: [String] = [],
        pluginVersion: String? = nil
    ) {
        self.id = id
        self.pluginID = pluginID
        self.pluginName = pluginName
        self.name = name
        self.shortName = shortName
        self.state = state
        self.features = features
        self.glyph = glyph
        self.palette = palette
        self.pluginVersion = pluginVersion
    }
}

public struct WatchPluginCatalog: Codable, Equatable, Sendable {
    public let sources: [WatchPluginSource]
    public let updatedAt: Date

    public init(sources: [WatchPluginSource] = [], updatedAt: Date = Date()) {
        self.sources = sources
        self.updatedAt = updatedAt
    }

    public func allowsSearch(sourceID: String) -> Bool {
        sources.contains {
            $0.id == sourceID
                && $0.state == "enabled"
                && $0.features.contains("searchSongs")
        }
    }
}

public struct WatchPluginStateChange: Codable, Equatable, Sendable {
    public let sourceID: String
    public let state: String

    public init(sourceID: String, state: String) {
        self.sourceID = sourceID
        self.state = state
    }
}

public struct WatchPluginSearchRequest: Codable, Equatable, Sendable {
    public let requestID: UUID
    public let sourceID: String
    public let keyword: String
    public let type: Int
    public let limit: Int
    public let offset: Int

    public init(requestID: UUID = UUID(), sourceID: String, keyword: String, type: Int = 1, limit: Int = 30, offset: Int = 0) {
        self.requestID = requestID
        self.sourceID = sourceID
        self.keyword = keyword
        self.type = type
        self.limit = limit
        self.offset = offset
    }
}

public struct WatchPluginSearchResponse: Codable, Equatable, Sendable {
    public let requestID: UUID
    public let tracks: [Track]
    public let errorMessage: String?

    public init(requestID: UUID, tracks: [Track] = [], errorMessage: String? = nil) {
        self.requestID = requestID
        self.tracks = tracks
        self.errorMessage = errorMessage
    }
}

public struct WatchPluginLyricsRequest: Codable, Equatable, Sendable {
    public let requestID: UUID
    public let track: Track

    public init(requestID: UUID = UUID(), track: Track) {
        self.requestID = requestID
        self.track = track
    }
}

public struct WatchPluginLyricsResponse: Codable, Equatable, Sendable {
    public let requestID: UUID
    public let lyric: LyricResponse?
    public let errorMessage: String?

    public init(
        requestID: UUID,
        lyric: LyricResponse? = nil,
        errorMessage: String? = nil
    ) {
        self.requestID = requestID
        self.lyric = lyric
        self.errorMessage = errorMessage
    }
}

public struct WatchPluginInstallRequest: Codable, Equatable, Sendable {
    public let requestID: UUID
    public let pluginID: String

    public init(requestID: UUID = UUID(), pluginID: String) {
        self.requestID = requestID
        self.pluginID = pluginID
    }
}

public struct WatchPluginInstallResponse: Codable, Equatable, Sendable {
    public let requestID: UUID
    public let installed: Bool
    public let catalog: WatchPluginCatalog?
    public let errorMessage: String?

    public init(
        requestID: UUID,
        installed: Bool,
        catalog: WatchPluginCatalog? = nil,
        errorMessage: String? = nil
    ) {
        self.requestID = requestID
        self.installed = installed
        self.catalog = catalog
        self.errorMessage = errorMessage
    }
}

public struct WatchPluginPlaylistSummary: Codable, Equatable, Sendable, Identifiable {
    public var id: Int { watchID }
    public let watchID: Int
    public let rawID: Int64
    public let name: String
    public let coverURL: String?
    public let trackCount: Int
    public let isLikedSongsList: Bool
    public let subscribed: Bool

    public init(
        watchID: Int,
        rawID: Int64,
        name: String,
        coverURL: String? = nil,
        trackCount: Int = 0,
        isLikedSongsList: Bool = false,
        subscribed: Bool = false
    ) {
        self.watchID = watchID
        self.rawID = rawID
        self.name = name
        self.coverURL = coverURL
        self.trackCount = trackCount
        self.isLikedSongsList = isLikedSongsList
        self.subscribed = subscribed
    }
}

public struct WatchPluginCatalogRequest: Codable, Equatable, Sendable {
    public enum Action: Codable, Equatable, Sendable {
        case userPlaylists
        case playlistTracks(rawPlaylistID: Int64)
        case dailySongs
        case personalFM
        case likedTrackIDs
        case setFavorite(track: Track, desired: Bool)
    }

    public let requestID: UUID
    public let sourceID: String
    public let action: Action

    public init(requestID: UUID = UUID(), sourceID: String, action: Action) {
        self.requestID = requestID
        self.sourceID = sourceID
        self.action = action
    }
}

public struct WatchPluginCatalogResponse: Codable, Equatable, Sendable {
    public let requestID: UUID
    public let playlists: [WatchPluginPlaylistSummary]?
    public let tracks: [Track]?
    public let likedTrackIDs: [Int]?
    public let saved: Bool?
    public let errorMessage: String?

    public init(
        requestID: UUID,
        playlists: [WatchPluginPlaylistSummary]? = nil,
        tracks: [Track]? = nil,
        likedTrackIDs: [Int]? = nil,
        saved: Bool? = nil,
        errorMessage: String? = nil
    ) {
        self.requestID = requestID
        self.playlists = playlists
        self.tracks = tracks
        self.likedTrackIDs = likedTrackIDs
        self.saved = saved
        self.errorMessage = errorMessage
    }
}

// MARK: - Wire Envelope (with v1 WatchAccountTransfer fallback)

public enum WatchWireEnvelope: Equatable, Sendable {
    public static let currentVersion = 2
    public static let maxPayloadBytes = 60_000

    case accountTransfer(WatchAccountTransfer)
    case accountBundle(WatchAccountCloudPayload)
    case remoteCommand(WatchRemoteCommand)
    case remoteState(WatchRemotePlaybackState)
    case offlineManifest(WatchOfflineTransferManifest)
    case offlineSyncConfig(WatchOfflineSyncConfig)
    /// Watch → iPhone: a file was stored (or failed after receipt).
    case offlineReceipt(WatchOfflineReceipt)
    /// Watch → iPhone: what the watch holds and how much space is left.
    case offlineInventory(WatchOfflineInventorySummary)
    case customUnblockRequest(WatchCustomUnblockRequest)
    case customUnblockResponse(WatchCustomUnblockResponse)
    case syncRequest
    case ack(WatchAccountTransferReply)
    /// GoCo → watch: the ordered membership of one playlist. The audio files
    /// travel separately and may arrive before or after this.
    case playlistManifest(WatchPlaylistManifest)
    /// Watch → GoCo: readiness of every known playlist, recomputed after each
    /// import, deletion or eviction.
    case playlistStatus([WatchPlaylistStatus])
    /// Watch → GoCo: what it actually holds and where its resume point is.
    /// The inventory carries hashes; this carries membership even for files
    /// adopted without one, and lets the iPhone's cold-start GC know which
    /// tracks the watch still needs.
    case offlineTransferState(WatchOfflineTransferState)
    /// GoCo → watch: free space now (drop unpinned files) so a task that
    /// failed with "空间不足" can retry.
    case offlineCleanupRequest(WatchOfflineCleanupRequest)
    /// GoCo → watch: the playlist was deleted on the iPhone; drop its copy
    /// of the membership. The audio stays until a sweep or quota reclaims it.
    case playlistDeletion(WatchPlaylistDeletion)
    case pluginCatalog(WatchPluginCatalog)
    case pluginStateChange(WatchPluginStateChange)
    case pluginSearchRequest(WatchPluginSearchRequest)
    case pluginSearchResponse(WatchPluginSearchResponse)
    case pluginLyricsRequest(WatchPluginLyricsRequest)
    case pluginLyricsResponse(WatchPluginLyricsResponse)
    case pluginInstallRequest(WatchPluginInstallRequest)
    case pluginInstallResponse(WatchPluginInstallResponse)
    case pluginCatalogRequest(WatchPluginCatalogRequest)
    case pluginCatalogResponse(WatchPluginCatalogResponse)
    case feedbackSyncRequest
    case feedbackSnapshot(FeedbackSyncSnapshot)

    public enum EnvelopeError: LocalizedError, Equatable {
        case payloadTooLarge(Int)
        case unsupportedVersion(Int)
        case invalidPayload

        public var errorDescription: String? {
            switch self {
            case .payloadTooLarge(let size):
                return "手表通信数据超出限制（\(size) 字节）。"
            case .unsupportedVersion(let version):
                return "不支持的手表通信协议版本（v\(version)）。"
            case .invalidPayload:
                return "手表通信数据格式无效。"
            }
        }
    }

    private enum Kind: String, Codable {
        case accountTransfer
        case accountBundle
        case remoteCommand
        case remoteState
        case offlineManifest
        case offlineSyncConfig
        case offlineReceipt
        case offlineInventory
        case customUnblockRequest
        case customUnblockResponse
        case syncRequest
        case ack
        /// GoCo → watch: ordered playlist membership (audio follows separately).
        case playlistManifest
        /// Watch → GoCo: how much of each playlist is actually playable here.
        case playlistStatus
        /// Watch → GoCo: stored membership plus the resume checkpoint.
        case offlineTransferState
        /// GoCo → watch: make room now.
        case offlineCleanupRequest
        /// GoCo → watch: drop a deleted playlist's membership.
        case playlistDeletion
        case pluginCatalog
        case pluginStateChange
        case pluginSearchRequest
        case pluginSearchResponse
        case pluginLyricsRequest
        case pluginLyricsResponse
        case pluginInstallRequest
        case pluginInstallResponse
        case pluginCatalogRequest
        case pluginCatalogResponse
        case feedbackSyncRequest
        case feedbackSnapshot
    }

    private struct WireFrame: Codable {
        let envelopeVersion: Int
        let kind: Kind
        let accountTransfer: WatchAccountTransfer?
        let accountBundle: WatchAccountCloudPayload?
        let remoteCommand: WatchRemoteCommand?
        let remoteState: WatchRemotePlaybackState?
        let offlineManifest: WatchOfflineTransferManifest?
        let offlineSyncConfig: WatchOfflineSyncConfig?
        let offlineReceipt: WatchOfflineReceipt?
        let offlineInventory: WatchOfflineInventorySummary?
        let customUnblockRequest: WatchCustomUnblockRequest?
        let customUnblockResponse: WatchCustomUnblockResponse?
        let ack: WatchAccountTransferReply?
        /// Optional vars with no explicit default get a `nil` default in the
        /// synthesized memberwise init, so the long-standing call sites above
        /// keep compiling while new kinds carry their own payloads.
        var playlistManifest: WatchPlaylistManifest?
        var playlistStatus: [WatchPlaylistStatus]?
        var offlineTransferState: WatchOfflineTransferState?
        var offlineCleanupRequest: WatchOfflineCleanupRequest?
        var playlistDeletion: WatchPlaylistDeletion?
        var pluginCatalog: WatchPluginCatalog? = nil
        var pluginStateChange: WatchPluginStateChange? = nil
        var pluginSearchRequest: WatchPluginSearchRequest? = nil
        var pluginSearchResponse: WatchPluginSearchResponse? = nil
        var pluginLyricsRequest: WatchPluginLyricsRequest? = nil
        var pluginLyricsResponse: WatchPluginLyricsResponse? = nil
        var pluginInstallRequest: WatchPluginInstallRequest? = nil
        var pluginInstallResponse: WatchPluginInstallResponse? = nil
        var pluginCatalogRequest: WatchPluginCatalogRequest? = nil
        var pluginCatalogResponse: WatchPluginCatalogResponse? = nil
        var feedbackSnapshot: FeedbackSyncSnapshot? = nil
    }

    /// The watch's whole offline story in one small payload. `storedTrackIDs`
    /// is the membership key set (hash or not); `checkpointTrackIDs` are the
    /// tracks its resume point (queue and current track) still names.
    public struct WatchOfflineTransferState: Codable, Equatable, Sendable {
        public let storedTrackIDs: Set<Int>
        public let checkpointTrackIDs: Set<Int>
        public let pendingTrackIDs: Set<Int>
        public let updatedAt: Date

        public init(
            storedTrackIDs: Set<Int>,
            checkpointTrackIDs: Set<Int> = [],
            pendingTrackIDs: Set<Int> = [],
            updatedAt: Date = Date()
        ) {
            self.storedTrackIDs = storedTrackIDs
            self.checkpointTrackIDs = checkpointTrackIDs
            self.pendingTrackIDs = pendingTrackIDs
            self.updatedAt = updatedAt
        }
    }

    public func encoded() throws -> Data {
        let frame: WireFrame
        switch self {
        case .accountTransfer(let v):
            frame = WireFrame(envelopeVersion: Self.currentVersion, kind: .accountTransfer,
                              accountTransfer: v, accountBundle: nil, remoteCommand: nil, remoteState: nil,
                              offlineManifest: nil, offlineSyncConfig: nil, offlineReceipt: nil, offlineInventory: nil,
                              customUnblockRequest: nil,
                              customUnblockResponse: nil, ack: nil)
        case .accountBundle(let v):
            frame = WireFrame(envelopeVersion: Self.currentVersion, kind: .accountBundle,
                              accountTransfer: nil, accountBundle: v, remoteCommand: nil, remoteState: nil,
                              offlineManifest: nil, offlineSyncConfig: nil, offlineReceipt: nil, offlineInventory: nil,
                              customUnblockRequest: nil,
                              customUnblockResponse: nil, ack: nil)
        case .remoteCommand(let v):
            let bounded = v.fittingPayload()
            frame = WireFrame(envelopeVersion: Self.currentVersion, kind: .remoteCommand,
                              accountTransfer: nil, accountBundle: nil, remoteCommand: bounded, remoteState: nil,
                              offlineManifest: nil, offlineSyncConfig: nil, offlineReceipt: nil, offlineInventory: nil,
                              customUnblockRequest: nil,
                              customUnblockResponse: nil, ack: nil)
        case .remoteState(let v):
            let bounded = v.fittingPayload()
            frame = WireFrame(envelopeVersion: Self.currentVersion, kind: .remoteState,
                              accountTransfer: nil, accountBundle: nil, remoteCommand: nil, remoteState: bounded,
                              offlineManifest: nil, offlineSyncConfig: nil, offlineReceipt: nil, offlineInventory: nil,
                              customUnblockRequest: nil,
                              customUnblockResponse: nil, ack: nil)
        case .offlineManifest(let v):
            frame = WireFrame(envelopeVersion: Self.currentVersion, kind: .offlineManifest,
                              accountTransfer: nil, accountBundle: nil, remoteCommand: nil, remoteState: nil,
                              offlineManifest: v, offlineSyncConfig: nil, offlineReceipt: nil, offlineInventory: nil,
                              customUnblockRequest: nil,
                              customUnblockResponse: nil, ack: nil)
        case .offlineSyncConfig(let v):
            frame = WireFrame(envelopeVersion: Self.currentVersion, kind: .offlineSyncConfig,
                              accountTransfer: nil, accountBundle: nil, remoteCommand: nil, remoteState: nil,
                              offlineManifest: nil, offlineSyncConfig: v, offlineReceipt: nil, offlineInventory: nil,
                              customUnblockRequest: nil,
                              customUnblockResponse: nil, ack: nil)
        case .offlineReceipt(let v):
            frame = WireFrame(envelopeVersion: Self.currentVersion, kind: .offlineReceipt,
                              accountTransfer: nil, accountBundle: nil, remoteCommand: nil, remoteState: nil,
                              offlineManifest: nil, offlineSyncConfig: nil, offlineReceipt: v, offlineInventory: nil,
                              customUnblockRequest: nil,
                              customUnblockResponse: nil, ack: nil)
        case .offlineInventory(let v):
            frame = WireFrame(envelopeVersion: Self.currentVersion, kind: .offlineInventory,
                              accountTransfer: nil, accountBundle: nil, remoteCommand: nil, remoteState: nil,
                              offlineManifest: nil, offlineSyncConfig: nil, offlineReceipt: nil, offlineInventory: v,
                              customUnblockRequest: nil,
                              customUnblockResponse: nil, ack: nil)
        case .customUnblockRequest(let v):
            frame = WireFrame(envelopeVersion: Self.currentVersion, kind: .customUnblockRequest,
                              accountTransfer: nil, accountBundle: nil, remoteCommand: nil, remoteState: nil,
                              offlineManifest: nil, offlineSyncConfig: nil, offlineReceipt: nil, offlineInventory: nil,
                              customUnblockRequest: v,
                              customUnblockResponse: nil, ack: nil)
        case .customUnblockResponse(let v):
            frame = WireFrame(envelopeVersion: Self.currentVersion, kind: .customUnblockResponse,
                              accountTransfer: nil, accountBundle: nil, remoteCommand: nil, remoteState: nil,
                              offlineManifest: nil, offlineSyncConfig: nil, offlineReceipt: nil, offlineInventory: nil,
                              customUnblockRequest: nil,
                              customUnblockResponse: v, ack: nil)
        case .syncRequest:
            frame = WireFrame(envelopeVersion: Self.currentVersion, kind: .syncRequest,
                              accountTransfer: nil, accountBundle: nil, remoteCommand: nil, remoteState: nil,
                              offlineManifest: nil, offlineSyncConfig: nil, offlineReceipt: nil, offlineInventory: nil,
                              customUnblockRequest: nil,
                              customUnblockResponse: nil, ack: nil)
        case .ack(let v):
            frame = WireFrame(envelopeVersion: Self.currentVersion, kind: .ack,
                              accountTransfer: nil, accountBundle: nil, remoteCommand: nil, remoteState: nil,
                              offlineManifest: nil, offlineSyncConfig: nil, offlineReceipt: nil, offlineInventory: nil,
                              customUnblockRequest: nil,
                              customUnblockResponse: nil, ack: v)
        case .playlistManifest(let v):
            frame = WireFrame(envelopeVersion: Self.currentVersion, kind: .playlistManifest,
                              accountTransfer: nil, accountBundle: nil, remoteCommand: nil, remoteState: nil,
                              offlineManifest: nil, offlineSyncConfig: nil, offlineReceipt: nil, offlineInventory: nil,
                              customUnblockRequest: nil, customUnblockResponse: nil, ack: nil,
                              playlistManifest: v)
        case .playlistStatus(let v):
            frame = WireFrame(envelopeVersion: Self.currentVersion, kind: .playlistStatus,
                              accountTransfer: nil, accountBundle: nil, remoteCommand: nil, remoteState: nil,
                              offlineManifest: nil, offlineSyncConfig: nil, offlineReceipt: nil, offlineInventory: nil,
                              customUnblockRequest: nil, customUnblockResponse: nil, ack: nil,
                              playlistStatus: v)
        case .offlineTransferState(let v):
            frame = WireFrame(envelopeVersion: Self.currentVersion, kind: .offlineTransferState,
                              accountTransfer: nil, accountBundle: nil, remoteCommand: nil, remoteState: nil,
                              offlineManifest: nil, offlineSyncConfig: nil, offlineReceipt: nil, offlineInventory: nil,
                              customUnblockRequest: nil, customUnblockResponse: nil, ack: nil,
                              offlineTransferState: v)
        case .offlineCleanupRequest(let v):
            frame = WireFrame(envelopeVersion: Self.currentVersion, kind: .offlineCleanupRequest,
                              accountTransfer: nil, accountBundle: nil, remoteCommand: nil, remoteState: nil,
                              offlineManifest: nil, offlineSyncConfig: nil, offlineReceipt: nil, offlineInventory: nil,
                              customUnblockRequest: nil, customUnblockResponse: nil, ack: nil,
                              offlineCleanupRequest: v)
        case .playlistDeletion(let v):
            frame = WireFrame(envelopeVersion: Self.currentVersion, kind: .playlistDeletion,
                              accountTransfer: nil, accountBundle: nil, remoteCommand: nil, remoteState: nil,
                              offlineManifest: nil, offlineSyncConfig: nil, offlineReceipt: nil, offlineInventory: nil,
                              customUnblockRequest: nil, customUnblockResponse: nil, ack: nil,
                              playlistDeletion: v)
        case .pluginCatalog(let v):
            frame = WireFrame(envelopeVersion: Self.currentVersion, kind: .pluginCatalog,
                              accountTransfer: nil, accountBundle: nil, remoteCommand: nil, remoteState: nil,
                              offlineManifest: nil, offlineSyncConfig: nil, offlineReceipt: nil, offlineInventory: nil,
                              customUnblockRequest: nil, customUnblockResponse: nil, ack: nil,
                              pluginCatalog: v)
        case .pluginStateChange(let v):
            frame = WireFrame(envelopeVersion: Self.currentVersion, kind: .pluginStateChange,
                              accountTransfer: nil, accountBundle: nil, remoteCommand: nil, remoteState: nil,
                              offlineManifest: nil, offlineSyncConfig: nil, offlineReceipt: nil, offlineInventory: nil,
                              customUnblockRequest: nil, customUnblockResponse: nil, ack: nil,
                              pluginStateChange: v)
        case .pluginSearchRequest(let v):
            frame = WireFrame(envelopeVersion: Self.currentVersion, kind: .pluginSearchRequest,
                              accountTransfer: nil, accountBundle: nil, remoteCommand: nil, remoteState: nil,
                              offlineManifest: nil, offlineSyncConfig: nil, offlineReceipt: nil, offlineInventory: nil,
                              customUnblockRequest: nil, customUnblockResponse: nil, ack: nil,
                              pluginSearchRequest: v)
        case .pluginSearchResponse(let v):
            frame = WireFrame(envelopeVersion: Self.currentVersion, kind: .pluginSearchResponse,
                              accountTransfer: nil, accountBundle: nil, remoteCommand: nil, remoteState: nil,
                              offlineManifest: nil, offlineSyncConfig: nil, offlineReceipt: nil, offlineInventory: nil,
                              customUnblockRequest: nil, customUnblockResponse: nil, ack: nil,
                              pluginSearchResponse: v)
        case .pluginLyricsRequest(let v):
            frame = WireFrame(envelopeVersion: Self.currentVersion, kind: .pluginLyricsRequest,
                              accountTransfer: nil, accountBundle: nil, remoteCommand: nil, remoteState: nil,
                              offlineManifest: nil, offlineSyncConfig: nil, offlineReceipt: nil, offlineInventory: nil,
                              customUnblockRequest: nil, customUnblockResponse: nil, ack: nil,
                              pluginLyricsRequest: v)
        case .pluginLyricsResponse(let v):
            frame = WireFrame(envelopeVersion: Self.currentVersion, kind: .pluginLyricsResponse,
                              accountTransfer: nil, accountBundle: nil, remoteCommand: nil, remoteState: nil,
                              offlineManifest: nil, offlineSyncConfig: nil, offlineReceipt: nil, offlineInventory: nil,
                              customUnblockRequest: nil, customUnblockResponse: nil, ack: nil,
                              pluginLyricsResponse: v)
        case .pluginInstallRequest(let v):
            frame = WireFrame(envelopeVersion: Self.currentVersion, kind: .pluginInstallRequest,
                              accountTransfer: nil, accountBundle: nil, remoteCommand: nil, remoteState: nil,
                              offlineManifest: nil, offlineSyncConfig: nil, offlineReceipt: nil, offlineInventory: nil,
                              customUnblockRequest: nil, customUnblockResponse: nil, ack: nil,
                              pluginInstallRequest: v)
        case .pluginInstallResponse(let v):
            frame = WireFrame(envelopeVersion: Self.currentVersion, kind: .pluginInstallResponse,
                              accountTransfer: nil, accountBundle: nil, remoteCommand: nil, remoteState: nil,
                              offlineManifest: nil, offlineSyncConfig: nil, offlineReceipt: nil, offlineInventory: nil,
                              customUnblockRequest: nil, customUnblockResponse: nil, ack: nil,
                              pluginInstallResponse: v)
        case .pluginCatalogRequest(let v):
            frame = WireFrame(envelopeVersion: Self.currentVersion, kind: .pluginCatalogRequest,
                              accountTransfer: nil, accountBundle: nil, remoteCommand: nil, remoteState: nil,
                              offlineManifest: nil, offlineSyncConfig: nil, offlineReceipt: nil, offlineInventory: nil,
                              customUnblockRequest: nil, customUnblockResponse: nil, ack: nil,
                              pluginCatalogRequest: v)
        case .pluginCatalogResponse(let v):
            frame = WireFrame(envelopeVersion: Self.currentVersion, kind: .pluginCatalogResponse,
                              accountTransfer: nil, accountBundle: nil, remoteCommand: nil, remoteState: nil,
                              offlineManifest: nil, offlineSyncConfig: nil, offlineReceipt: nil, offlineInventory: nil,
                              customUnblockRequest: nil, customUnblockResponse: nil, ack: nil,
                              pluginCatalogResponse: v)
        case .feedbackSyncRequest:
            frame = WireFrame(envelopeVersion: Self.currentVersion, kind: .feedbackSyncRequest,
                              accountTransfer: nil, accountBundle: nil, remoteCommand: nil, remoteState: nil,
                              offlineManifest: nil, offlineSyncConfig: nil, offlineReceipt: nil, offlineInventory: nil,
                              customUnblockRequest: nil, customUnblockResponse: nil, ack: nil)
        case .feedbackSnapshot(let v):
            frame = WireFrame(envelopeVersion: Self.currentVersion, kind: .feedbackSnapshot,
                              accountTransfer: nil, accountBundle: nil, remoteCommand: nil, remoteState: nil,
                              offlineManifest: nil, offlineSyncConfig: nil, offlineReceipt: nil, offlineInventory: nil,
                              customUnblockRequest: nil, customUnblockResponse: nil, ack: nil,
                              feedbackSnapshot: v)
        }
        let data = try JSONEncoder().encode(frame)
        guard data.count <= Self.maxPayloadBytes else {
            throw EnvelopeError.payloadTooLarge(data.count)
        }
        return data
    }

    /// Decodes a v2 `WatchWireEnvelope`, falling back to legacy v1 `WatchAccountTransfer` payloads.
    public static func decode(_ data: Data) throws -> WatchWireEnvelope {
        guard data.count <= maxPayloadBytes else {
            throw EnvelopeError.payloadTooLarge(data.count)
        }
        if let frame = try? JSONDecoder().decode(WireFrame.self, from: data) {
            guard frame.envelopeVersion == currentVersion else {
                throw EnvelopeError.unsupportedVersion(frame.envelopeVersion)
            }
            switch frame.kind {
            case .accountTransfer:
                guard let value = frame.accountTransfer else { throw EnvelopeError.invalidPayload }
                return .accountTransfer(value)
            case .accountBundle:
                guard let value = frame.accountBundle else { throw EnvelopeError.invalidPayload }
                return .accountBundle(value)
            case .remoteCommand:
                guard let value = frame.remoteCommand else { throw EnvelopeError.invalidPayload }
                return .remoteCommand(value)
            case .remoteState:
                guard let value = frame.remoteState else { throw EnvelopeError.invalidPayload }
                return .remoteState(value)
            case .offlineManifest:
                guard let value = frame.offlineManifest else { throw EnvelopeError.invalidPayload }
                return .offlineManifest(value)
            case .offlineSyncConfig:
                guard let value = frame.offlineSyncConfig else { throw EnvelopeError.invalidPayload }
                return .offlineSyncConfig(value)
            case .offlineReceipt:
                guard let value = frame.offlineReceipt else { throw EnvelopeError.invalidPayload }
                return .offlineReceipt(value)
            case .offlineInventory:
                guard let value = frame.offlineInventory else { throw EnvelopeError.invalidPayload }
                return .offlineInventory(value)
            case .customUnblockRequest:
                guard let value = frame.customUnblockRequest else { throw EnvelopeError.invalidPayload }
                return .customUnblockRequest(value)
            case .customUnblockResponse:
                guard let value = frame.customUnblockResponse else { throw EnvelopeError.invalidPayload }
                return .customUnblockResponse(value)
            case .syncRequest:
                return .syncRequest
            case .ack:
                guard let value = frame.ack else { throw EnvelopeError.invalidPayload }
                return .ack(value)
            case .playlistManifest:
                guard let value = frame.playlistManifest else { throw EnvelopeError.invalidPayload }
                return .playlistManifest(value)
            case .playlistStatus:
                guard let value = frame.playlistStatus else { throw EnvelopeError.invalidPayload }
                return .playlistStatus(value)
            case .offlineTransferState:
                guard let value = frame.offlineTransferState else { throw EnvelopeError.invalidPayload }
                return .offlineTransferState(value)
            case .offlineCleanupRequest:
                guard let value = frame.offlineCleanupRequest else { throw EnvelopeError.invalidPayload }
                return .offlineCleanupRequest(value)
            case .playlistDeletion:
                guard let value = frame.playlistDeletion else { throw EnvelopeError.invalidPayload }
                return .playlistDeletion(value)
            case .pluginCatalog:
                guard let value = frame.pluginCatalog else { throw EnvelopeError.invalidPayload }
                return .pluginCatalog(value)
            case .pluginStateChange:
                guard let value = frame.pluginStateChange else { throw EnvelopeError.invalidPayload }
                return .pluginStateChange(value)
            case .pluginSearchRequest:
                guard let value = frame.pluginSearchRequest else { throw EnvelopeError.invalidPayload }
                return .pluginSearchRequest(value)
            case .pluginSearchResponse:
                guard let value = frame.pluginSearchResponse else { throw EnvelopeError.invalidPayload }
                return .pluginSearchResponse(value)
            case .pluginLyricsRequest:
                guard let value = frame.pluginLyricsRequest else { throw EnvelopeError.invalidPayload }
                return .pluginLyricsRequest(value)
            case .pluginLyricsResponse:
                guard let value = frame.pluginLyricsResponse else { throw EnvelopeError.invalidPayload }
                return .pluginLyricsResponse(value)
            case .pluginInstallRequest:
                guard let value = frame.pluginInstallRequest else { throw EnvelopeError.invalidPayload }
                return .pluginInstallRequest(value)
            case .pluginInstallResponse:
                guard let value = frame.pluginInstallResponse else { throw EnvelopeError.invalidPayload }
                return .pluginInstallResponse(value)
            case .pluginCatalogRequest:
                guard let value = frame.pluginCatalogRequest else { throw EnvelopeError.invalidPayload }
                return .pluginCatalogRequest(value)
            case .pluginCatalogResponse:
                guard let value = frame.pluginCatalogResponse else { throw EnvelopeError.invalidPayload }
                return .pluginCatalogResponse(value)
            case .feedbackSyncRequest:
                return .feedbackSyncRequest
            case .feedbackSnapshot:
                guard let value = frame.feedbackSnapshot else { throw EnvelopeError.invalidPayload }
                return .feedbackSnapshot(value)
            }
        }
        // v1 fallback: raw WatchAccountTransfer payload
        if let legacy = try? WatchAccountTransfer.decode(data) {
            return .accountTransfer(legacy)
        }
        if let legacyReply = try? JSONDecoder().decode(WatchAccountTransferReply.self, from: data) {
            return .ack(legacyReply)
        }
        throw EnvelopeError.invalidPayload
    }
}

extension WatchAccountTransferReply: Equatable {
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.accountCount == rhs.accountCount && lhs.saved == rhs.saved
    }
}

extension WatchWireEnvelope: Codable {
    public init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        let data = try single.decode(Data.self)
        self = try Self.decode(data)
    }

    public func encode(to encoder: Encoder) throws {
        var single = encoder.singleValueContainer()
        try single.encode(try encoded())
    }
}

// MARK: - Watch Playback Engine Protocol

@MainActor
public protocol WatchPlaybackEngine: AnyObject {
    var queue: [Track] { get }
    var currentIndex: Int? { get }
    var currentTrack: Track? { get }
    var elapsed: TimeInterval { get }
    var duration: TimeInterval { get }
    var wantsPlayback: Bool { get }
    var isBuffering: Bool { get }
    var errorMessage: String? { get }
    func play(_ tracks: [Track], startingAt index: Int)
    func togglePlayback()
    func resume()
    func pause()
    func stop()
    func next()
    func previous()
    func jump(to index: Int)
    func seek(to seconds: TimeInterval)
}
