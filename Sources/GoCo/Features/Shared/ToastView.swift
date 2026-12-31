#if os(iOS)
import SwiftUI

struct ToastView: View {
    let toast: Toast

    var body: some View {
        Text(toast.message)
            .font(.system(size: 12.5, weight: .medium))
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .compatGlass(in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
    }
}

/// Shows the current toast at the top of a surface. The now-playing page is
/// presented above the window root (a full-screen cover on iOS), so it hosts
/// its own copy while the root hides theirs.
struct ToastOverlay: ViewModifier {
    @ObservedObject private var center = ToastCenter.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var enabled = true
    var topPadding: CGFloat = 8

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            ZStack {
                if enabled, let toast = center.current {
                    ToastView(toast: toast)
                        .padding(.top, topPadding)
                        .frame(maxWidth: 460)
                        .padding(.horizontal, 16)
                        .id(toast.id)
                        .zIndex(1)
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }
            }
            .allowsHitTesting(false)
            .animation(reduceMotion ? AppAnimation.quick : .spring(duration: 0.3), value: enabled ? center.current : nil)
        }
    }
}
#endif
