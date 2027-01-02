import Foundation
import SwiftUI

/// Executes `body` synchronously on the main actor without triggering the
/// iOS 16 `_swift_task_isCurrentExecutor` crash inside
/// `MainActor.assumeIsolated` when invoked from UIKit/CoreAnimation/Combine
/// callbacks on the main thread.
@discardableResult
func runOnMainActorCompat<T: Sendable>(_ body: @MainActor () -> T) -> T {
    if #available(iOS 17.0, watchOS 10.0, macOS 14.0, *) {
        return MainActor.assumeIsolated(body)
    } else {
        precondition(Thread.isMainThread, "Expected execution on the main thread")
        return withoutActuallyEscaping(body) { (_ fn: @escaping @MainActor () -> T) -> T in
            let nonIsolated = unsafeBitCast(fn, to: (() -> T).self)
            return nonIsolated()
        }
    }
}

#if os(iOS)
private struct CompatGeometryObserver<T: Equatable>: View {
    let value: T
    let action: (T) -> Void

    var body: some View {
        Color.clear
            .onAppear { action(value) }
            .onChange(of: value) { newValue in
                action(newValue)
            }
    }
}
#endif

extension View {
    /// Reads geometry changes natively on iOS 17+ / macOS / watchOS, and falls
    /// back on iOS 16 to an isolated per-view `GeometryReader` observer with no
    /// shared `PreferenceKey` (avoiding nested key collisions and O(N) merges).
    @preconcurrency
    @ViewBuilder
    func compatOnGeometryChange<T: Equatable & Sendable>(
        for type: T.Type,
        of transform: @escaping @Sendable (GeometryProxy) -> T,
        action: @escaping (T) -> Void
    ) -> some View {
        #if os(iOS)
        if #available(iOS 17.0, *) {
            self.onGeometryChange(for: type, of: transform, action: action)
        } else {
            self.background(
                GeometryReader { proxy in
                    CompatGeometryObserver(value: transform(proxy), action: action)
                }
            )
        }
        #else
        self.onGeometryChange(for: type, of: transform, action: action)
        #endif
    }
}
