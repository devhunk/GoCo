// SPDX-License-Identifier: GPL-3.0-only
// Adapted from MeloX, GPL-3.0-only. See ThirdPartyNotices/MeloX.md.
import CoreGraphics

 public struct LyricsScrollInterfaceVisibilityTracker {
    private var downwardDistance: CGFloat = 0
    private var isInterfaceVisible = true

    public init() {}

     public mutating func begin(isInterfaceVisible: Bool) {
        downwardDistance = 0
        self.isInterfaceVisible = isInterfaceVisible
    }

     public mutating func update(offsetDelta: CGFloat, hideThreshold: CGFloat) -> Bool? {
        guard offsetDelta.isFinite, hideThreshold.isFinite else { return nil }
        if offsetDelta < 0 {
            downwardDistance = 0
            guard !isInterfaceVisible else { return nil }
            isInterfaceVisible = true
            return true
        }
        guard offsetDelta > 0, isInterfaceVisible else { return nil }
        downwardDistance += offsetDelta
        guard downwardDistance >= max(hideThreshold, 1) else { return nil }
        downwardDistance = 0
        isInterfaceVisible = false
        return false
    }

     public mutating func end() {
        downwardDistance = 0
    }
}
