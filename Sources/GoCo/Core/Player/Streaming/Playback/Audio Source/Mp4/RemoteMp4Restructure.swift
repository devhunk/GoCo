#if os(iOS) || GOCO_STREAMING_TESTS
//
//  Created by Dimitrios Chatzieleftheriou on 10/03/2024.
//  Copyright © 2020 Decimal. All rights reserved.
//

import Foundation

final class RemoteMp4Restructure {
    struct RestructuredData {
        var initialData: Data
        var mdatOffset: Int
    }

    private enum HeaderScanState {
        case needMore
        case optimized
        case needsRestructure
        case invalid
    }

    private static let maxProbeBufferBytes = 1024 * 1024

    private let lock = UnfairLock()
    private var generation: UInt64 = 0
    private var audioData: Data

    private var atomOffset: Int = 0
    private var atoms: [MP4Atom] = []
    private var ftyp: MP4Atom?
    private var foundMoov = false
    private var foundMdat = false

    private var task: NetworkDataStream?
    private var moovTask: URLSessionDataTask?

    private(set) var dataOptimized: Bool = false

    private var moovAtomSize: Int = 0

    private let url: URL
    private let networking: NetworkingClient
    private let additionalRequestHeaders: [String: String]

    private let mp4Restructure: Mp4Restructure

    init(url: URL,
         networking: NetworkingClient,
         httpHeaders: [String: String] = [:],
         restructure: Mp4Restructure = Mp4Restructure())
    {
        self.url = url
        self.networking = networking
        self.additionalRequestHeaders = httpHeaders
        self.audioData = Data()
        self.mp4Restructure = restructure
    }

    func clear() {
        let (streamTask, dataTask) = lock.withLock { () -> (NetworkDataStream?, URLSessionDataTask?) in
            generation &+= 1
            audioData = Data()
            mp4Restructure.clear()
            let currentStream = task
            let currentDataTask = moovTask
            task = nil
            moovTask = nil
            return (currentStream, currentDataTask)
        }
        streamTask?.cancel()
        dataTask?.cancel()
    }

    /// Adjust the seekOffset of subtracting the moovAtomSize
    /// - Parameter offset: A byte offset
    /// - Returns: An adjusted byte offset
    func seekAdjusted(offset: Int) -> Int {
        mp4Restructure.seekAdjusted(offset: offset)
    }

    ///
    /// Gather audio and parse along the way, if moov atom is found, continue as usual
    /// if mdat is found before moov:
    ///  - Get mdat size and make a byte request Range: bytes=mdatAtomSize- for possible moov atom
    ///  - once the request is complete search for an moov atom and restructure it
    ///  - finally, make a byte request Range: bytes=mdatOffset- to get the mdat
    /// Atoms needs to be as following for the AudioFileStreamParse to work
    /// [ftyp][moov][mdat]
    ///
    func optimizeIfNeeded(completion: @escaping (Result<RestructuredData?, Error>) -> Void) {
        let currentGeneration = lock.withLock { () -> UInt64 in
            generation &+= 1
            audioData = Data()
            return generation
        }
        var didComplete = false
        let finish: (Result<RestructuredData?, Error>) -> Void = { [weak self] result in
            guard let self else { return }
            let streamTask = self.lock.withLock { () -> NetworkDataStream? in
                guard self.generation == currentGeneration, !didComplete else { return nil }
                didComplete = true
                self.audioData = Data()
                let current = self.task
                self.task = nil
                return current
            }
            streamTask?.cancel()
            guard self.lock.withLock(body: { self.generation == currentGeneration }) else { return }
            completion(result)
        }

        let streamTask = networking.stream(request: urlForPartialContent(with: url, offset: 0))
        streamTask.responseStream { [weak self, weak streamTask] event in
            guard let self else { return }
            guard self.lock.withLock(body: { self.generation == currentGeneration && !didComplete }) else {
                streamTask?.cancel()
                return
            }
            switch event {
            case .response:
                break
            case let .stream(.success(response)):
                guard let data = response.data else {
                    finish(.failure(Mp4RestructureError.unableToRestructureData))
                    return
                }
                let (buffer, scanState) = self.lock.withLock { () -> (Data, HeaderScanState) in
                    self.audioData.append(data)
                    if self.audioData.count > Self.maxProbeBufferBytes {
                        return (self.audioData, .optimized)
                    }
                    return (self.audioData, Self.scanHeader(in: self.audioData))
                }
                switch scanState {
                case .needMore:
                    // Short chunk does not contain enough box data yet; keep reading.
                    return
                case .optimized:
                    finish(.success(nil))
                case .invalid:
                    finish(.failure(Mp4RestructureError.invalidAtomSize))
                case .needsRestructure:
                    do {
                        guard let value = try self.mp4Restructure.checkIsOptimized(data: buffer) else {
                            return
                        }
                        guard response.response?.statusCode == 206 else {
                            StreamingLogger.error("⛔️ mp4 error: no moov before mdat and the stream is not seekable", category: .networking)
                            finish(.failure(Mp4RestructureError.nonOptimizedMp4AndServerCannotSeek))
                            return
                        }
                        // stop request, fetch moov and restructure
                        let oldStream = self.lock.withLock { () -> NetworkDataStream? in
                            guard self.generation == currentGeneration, !didComplete else { return nil }
                            didComplete = true
                            self.audioData = Data()
                            let current = self.task
                            self.task = nil
                            return current
                        }
                        oldStream?.cancel()
                        guard self.lock.withLock(body: { self.generation == currentGeneration }) else { return }
                        self.fetchAndRestructureMoovAtom(offset: value.moovOffset, generation: currentGeneration) { [weak self] result in
                            guard let self else { return }
                            guard self.lock.withLock(body: { self.generation == currentGeneration }) else { return }
                            switch result {
                            case let .success(value):
                                self.dataOptimized = true
                                completion(.success(RestructuredData(initialData: value.data, mdatOffset: value.offset)))
                            case let .failure(error):
                                completion(.failure(Mp4RestructureError.networkError(error)))
                            }
                        }
                    } catch {
                        finish(.failure(Mp4RestructureError.invalidAtomSize))
                    }
                }
            case let .stream(.failure(error)):
                finish(.failure(Mp4RestructureError.networkError(error)))
            case .complete:
                finish(.success(nil))
            }
        }
        let installed = lock.withLock { () -> Bool in
            guard generation == currentGeneration, !didComplete else { return false }
            task = streamTask
            return true
        }
        guard installed else {
            streamTask.cancel()
            return
        }
        streamTask.resume()
    }

