import Foundation

/// Why a track in a GoCo playlist is not (yet) playable on the watch.
///
/// This is the iPhone's own explanation, computed from what it sent and what
/// the watch confirmed. It exists so the home screen and the playlist detail
/// can say "waiting for the watch's receipt" rather than a generic spinner,
/// and so each state has its own next step (send, retry, clean up, pick a
/// different source).
public enum WatchTrackReadinessReason: String, Codable, Equatable, Sendable, CaseIterable {
    /// The watch has not confirmed this exact asset version. A transfer is
    /// queued or in flight.
    case awaitingConfirmation
    /// A `WCSessionFileTransfer` is carrying the file right now.
    case transferring
    /// The watch stored an older version; this one replaces it.
    case replacingVersion
    /// The watch confirmed it stored this exact asset version.
    case ready
    /// The member has no local file behind its reference (a platform song
    /// with no downloaded copy, or a removed import).
    case noLocalFile
    /// The watch could not read or store the file it was sent.
    case watchFailed
    /// The transfer failed before it ever reached the watch (preparation,
    /// network, or a system-level file transfer error).
    case sendFailed
    /// Not enough free space on the watch to queue this one.
    case insufficientSpace
    /// The watch's quota/last-played eviction removed it.
    case evicted
    /// The track was queued but the watch is not paired, not installed, or
    /// not activated, so it has not started.
    case watchUnavailable
    /// Nothing was ever queued for this track: it is in a playlist, but the
    /// user has not sent the playlist (or this song) yet.
    case notQueued

    /// One line for a row. `nil` for `.ready`: a ready row reads better.
    public var shortText: String? {
        switch self {
        case .ready: return nil
        case .awaitingConfirmation: return String(localized: "等待手表确认")
        case .transferring: return String(localized: "传输中")
        case .replacingVersion: return String(localized: "更新版本")
        case .noLocalFile: return String(localized: "不在本机")
        case .watchFailed: return String(localized: "Apple Watch 无法保存")
        case .sendFailed: return String(localized: "发送失败")
        case .insufficientSpace: return String(localized: "手表空间不足")
        case .evicted: return String(localized: "已被手表清理")
        case .watchUnavailable: return String(localized: "手表不可用")
        case .notQueued: return String(localized: "未传输至 Apple Watch")
        }
    }

    /// The one thing the user can do about it, shown beside the reason.
    public var actionText: String? {
        switch self {
        case .ready: return nil
        case .awaitingConfirmation, .transferring: return nil
        // There is nothing on this device to send: the file has to be
        // re-imported, so no button on the row can fix it. The reason text
        // ("不在本机") is the whole answer.
        case .noLocalFile: return nil
        case .replacingVersion, .watchFailed, .sendFailed, .evicted, .notQueued:
            return String(localized: "重试")
        case .insufficientSpace:
            return String(localized: "清理 Apple Watch")
        case .watchUnavailable:
            return String(localized: "检查连接")
        }
    }

    public var isReady: Bool { self == .ready }

    /// A SF Symbol for the row's leading icon, so every screen uses the same
    /// picture for the same reason.
    public var symbolName: String {
        switch self {
        case .ready: return "checkmark.circle.fill"
        case .transferring: return "arrow.up.circle"
        case .awaitingConfirmation: return "clock"
        case .replacingVersion: return "arrow.triangle.2.circlepath"
        case .notQueued: return "applewatch.slash"
        case .noLocalFile: return "questionmark.circle"
        case .watchFailed: return "exclamationmark.triangle"
        case .sendFailed: return "exclamationmark.arrow.circlepath"
        case .insufficientSpace: return "internaldrive"
        case .evicted: return "trash"
        case .watchUnavailable: return "applewatch.slash"
        }
    }
}

/// What one track needs before its playlist counts as fully ready.
///
/// The bridge computes this per track from the stored state, the in-flight
/// queue, and the watch's own inventory; the view only renders it. Title and
/// artist ride along so a row can be shown even when the track is not in the
/// local library (a platform member whose detail is only in the playlist).
public struct WatchTrackReadiness: Equatable, Sendable, Identifiable {
    public var id: Int { trackID }
    public let trackID: Int
    public let title: String
    public let artist: String
    public let reason: WatchTrackReadinessReason
    /// A more specific explanation, e.g. a failure message from the watch.
    public let detail: String?
    /// 0…1 when a file transfer is in flight; `nil` otherwise.
    public let progress: Double?
    /// The asset version this verdict is about; `nil` when the track has none.
    public let assetHash: String?

