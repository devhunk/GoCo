import Foundation

/// Chooses between concurrent source answers by the tier they actually serve.
///
/// A source that reaches the wanted tier wins immediately. A source with an
/// unknown or lower tier can still win as the best fallback once every source
/// has answered or the race window expires. Unknown tiers never win while a
/// better answer may still arrive.
public enum QualityRace {
    public enum Answer<Value: Sendable>: Sendable {
        case found(Value, quality: AudioQuality?)
        case failed(String)
    }

    public struct Result<Value: Sendable>: Sendable {
        public let winner: Int?
        public let answers: [Answer<Value>?]
    }

    public static let defaultWindow: TimeInterval = 6

    private enum Event<Value: Sendable>: Sendable {
        case answered(Int, Answer<Value>)
        case windowEnded
        case timedOut
        case cancelled
    }

    private final class CancellationSignal: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Never>?
        private var cancelled = false

        func wait() async {
            await withCheckedContinuation { continuation in
                lock.lock()
                if cancelled {
                    lock.unlock()
                    continuation.resume()
                } else {
                    self.continuation = continuation
                    lock.unlock()
                }
            }
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let continuation = continuation
            self.continuation = nil
            lock.unlock()
            continuation?.resume()
        }
    }

    public static func run<Value: Sendable>(
        _ entries: [@Sendable () async -> Answer<Value>],
        wanted: AudioQuality,
        window: TimeInterval = QualityRace.defaultWindow,
        timeout: TimeInterval? = nil
    ) async -> Result<Value> {
        guard !entries.isEmpty else { return Result(winner: nil, answers: []) }
        guard !Task.isCancelled else { return Result(winner: nil, answers: []) }

        return await withTaskGroup(of: Event<Value>.self) { group in
            let cancellation = CancellationSignal()
            for (index, entry) in entries.enumerated() {
                group.addTask {
                    .answered(index, await entry())
                }
            }
            group.addTask {
                let safeWindow = window.isFinite ? min(max(0, window), 86_400) : 0
                let nanoseconds = UInt64(safeWindow * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanoseconds)
                return .windowEnded
            }
            if let timeout {
                group.addTask {
                    let safeTimeout = timeout.isFinite ? min(max(0, timeout), 86_400) : 0
                    let nanoseconds = UInt64(safeTimeout * 1_000_000_000)
                    try? await Task.sleep(nanoseconds: nanoseconds)
                    return .timedOut
                }
            }
            group.addTask {
                await withTaskCancellationHandler {
                    await cancellation.wait()
                    return .cancelled
                } onCancel: {
                    cancellation.cancel()
                }
            }
            defer { group.cancelAll() }

            var answers = Array<Answer<Value>?>(repeating: nil, count: entries.count)
            var remaining = entries.count
            var arrival = 0
            var best: (index: Int, rank: Int, arrival: Int)?
            var windowExpired = false

            func consider(_ index: Int, _ answer: Answer<Value>) {
                guard case .found(_, let served) = answer else { return }
                let rank = score(served: served, wanted: wanted)
                let order = arrival
                arrival += 1
                if best == nil || rank > best!.rank
                    || (rank == best!.rank && order < best!.arrival) {
                    best = (index, rank, order)
                }
            }

            for await event in group {
                if Task.isCancelled {
                    return Result(winner: nil, answers: answers)
                }
                switch event {
                case .answered(let index, let answer):
                    answers[index] = answer
                    remaining -= 1
                    consider(index, answer)
                    if case .found(_, let served) = answer, meets(served, wanted: wanted) {
                        return Result(winner: index, answers: answers)
                    }
                    if windowExpired, let best {
                        return Result(winner: best.index, answers: answers)
                    }
                    if remaining == 0 { return Result(winner: best?.index, answers: answers) }
                case .windowEnded:
                    if let best {
                        return Result(winner: best.index, answers: answers)
                    }
                    windowExpired = true
                case .timedOut:
                    return Result(winner: best?.index, answers: answers)
                case .cancelled:
                    return Result(winner: nil, answers: answers)
                }
            }
            return Result(winner: best?.index, answers: answers)
        }
    }

    public static func meets(_ served: AudioQuality?, wanted: AudioQuality) -> Bool {
        guard let served else { return false }
        return rank(served) >= rank(wanted)
    }

    private static func rank(_ quality: AudioQuality) -> Int {
        AudioQuality.allCases.firstIndex(of: quality) ?? 0
    }

    /// Keeps a lower-tier known answer above an unknown one, while retaining
    /// unknown-but-playable streams as the final fallback.
    private static func score(
        served: AudioQuality?,
        wanted: AudioQuality
    ) -> Int {
        guard let served else { return -1 }
        let base = rank(served)
        return meets(served, wanted: wanted) ? 100 + base : base
    }
}
