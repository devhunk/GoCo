import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Tracks scrolling without publishing anything, so hover handlers can
/// consult it without re-rendering the views that read it.
@MainActor
enum ScrollActivity {
    /// Hover entries are ignored for this long after the last scroll event,
    /// which also covers the gaps between momentum events.
    private static let settleInterval: TimeInterval = 0.2
    private static var lastScrollTime: TimeInterval = -.infinity
    #if os(macOS)
    private static var monitor: Any?
    #endif

    static var isScrolling: Bool {
        #if os(macOS)
        installIfNeeded()
        #endif
        return ProcessInfo.processInfo.systemUptime - lastScrollTime < settleInterval
    }

    static func recordScroll(at timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lastScrollTime = timestamp
    }

    #if os(macOS)
    static func installIfNeeded() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            // Event timestamps share the system uptime clock.
            ScrollActivity.recordScroll(at: event.timestamp)
            return event
        }
    }
    #endif
}

extension View {
    /// `onHover` that ignores pointer entries while content scrolls beneath a
    /// stationary pointer. Otherwise every card and row crossed during a
    /// scroll starts its own hover animation and shadow pass. Exits still
    /// arrive, so nothing stays highlighted.
    func scrollAwareHover(perform action: @escaping (Bool) -> Void) -> some View {
        onHover { hovering in
            if hovering, ScrollActivity.isScrolling { return }
            action(hovering)
        }
    }
}