    public init(
        trackID: Int,
        title: String,
        artist: String,
        reason: WatchTrackReadinessReason,
        detail: String? = nil,
        progress: Double? = nil,
        assetHash: String? = nil
    ) {
        self.trackID = trackID
        self.title = title
        self.artist = artist
        self.reason = reason
        self.detail = detail
        self.progress = progress
        self.assetHash = assetHash
    }
}

/// A transfer task the iPhone queued, written to disk so a relaunch does not
/// lose the user's request.
///
/// `assetHash` is the version the task is for. It is `nil` until the track has
/// been prepared once: a platform song's version is only known after the
/// transcode, so a persisted task can say "send this at the current setting"
/// without pretending to know the bytes.
public struct WatchPendingTransfer: Codable, Equatable, Sendable, Identifiable {
    /// The priority bands a task can sit in. The queue runs the highest band
    /// first and keeps the oldest request first inside a band.
    public enum Priority {
        /// The library or recent-played sync nobody is watching.
        public static let background = 0
        /// An ordinary GoCo playlist.
        public static let playlist = 1
        /// A playlist the user pinned for transfer priority.
        public static let pinnedPlaylist = 2
        /// The user tapped "传到手表" for this track or playlist.
        public static let userRequest = 3
    }

    public var id: Int { trackID }
    public let trackID: Int
    /// The track as the watch knows it (identity, provider, display fields).
    public let track: Track
    public let playlistID: Int?
    public let playlistName: String?
    /// The version this task aims for, when already known. A task whose
    /// `assetHash` no longer matches the current preference is superseded.
    public var assetHash: String?
    /// The transfer encoding key (`aac256`, `aac128`, `original`) this task
    /// was queued under. Recomputed from the config before sending.
    public let encoding: String
    /// Higher runs first: a pinned playlist outranks an ordinary one, and a
    /// track the user tapped individually outranks a background sync.
    public var priority: Int
    public let queuedAt: Date
    /// The prepared size once it is known, so the capacity pre-check can
    /// count this task out of the watch's free space for the next one.
    public var byteCount: Int64?
    /// Why the last attempt failed, kept with the task so "重试" still knows
    /// whether it was the watch or the send that failed after a relaunch.
    public var failureReason: WatchTrackReadinessReason?
    /// The failure text the watch (or the sender) reported.
    public var failureDetail: String?

    public init(
        track: Track,
        playlistID: Int? = nil,
        playlistName: String? = nil,
        assetHash: String? = nil,
        encoding: String,
        priority: Int = Priority.background,
        queuedAt: Date = Date(),
        byteCount: Int64? = nil,
        failureReason: WatchTrackReadinessReason? = nil,
        failureDetail: String? = nil
    ) {
        self.trackID = track.id
        self.track = track
        self.playlistID = playlistID
        self.playlistName = playlistName
        self.assetHash = assetHash
        self.encoding = encoding
        self.priority = priority
        self.queuedAt = queuedAt
        self.byteCount = byteCount
        self.failureReason = failureReason
        self.failureDetail = failureDetail
    }
}

/// The whole persisted queue plus the last time the watch's inventory was
/// applied. Written on every mutation, small enough for `UserDefaults`.
public struct WatchTransferTaskSnapshot: Codable, Equatable, Sendable {
    public var tasks: [WatchPendingTransfer]
    /// Tracks whose last attempt failed and which the user has not retried.
    /// They stay here across a relaunch so "重试" still has something to do.
    public var failures: [WatchPendingTransfer]
    public var savedAt: Date

    public init(
        tasks: [WatchPendingTransfer] = [],
        failures: [WatchPendingTransfer] = [],
        savedAt: Date = Date()
    ) {
        self.tasks = tasks
        self.failures = failures
        self.savedAt = savedAt
    }

