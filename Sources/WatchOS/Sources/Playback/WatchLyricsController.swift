import Combine
import GoCoMusicKit
import Foundation

/// One word/phrase block inside a timed lyric line, pre-segmented for smooth
/// watchOS karaoke highlighting without per-frame NLP work.
struct WatchLyricWordSegment: Equatable, Sendable {
    let text: String
    let startTime: TimeInterval
    let endTime: TimeInterval
    let attributes: [LyricTimingTextAttribute]
}

/// Manages lyric loading, caching, word segmentation, and real-time playback
/// timeline & syllable/word reveal progress on watchOS.
@MainActor
final class WatchLyricsController: ObservableObject {
    static let shared = WatchLyricsController()

    @Published private(set) var trackID: Int?
    @Published private(set) var lines: [TimedLyricLine] = []
    @Published private(set) var parsedLines: [LyricLine] = []
    @Published private(set) var isInstrumental = false
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?

    @Published private(set) var highlightedLineID: TimedLyricLine.ID?
    @Published private(set) var activeLineIDs: Set<TimedLyricLine.ID> = []

    var highlightedIndex: Int? { highlightedLineID.flatMap { lineIndexByID[$0] } }

    @Published var showTranslation: Bool {
        didSet { defaults.set(showTranslation, forKey: showTranslationKey) }
    }
    @Published var showRomaji: Bool {
        didSet { defaults.set(showRomaji, forKey: showRomajiKey) }
    }

    /// Optional provider for offline-cached lyrics (wired to `WatchOfflineManager`).
    var offlineLyricsProvider: (@MainActor (Int) async -> LyricResponse?)?

    /// Whether the loaded lyrics contain any translated lines.
    var hasTranslation: Bool {
        lines.contains { !($0.translation?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }
    }

    /// Whether the loaded lyrics contain any romaji/romanization lines.
    var hasRomaji: Bool {
        lines.enumerated().contains { index, line in
            if let roman = line.romanization?.trimmingCharacters(in: .whitespacesAndNewlines), !roman.isEmpty {
                return true
            }
            if parsedLines.indices.contains(index),
               let romaji = parsedLines[index].romaji?.trimmingCharacters(in: .whitespacesAndNewlines),
               !romaji.isEmpty {
                return true
            }
            return false
        }
    }

    /// Whether the loaded lyrics carry word/syllable-level timestamps.
    var hasWordTiming: Bool {
        lines.contains(where: \.isSyllableSynced)
    }

    var isEmpty: Bool { lines.isEmpty }

    private let defaults: UserDefaults
    private let showTranslationKey = "watch.lyrics.showTranslation"
    private let showRomajiKey = "watch.lyrics.showRomaji"
    private let longToneDetectionMode: LyricsLongSyllableDetectionMode = .word
    private let longToneDurationThreshold: TimeInterval = 0.85

    private var loadTask: Task<Void, Never>?
    private var memoryCache: [Int: LyricResponse] = [:]
    private var cacheOrder: [Int] = []
    private let maxCachedTracks = 24
    private var wordSegmentCache: [TimedLyricLine.ID: [WatchLyricWordSegment]] = [:]
    private var lineIndexByID: [TimedLyricLine.ID: Int] = [:]
    private var lastPlaybackTime: TimeInterval = 0

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if defaults.object(forKey: showTranslationKey) == nil {
            self.showTranslation = true
        } else {
            self.showTranslation = defaults.bool(forKey: showTranslationKey)
        }
        self.showRomaji = defaults.bool(forKey: showRomajiKey)
    }

    // MARK: - Loading & Caching

