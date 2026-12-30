#if os(iOS) || GOCO_STREAMING_TESTS
//
//  Created by Dimitrios Chatzieleftheriou on 27/05/2020.
//  Copyright © 2020 Decimal. All rights reserved.
//

import AudioToolbox
import AVFoundation
import Foundation
import Network

enum RemoteAudioSourceError: Error {
    case mp4NotSeekable
}

public class RemoteAudioSource: AudioStreamSource {
    public weak var delegate: AudioStreamSourceDelegate?

    public var position: Int {
        stateLock.withLock { seekOffset + relativePosition }
    }

    public var length: Int {
        stateLock.withLock {
            guard let parsedHeader = parsedHeaderOutput else { return 0 }
            return parsedHeader.fileLength
        }
    }

    private let stateLock = UnfairLock()
    private var isClosed = false
    private var isExternallySuspended = false
    private var requestGeneration: UInt64 = 0

    private let url: URL
    private let httpMethod: String?
    private let httpBody: Data?
    private let networkingClient: NetworkingClient
    private var streamRequest: NetworkDataStream?

    private var additionalRequestHeaders: [String: String]

    private var parsedHeaderOutput: HTTPHeaderParserOutput?
    private var relativePosition: Int
    private var seekOffset: Int
    private var supportsSeek: Bool

    var metadataStreamProcessor: MetadataStreamSource

    private var shouldTryParsingIcycastHeaders: Bool = false
    private let icycastHeadersProcessor: IcycastHeadersProcessor

    public var audioFileHint: AudioFileTypeID {
        let output = stateLock.withLock { parsedHeaderOutput }
        guard let output, output.typeId != 0 else {
            return audioFileType(fileExtension: url.pathExtension)
        }
        return output.typeId
    }

    private let mp4Restructure: RemoteMp4Restructure

    public let underlyingQueue: DispatchQueue
    let streamOperationQueue: OperationQueue
    let netStatusService: NetStatusProvider
    var waitingForNetwork = false
    let retrierTimeout: Retrier
    /// Failures since the last audio byte. An address that never answers, or
    /// keeps dropping, must end in an error: the player only moves on to
    /// another source once it hears one.
    private var consecutiveFailures = 0
    private static let maximumFailures = 4
    /// Before any audio arrived there is nothing to keep playing while waiting.
    private static let maximumOpeningFailures = 2
    private static let openingTimeout: TimeInterval = 12

    init(networking: NetworkingClient,
         metadataStreamSource: MetadataStreamSource,
         icycastHeadersProcessor: IcycastHeadersProcessor,
         netStatusProvider: NetStatusProvider,
         retrier: Retrier,
         url: URL,
         httpMethod: String?,
         httpBody: Data?,
         underlyingQueue: DispatchQueue,
         httpHeaders: [String: String])
    {
        networkingClient = networking
        metadataStreamProcessor = metadataStreamSource
        self.url = url
        self.httpMethod = httpMethod
        self.httpBody = httpBody
        additionalRequestHeaders = httpHeaders
        relativePosition = 0
        seekOffset = 0
        supportsSeek = false
        netStatusService = netStatusProvider
        self.icycastHeadersProcessor = icycastHeadersProcessor
        self.underlyingQueue = underlyingQueue
        streamOperationQueue = OperationQueue()
        streamOperationQueue.underlyingQueue = underlyingQueue
        streamOperationQueue.maxConcurrentOperationCount = 1
        streamOperationQueue.isSuspended = true
        streamOperationQueue.name = "remote.audio.source.data.stream.queue"
        retrierTimeout = retrier
        mp4Restructure = RemoteMp4Restructure(url: url, networking: networkingClient, httpHeaders: additionalRequestHeaders)
        startNetworkService()
    }

    deinit {
        close()
    }
    
