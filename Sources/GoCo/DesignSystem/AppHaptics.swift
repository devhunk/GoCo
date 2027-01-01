#if os(iOS)
import UIKit

/// Call from the initiating control so remote commands and playback updates stay silent.
@MainActor
enum AppHaptics {
    private static let selectionGenerator = UISelectionFeedbackGenerator()
    private static let impactGenerator = UIImpactFeedbackGenerator(style: .light)
    private static let notificationGenerator = UINotificationFeedbackGenerator()

    private static var canPlay: Bool {
        MainWindowVisibility.shared.isActive && HapticFeedbackPreference.isEnabled() && !Task.isCancelled
    }

    static func prepareSelection() {
        guard canPlay else { return }
        selectionGenerator.prepare()
    }

    static func selection() {
        guard canPlay else { return }
        selectionGenerator.selectionChanged()
    }

    static func lightImpact() {
        guard canPlay else { return }
        impactGenerator.impactOccurred()
    }

    static func notification(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        guard canPlay else { return }
        notificationGenerator.notificationOccurred(type)
    }

    static func importCompleted(imported: Int, total: Int) {
        guard let type = importFeedback(imported: imported, total: total) else { return }
        notification(type)
    }

    static func importFeedback(imported: Int, total: Int) -> UINotificationFeedbackGenerator.FeedbackType? {
        guard total > 0 else { return nil }
        if imported == 0 { return .error }
        return imported == total ? .success : .warning
    }
}
#endif