    /// Task order: highest priority first, then oldest first inside a
    /// priority. A stable order keeps a relaunch from reshuffling the queue.
    public var ordered: [WatchPendingTransfer] {
        tasks.sorted { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            return lhs.queuedAt < rhs.queuedAt
        }
    }

    /// Drops a task for a track superseded by a newer version or replaced by
    /// a fresh request, and keeps at most one task per track.
    public mutating func upsert(_ task: WatchPendingTransfer) {
        tasks.removeAll { $0.trackID == task.trackID }
        failures.removeAll { $0.trackID == task.trackID }
        tasks.append(task)
    }

    public mutating func remove(trackIDs: Set<Int>) {
        tasks.removeAll { trackIDs.contains($0.trackID) }
        failures.removeAll { trackIDs.contains($0.trackID) }
    }

    public mutating func removeAll() {
        tasks.removeAll()
        failures.removeAll()
    }

    public mutating func recordFailure(_ task: WatchPendingTransfer) {
        tasks.removeAll { $0.trackID == task.trackID }
        failures.removeAll { $0.trackID == task.trackID }
        failures.append(task)
    }

    /// Moves a failed task back into the queue at the priority it had, so
    /// "重试" runs it ahead of whatever was queued behind it originally.
    public mutating func requeueFailures(only trackIDs: Set<Int>? = nil) {
        let selected = failures.filter { trackIDs?.contains($0.trackID) ?? true }
        failures.removeAll { trackIDs?.contains($0.trackID) ?? true }
        for var task in selected {
            task.failureReason = nil
            task.failureDetail = nil
            tasks.removeAll { $0.trackID == task.trackID }
            tasks.append(task)
        }
    }
}

/// How much room a queue needs, against the watch's reported free space.
///
/// The watch's inventory reports its plain free size; the iPhone subtracts a
/// guard band so a transfer never fills the disk the watch needs for its own
/// database and the next receipt.
public struct WatchCapacityPrecheck: Equatable, Sendable {
    /// Room kept free beyond the queued bytes, aligned with Watch admission.
    public static let reserveBytes: Int64 = WatchOfflineStore.defaultMinimumFreeBytes

    public let availableBytes: Int64?
    public let queuedBytes: Int64
    public let oversizedTrackIDs: [Int]
    /// True when the whole queue fits; false means the listed tracks must
    /// wait for the watch to free space.
    public let fits: Bool

    /// `availableBytes` is free space *before* the queue; `queuedBytes` is
    /// what the earlier entries in this queue already claim of it.
    public init(availableBytes: Int64?, queuedBytes: Int64, trackBytes: [(id: Int, bytes: Int64)]) {
        self.availableBytes = availableBytes
        self.queuedBytes = queuedBytes
        let budget = availableBytes.map { max($0 - Self.reserveBytes - queuedBytes, 0) }
        var used: Int64 = 0
        var oversized: [Int] = []
        for entry in trackBytes.sorted(by: { $0.id < $1.id }) {
            used += entry.bytes
            if let budget, used > budget {
                oversized.append(entry.id)
            }
        }
        self.oversizedTrackIDs = oversized
        self.fits = oversized.isEmpty
    }

    /// Convenience for a single track, the case the transfer loop asks about.
    /// `queuedBytes` covers files this queue is still waiting on; the watch
    /// has not taken their space yet, so they must be counted out of the
    /// free size or the second track would be pre-checked against room the
    /// first one is about to use.
    public static func fits(_ byteCount: Int64, in availableBytes: Int64?, queuedBytes: Int64 = 0) -> Bool {
        guard let availableBytes else { return true }
        return byteCount <= max(availableBytes - reserveBytes - queuedBytes, 0)
    }

    /// The bytes a queue still waits on, not counting one track twice: a
    /// track already on the wire is back in the persisted queue only so a
    /// system-level failure can restore it, and it claims its room once.
    public static func pendingBytes(
        tasks: [WatchPendingTransfer],
        inFlight: [Int: WatchPendingTransfer],
        excluding trackID: Int
    ) -> Int64 {
        let onWire = inFlight.filter { $0.key != trackID }
        let queued = tasks
            .filter { $0.trackID != trackID && onWire[$0.trackID] == nil }
            .compactMap(\.byteCount)
        return (queued + onWire.values.compactMap(\.byteCount)).reduce(0, +)
    }
}