    convenience init(networking: NetworkingClient,
                     url: URL,
                     httpMethod: String?,
                     httpBody: Data?,
                     underlyingQueue: DispatchQueue,
                     httpHeaders: [String: String])
    {
        let metadataParser = MetadataParser()
        let metadataProcessor = MetadataStreamProcessor(parser: metadataParser.eraseToAnyParser())
        let netStatusProvider = NetStatusService(network: NWPathMonitor())
        let icyheaderProcessor = IcycastHeadersProcessor()
        let retrierTimeout = Retrier(interval: .seconds(1), maxInterval: 5, underlyingQueue: underlyingQueue)
        self.init(networking: networking,
                  metadataStreamSource: metadataProcessor,
                  icycastHeadersProcessor: icyheaderProcessor,
                  netStatusProvider: netStatusProvider,
                  retrier: retrierTimeout,
                  url: url,
                  httpMethod: httpMethod,
                  httpBody: httpBody,
                  underlyingQueue: underlyingQueue,
                  httpHeaders: httpHeaders)
    }

    convenience init(networking: NetworkingClient,
                     url: URL,
                     underlyingQueue: DispatchQueue,
                     httpHeaders: [String: String])
    {
        self.init(networking: networking,
                  url: url,
                  httpMethod: nil,
                  httpBody: nil,
                  underlyingQueue: underlyingQueue,
                  httpHeaders: httpHeaders)
    }

    convenience init(networking: NetworkingClient,
                     url: URL,
                     underlyingQueue: DispatchQueue)
    {
        self.init(networking: networking,
                  url: url,
                  underlyingQueue: underlyingQueue,
                  httpHeaders: [:])
    }

    public func close() {
        cancelActiveRequests(markClosed: true)
    }

    public func seek(at offset: Int) {
        let canSeek = stateLock.withLock { supportsSeek }
        if !canSeek, offset != 0 {
            close()
            stateLock.withLock {
                relativePosition = 0
                seekOffset = offset
            }
            return
        }

        let generation = cancelActiveRequests(markClosed: false)
        stateLock.withLock {
            relativePosition = 0
            seekOffset = offset
            isExternallySuspended = false
        }

        metadataStreamProcessor.reset()
        icycastHeadersProcessor.reset()
        shouldTryParsingIcycastHeaders = false

        performOpen(seek: offset, generation: generation)
    }

    public func suspend() {
        stateLock.withLock {
            isExternallySuspended = true
            streamOperationQueue.isSuspended = true
        }
    }

    public func resume() {
        stateLock.withLock {
            isExternallySuspended = false
            if !isClosed {
                streamOperationQueue.isSuspended = false
            }
        }
    }

    // MARK: Private

    @discardableResult
    private func cancelActiveRequests(markClosed: Bool) -> UInt64 {
        let (streamTask, generation) = stateLock.withLock { () -> (NetworkDataStream?, UInt64) in
            isClosed = markClosed
            requestGeneration &+= 1
            if markClosed {
                waitingForNetwork = false
            }
            let current = streamRequest
            streamRequest = nil
            return (current, requestGeneration)
        }
        retrierTimeout.cancel()
        mp4Restructure.clear()
        streamOperationQueue.isSuspended = false
        streamOperationQueue.cancelAllOperations()
        if let streamTask {
            streamTask.cancel()
            networkingClient.remove(task: streamTask)
        }
        return generation
    }

    private func isCurrent(_ generation: UInt64) -> Bool {
        stateLock.withLock { !isClosed && requestGeneration == generation }
    }

    private func startNetworkService() {
        netStatusService.start { [weak self] connection in
            guard let self = self else { return }
            self.underlyingQueue.async { [weak self] in
                guard let self = self else { return }
                let seekOffset = self.stateLock.withLock { () -> Int? in
                    guard !self.isClosed, connection.isConnected, self.waitingForNetwork else {
                        return nil
                    }
                    self.waitingForNetwork = false
                    return self.supportsSeek ? (self.seekOffset + self.relativePosition) : 0
                }
                guard let seekOffset else { return }
                self.seek(at: seekOffset)
            }
        }
    }

    private func performOpen(seek seekOffset: Int, generation: UInt64) {
        guard isCurrent(generation) else { return }
        if seekOffset == 0 {
            initialRequest(generation: generation) { [weak self] in
                guard let self, self.isCurrent(generation) else { return }
                let isMp4 = self.stateLock.withLock { self.parsedHeaderOutput?.isMp4 == true }
                if isMp4 {
                    self.handleMp4Files(generation: generation)
                } else {
                    self.doPerfomOpen(seek: 0, generation: generation)
                }
            }
        } else {
            if mp4Restructure.dataOptimized {
                let adjustedOffset = mp4Restructure.seekAdjusted(offset: seekOffset)
                doPerfomOpen(seek: adjustedOffset, generation: generation)
            } else {
                doPerfomOpen(seek: seekOffset, generation: generation)
            }
        }
    }

