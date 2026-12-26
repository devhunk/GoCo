import SwiftUI

/// Preserve the last usable viewport through scene deactivation. UIKit's
/// snapshot/reattachment layouts must not resize scroll views and clamp their
/// native offsets. This stores geometry only; it never scrolls a page.
struct SceneViewportSize {
    private(set) var lastActiveSize: CGSize?

    func resolved(_ proposed: CGSize, active: Bool) -> CGSize {
        if active, Self.isUsable(proposed) { return proposed }
        return lastActiveSize ?? (Self.isUsable(proposed) ? proposed : .zero)
    }

    mutating func record(_ proposed: CGSize, active: Bool) {
        guard active, Self.isUsable(proposed) else { return }
        lastActiveSize = proposed
    }

    private static func isUsable(_ size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
    }
}