    func fetchAndRestructureMoovAtom(offset: Int, completion: @escaping (Result<(data: Data, offset: Int), Error>) -> Void) {
        let currentGeneration = lock.withLock { generation }
        fetchAndRestructureMoovAtom(offset: offset, generation: currentGeneration, completion: completion)
    }

    private func fetchAndRestructureMoovAtom(offset: Int,
                                             generation currentGeneration: UInt64,
                                             completion: @escaping (Result<(data: Data, offset: Int), Error>) -> Void)
    {
        let dataTask = networking.task(request: urlForPartialContent(with: url, offset: offset)) { [weak self] result in
            guard let self else { return }
            let isCurrent = self.lock.withLock { () -> Bool in
                self.moovTask = nil
                return self.generation == currentGeneration
            }
            guard isCurrent else { return }
            switch result {
            case let .success(data):
                do {
                    let (initialData, mdatOffset) = try self.mp4Restructure.restructureMoov(data: data)
                    completion(.success((initialData, mdatOffset)))
                } catch {
                    completion(.failure(error))
                }
            case let .failure(failure):
                completion(.failure(Mp4RestructureError.networkError(failure)))
            }
        }
        lock.withLock {
            if generation == currentGeneration {
                moovTask = dataTask
            } else {
                dataTask.cancel()
            }
        }
    }

    private func urlForPartialContent(with url: URL, offset: Int) -> URLRequest {
        var urlRequest = URLRequest(url: url)
        urlRequest.networkServiceType = .avStreaming
        urlRequest.cachePolicy = .reloadIgnoringLocalCacheData
        urlRequest.timeoutInterval = 60

        for header in additionalRequestHeaders {
            urlRequest.addValue(header.value, forHTTPHeaderField: header.key)
        }
        urlRequest.addValue("*/*", forHTTPHeaderField: "Accept")
        urlRequest.addValue("identity", forHTTPHeaderField: "Accept-Encoding")
        urlRequest.addValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
        return urlRequest
    }

    private static func scanHeader(in data: Data) -> HeaderScanState {
        var cursor = 0
        var seenFtyp = false
        var seenMoov = false
        var seenMdat = false
        let count = data.count

        while cursor < count {
            guard count - cursor >= 8 else { return .needMore }
            let rawSize = readUInt32BE(data, at: cursor)
            let atomType = Int(readUInt32BE(data, at: cursor + 4))
            if rawSize == 0 {
                // Box extends to EOF, so no moov can follow it.
                return .optimized
            }
            let atomSize: Int
            if rawSize == 1 {
                guard count - cursor >= 16 else { return .needMore }
                let extendedSize = readUInt64BE(data, at: cursor + 8)
                guard extendedSize >= 16, extendedSize <= UInt64(Int.max) else {
                    return .invalid
                }
                atomSize = Int(extendedSize)
            } else if rawSize < 8 {
                return .invalid
            } else {
                atomSize = Int(rawSize)
            }
            let (next, overflow) = cursor.addingReportingOverflow(atomSize)
            guard !overflow else { return .invalid }

            if atomType == Atoms.ftyp {
                guard next <= count else { return .needMore }
                seenFtyp = true
            } else if atomType == Atoms.moov {
                seenMoov = true
            } else if atomType == Atoms.mdat {
                seenMdat = true
            }

            if seenFtyp {
                if seenMoov && !seenMdat {
                    return .optimized
                } else if !seenMoov && seenMdat {
                    return .needsRestructure
                }
            }

            guard next <= count else { return .needMore }
            cursor = next
        }
        return .needMore
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        let start = data.startIndex + offset
        return data[start ..< start + 4].withUnsafeBytes {
            UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self))
        }
    }

    private static func readUInt64BE(_ data: Data, at offset: Int) -> UInt64 {
        let start = data.startIndex + offset
        return data[start ..< start + 8].withUnsafeBytes {
            UInt64(bigEndian: $0.loadUnaligned(as: UInt64.self))
        }
    }
}
#endif