    private func doPerfomOpen(seek seekOffset: Int, generation: UInt64) {
        guard isCurrent(generation) else { return }
        let urlRequest = buildUrlRequest(with: url, seekIfNeeded: seekOffset)
        let stream = networkingClient.stream(request: urlRequest)
            .responseStream { [weak self] event in
                guard let self = self, self.isCurrent(generation) else { return }
                self.handleResponse(event: event, generation: generation)
            }
        let installed = stateLock.withLock { () -> Bool in
            guard !isClosed, requestGeneration == generation else { return false }
            streamRequest = stream
            return true
        }
        guard installed else {
            stream.cancel()
            networkingClient.remove(task: stream)
            return
        }
        stream.resume()
        metadataStreamProcessor.delegate = self
    }

    private func initialRequest(generation: UInt64, completion: @escaping () -> Void) {
        let urlRequest = fetchUrlForPartialContent(with: url)
        let task: NetworkDataStream = networkingClient.stream(request: urlRequest)
        // Owned like the main stream, so close() also stops a pending probe.
        let installed = stateLock.withLock { () -> Bool in
            guard !isClosed, requestGeneration == generation else { return false }
            streamRequest = task
            return true
        }
        guard installed else {
            task.cancel()
            networkingClient.remove(task: task)
            return
        }
        task.responseStream { [weak self, weak task] event in
            guard let self, self.isCurrent(generation) else { return }
            switch event {
            case let .response(urlResponse):
                if let task {
                    task.cancel()
                    self.networkingClient.remove(task: task)
                }
                self.stateLock.withLock {
                    if self.streamRequest === task { self.streamRequest = nil }
                }
                // A server that refuses the range probe may still serve the file.
                if let status = urlResponse?.statusCode, [405, 416, 501].contains(status) {
                    self.doPerfomOpen(seek: 0, generation: generation)
                    return
                }
                self.parseResponseHeader(response: urlResponse, generation: generation)
                if let status = urlResponse?.statusCode, status >= 300 { return }
                completion()
            case let .stream(.failure(error)):
                self.handleFailedStreamEvent(error: error, generation: generation)
            case let .complete(event):
                // Ended before any response: treat it like a dropped connection.
                self.handleFailedStreamEvent(error: event.error ?? URLError(.badServerResponse), generation: generation)
            case .stream(.success):
                break
            }
        }.resume()
    }

    private func handleMp4Files(generation: UInt64) {
        mp4Restructure.optimizeIfNeeded { [weak self] result in
            guard let self, self.isCurrent(generation) else { return }
            switch result {
            case let .success(value):
                if let value {
                    self.addStreamOperation { [weak self] in
                        guard let self, self.isCurrent(generation) else { return }
                        let audioCount = self.processAudio(data: value.initialData)
                        self.stateLock.withLock { self.relativePosition += audioCount }
                    }
                    self.doPerfomOpen(seek: value.mdatOffset, generation: generation)
                } else {
                    self.doPerfomOpen(seek: 0, generation: generation)
                }
            case let .failure(failure):
                self.delegate?.errorOccurred(source: self, error: failure)
            }
        }
    }

    // MARK: - Network Handle Methods

    private func handleResponse(event: NetworkDataStream.ResponseEvent, generation: UInt64) {
        guard isCurrent(generation) else { return }
        switch event {
        case let .response(urlResponse):
            parseResponseHeader(response: urlResponse, generation: generation)
            stateLock.withLock {
                if !isClosed && !isExternallySuspended {
                    streamOperationQueue.isSuspended = false
                }
            }
        case let .stream(.success(response)):
            handleSuccessfulStreamEvent(response: response, generation: generation)
        case let .stream(.failure(error)):
            handleFailedStreamEvent(error: error, generation: generation)
        case let .complete(event):
            if let error = event.error {
                delegate?.errorOccurred(source: self, error: error)
            } else {
                addCompletionOperation { [weak self] in
                    guard let self = self, self.isCurrent(generation) else { return }
                    self.delegate?.endOfFileOccurred(source: self)
                }
            }
        }
    }

