import Foundation

public enum OnboardingStepKind: Equatable, Sendable, CaseIterable {
    case disclaimer
    case welcome
    case plugins
    case signIn
    case explore
    case transfer
    case feedback
    case library
}

public enum OnboardingGuidePolicy {
    public static let currentGuideVersion = 1
    public static let guideVersionKey = "onboarding.guideVersion"
    public static let legacyCompletedKey = "onboarding.completed"

    public static let reviewSteps: [OnboardingStepKind] = [
        .welcome, .plugins, .signIn, .explore, .transfer, .feedback, .library,
    ]

    public static func automaticSteps(
        acceptedDisclaimer: Int,
        currentDisclaimerVersion: Int,
        guideVersion: Int,
        legacyCompleted: Bool,
        hasAccount: Bool
    ) -> [OnboardingStepKind] {
        _ = legacyCompleted
        _ = hasAccount
        if acceptedDisclaimer < currentDisclaimerVersion {
            return [.disclaimer] + reviewSteps
        }
        if guideVersion < currentGuideVersion {
            return reviewSteps
        }
        return []
    }

    public static func shouldPresentAutomatically(
        acceptedDisclaimer: Int,
        currentDisclaimerVersion: Int,
        guideVersion: Int,
        legacyCompleted: Bool,
        hasAccount: Bool
    ) -> Bool {
        !automaticSteps(
            acceptedDisclaimer: acceptedDisclaimer,
            currentDisclaimerVersion: currentDisclaimerVersion,
            guideVersion: guideVersion,
            legacyCompleted: legacyCompleted,
            hasAccount: hasAccount
        ).isEmpty
    }

    public static func shouldCompleteOnDismiss(
        acceptedDisclaimer: Int,
        currentDisclaimerVersion: Int,
        guideVersion: Int
    ) -> Bool {
        acceptedDisclaimer >= currentDisclaimerVersion && guideVersion < currentGuideVersion
    }

    public static func complete(in defaults: UserDefaults = .standard) {
        defaults.set(currentGuideVersion, forKey: guideVersionKey)
        defaults.set(true, forKey: legacyCompletedKey)
    }

    public static func reset(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: guideVersionKey)
        defaults.removeObject(forKey: legacyCompletedKey)
    }
}