    /// Loads lyrics for `track`, checking in-memory cache -> offline store -> network catalog.
    func load(
        for track: Track?,
        catalog: WatchMusicCatalogService? = nil,
        playbackTime: TimeInterval = 0
    ) {
        let catalog = catalog ?? .shared
        loadTask?.cancel()
        lastPlaybackTime = playbackTime

        guard let track else {
            clear()
            return
        }

        if trackID == track.id, !isLoading, (!lines.isEmpty || isInstrumental) {
            update(playbackTime: playbackTime)
            return
        }

        trackID = track.id
        errorMessage = nil
        lines = []
        parsedLines = []
        isInstrumental = false
        wordSegmentCache.removeAll()
        lineIndexByID.removeAll()
        highlightedLineID = nil
        activeLineIDs = []

        if let cached = memoryCache[track.id] {
            apply(cached, for: track, playbackTime: playbackTime)
            return
        }

        isLoading = true
        let expectedTrackID = track.id
        let startedAt = Date()
        let isPlugin = PluginSourceDirectory.shared.descriptor(for: track.provider) != nil
        let trackPlatform = track.isGoCoLocal ? "local" : track.provider.rawValue
        let requestedSource = track.isGoCoLocal ? "offline_cache" : (isPlugin ? "plugin" : track.provider.rawValue)
        loadTask = Task { [weak self] in
            guard let self else { return }
            // 1. Offline lyrics take priority (instant, works without network).
            if let offline = await self.offlineLyricsProvider?(track.id) {
                guard !Task.isCancelled, self.trackID == expectedTrackID else { return }
                self.cache(offline, for: track.id)
                self.isLoading = false
                self.apply(offline, for: track, playbackTime: self.lastPlaybackTime)
                let hasContent = !self.lines.isEmpty || self.isInstrumental
                self.trackLyricsLoaded(
                    trackPlatform: trackPlatform,
                    requestedSource: requestedSource,
                    resolvedSource: hasContent ? "offline_cache" : "none",
                    outcome: hasContent ? "hit" : "miss",
                    cacheHit: true,
                    latencyMs: Self.elapsedMs(since: startedAt)
                )
                return
            }

            if track.isGoCoLocal {
                guard !Task.isCancelled, self.trackID == expectedTrackID else { return }
                self.isLoading = false
                self.lines = []
                self.parsedLines = []
                self.activeLineIDs = []
                self.highlightedLineID = nil
                self.errorMessage = nil
                self.trackLyricsLoaded(
                    trackPlatform: trackPlatform,
                    requestedSource: requestedSource,
                    resolvedSource: "none",
                    outcome: "miss",
                    cacheHit: false,
                    latencyMs: Self.elapsedMs(since: startedAt)
                )
                return
            }

            // 2. Network fetch via WatchMusicCatalogService.
            do {
                let response = try await catalog.fetchLyrics(for: track)
                guard !Task.isCancelled, self.trackID == expectedTrackID else { return }
                self.cache(response, for: track.id)
                self.isLoading = false
                self.apply(response, for: track, playbackTime: self.lastPlaybackTime)
                let hasContent = !self.lines.isEmpty || self.isInstrumental
                let resolvedSource = hasContent
                    ? Self.resolvedLyricSource(for: track.provider, isPlugin: isPlugin)
                    : "none"
                self.trackLyricsLoaded(
                    trackPlatform: trackPlatform,
                    requestedSource: requestedSource,
                    resolvedSource: resolvedSource,
                    outcome: hasContent ? "hit" : "miss",
                    cacheHit: false,
                    latencyMs: Self.elapsedMs(since: startedAt)
                )
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.trackID == expectedTrackID else { return }
                self.isLoading = false
                self.errorMessage = error.localizedDescription
                self.trackLyricsLoaded(
                    trackPlatform: trackPlatform,
                    requestedSource: requestedSource,
                    resolvedSource: "none",
                    outcome: "error",
                    cacheHit: false,
                    latencyMs: Self.elapsedMs(since: startedAt)
                )
            }
        }
    }

    private func trackLyricsLoaded(
        trackPlatform: String,
        requestedSource: String,
        resolvedSource: String,
        outcome: String,
        cacheHit: Bool,
        latencyMs: Int
    ) {
        TelemetryManager.shared.track(.lyricsLoaded, properties: [
            "track_platform": .string(trackPlatform),
            "requested_source": .string(requestedSource),
            "resolved_source": .string(resolvedSource),
            "outcome": .string(outcome),
            "cache_hit": .bool(cacheHit),
            "word_timed": .bool(hasWordTiming),
            "has_translation": .bool(hasTranslation),
            "user_initiated": .bool(false),
            "latency_bucket": .string(TelemetryBuckets.latency(ms: latencyMs)),
        ])
    }