    private func handleSuccessfulStreamEvent(response: NetworkDataStream.Response, generation: UInt64) {
        guard isCurrent(generation) else { return }
        guard let audioData = response.data else {
            delegate?.errorOccurred(source: self, error: NetworkError.missingData)
            return
        }
        if let status = response.response?.statusCode, status >= 300 { return }
        if !audioData.isEmpty { stateLock.withLock { consecutiveFailures = 0 } }
        addStreamOperation { [weak self] in
            guard let self = self, self.isCurrent(generation) else { return }
            if self.shouldTryParsingIcycastHeaders {
                let (header, extractedAudio) = self.icycastHeadersProcessor.process(data: audioData)
                if let header = header {
                    self.shouldTryParsingIcycastHeaders = false
                    let parser = IcycastHeaderParser()
                    let parsed = parser.parse(input: header)
                    self.stateLock.withLock { self.parsedHeaderOutput = parsed }
                    if let metadataStep = parsed?.metadataStep {
                        self.metadataStreamProcessor.metadataAvailable(step: metadataStep)
                    }
                }
                let audioCount = self.processAudio(data: extractedAudio)
                self.stateLock.withLock { self.relativePosition += audioCount }
                return
            }
            let audioCount = self.processAudio(data: audioData)
            self.stateLock.withLock { self.relativePosition += audioCount }
        }
    }

    private func handleFailedStreamEvent(error: Error, generation: UInt64) {
        guard isCurrent(generation) else { return }
        if !netStatusService.isConnected {
            stateLock.withLock {
                if !isClosed && requestGeneration == generation {
                    waitingForNetwork = true
                }
            }
            return
        }
        let shouldFail = stateLock.withLock { () -> Bool in
            guard !isClosed, requestGeneration == generation else { return false }
            waitingForNetwork = false
            consecutiveFailures += 1
            let limit = (seekOffset + relativePosition) > 0 ? Self.maximumFailures : Self.maximumOpeningFailures
            return consecutiveFailures >= limit || Self.isPermanent(error)
        }
        guard isCurrent(generation) else { return }
        if shouldFail {
            delegate?.errorOccurred(source: self, error: error)
            return
        }
        retryOnError(generation: generation)
    }

    /// Certificate and address errors that the same URL will hit every time.
    private static func isPermanent(_ error: Error) -> Bool {
        let error = error as NSError
        guard error.domain == NSURLErrorDomain else { return false }
        return [NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate,
                NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot,
                NSURLErrorServerCertificateNotYetValid, NSURLErrorBadURL, NSURLErrorUnsupportedURL,
                NSURLErrorAppTransportSecurityRequiresSecureConnection].contains(error.code)
    }

    /// Processing audio data, extracting metadata if needed.
    /// - Parameter data: The audio to be processed
    /// - Returns: An `Int` value representing the amount of audio data bytes.
    private func processAudio(data: Data) -> Int {
        if metadataStreamProcessor.canProcessMetadata {
            let extractedAudioData = metadataStreamProcessor.processMetadata(data: data)
            delegate?.dataAvailable(source: self, data: extractedAudioData)
            return extractedAudioData.count
        } else {
            delegate?.dataAvailable(source: self, data: data)
            return data.count
        }
    }

    private func parseResponseHeader(response: HTTPURLResponse?, generation: UInt64) {
        guard let response = response, isCurrent(generation) else { return }
        let httpStatusCode = response.statusCode
        let parser = HTTPHeaderParser()
        let parsed = parser.parse(input: response)
        stateLock.withLock { parsedHeaderOutput = parsed }

        if parsed == nil {
            shouldTryParsingIcycastHeaders = true
            checkHTTP(statusCode: httpStatusCode, generation: generation)
            return
        }

        if httpStatusCode == 206 {
            stateLock.withLock { supportsSeek = true }
        } else if let acceptRanges = parser.value(forHTTPHeaderField: HeaderField.acceptRanges, in: response) {
            stateLock.withLock { supportsSeek = acceptRanges != "none" }
        }

        // check to see if we have metadata to process
        if let metadataStep = parsed?.metadataStep {
            metadataStreamProcessor.metadataAvailable(step: metadataStep)
        }
        checkHTTP(statusCode: httpStatusCode, generation: generation)
    }

