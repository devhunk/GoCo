import Foundation

/// A queue cursor identifies an occurrence, including duplicate songs. A separate
/// current track covers play-next entries and personal FM, outside the main queue.
 public struct PlaybackSession: Codable, Equatable {
     public let accountID: Int?
     public let queue: [Track]
     public let orderedQueue: [Track]
     public let currentIndex: Int
     public let currentTrack: Track
     public let playNext: [Track]
     public let source: PlaySource
     public let repeatMode: String
     public let shuffled: Bool
     public let automaticOrder: Bool
     public let isFM: Bool
     public let progress: TimeInterval

     public init(accountID: Int?, queue: [Track], orderedQueue: [Track], currentIndex: Int, currentTrack: Track, playNext: [Track], source: PlaySource, repeatMode: String, shuffled: Bool, automaticOrder: Bool, isFM: Bool, progress: TimeInterval) {
        self.accountID = accountID
        self.queue = queue
        self.orderedQueue = orderedQueue
        self.currentIndex = currentIndex
        self.currentTrack = currentTrack
        self.playNext = playNext
        self.source = source
        self.repeatMode = repeatMode
        self.shuffled = shuffled
        self.automaticOrder = automaticOrder
        self.isFM = isFM
        self.progress = progress
    }

     public func validate() throws {
        guard RepeatMode(rawValue: repeatMode) != nil else { throw SyncError.invalidRecord }
        try PlaybackQueueSnapshot(self).validate()
        try Self.validatePosition(currentIndex, progress: progress, count: orderedQueue.count)
    }

     public static func validatePosition(_ index: Int, progress: TimeInterval, count: Int) throws {
        guard progress.isFinite, progress >= 0, index == -1 || (0..<count).contains(index)
        else { throw SyncError.invalidRecord }
    }

     public func validateAccess(accountID: Int?) throws {
        try validate()
        guard let accountID, accountID > 0, self.accountID == accountID else { throw SyncError.accountMismatch }
    }
}

extension PlaybackSession {
    /// One song table serves all queue occurrences. Full Track equality keeps
    /// distinct metadata for the same song ID instead of silently replacing it.
    private struct Snapshot: Codable {
        let tracks: [Track]
        let queue: [Int]
        let orderedQueue: [Int]
        let currentTrack: Int
        let playNext: [Int]
        let accountID: Int?
        let currentIndex: Int
        let source: PlaySource
        let repeatMode: String
        let shuffled: Bool
        let automaticOrder: Bool
        let isFM: Bool
        let progress: TimeInterval
    }

     public init(from decoder: Decoder) throws {
        let snapshot = try Snapshot(from: decoder)
        self.init(accountID: snapshot.accountID,
                  queue: try snapshot.queue.map { try snapshot.tracks.referencedTrack(at: $0) },
                  orderedQueue: try snapshot.orderedQueue.map { try snapshot.tracks.referencedTrack(at: $0) },
                  currentIndex: snapshot.currentIndex,
                  currentTrack: try snapshot.tracks.referencedTrack(at: snapshot.currentTrack),
                  playNext: try snapshot.playNext.map { try snapshot.tracks.referencedTrack(at: $0) },
                  source: snapshot.source, repeatMode: snapshot.repeatMode,
                  shuffled: snapshot.shuffled, automaticOrder: snapshot.automaticOrder,
                  isFM: snapshot.isFM, progress: snapshot.progress)
        try validate()
    }

     public func encode(to encoder: Encoder) throws {
        try validate()
        var table = PlaybackTrackTable()
        let queue = queue.map { table.reference(for: $0) }
        let orderedQueue = orderedQueue.map { table.reference(for: $0) }
        let currentTrack = table.reference(for: currentTrack)
        let playNext = playNext.map { table.reference(for: $0) }
        try Snapshot(tracks: table.tracks, queue: queue, orderedQueue: orderedQueue,
                     currentTrack: currentTrack, playNext: playNext, accountID: accountID,
                     currentIndex: currentIndex, source: source, repeatMode: repeatMode,
                     shuffled: shuffled, automaticOrder: automaticOrder, isFM: isFM,
                     progress: progress).encode(to: encoder)
    }
}