    private static func elapsedMs(since start: Date) -> Int {
        SafeNumericConversion.roundedNonNegativeInt(Date().timeIntervalSince(start) * 1_000)
    }

    private static func resolvedLyricSource(for provider: MusicProvider, isPlugin: Bool) -> String {
        if isPlugin { return "plugin" }
        switch provider {
        case .netease: return "netease"
        case .qq: return "qq"
        case .kugou: return "kugou"
        case .qishui: return "qishui"
        case .bodian: return "bodian"
        default: return "none"
        }
    }

    /// Pre-populates the in-memory cache (e.g. from offline transfer manifest or prefetch).
    func cache(_ response: LyricResponse, for trackID: Int) {
        memoryCache[trackID] = response
        cacheOrder.removeAll { $0 == trackID }
        cacheOrder.append(trackID)
        while cacheOrder.count > maxCachedTracks {
            let evicted = cacheOrder.removeFirst()
            memoryCache.removeValue(forKey: evicted)
        }
    }

    /// Applies an already-fetched `LyricResponse` directly.
    func apply(_ response: LyricResponse, for track: Track?, playbackTime: TimeInterval? = nil) {
        let parsed = LyricsParser.parse(response, track: track)
        let timed = parsed.synchronizedLines

        isLoading = false
        errorMessage = nil
        isInstrumental = parsed.isInstrumental
        parsedLines = parsed.lines
        lines = timed
        lineIndexByID = Dictionary(
            timed.enumerated().map { ($0.element.id, $0.offset) },
            uniquingKeysWith: { _, latest in latest }
        )
        wordSegmentCache = Self.buildWordSegmentCache(for: timed)

        let time = playbackTime ?? lastPlaybackTime
        update(playbackTime: time)
    }

    func clear() {
        loadTask?.cancel()
        loadTask = nil
        trackID = nil
        lines = []
        parsedLines = []
        isInstrumental = false
        isLoading = false
        errorMessage = nil
        highlightedLineID = nil
        activeLineIDs = []
        wordSegmentCache.removeAll()
        lineIndexByID.removeAll()
    }

    // MARK: - Timeline Tracking

    /// Updates active / highlighted lyric lines for the current playback time.
    func update(playbackTime: TimeInterval) {
        guard playbackTime.isFinite else { return }
        lastPlaybackTime = playbackTime
        guard !lines.isEmpty else {
            if highlightedLineID != nil { highlightedLineID = nil }
            if !activeLineIDs.isEmpty { activeLineIDs = [] }
            return
        }

        let position = LyricPlaybackTimeline.position(at: playbackTime, in: lines)
        if highlightedLineID != position.highlightedLyricID {
            highlightedLineID = position.highlightedLyricID
        }
        if activeLineIDs != position.activeLyricIDs {
            activeLineIDs = position.activeLyricIDs
        }
    }

    func isBeforeHighlightedLine(_ line: TimedLyricLine) -> Bool {
        guard let highlightedIndex, let index = lineIndexByID[line.id] else { return false }
        return index < highlightedIndex
    }

    // MARK: - Word-by-Word Reveal & Annotations

    /// Pre-segmented word blocks for a line (using `LyricWordSegmenter` + `TimedLyricTextBuilder`).
    func wordSegments(for line: TimedLyricLine) -> [WatchLyricWordSegment] {
        if let cached = wordSegmentCache[line.id] { return cached }
        return Self.segmentLine(line)
    }

    /// Character/syllable reveal progress in `0...1` via `LyricHighlightRevealProgress`.
    func revealProgress(
        for attribute: LyricTimingTextAttribute,
        at playbackTime: TimeInterval
    ) -> Double {
        LyricHighlightRevealProgress.progress(
            playbackTime: playbackTime,
            timing: attribute,
            detectionMode: longToneDetectionMode,
            durationThreshold: longToneDurationThreshold
        )
    }

