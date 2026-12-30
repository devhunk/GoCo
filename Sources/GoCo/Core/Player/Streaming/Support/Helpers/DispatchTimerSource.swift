#if os(iOS) || GOCO_STREAMING_TESTS
//
//  Created by Dimitrios Chatzieleftheriou on 08/06/2020.
//  Copyright © 2020 Decimal. All rights reserved.
//

import Foundation

/**
 A Timer implementation using `DispatchSource.makeTimerSource`.
 */
final class DispatchTimerSource {
    private var handler: (() -> Void)?
    private let timer: DispatchSourceTimer
    private let lock = UnfairLock()
    private var _state: SourceState = .suspended
    var state: SourceState {
        lock.withLock { _state }
    }

    /// The state of the timer
    enum SourceState {
        case activated
        case suspended
    }

    var isRunning: Bool {
        state == .activated
    }

    /// Initializes an new `DispatchTimerSource`
    ///
    /// - parameter interval: A `DispatchTimeInterval` value indicating the interval of te timer.
    /// - parameter queue: An optional `DispatchQueue` in which to execute the installed handlers.
    required init(queue: DispatchQueue?) {
        timer = DispatchSource.makeTimerSource(flags: [], queue: queue)
    }

    convenience init(interval: DispatchTimeInterval, queue: DispatchQueue?, repeats: Bool = true) {
        self.init(queue: queue)
        schedule(interval: interval, repeats: repeats)
    }

    deinit {
        timer.setEventHandler(handler: nil)
        timer.cancel()
        // Only resume a suspended timer; resuming an already-activated source crashes libdispatch.
        if _state == .suspended {
            _state = .activated
            timer.resume()
        }
    }

    /// Adds an event handler to the timer.
    ///
    /// - parameter handler: A closure for the event handler
    func add(handler: @escaping () -> Void) {
        let handler = handler
        timer.setEventHandler(handler: handler)
    }

    /// Removes the added event handler from the timer.
    func removeHandler() {
        timer.setEventHandler(handler: nil)
    }

    /// Activates the timer, if needed
    func activate() {
        lock.lock()
        guard _state == .suspended else {
            lock.unlock()
            return
        }
        _state = .activated
        timer.resume()
        lock.unlock()
    }

    /// Suspends the timer, if needed.
    func suspend() {
        lock.lock()
        guard _state == .activated else {
            lock.unlock()
            return
        }
        _state = .suspended
        timer.suspend()
        lock.unlock()
    }

    func schedule(interval: DispatchTimeInterval, repeats: Bool) {
        timer.schedule(deadline: .now() + interval, repeating: repeats ? interval : .never)
    }
}
#endif
