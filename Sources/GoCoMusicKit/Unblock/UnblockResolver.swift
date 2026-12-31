import Foundation
import os.log

/// Finds a full-length stream for a track its own platform will not play:
/// the user's imported sources first, then the other platforms in the
/// user's account order, with Qishui last. Lookups run in parallel, but the earliest source in that
/// order that succeeds always wins, so the result does not depend on timing.
 public enum UnblockResolver {
     public enum Purpose {
        case playback
        /// Skip Qishui and plugins that download the entire file before playback.
        case prefetch
    }

    /// Why one source could not serve the song.
     public struct Failure: Sendable, Equatable {
         public let source: AudioSourceID
         public let reason: String

         public init(source: AudioSourceID, reason: String) {
            self.source = source
            self.reason = reason
        }
    }

     public struct Resolution {
         public let source: ResolvedAudioSource?
        /// Sources that were tried and failed, plus the one returned.
         public let attemptedSources: Set<AudioSourceID>
        /// One entry per source that failed, in the order they are preferred.
         public var failures: [Failure] = []
    }

     public static let sourceTimeout: TimeInterval = 10
    /// Imported scripts load, search and call their own servers in turn.
     public static let importedTimeout: TimeInterval = 25
    /// How long a ready answer below the wanted tier may wait for a better one.
     public static let preferenceWindow: TimeInterval = QualityRace.defaultWindow
    /// Qishui runs after the others and needs time to fetch and decrypt.
     public static let qishuiTimeout: TimeInterval = 20

    private static let log = Logger(subsystem: "com.iodevo.goco", category: "audio-source")
    private static let parallelSources: [any UnblockSource] = [
        NeteaseUnblockSource(),
        QQUnblockSource(),
        KugouUnblockSource(),
    ]
    private static let lastSource: any UnblockSource = QishuiUnblockSource()

    private static func availableSources() async -> [any UnblockSource] {
        var sources = parallelSources
#if canImport(JavaScriptCore)
        let plugins = await MainActor.run { PluginManager.shared.foreignAudioSources }
        sources.insert(contentsOf: plugins, at: min(1, sources.count))
#endif
        var seen: Set<AudioSourceID> = []
        return sources.filter { seen.insert($0.id).inserted }
    }

     public static func resolve(
        _ track: Track,
        quality: AudioQuality,
        excluding excluded: Set<AudioSourceID> = [],
        purpose: Purpose = .playback,
        platformOrder: [MusicProvider]? = nil
    ) async -> Resolution {
        let query = UnblockQuery(track: track)
        let origin = AudioSourceID(platform: query.origin)
        let startedAt = Date()
        let available = await availableSources()
        var usable: [any UnblockSource] = []
        for source in available where source.id != origin && !excluded.contains(source.id) {
            #if canImport(JavaScriptCore)
            if purpose == .prefetch, let plugin = source as? PluginAudioSource,
               await plugin.adapter.fetchesWholeFile { continue }
            #endif
            if await source.isAvailable() { usable.append(source) }
        }
        let ordered: [any UnblockSource]
        if let platformOrder {
            ordered = order(usable, platforms: platformOrder)
        } else {
            ordered = await order(usable)
        }

        GoCoRunLog.debug(
            .unblock,
            "开始匹配替代音源 trackID=\(track.id) origin=\(origin?.rawValue ?? "-") quality=\(quality.rawValue) purpose=\(purpose == .prefetch ? "prefetch" : "playback") candidates=[\(ordered.map(\.id.rawValue).joined(separator: ","))] excludedCount=\(excluded.count)"
        )

        var attempted = Set<AudioSourceID>()
        var failures: [Failure] = []
        if !ordered.isEmpty {
            let (winner, failed) = await race(ordered, query: query, quality: quality)
            failures = failed
            attempted.formUnion(failed.map(\.source))
            if let winner {
                attempted.insert(winner.id)
                GoCoRunLog.debug(
                    .unblock,
                    "匹配替代音源成功 trackID=\(track.id) winner=\(winner.id.rawValue) quality=\(winner.quality?.rawValue ?? "-") bitrate=\(winner.bitrate.map(String.init) ?? "-") attempted=\(attempted.count) failed=\(failures.count) elapsedMs=\(GoCoRunLog.elapsedMS(since: startedAt))"
                )
                return Resolution(source: winner, attemptedSources: attempted, failures: failures)
            }
        }

        if purpose == .playback, lastSource.id != origin, !excluded.contains(lastSource.id),
           !Task.isCancelled, await lastSource.isAvailable() {
            attempted.insert(lastSource.id)
            switch await attempt(lastSource, query: query, quality: quality, timeout: qishuiTimeout) {
            case .found(let stream):
                let winner = ResolvedAudioSource(id: lastSource.id, stream: stream)
                GoCoRunLog.debug(
                    .unblock,
                    "匹配替代音源成功 trackID=\(track.id) winner=\(winner.id.rawValue) quality=\(winner.quality?.rawValue ?? "-") bitrate=\(winner.bitrate.map(String.init) ?? "-") attempted=\(attempted.count) failed=\(failures.count) elapsedMs=\(GoCoRunLog.elapsedMS(since: startedAt))"
                )
                return Resolution(source: winner, attemptedSources: attempted, failures: failures)
            case .failed(let reason):
                failures.append(.init(source: lastSource.id, reason: reason))
            }
        }

        if !Task.isCancelled, !failures.isEmpty {
            let summary = failures.prefix(6).map { "\($0.source.rawValue):\($0.reason)" }.joined(separator: "; ")
            GoCoRunLog.warning(
                .unblock,
                "全部替代音源均失败 trackID=\(track.id) origin=\(origin?.rawValue ?? "-") quality=\(quality.rawValue) count=\(failures.count) elapsedMs=\(GoCoRunLog.elapsedMS(since: startedAt)) detail=\(summary)"
            )
        } else {
            GoCoRunLog.debug(
                .unblock,
                "无可用替代音源 trackID=\(track.id) origin=\(origin?.rawValue ?? "-") attempted=\(attempted.count) elapsedMs=\(GoCoRunLog.elapsedMS(since: startedAt))"
            )
        }
        return Resolution(source: nil, attemptedSources: attempted, failures: failures)
    }

    /// Resolve only the selected source, even if installed plugins change during the request.
    public static func resolve(_ track: Track, source id: AudioSourceID, quality: AudioQuality) async -> Resolution {
        let query = UnblockQuery(track: track)
        let startedAt = Date()
        let sources = await availableSources()
        guard id != AudioSourceID(platform: query.origin),
              let source = (sources + [lastSource]).first(where: { $0.id == id }),
              await source.isAvailable(), !Task.isCancelled else {
            GoCoRunLog.debug(.unblock, "指定音源不可用 trackID=\(track.id) source=\(id.rawValue)")
            return Resolution(source: nil, attemptedSources: [])
        }
        let timeout = await Self.timeout(for: source)
        switch await attempt(source, query: query, quality: quality, timeout: timeout) {
        case .found(let stream):
            GoCoRunLog.debug(
                .unblock,
                "指定音源匹配成功 trackID=\(track.id) source=\(id.rawValue) quality=\(stream.quality?.rawValue ?? "-") elapsedMs=\(GoCoRunLog.elapsedMS(since: startedAt))"
            )
            return Resolution(source: ResolvedAudioSource(id: id, stream: stream), attemptedSources: [id])
        case .failed(let reason):
            if !Task.isCancelled {
                GoCoRunLog.warning(
                    .unblock,
                    "指定音源匹配失败 trackID=\(track.id) source=\(id.rawValue) reason=\(reason) elapsedMs=\(GoCoRunLog.elapsedMS(since: startedAt))"
                )
            }
            return Resolution(source: nil, attemptedSources: [id], failures: [.init(source: id, reason: reason)])
        }
    }

    /// A source without declared tiers can still accept a playback request.
    public static func pluginQualityOptions(for query: UnblockQuery, source id: AudioSourceID) async throws -> [AudioQualityOption] {
        #if canImport(JavaScriptCore)
        let plugins = await MainActor.run { PluginManager.shared.foreignAudioSources }
        guard id != AudioSourceID(platform: query.origin),
              let plugin = plugins.first(where: { $0.id == id }) as? PluginAudioSource,
              await plugin.isAvailable() else {
            throw UnblockMiss.noStream(String(localized: "音源未配置或已停用"))
        }
        let options = try await plugin.qualityOptions(query)
        if options.isEmpty, await plugin.adapter.has("playback.audio@1", "qualityOptions") {
            throw UnblockMiss.noMatch
        }
        return AudioQualityOption.unified(options)
        #else
        throw MusicProviderError.unsupported
        #endif
    }

    /// The tiers the source serving a gray track offers, for the quality menu.
     public static func qualityOptions(for track: Track, source id: AudioSourceID) async -> [AudioQualityOption] {
        let available = await availableSources()
        guard let source = (available + [lastSource]).first(where: { $0.id == id }) else { return [] }
        let options = (try? await source.qualityOptions(UnblockQuery(track: track))) ?? []
        return AudioQualityOption.unified(options)
    }

    /// Imported sources first; then the platforms in the order the user
    /// arranged the accounts.
    private static func order(_ sources: [any UnblockSource]) async -> [any UnblockSource] {
        let platforms = await MainActor.run { GoCoMusicKitHooks.platformOrderProvider() }
        return order(sources, platforms: platforms)
    }

     public static func order(_ sources: [any UnblockSource], platforms: [MusicProvider]) -> [any UnblockSource] {
        func rank(_ source: any UnblockSource) -> Int {
            source.id.platform.flatMap(platforms.firstIndex(of:)) ?? platforms.count
        }
        let imported = sources.filter { $0.id.isImported }
        // Stable: sources the order does not rank keep their place after the ranked ones.
        let ranked = sources.filter { !$0.id.isImported }.enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map(\.element)
        return imported + ranked
    }

    private enum Outcome: Sendable { case found(UnblockStream), failed(String) }

     public static func race(
        _ sources: [any UnblockSource],
        query: UnblockQuery,
        quality: AudioQuality,
        preferenceWindow: TimeInterval = UnblockResolver.preferenceWindow
    ) async -> (ResolvedAudioSource?, [Failure]) {
        let entries: [@Sendable () async -> QualityRace.Answer<UnblockStream>] = sources.map { source in
            {
                let timeout = await Self.timeout(for: source)
                switch await attempt(source, query: query, quality: quality, timeout: timeout) {
                case .found(let stream):
                    return .found(stream, quality: stream.quality)
                case .failed(let reason):
                    return .failed(reason)
                }
            }
        }
        let raced = await QualityRace.run(entries, wanted: quality, window: preferenceWindow)
        let failures = raced.answers.enumerated().compactMap { index, answer -> Failure? in
            guard case .failed(let reason)? = answer else { return nil }
            return Failure(source: sources[index].id, reason: reason)
        }
        guard let index = raced.winner,
              case .found(let stream, quality: _)? = raced.answers[index] else {
            return (nil, failures)
        }
        return (ResolvedAudioSource(id: sources[index].id, stream: stream), failures)
    }

    static func timeout(for source: any UnblockSource) async -> TimeInterval {
        if source.id == .qishui { return qishuiTimeout }
        #if canImport(JavaScriptCore)
        if let plugin = source as? PluginAudioSource {
            return await plugin.adapter.fetchesWholeFile ? qishuiTimeout : sourceTimeout
        }
        #endif
        if source.id.isImported { return importedTimeout }
        return sourceTimeout
    }

    /// One source's answer, with the reason when it has no stream.
    private static func attempt(
        _ source: any UnblockSource,
        query: UnblockQuery,
        quality: AudioQuality,
        timeout: TimeInterval
    ) async -> Outcome {
        // Imported scripts can be edited, replaced or recover at any time.
        let remembers = !source.id.isImported
        let startedAt = Date()
        if remembers, let reason = await UnblockFailureMemory.shared.reason(source.id, query) {
            GoCoRunLog.debug(.unblock, "命中音源失败缓存 source=\(source.id.rawValue) reason=\(reason)")
            return .failed(reason)
        }
        do {
            let stream = try await withTimeout(timeout) { try await source.resolve(query, quality: quality) }
            guard let stream else { throw UnblockMiss.noMatch }
            GoCoRunLog.debug(
                .unblock,
                "音源返回有效结果 source=\(source.id.rawValue) quality=\(stream.quality?.rawValue ?? "-") bitrate=\(stream.bitrate.map(String.init) ?? "-") elapsedMs=\(GoCoRunLog.elapsedMS(since: startedAt))"
            )
            return .found(stream)
        } catch {
            let reason = PlaybackFailure.describe(error)
            if !Task.isCancelled {
                if remembers, let miss = error as? UnblockMiss {
                    await UnblockFailureMemory.shared.remember(miss, source: source.id, query)
                }
                let elapsedMS = GoCoRunLog.elapsedMS(since: startedAt)
                log.error("source=\(source.id.rawValue, privacy: .public) operation=resolve error=\(reason, privacy: .public)")
                GoCoRunLog.warning(
                    .unblock,
                    "音源匹配失败 source=\(source.id.rawValue) reason=\(reason) elapsedMs=\(elapsedMS)"
                )
            }
            return .failed(reason)
        }
    }

     public struct TimeoutError: LocalizedError {
         public var errorDescription: String? { String(localized: "查找超时") }
    }

    /// Returns at the deadline even when the operation ignores cancellation,
    /// e.g. while it waits for a shared script load or search.
     public static func withTimeout<T: Sendable>(
        _ seconds: TimeInterval,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let gate = TimeoutGate<T>()
        let safeSeconds = seconds.isFinite ? min(max(0, seconds), 86_400) : 0
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard gate.start(continuation) else { return }
                let work = Task {
                    do { gate.finish(.success(try await operation())) }
                    catch { gate.finish(.failure(error)) }
                }
                let timer = Task {
                    try await Task.sleep(nanoseconds: UInt64(safeSeconds * 1_000_000_000))
                    gate.finish(.failure(TimeoutError()))
                }
                gate.own([work], timer)
            }
        } onCancel: {
            gate.finish(.failure(CancellationError()))
        }
    }

    private final class TimeoutGate<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Error>?
        private var result: Result<T, Error>?
        private var work: [Task<Void, Never>] = []
        private var timer: Task<Void, Error>?

        func start(_ continuation: CheckedContinuation<T, Error>) -> Bool {
            lock.lock()
            // Cancelled before it began.
            if let result { lock.unlock(); continuation.resume(with: result); return false }
            self.continuation = continuation
            lock.unlock()
            return true
        }

        func own(_ work: [Task<Void, Never>], _ timer: Task<Void, Error>) {
            lock.lock()
            self.work = work
            self.timer = timer
            let done = result != nil
            if done {
                self.work = []
                self.timer = nil
            }
            lock.unlock()
            if done { work.forEach { $0.cancel() }; timer.cancel() }
        }

        func finish(_ value: Result<T, Error>) {
            lock.lock()
            guard result == nil else { lock.unlock(); return }
            result = value
            let waiting = continuation
            continuation = nil
            let tasks = work
            let timer = timer
            self.work = []
            self.timer = nil
            lock.unlock()
            tasks.forEach { $0.cancel() }
            timer?.cancel()
            waiting?.resume(with: value)
        }
    }
}