    /// Smooth word-level reveal progress in `0...1` across a `WatchLyricWordSegment`.
    func wordRevealProgress(
        for segment: WatchLyricWordSegment,
        at playbackTime: TimeInterval
    ) -> Double {
        guard !segment.attributes.isEmpty else {
            let duration = segment.endTime - segment.startTime
            guard duration > 0 else { return playbackTime >= segment.startTime ? 1 : 0 }
            return min(max((playbackTime - segment.startTime) / duration, 0), 1)
        }
        let total = segment.attributes.reduce(0.0) { partial, attribute in
            partial + revealProgress(for: attribute, at: playbackTime)
        }
        return min(max(total / Double(segment.attributes.count), 0), 1)
    }

    /// Whole-line progress in `0...1` for line-synced (LRC) lines or simplified AOD rendering.
    func lineRevealProgress(for line: TimedLyricLine, at playbackTime: TimeInterval) -> Double {
        guard playbackTime >= line.time else { return 0 }
        let duration: TimeInterval
        if let explicit = line.duration, explicit > 0 {
            duration = explicit
        } else if let index = lineIndexByID[line.id], lines.indices.contains(index + 1) {
            duration = max(lines[index + 1].time - line.time, 0.25)
        } else {
            return 1
        }
        return min(max((playbackTime - line.time) / duration, 0), 1)
    }

    /// Secondary translation text for a line when `showTranslation` is enabled.
    func translationText(for line: TimedLyricLine) -> String? {
        guard showTranslation,
              let text = line.translation?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return text
    }

    /// Secondary romaji / romanization text for a line when `showRomaji` is enabled.
    func romajiText(for line: TimedLyricLine) -> String? {
        guard showRomaji else { return nil }
        if let roman = line.romanization?.trimmingCharacters(in: .whitespacesAndNewlines), !roman.isEmpty {
            return roman
        }
        if let index = lineIndexByID[line.id], parsedLines.indices.contains(index),
           let romaji = parsedLines[index].romaji?.trimmingCharacters(in: .whitespacesAndNewlines),
           !romaji.isEmpty {
            return romaji
        }
        return nil
    }

    func toggleTranslation() { showTranslation.toggle() }
    func toggleRomaji() { showRomaji.toggle() }

    // MARK: - Segmentation Builder

    private static func buildWordSegmentCache(for lines: [TimedLyricLine]) -> [TimedLyricLine.ID: [WatchLyricWordSegment]] {
        var cache: [TimedLyricLine.ID: [WatchLyricWordSegment]] = [:]
        cache.reserveCapacity(lines.count)
        for line in lines where line.isSyllableSynced {
            cache[line.id] = segmentLine(line)
        }
        return cache
    }

    private static func segmentLine(_ line: TimedLyricLine) -> [WatchLyricWordSegment] {
        guard line.isSyllableSynced else { return [] }
        let attributes = TimedLyricTextBuilder.attributes(from: line.syllables)
        let joinedText = line.syllables.map(\.text).joined()
        let characters = Array(joinedText)
        let ranges = LyricWordSegmenter.blockRanges(in: joinedText)

        return ranges.compactMap { range in
            guard range.lowerBound >= 0,
                  range.upperBound <= characters.count,
                  range.upperBound <= attributes.count,
                  range.lowerBound < range.upperBound else { return nil }
            let segmentAttributes = Array(attributes[range])
            let nonWhitespace = segmentAttributes.filter { !$0.isWhitespace }
            let start = segmentAttributes.map(\.startTime).min() ?? line.time
            let end = segmentAttributes.map(\.endTime).max() ?? start
            return WatchLyricWordSegment(
                text: String(characters[range]),
                startTime: start,
                endTime: end,
                attributes: nonWhitespace.isEmpty ? segmentAttributes : nonWhitespace
            )
        }
    }
}
