import Foundation
import Testing
@testable import GoCoMusicKit

@Suite("Audio source quality race")
struct QualityRaceTests {
    private func answer(
        delay: TimeInterval,
        quality: AudioQuality?
    ) -> @Sendable () async -> QualityRace.Answer<String> {
        {
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            return .found(quality.map(\.rawValue) ?? "unknown", quality: quality)
        }
    }

    @Test func firstAnswerMeetingTargetWinsImmediately() async {
        let clock = ContinuousClock()
        let started = clock.now
        let result = await QualityRace.run([
            answer(delay: 0.02, quality: .exhigh),
            answer(delay: 120, quality: .lossless),
        ], wanted: .exhigh, window: 1)
        #expect(result.winner == 0)
        #expect(started.duration(to: clock.now) < .seconds(25))
    }

    @Test func lowerTierWaitsForAHigherOneInsideWindow() async {
        let result = await QualityRace.run([
            answer(delay: 0.01, quality: .exhigh),
            answer(delay: 0.08, quality: .hires),
        ], wanted: .hires, window: 0.5)
        #expect(result.winner == 1)
    }

    @Test func unknownQualityNeverWinsWhileKnownAudioCanArrive() async {
        let result = await QualityRace.run([
            answer(delay: 0.01, quality: nil),
            answer(delay: 0.08, quality: .standard),
        ], wanted: .standard, window: 0.5)
        #expect(result.winner == 1)
    }

    @Test func windowReturnsBestAvailableWithoutWaitingForSlowSource() async {
        let clock = ContinuousClock()
        let started = clock.now
        let result = await QualityRace.run([
            answer(delay: 0.01, quality: .standard),
            answer(delay: 120, quality: .hires),
        ], wanted: .hires, window: 0.12)
        #expect(result.winner == 0)
        #expect(started.duration(to: clock.now) < .seconds(25))
    }

    @Test func cancellationDoesNotKeepCompletedRaceAlive() async {
        let clock = ContinuousClock()
        let started = clock.now
        let result = await QualityRace.run([
            answer(delay: 0.01, quality: .exhigh),
            answer(delay: 120, quality: .hires),
        ], wanted: .exhigh, window: 20)
        #expect(result.winner == 0)
        #expect(started.duration(to: clock.now) < .seconds(25))
    }

    @Test func callerCancellationEndsARaceWaitingForSlowSource() async {
        let task = Task {
            await QualityRace.run([
                answer(delay: 10, quality: .hires),
            ], wanted: .hires, window: 20)
        }
        try? await Task.sleep(nanoseconds: 30_000_000)
        task.cancel()
        let clock = ContinuousClock()
        let started = clock.now
        let result = await task.value
        #expect(result.winner == nil)
        #expect(started.duration(to: clock.now) < .milliseconds(300))
    }

    @Test func failuresProduceNoWinnerAfterAllSourcesAnswered() async {
        let first: @Sendable () async -> QualityRace.Answer<String> = { .failed("甲") }
        let second: @Sendable () async -> QualityRace.Answer<String> = { .failed("乙") }
        let result = await QualityRace.run([
            first,
            second,
        ], wanted: .lossless, window: 1)
        #expect(result.winner == nil)
        #expect(result.answers.count == 2)
    }
}