/// A source's definite answer that it cannot serve the song.
 public enum UnblockMiss: LocalizedError, Equatable {
    /// The platform has no copy of the same recording.
    case noMatch
    /// It has the recording but gave no full stream.
    case noStream(String)

     public var errorDescription: String? {
        switch self {
        case .noMatch: return String(localized: "未找到匹配的歌曲")
        case .noStream(let reason): return reason
        }
    }

    /// Whether the platform has the song rarely changes; whether the account
    /// may play it can change at any moment.
     public var lifetime: TimeInterval {
        switch self {
        case .noMatch: return 10 * 60
        case .noStream: return 60
        }
    }
}

/// Remembers, for a while, that a source has no copy of a song, so skipping
/// back and forth does not search every platform again.
 public actor UnblockFailureMemory {
     public static let shared = UnblockFailureMemory()

    private struct Key: Hashable {
        let source: AudioSourceID
        let query: UnblockQuery
    }

    private var misses: [Key: (reason: String, expiry: Date)] = [:]

     public func reason(_ source: AudioSourceID, _ query: UnblockQuery) -> String? {
        let key = Key(source: source, query: query)
        guard let miss = misses[key] else { return nil }
        if miss.expiry > Date() { return miss.reason }
        misses[key] = nil
        return nil
    }

     public func remember(_ miss: UnblockMiss, source: AudioSourceID, _ query: UnblockQuery) {
        let now = Date()
        if misses.count > 500 { misses = misses.filter { $0.value.expiry > now } }
        misses[Key(source: source, query: query)] = (PlaybackFailure.describe(miss), now.addingTimeInterval(miss.lifetime))
    }

     public func removeAll() {
        misses.removeAll()
    }
}