    private func checkHTTP(statusCode: Int, generation: UInt64) {
        guard isCurrent(generation) else { return }
        // check for error
        if statusCode == 416 { // range not satisfied error
            stateLock.withLock {
                if let fileLength = parsedHeaderOutput?.fileLength, fileLength >= 0 {
                    seekOffset = fileLength
                }
            }
            delegate?.endOfFileOccurred(source: self)
        } else if statusCode >= 300 {
            delegate?.errorOccurred(
                source: self,
                error: NetworkError.badStatus(statusCode)
            )
        }
    }

    private func buildUrlRequest(with url: URL, seekIfNeeded seekOffset: Int) -> URLRequest {
        var urlRequest = URLRequest(url: url)
        urlRequest.networkServiceType = .avStreaming
        urlRequest.cachePolicy = .reloadIgnoringLocalCacheData
        urlRequest.timeoutInterval = 60
        urlRequest.httpMethod = httpMethod
        urlRequest.httpBody = httpBody

        for header in additionalRequestHeaders {
            urlRequest.addValue(header.value, forHTTPHeaderField: header.key)
        }
        urlRequest.addValue("*/*", forHTTPHeaderField: "Accept")
        urlRequest.addValue("1", forHTTPHeaderField: "Icy-MetaData")
        urlRequest.addValue("identity", forHTTPHeaderField: "Accept-Encoding")

        if stateLock.withLock(body: { supportsSeek }), seekOffset > 0 {
            urlRequest.addValue("bytes=\(seekOffset)-", forHTTPHeaderField: "Range")
        }
        return urlRequest
    }

    private func fetchUrlForPartialContent(with url: URL) -> URLRequest {
        var urlRequest = URLRequest(url: url)
        urlRequest.networkServiceType = .avStreaming
        urlRequest.cachePolicy = .reloadIgnoringLocalCacheData
        urlRequest.timeoutInterval = Self.openingTimeout
        urlRequest.httpMethod = httpMethod
        urlRequest.httpBody = httpBody

        for header in additionalRequestHeaders {
            urlRequest.addValue(header.value, forHTTPHeaderField: header.key)
        }
        urlRequest.addValue("*/*", forHTTPHeaderField: "Accept")
        urlRequest.addValue("1", forHTTPHeaderField: "Icy-MetaData")
        urlRequest.addValue("identity", forHTTPHeaderField: "Accept-Encoding")
        urlRequest.addValue("bytes=0-1", forHTTPHeaderField: "Range")
        return urlRequest
    }

    private func retryOnError(generation: UInt64) {
        retrierTimeout.retry { [weak self] in
            guard let self = self else { return }
            self.underlyingQueue.async { [weak self] in
                guard let self = self else { return }
                let seekOffset = self.stateLock.withLock { () -> Int? in
                    guard !self.isClosed, self.requestGeneration == generation else {
                        return nil
                    }
                    return self.supportsSeek ? (self.seekOffset + self.relativePosition) : 0
                }
                guard let seekOffset else { return }
                self.seek(at: seekOffset)
            }
        }
    }

    // MARK: - Network Stream Operation Queue

    /// Schedules the given block on the stream operation queue
    ///
    /// - Parameter block: A closure to be executed
    private func addStreamOperation(_ block: @escaping () -> Void) {
        let operation = BlockOperation(block: block)
        operation.qualityOfService = .userInitiated
        streamOperationQueue.addOperation(operation)
    }

    /// Schedules the given block on the stream operation queue as a completion
    ///
    /// - Parameter block: A closure to be executed
    private func addCompletionOperation(_ block: @escaping () -> Void) {
        let operation = BlockOperation(block: block)
        operation.queuePriority = .veryLow
        streamOperationQueue.addOperation(operation)
    }
}

extension RemoteAudioSource: MetadataStreamSourceDelegate {
    func didReceiveMetadata(metadata: Result<[String: String], MetadataParsingError>) {
        guard case let .success(data) = metadata else { return }
        delegate?.metadataReceived(data: data)
    }
}
#endif
