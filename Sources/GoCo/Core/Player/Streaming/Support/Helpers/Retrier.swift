#if os(iOS) || GOCO_STREAMING_TESTS
//
//  Created by Dimitrios Chatzieleftheriou on 13/11/2020.
//  Copyright © 2020 Decimal. All rights reserved.
//

import Foundation

/// An object that coordinates the retrying of a method (closure)
final class Retrier {
    private let lock = UnfairLock()
    private var interval: DispatchTimeInterval = .seconds(1)
    private var callback: (() -> Void)?

    private let maxInterval: Int
    private let timeoutTimer: DispatchTimerSource

    var currentInterval: DispatchTimeInterval {
        lock.withLock { interval }
    }

    /// Initializes a new object with the given parameters
    /// - Parameters:
    ///   - interval: The Mach absolute time at which to execute the dispatch source's event handler.
    ///   - maxInterval: The maximum interval in which the internal timer will retry the callback.
    ///   - underlyingQueue: An optional `DispatchQueue` objects to be assigned on the timer.
    init(interval: DispatchTimeInterval, maxInterval: Int, underlyingQueue: DispatchQueue?) {
        self.interval = interval
        self.maxInterval = maxInterval
        timeoutTimer = DispatchTimerSource(queue: underlyingQueue)
    }

    /// Starts the process of retrying, this should be called each time the need for retry.
    ///
    /// Each time the timer fires the interval will increment
    /// itself by 1 with a maximum value of the given `maxInterval`
    ///
    /// - Parameter callback: The method to be executed when timer is fired.
    func retry(callback: @escaping () -> Void) {
        lock.lock()
        guard !timeoutTimer.isRunning else {
            lock.unlock()
            return
        }
        self.callback = callback
        internalRetryLocked()
        lock.unlock()
    }

    /// Cancels retrying
    func cancel() {
        lock.lock()
        interval = .seconds(1)
        callback = nil
        timeoutTimer.removeHandler()
        timeoutTimer.suspend()
        lock.unlock()
    }

    // MARK: - Private

    private func internalRetryLocked() {
        let scheduledInterval = interval
        timeoutTimer.schedule(interval: scheduledInterval, repeats: false)
        timeoutTimer.add { [weak self] in
            guard let self else { return }
            let callback = self.lock.withLock { () -> (() -> Void)? in
                self.timeoutTimer.removeHandler()
                self.timeoutTimer.suspend()
                return self.callback
            }
            callback?()
        }
        timeoutTimer.activate()
        switch scheduledInterval {
        case let .seconds(value):
            interval = .seconds(min(value + 1, maxInterval))
        default:
            interval = .seconds(1)
        }
    }
}
#endif
