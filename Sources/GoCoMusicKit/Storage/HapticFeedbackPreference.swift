import Foundation

/// Each device keeps its own preference for app-provided feedback.
public enum HapticFeedbackPreference {
    public static let key = "settings.hapticsEnabled"

    public static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }
}
