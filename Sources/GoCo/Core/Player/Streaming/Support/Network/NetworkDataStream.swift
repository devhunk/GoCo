#if os(iOS) || GOCO_STREAMING_TESTS
//
//  Created by Dimitrios Chatzieleftheriou on 22/05/2020.
//  Copyright © 2020 Decimal. All rights reserved.
//

import Foundation

final class NetworkDataStream {
    typealias StreamResult = Result<Response, Error>
    typealias StreamCompletion = (_ event: NetworkDataStream.ResponseEvent) -> Void

    enum State {
        case initialised
        case resumed
        case suspended
        case cancelled
        case finished
    }

    struct Response {
        let response: HTTPURLResponse?
        let data: Data?
    }

    enum ResponseEvent {
        case stream(StreamResult)
        case complete(Completion)
        case response(HTTPURLResponse?)
    }

    struct Completion {
        let response: HTTPURLResponse?
        let error: Error?
    }

    private let lock = UnfairLock()
    private var streamCallback: StreamCompletion?
    private var _onTermination: (() -> Void)?

    /// The serial queue for all internal async actions.
    private let underlyingQueue: DispatchQueue
    private let id: UUID

    private var state: State

    var onTermination: (() -> Void)? {
        get { lock.withLock { _onTermination } }
        set { lock.withLock { _onTermination = newValue } }
    }

    var isCancelled: Bool {
        lock.withLock { state == .cancelled }
    }

    /// the underlying task of the network request
    var task: URLSessionTask?

    var urlResponse: HTTPURLResponse? {
        lock.withLock { task?.response as? HTTPURLResponse }
    }

    init(id: UUID, underlyingQueue: DispatchQueue) {
        self.id = id
        self.underlyingQueue = underlyingQueue
        state = .initialised
    }

    func task(for request: URLRequest, using session: URLSession) -> URLSessionTask {
        let task = session.dataTask(with: request)
        let shouldCancel = lock.withLock { () -> Bool in
            if state == .cancelled || state == .finished {
                return true
            }
            self.task = task
            return false
        }
        if shouldCancel {
            task.cancel()
        }
        return task
    }

    @discardableResult
    func responseStream(completion: @escaping StreamCompletion) -> Self {
        lock.withLock {
            guard state != .cancelled, state != .finished else { return }
            streamCallback = completion
        }
        return self
    }

    @discardableResult
    func resume() -> Self {
        let currentTask = lock.withLock { () -> URLSessionTask? in
            guard state.canBecome(.resumed) else { return nil }
            state = .resumed
            return task
        }
        currentTask?.resume()
        return self
    }

    func cancel() {
        let (currentTask, termination) = lock.withLock { () -> (URLSessionTask?, (() -> Void)?) in
            guard state.canBecome(.cancelled) else { return (nil, nil) }
            state = .cancelled
            streamCallback = nil
            let current = task
            task = nil
            let term = _onTermination
            _onTermination = nil
            return (current, term)
        }
        currentTask?.cancel()
        termination?()
    }

    func suspend() {
        let currentTask = lock.withLock { () -> URLSessionTask? in
            guard state.canBecome(.suspended) else { return nil }
            state = .suspended
            return task
        }
        currentTask?.suspend()
    }

    // MARK: Internal

    func didReceive(response: HTTPURLResponse?) {
        underlyingQueue.async { [weak self] in
            guard let self = self else { return }
            let streamCallback = self.lock.withLock { () -> StreamCompletion? in
                guard self.state != .cancelled, self.state != .finished else { return nil }
                return self.streamCallback
            }
            streamCallback?(.response(response))
        }
    }

    func didReceive(data: Data, response: HTTPURLResponse?) {
        underlyingQueue.async { [weak self] in
            guard let self = self else { return }
            let streamCallback = self.lock.withLock { () -> StreamCompletion? in
                guard self.state != .cancelled, self.state != .finished else { return nil }
                return self.streamCallback
            }
            guard let streamCallback else { return }
            let streamResponse = Response(response: response, data: data)
            streamCallback(.stream(.success(streamResponse)))
        }
    }

    func didComplete(with error: Error?, response: HTTPURLResponse?) {
        underlyingQueue.async { [weak self] in
            guard let self = self else { return }
            let (stream, termination) = self.lock.withLock { () -> (StreamCompletion?, (() -> Void)?) in
                guard self.state != .cancelled, self.state != .finished else {
                    let term = self._onTermination
                    self._onTermination = nil
                    self.streamCallback = nil
                    self.task = nil
                    return (nil, term)
                }
                self.state = .finished
                let cb = self.streamCallback
                let term = self._onTermination
                self.streamCallback = nil
                self._onTermination = nil
                self.task = nil
                return (cb, term)
            }
            if let stream = stream {
                if let error = error {
                    stream(.stream(.failure(error)))
                } else {
                    let completion = Completion(response: response, error: error)
                    stream(.complete(completion))
                }
            }
            termination?()
        }
    }
}

// MARK: Equatable & Hashable

extension NetworkDataStream: Equatable {
    static func == (lhs: NetworkDataStream, rhs: NetworkDataStream) -> Bool {
        lhs.id == rhs.id
    }
}

extension NetworkDataStream: Hashable {
    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

extension NetworkDataStream.State {
    func canBecome(_ state: NetworkDataStream.State) -> Bool {
        switch (self, state) {
        case (.initialised, _):
            return true
        case (_, .initialised),
             (.cancelled, _),
             (.finished, _):
            return false
        case (.resumed, .cancelled),
             (.resumed, .suspended),
             (.suspended, .resumed),
             (.suspended, .cancelled):
            return true
        case (.suspended, .suspended),
             (.resumed, .resumed):
            return false
        case (_, .finished):
            return true
        }
    }
}
#endif
