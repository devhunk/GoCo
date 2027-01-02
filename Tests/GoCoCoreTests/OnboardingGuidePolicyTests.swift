import Foundation
import Testing
@testable import GoCoCore

@Suite("Onboarding guide policy tests")
struct OnboardingGuidePolicyTests {
    private let currentDisclaimer = 4

    @Test func freshInstallShowsDisclaimerThenGuide() {
        let initial = OnboardingGuidePolicy.automaticSteps(
            acceptedDisclaimer: 0,
            currentDisclaimerVersion: currentDisclaimer,
            guideVersion: 0,
            legacyCompleted: false,
            hasAccount: false
        )
        #expect(initial == [.disclaimer] + OnboardingGuidePolicy.reviewSteps)

        let afterDisclaimer = OnboardingGuidePolicy.automaticSteps(
            acceptedDisclaimer: currentDisclaimer,
            currentDisclaimerVersion: currentDisclaimer,
            guideVersion: 0,
            legacyCompleted: false,
            hasAccount: false
        )
        #expect(afterDisclaimer == OnboardingGuidePolicy.reviewSteps)
        #expect(!afterDisclaimer.contains(.disclaimer))
    }

    @Test func legacyOrSignedInUsersStillSeeGuideOnce() {
        for (legacyCompleted, hasAccount) in [(true, false), (false, true), (true, true)] {
            let steps = OnboardingGuidePolicy.automaticSteps(
                acceptedDisclaimer: currentDisclaimer,
                currentDisclaimerVersion: currentDisclaimer,
                guideVersion: 0,
                legacyCompleted: legacyCompleted,
                hasAccount: hasAccount
            )
            #expect(steps == OnboardingGuidePolicy.reviewSteps)
        }
    }

    @Test func expiredDisclaimerPrecedesGuideForUpgradingUsers() {
        let steps = OnboardingGuidePolicy.automaticSteps(
            acceptedDisclaimer: currentDisclaimer - 1,
            currentDisclaimerVersion: currentDisclaimer,
            guideVersion: 0,
            legacyCompleted: true,
            hasAccount: true
        )
        #expect(steps == [.disclaimer] + OnboardingGuidePolicy.reviewSteps)
    }

    @Test func completedGuideDoesNotPresentAgain() {
        let steps = OnboardingGuidePolicy.automaticSteps(
            acceptedDisclaimer: currentDisclaimer,
            currentDisclaimerVersion: currentDisclaimer,
            guideVersion: OnboardingGuidePolicy.currentGuideVersion,
            legacyCompleted: true,
            hasAccount: true
        )
        #expect(steps.isEmpty)
        #expect(!OnboardingGuidePolicy.shouldPresentAutomatically(
            acceptedDisclaimer: currentDisclaimer,
            currentDisclaimerVersion: currentDisclaimer,
            guideVersion: OnboardingGuidePolicy.currentGuideVersion,
            legacyCompleted: true,
            hasAccount: true
        ))
    }

    @Test func reviewStepsExcludeDisclaimer() {
        #expect(!OnboardingGuidePolicy.reviewSteps.contains(.disclaimer))
        #expect(OnboardingGuidePolicy.reviewSteps.count == 7)
        #expect(OnboardingGuidePolicy.reviewSteps == [
            .welcome, .plugins, .signIn, .explore, .transfer, .feedback, .library,
        ])
    }

    @Test func completeAndResetPersistExpectedKeys() {
        let suiteName = "OnboardingGuidePolicyTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        OnboardingGuidePolicy.complete(in: defaults)
        #expect(defaults.integer(forKey: OnboardingGuidePolicy.guideVersionKey) == OnboardingGuidePolicy.currentGuideVersion)
        #expect(defaults.bool(forKey: OnboardingGuidePolicy.legacyCompletedKey))

        OnboardingGuidePolicy.reset(in: defaults)
        #expect(defaults.object(forKey: OnboardingGuidePolicy.guideVersionKey) == nil)
        #expect(defaults.object(forKey: OnboardingGuidePolicy.legacyCompletedKey) == nil)
    }

    @Test func dismissOnlyCompletesAfterDisclaimerIsAccepted() {
        #expect(!OnboardingGuidePolicy.shouldCompleteOnDismiss(
            acceptedDisclaimer: currentDisclaimer - 1,
            currentDisclaimerVersion: currentDisclaimer,
            guideVersion: 0
        ))
        #expect(OnboardingGuidePolicy.shouldCompleteOnDismiss(
            acceptedDisclaimer: currentDisclaimer,
            currentDisclaimerVersion: currentDisclaimer,
            guideVersion: 0
        ))
        #expect(!OnboardingGuidePolicy.shouldCompleteOnDismiss(
            acceptedDisclaimer: currentDisclaimer,
            currentDisclaimerVersion: currentDisclaimer,
            guideVersion: OnboardingGuidePolicy.currentGuideVersion
        ))
    }
}
