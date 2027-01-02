import Foundation
#if canImport(ActivityKit) && os(iOS)
import ActivityKit
#endif

/// Primary visual mode of the GoCo Live Activity mirrored to iPhone Lock Screen,
/// Dynamic Island, and watchOS 11+ Smart Stack (via `.supplementalActivityFamilies([.small])`).
public enum GoCoLiveActivityMode: String, Codable, Hashable, Sendable {
    case playback
    case offlineTransfer
}

/// Codable, Sendable state payload shared between `GoCoCore` (`PlaybackLiveActivityController`),
/// `GoCoIOSWidgets` (`ActivityConfiguration`), and unit tests on macOS.
///
/// Kept compact (well under ActivityKit's 4 KB payload limit): artwork is stored as a <=160px JPEG
/// in the shared App Group container (`GoCoAppGroup.liveActivityArtworkFilename`), never inlined.
public struct GoCoPlaybackActivityState: Codable, Hashable, Sendable {
    public let mode: GoCoLiveActivityMode
    public let trackID: Int
    public let title: String
    public let artist: String
    public let album: String
    public let providerName: String
    public let isPlaying: Bool
    public let isFavorite: Bool
    public let isBuffering: Bool
    public let elapsed: TimeInterval
    public let duration: TimeInterval
    public let updatedAt: Date
    public let artworkFilename: String?
    /// Dominant artwork RGB color components in `0...1`: `[r, g, b]`.
    public let artworkRGB: [Double]?
    public let transferActiveCount: Int
    public let transferTotalCount: Int
    public let transferCompletedCount: Int
    public let transferProgress: Double
    public let transferTrackTitle: String?

    public init(
        mode: GoCoLiveActivityMode = .playback,
        trackID: Int = 0,
        title: String = "",
        artist: String = "",
        album: String = "",
        providerName: String = "",
        isPlaying: Bool = false,
        isFavorite: Bool = false,
        isBuffering: Bool = false,
        elapsed: TimeInterval = 0,
        duration: TimeInterval = 0,
        updatedAt: Date = Date(),
        artworkFilename: String? = nil,
        artworkRGB: [Double]? = nil,
        transferActiveCount: Int = 0,
        transferTotalCount: Int = 0,
        transferCompletedCount: Int = 0,
        transferProgress: Double = 0,
        transferTrackTitle: String? = nil
    ) {
        self.mode = mode
        self.trackID = trackID
        self.title = title
        self.artist = artist
        self.album = album
        self.providerName = providerName
        self.isPlaying = isPlaying
        self.isFavorite = isFavorite
        self.isBuffering = isBuffering
        self.elapsed = max(0, elapsed.isFinite ? elapsed : 0)
        self.duration = max(0, duration.isFinite ? duration : 0)
        self.updatedAt = updatedAt
        self.artworkFilename = artworkFilename
        self.artworkRGB = artworkRGB
        self.transferActiveCount = max(0, transferActiveCount)
        self.transferTotalCount = max(0, transferTotalCount)
        self.transferCompletedCount = max(0, transferCompletedCount)
        let safeTransferProgress = transferProgress.isFinite ? transferProgress : 0
        self.transferProgress = min(max(safeTransferProgress, 0), 1)
        self.transferTrackTitle = transferTrackTitle
    }

    public var hasTrack: Bool {
        trackID != 0 && !title.isEmpty
    }

    public var hasActiveTransfer: Bool {
        transferActiveCount > 0
    }

    public var shouldKeepAlive: Bool {
        (hasTrack && isPlaying) || hasActiveTransfer
    }

    public var clampedProgress: Double {
        guard duration > 0 else { return 0 }
        return min(max(elapsed / duration, 0), 1)
    }

    /// Estimated playback position at `date`, advancing only while `isPlaying` is true.
    public func estimatedElapsed(at date: Date = Date()) -> TimeInterval {
        guard isPlaying, !isBuffering else { return elapsed }
        let delta = max(0, date.timeIntervalSince(updatedAt))
        if duration > 0 {
            return min(duration, elapsed + delta)
        }
        return elapsed + delta
    }

    /// Live `ProgressView(timerInterval:)` range when actively playing, avoiding per-second pushes.
    public func timerInterval(referenceDate: Date = Date()) -> ClosedRange<Date>? {
        guard isPlaying, !isBuffering, duration > 1 else { return nil }
        let clampedElapsed = min(max(elapsed, 0), duration)
        let startDate = updatedAt.addingTimeInterval(-clampedElapsed)
        let endDate = startDate.addingTimeInterval(duration)
        guard endDate > startDate, endDate > referenceDate else { return nil }
        return startDate...endDate
    }

    /// Detects user scrubbing or seek jumps (> `threshold` seconds from expected timer progression)
    /// so Live Activity timer intervals re-anchor without emitting updates on normal playback ticks.
    public static func needsSeekSync(
        lastState: GoCoPlaybackActivityState,
        currentElapsed: TimeInterval,
        now: Date = Date(),
        threshold: TimeInterval = 2.5
    ) -> Bool {
        guard lastState.isPlaying, !lastState.isBuffering, lastState.duration > 0 else { return false }
        let expected = lastState.estimatedElapsed(at: now)
        return abs(currentElapsed - expected) > threshold
    }

    /// Quantizes transfer progress to 5% buckets so ActivityKit update budgets are respected.
    public var transferProgressBucket: Int {
        SafeNumericConversion.clampedInt((transferProgress * 20).rounded(.down))
    }

    /// Structural equality excluding `elapsed` and `updatedAt` so progress ticks never spam updates.
    public func matchesStructurally(_ other: GoCoPlaybackActivityState) -> Bool {
        mode == other.mode
            && trackID == other.trackID
            && title == other.title
            && artist == other.artist
            && album == other.album
            && providerName == other.providerName
            && isPlaying == other.isPlaying
            && isFavorite == other.isFavorite
            && isBuffering == other.isBuffering
            && SafeNumericConversion.roundedInt(duration) == SafeNumericConversion.roundedInt(other.duration)
            && artworkFilename == other.artworkFilename
            && artworkRGB == other.artworkRGB
            && transferActiveCount == other.transferActiveCount
            && transferTotalCount == other.transferTotalCount
            && transferCompletedCount == other.transferCompletedCount
            && transferProgressBucket == other.transferProgressBucket
            && transferTrackTitle == other.transferTrackTitle
    }
}

public extension GoCoAppGroup {
    /// Separate <=160px JPEG filename for iOS Live Activity artwork so it never collides
    /// with Apple Watch's `watch-artwork-thumb.jpg`.
    static let liveActivityArtworkFilename = "ios-live-activity-artwork.jpg"

    @discardableResult
    static func writeLiveActivityArtworkThumbnail(_ jpegData: Data?, to directory: URL? = nil) -> Bool {
        guard let root = directory ?? containerURL else { return false }
        let target = root.appendingPathComponent(liveActivityArtworkFilename)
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

    static func liveActivityArtworkThumbnailURL(in directory: URL? = nil) -> URL? {
        guard let root = directory ?? containerURL else { return nil }
        let url = root.appendingPathComponent(liveActivityArtworkFilename)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

#if canImport(ActivityKit) && os(iOS)
@available(iOS 16.1, *)
public struct GoCoPlaybackActivityAttributes: ActivityAttributes {
    public typealias ContentState = GoCoPlaybackActivityState

    public let sessionID: String

    public init(sessionID: String = "goco.playback") {
        self.sessionID = sessionID
    }
}
#endif
