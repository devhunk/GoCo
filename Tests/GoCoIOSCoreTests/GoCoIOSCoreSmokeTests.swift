import Foundation
import Testing
import UIKit
@testable import GoCoCore
@testable import GoCoMusicKit

@Suite("GoCo iOS core smoke tests")
struct GoCoIOSCoreSmokeTests {
    @Test func identityUsesGoCoNamespace() {
        #expect(GoCoIdentity.namespace(for: "com.iodevo.goco") == "com.iodevo.goco")
        #expect(GoCoIdentity.namespace(for: "com.iodevo.goco.dev") == "com.iodevo.goco.dev")
    }

    @Test @MainActor func iosMainWindowCanBeConstructed() {
        let window = IOSMainWindow()
        _ = window.body
    }
}

@Suite("App haptics")
struct AppHapticsTests {
    @Test func preferenceDefaultsOnAndRespectsAnExplicitOptOut() throws {
        let suite = "GoCoHapticsTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(HapticFeedbackPreference.isEnabled(in: defaults))
        defaults.set(false, forKey: HapticFeedbackPreference.key)
        #expect(!HapticFeedbackPreference.isEnabled(in: defaults))
        defaults.set(true, forKey: HapticFeedbackPreference.key)
        #expect(HapticFeedbackPreference.isEnabled(in: defaults))
    }

    @Test @MainActor func importFeedbackUsesOneBatchOutcome() {
        #expect(AppHaptics.importFeedback(imported: 0, total: 0) == nil)
        #expect(AppHaptics.importFeedback(imported: 0, total: 3) == .error)
        #expect(AppHaptics.importFeedback(imported: 2, total: 3) == .warning)
        #expect(AppHaptics.importFeedback(imported: 3, total: 3) == .success)
    }

    @Test func scrubberIgnoresHoldingAndJitterAtAnEdge() {
        var feedback = ScrubberBoundaryFeedback(start: 0.4)
        let values = [0.8, 1, 1, 0.997, 1, 0.8, 1, 0, 0]
        let impacts = values.map { feedback.reachedEdge(at: $0) }
        #expect(impacts == [false, true, false, false, false, false, true, true, false])
    }

    @Test func scrubberMustLeaveItsStartingEdgeBeforeReturning() {
        var feedback = ScrubberBoundaryFeedback(start: 0)
        let values = [0.0, 0.01, 0, 0.1, 0]
        let impacts = values.map { feedback.reachedEdge(at: $0) }
        #expect(impacts == [false, false, false, false, true])
    }
}
