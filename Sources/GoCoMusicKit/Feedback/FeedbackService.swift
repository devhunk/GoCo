import CryptoKit
import Foundation

public protocol FeedbackTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, URLResponse)
}

public struct URLSessionFeedbackTransport: FeedbackTransport {
    private let session: URLSession

    public init() {
        let configuration = GoCoURLSession.makeEphemeralConfiguration(
            requestTimeout: 20,
            resourceTimeout: 30
        )
        #if !os(watchOS)
        configuration.timeoutIntervalForResource = 30
        configuration.waitsForConnectivity = false
        #endif
        self.session = URLSession(configuration: configuration)
    }

    public func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }
}

public enum FeedbackLogExcerpt {
    public static let defaultMaxBytes = 49_152
    public static let defaultMaxLines = 600

    public static func extract(
        from rawLog: String,
        maxBytes: Int = defaultMaxBytes,
        maxLines: Int = defaultMaxLines
    ) -> (excerpt: String?, truncated: Bool) {
        let safeMaxBytes = max(1, maxBytes)
        let safeMaxLines = max(1, maxLines)

        let rawLines = rawLog
            .split(whereSeparator: \.isNewline)
            .map { GoCoLogRedactor.redact(String($0)) }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

        guard !rawLines.isEmpty else {
            return (nil, false)
        }

        var truncated = false
        let lineBounded: [String]
        if rawLines.count > safeMaxLines {
            lineBounded = Array(rawLines.suffix(safeMaxLines))
            truncated = true
        } else {
            lineBounded = rawLines
        }

        var selectedReversed: [String] = []
        var usedBytes = 0

        for line in lineBounded.reversed() {
            let lineBytes = line.utf8.count
            let separatorBytes = selectedReversed.isEmpty ? 0 : 1
            if usedBytes + separatorBytes + lineBytes <= safeMaxBytes {
                selectedReversed.append(line)
                usedBytes += separatorBytes + lineBytes
            } else {
                truncated = true
                if selectedReversed.isEmpty {
                    let suffix = tailUTF8(of: line, maxBytes: safeMaxBytes)
                    if !suffix.isEmpty {
                        selectedReversed.append(suffix)
                    }
                }
                break
            }
        }

        let excerpt = selectedReversed.reversed().joined(separator: "\n")
        return (excerpt.isEmpty ? nil : excerpt, truncated)
    }

    private static func tailUTF8(of text: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        let bytes = Array(text.utf8)
        guard bytes.count > maxBytes else { return text }
        var start = bytes.count - maxBytes
        while start < bytes.count && (bytes[start] & 0xC0) == 0x80 {
            start += 1
        }
        return String(decoding: bytes[start...], as: UTF8.self)
    }
}

public enum FeedbackSigner {
    public static func sign(body: Data, timestamp: Int64, secret: String) -> String {
        var payload = Data("\(timestamp).".utf8)
        payload.append(body)
        let key = SymmetricKey(data: Data(secret.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: payload, using: key)
        let hex = mac.map { String(format: "%02x", $0) }.joined()
        return "sha256=\(hex)"
    }
}

public enum FeedbackPushPlatform: String, Codable, Sendable {
    case ios
    case watchos

    public static var current: FeedbackPushPlatform {
        #if os(watchOS)
        return .watchos
        #else
        return .ios
        #endif
    }
}

public enum FeedbackPushEnvironment: String, Codable, Sendable {
    case production
    case sandbox

    public static var current: FeedbackPushEnvironment {
        #if DEBUG
        return .sandbox
        #else
        return .production
        #endif
    }
}

public enum FeedbackPushRequestPath {
    public static let registrations = "/v1/push/registrations"

    public static func unregistration(platform: FeedbackPushPlatform) -> String {
        "\(registrations)?platform=\(platform.rawValue)"
    }
}

public final class FeedbackService: @unchecked Sendable {
    public static let shared = FeedbackService()
    public static let maxMessageLength = 2_000
    public static let maxDetailLength = 4_000
    public static let maxTitleLength = 120
    public static let maxContactLength = 120
    private static let clientIDDefaultsKey = "feedback.anonymousClientID"

    private let endpointURL: URL
    private let signingSecret: String?
    private let transport: FeedbackTransport
    private let userDefaults: UserDefaults
    private let bundle: Bundle
    private let now: @Sendable () -> Date
    private let identityStore: FeedbackDeviceIdentityStore
    public let ticketDirectory: URL?
    private let clientIDLock = NSLock()

    public init(
        endpointURL: URL = GoCoIdentity.feedbackEndpointURL,
        signingSecret: String? = GoCoIdentity.feedbackSigningSecret,
        transport: FeedbackTransport = URLSessionFeedbackTransport(),
        userDefaults: UserDefaults = .standard,
        bundle: Bundle = .main,
        now: @escaping @Sendable () -> Date = Date.init,
        identityStore: FeedbackDeviceIdentityStore? = nil,
        ticketDirectory: URL? = nil
    ) {
        self.endpointURL = endpointURL
        if let secret = signingSecret?.trimmingCharacters(in: .whitespacesAndNewlines),
           !secret.isEmpty {
            self.signingSecret = secret
        } else {
            self.signingSecret = nil
        }
        self.transport = transport
        self.userDefaults = userDefaults
        self.bundle = bundle
        self.now = now
        self.identityStore = identityStore ?? .shared
        self.ticketDirectory = ticketDirectory
    }

    public func submit(
        category: FeedbackCategory,
        message: String,
        contact: String? = nil,
        includeRunLog: Bool,
        extraContext: [String: String] = [:],
        rawLogOverride: String? = nil
    ) async throws -> FeedbackSubmissionResponse {
        let trimmedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedMessage.isEmpty else {
            throw FeedbackSubmissionError.emptyMessage
        }
        guard trimmedMessage.count <= Self.maxMessageLength else {
            throw FeedbackSubmissionError.messageTooLong(limit: Self.maxMessageLength)
        }

        let trimmedContact = contact?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedContact: String?
        if let trimmedContact, !trimmedContact.isEmpty {
            guard trimmedContact.count <= Self.maxContactLength else {
                throw FeedbackSubmissionError.contactTooLong(limit: Self.maxContactLength)
            }
            normalizedContact = trimmedContact
        } else {
            normalizedContact = nil
        }

        let logResult: (excerpt: String?, truncated: Bool)
        if includeRunLog {
            let rawLog: String
            if let rawLogOverride {
                rawLog = rawLogOverride
            } else {
                rawLog = await GoCoRunLog.read()
            }
            logResult = FeedbackLogExcerpt.extract(from: rawLog)
        } else {
            logResult = (nil, false)
        }

        let currentDate = now()
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        let diagnostics = FeedbackDiagnostics.collect(bundle: bundle, extra: extraContext)
        let payload = FeedbackSubmissionRequest(
            category: category.rawValue,
            categoryTitle: category.title,
            message: trimmedMessage,
            contact: normalizedContact,
            clientID: loadOrCreateClientID(),
            diagnostics: diagnostics,
            runLogExcerpt: logResult.excerpt,
            runLogTruncated: logResult.truncated,
            submittedAt: formatter.string(from: currentDate)
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let body = try encoder.encode(payload)

        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(
            "GoCo/\(diagnostics.appVersion) (\(diagnostics.platform); build \(diagnostics.appBuild))",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue(diagnostics.platform, forHTTPHeaderField: "X-GoCo-Platform")
        request.setValue(bundle.bundleIdentifier ?? GoCoIdentity.releaseBundleIdentifier, forHTTPHeaderField: "X-GoCo-Bundle")

        if let signingSecret {
            let timestamp = Int64(currentDate.timeIntervalSince1970)
            request.setValue(String(timestamp), forHTTPHeaderField: "X-GoCo-Timestamp")
            request.setValue(
                FeedbackSigner.sign(body: body, timestamp: timestamp, secret: signingSecret),
                forHTTPHeaderField: "X-GoCo-Signature"
            )
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch let urlError as URLError where Self.isNetworkUnavailable(urlError) {
            GoCoRunLog.warning(.network, "提交反馈网络异常 code=\(urlError.errorCode) \(GoCoRunLog.describe(urlError))")
            throw FeedbackSubmissionError.networkUnavailable
        } catch {
            GoCoRunLog.warning(.network, "提交反馈请求失败 \(GoCoRunLog.describe(error))")
            throw FeedbackSubmissionError.networkUnavailable
        }

        guard let http = response as? HTTPURLResponse else {
            throw FeedbackSubmissionError.invalidResponse
        }

        switch http.statusCode {
        case 200, 201:
            guard let decoded = try? JSONDecoder().decode(FeedbackSubmissionResponse.self, from: data),
                  decoded.ok,
                  decoded.issueNumber > 0 else {
                throw FeedbackSubmissionError.invalidResponse
            }
            GoCoRunLog.info(.app, "已提交反馈 issue=#\(decoded.issueNumber) category=\(category.rawValue)")
            return decoded

        case 429:
            let retryAfter = http.value(forHTTPHeaderField: "Retry-After")
                .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            GoCoRunLog.warning(.network, "提交反馈过于频繁，触发限流 retryAfter=\(retryAfter.map(String.init) ?? "-")")
            throw FeedbackSubmissionError.rateLimited(retryAfterSeconds: retryAfter)

        case 503:
            let serverMessage = Self.parseErrorMessage(from: data)
            GoCoRunLog.warning(.network, "反馈服务暂不可用 status=503")
            throw FeedbackSubmissionError.serviceUnavailable(serverMessage)

        default:
            let serverMessage = Self.parseErrorMessage(from: data)
            GoCoRunLog.warning(.network, "反馈服务拒绝提交 status=\(http.statusCode)")
            throw FeedbackSubmissionError.serverRejected(statusCode: http.statusCode, message: serverMessage)
        }
    }

    // MARK: - Ticket API

    /// Submits a structured feedback item and returns a locally persisted ticket.
    @discardableResult
    public func submit(
        draft: FeedbackDraft,
        includeRunLog: Bool,
        extraContext: [String: String] = [:],
        rawLogOverride: String? = nil
    ) async throws -> FeedbackTicket {
        let prepared = draft.withResolvedTitle()
        guard prepared.isValid else {
            throw FeedbackSubmissionError.emptyMessage
        }
        guard prepared.sanitizedTitle.count <= Self.maxTitleLength else {
            throw FeedbackSubmissionError.messageTooLong(limit: Self.maxTitleLength)
        }
        guard prepared.sanitizedDetail.count <= Self.maxDetailLength else {
            throw FeedbackSubmissionError.messageTooLong(limit: Self.maxDetailLength)
        }

        let identity = try await identityStore.identity()
        var logs = FeedbackEnvironmentCollector.collectMinimalLogs(
            bundle: bundle,
            extra: extraContext
        )
        if includeRunLog {
            let rawLog: String
            if let rawLogOverride {
                rawLog = rawLogOverride
            } else {
                rawLog = await GoCoRunLog.read()
            }
            let extracted = FeedbackLogExcerpt.extract(from: rawLog)
            if let excerpt = extracted.excerpt {
                logs.append(contentsOf: excerpt.split(separator: "\n").map(String.init))
            }
        }
        logs = Array(logs.filter {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.prefix(700)).map {
            FeedbackTextSanitizer.redact(String($0.prefix(2_000)))
        }

        let snapshot = FeedbackEnvironmentCollector.collectSnapshot(bundle: bundle)
        let submittedAtFormatter = ISO8601DateFormatter()
        submittedAtFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let payload = SubmitIssuePayloadV2(
            deviceID: identity.deviceID,
            type: prepared.submissionType,
            category: prepared.category.rawValue,
            title: FeedbackTextSanitizer.redact(prepared.sanitizedTitle),
            detail: FeedbackTextSanitizer.redact(prepared.sanitizedDetail),
            reproductionSteps: redactedOptional(prepared.reproductionSteps),
            expectedBehavior: redactedOptional(prepared.expectedBehavior),
            actualBehavior: redactedOptional(prepared.actualBehavior),
            extraContext: redactedOptional(prepared.extraContext),
            environment: snapshot,
            submittedAt: submittedAtFormatter.string(from: now()),
            logs: logs
        )
        let body = try FeedbackDateCodec.makeJSONEncoder().encode(payload)
        let bodyHash = FeedbackSignature.bodyHashHex(body)
        let submitPath = "/v1/feedback/issues"
        let challenge = try await requestTicketChallenge()
        let timestamp = String(Int64(now().timeIntervalSince1970))
        let signingText = [
            "POST",
            submitPath,
            timestamp,
            bodyHash,
            challenge.nonce,
        ].joined(separator: "\n")
        let signature = FeedbackSignature.hmacSHA256Hex(
            message: signingText,
            secret: challenge.clientSecret
        )
        let powSolution = await Task.detached(priority: .userInitiated) {
            FeedbackProofOfWork.solve(
                method: "POST",
                path: submitPath,
                timestamp: timestamp,
                bodyHashHex: bodyHash,
                challengeID: challenge.challengeID,
                powSalt: challenge.powSalt ?? "",
                bits: challenge.powBits
            )
        }.value
        if challenge.powBits > 0 && powSolution == nil {
            throw FeedbackSubmissionError.serverRejected(
                statusCode: 503,
                message: "反馈安全校验失败，请稍后重试"
            )
        }

        var request = try makeTicketRequest(
            path: submitPath,
            method: "POST",
            body: body,
            queryItems: []
        )
        applySignedHeaders(
            to: &request,
            identity: identity,
            challenge: challenge,
            timestamp: timestamp,
            signature: signature,
            powSolution: powSolution
        )
        let data = try await sendTicketRequest(request)
        let response: SubmitIssueResponseV2
        do {
            response = try FeedbackDateCodec.makeJSONDecoder().decode(
                SubmitIssueResponseV2.self,
                from: data
            )
        } catch {
            throw FeedbackSubmissionError.invalidResponse
        }

        let status = FeedbackStatusMapper.map(
            serverStatus: response.status,
            labels: [],
            isClosed: false
        )
        let createdAt = now()
        let ticket = FeedbackTicket(
            issueNumber: response.issueNumber,
            ticketToken: response.ticketToken,
            category: prepared.category,
            title: prepared.sanitizedTitle,
            createdAt: createdAt,
            lastKnownStatus: status,
            lastCheckedAt: createdAt,
            lastKnownUpdatedAt: createdAt,
            publicURL: response.publicURL,
            submittedTitle: prepared.sanitizedTitle,
            submittedDetail: prepared.sanitizedDetail,
            submittedReproductionSteps: normalizedOptional(prepared.reproductionSteps),
            submittedExpectedBehavior: normalizedOptional(prepared.expectedBehavior),
            submittedActualBehavior: normalizedOptional(prepared.actualBehavior),
            submittedExtraContext: normalizedOptional(prepared.extraContext),
            lastKnownCommentCount: 0,
            lastKnownReferencedCommitIDs: []
        )
        _ = FeedbackTicketStore.upsert(ticket, directory: ticketDirectory)
        return ticket
    }

    @discardableResult
    public func fetchStatus(ticket: FeedbackTicket) async throws -> FeedbackStatusSnapshot {
        let identity = try await identityStore.identity()
        let path = "/v1/feedback/issues/\(ticket.issueNumber)"
        var request = try makeTicketRequest(
            path: path,
            method: "GET",
            body: nil,
            queryItems: [URLQueryItem(name: "ticket_token", value: ticket.ticketToken)]
        )
        applyDeviceHeaders(to: &request, identity: identity)
        let data = try await sendTicketRequest(request)
        let response: IssueStatusResponseV2
        do {
            response = try FeedbackDateCodec.makeJSONDecoder().decode(
                IssueStatusResponseV2.self,
                from: data
            )
        } catch {
            throw FeedbackSubmissionError.invalidResponse
        }

        let labels = FeedbackLabelFilter.visibleLabels(from: response.labels)
        let status = FeedbackStatusMapper.map(
            serverStatus: response.status,
            labels: response.labels,
            isClosed: response.closed
        )
        let timeline = response.comments.map(FeedbackTimelineEvent.comment)
            + response.timelineEvents.compactMap { $0.makeTimelineEvent() }
        let snapshot = FeedbackStatusSnapshot(
            issueNumber: response.issueNumber,
            title: response.title,
            status: status,
            labels: labels,
            updatedAt: response.updatedAt,
            publicURL: response.publicURL,
            isClosed: response.closed,
            comments: response.comments,
            timelineEvents: timeline
        )
        let merge = FeedbackTicketStore.mergeStatus(
            snapshot,
            fallbackTicket: ticket,
            directory: ticketDirectory,
            checkedAt: now()
        )
        await FeedbackNotificationScheduler.shared.notifyIfNeeded(
            previous: merge.previous,
            snapshot: snapshot,
            ticket: merge.updated
        )
        return snapshot
    }

    @discardableResult
    public func submitComment(
        ticket: FeedbackTicket,
        body: String
    ) async throws -> FeedbackComment {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw FeedbackSubmissionError.emptyMessage
        }
        guard trimmed.count <= Self.maxDetailLength else {
            throw FeedbackSubmissionError.messageTooLong(limit: Self.maxDetailLength)
        }
        let identity = try await identityStore.identity()
        let path = "/v1/feedback/issues/\(ticket.issueNumber)/comments"
        let payload = SubmitCommentPayloadV2(
            body: FeedbackTextSanitizer.redact(trimmed)
        )
        let bodyData = try FeedbackDateCodec.makeJSONEncoder().encode(payload)
        let bodyHash = FeedbackSignature.bodyHashHex(bodyData)
        let challenge = try await requestTicketChallenge()
        let timestamp = String(Int64(now().timeIntervalSince1970))
        let signingText = [
            "POST",
            path,
            timestamp,
            bodyHash,
            challenge.nonce,
        ].joined(separator: "\n")
        let signature = FeedbackSignature.hmacSHA256Hex(
            message: signingText,
            secret: challenge.clientSecret
        )
        let powSolution = await Task.detached(priority: .userInitiated) {
            FeedbackProofOfWork.solve(
                method: "POST",
                path: path,
                timestamp: timestamp,
                bodyHashHex: bodyHash,
                challengeID: challenge.challengeID,
                powSalt: challenge.powSalt ?? "",
                bits: challenge.powBits
            )
        }.value
        if challenge.powBits > 0 && powSolution == nil {
            throw FeedbackSubmissionError.serverRejected(
                statusCode: 503,
                message: "反馈安全校验失败，请稍后重试"
            )
        }

        var request = try makeTicketRequest(
            path: path,
            method: "POST",
            body: bodyData,
            queryItems: [URLQueryItem(name: "ticket_token", value: ticket.ticketToken)]
        )
        applySignedHeaders(
            to: &request,
            identity: identity,
            challenge: challenge,
            timestamp: timestamp,
            signature: signature,
            powSolution: powSolution
        )
        let data = try await sendTicketRequest(request)
        let response: SubmitCommentResponseV2
        do {
            response = try FeedbackDateCodec.makeJSONDecoder().decode(
                SubmitCommentResponseV2.self,
                from: data
            )
        } catch {
            throw FeedbackSubmissionError.invalidResponse
        }
        guard let comment = response.comment else {
            throw FeedbackSubmissionError.invalidResponse
        }
        return comment
    }

    public func deleteTicket(issueNumber: Int) {
        _ = FeedbackTicketStore.delete(
            issueNumber: issueNumber,
            directory: ticketDirectory
        )
    }

    public func registerPushToken(
        _ token: String,
        platform: FeedbackPushPlatform,
        environment: FeedbackPushEnvironment
    ) async throws {
        let normalized = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else {
            throw FeedbackSubmissionError.serverRejected(
                statusCode: 400,
                message: "推送令牌为空"
            )
        }
        let identity = try await identityStore.identity()
        let payload = PushRegistrationPayload(
            token: normalized,
            platform: platform,
            environment: environment
        )
        let body = try JSONEncoder().encode(payload)
        var request = try makeTicketRequest(
            path: FeedbackPushRequestPath.registrations,
            method: "POST",
            body: body,
            queryItems: []
        )
        applyDeviceHeaders(to: &request, identity: identity)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        _ = try await sendTicketRequest(request)
    }

    public func unregisterPushToken(platform: FeedbackPushPlatform) async throws {
        let identity = try await identityStore.identity()
        var request = try makeTicketRequest(
            path: FeedbackPushRequestPath.registrations,
            method: "DELETE",
            body: nil,
            queryItems: [URLQueryItem(name: "platform", value: platform.rawValue)]
        )
        applyDeviceHeaders(to: &request, identity: identity)
        _ = try await sendTicketRequest(request)
    }

    public func refreshAllTickets() async {
        _ = await refreshAllTicketsReportingError()
    }

    public func refreshAllTicketsReportingError() async -> Error? {
        let tickets = FeedbackTicketStore.loadTickets(directory: ticketDirectory)
        var firstError: Error?
        for ticket in tickets {
            guard !Task.isCancelled else { break }
            do {
                _ = try await fetchStatus(ticket: ticket)
            } catch is CancellationError {
                break
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        return firstError
    }

    public func refreshTicketsOnLaunch() async {
        let tickets = FeedbackTicketStore.loadTickets(directory: ticketDirectory)
            .filter { $0.lastKnownStatus != .closed }
        for ticket in tickets {
            guard !Task.isCancelled else { break }
            _ = try? await fetchStatus(ticket: ticket)
        }
    }

    public func makeSyncSnapshot(limit: Int = 6) async -> FeedbackSyncSnapshot? {
        guard let identity = try? await identityStore.identity() else { return nil }
        let tickets = Array(
            FeedbackTicketStore.loadTickets(directory: ticketDirectory).prefix(max(0, limit))
        )
        return FeedbackSyncSnapshot(
            identityToken: identity.token,
            deviceID: identity.deviceID,
            tickets: tickets
        )
    }

    public func applySyncSnapshot(
        _ snapshot: FeedbackSyncSnapshot
    ) async -> FeedbackSyncSnapshot? {
        guard FeedbackDeviceIdentity(token: snapshot.identityToken)?.deviceID == snapshot.deviceID else {
            return await makeSyncSnapshot()
        }
        let localTickets = FeedbackTicketStore.loadTickets(directory: ticketDirectory)
        let existing = await identityStore.existingIdentity()
        if existing == nil || (existing?.token != snapshot.identityToken && localTickets.isEmpty) {
            do {
                try await identityStore.adopt(
                    token: snapshot.identityToken,
                    deviceID: snapshot.deviceID
                )
            } catch {
                return await makeSyncSnapshot()
            }
            let merged = FeedbackTicketStore.mergeTickets(
                snapshot.tickets,
                directory: ticketDirectory
            )
            return FeedbackSyncSnapshot(
                identityToken: snapshot.identityToken,
                deviceID: snapshot.deviceID,
                tickets: Array(merged.prefix(6))
            )
        }
        guard existing?.token == snapshot.identityToken else {
            return await makeSyncSnapshot()
        }
        let merged = FeedbackTicketStore.mergeTickets(
            snapshot.tickets,
            directory: ticketDirectory
        )
        return FeedbackSyncSnapshot(
            identityToken: snapshot.identityToken,
            deviceID: snapshot.deviceID,
            tickets: Array(merged.prefix(6))
        )
    }

    private func requestTicketChallenge() async throws -> ChallengeResponseV2 {
        var request = try makeTicketRequest(
            path: "/v1/feedback/challenge",
            method: "POST",
            body: Data("{}".utf8),
            queryItems: []
        )
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let data = try await sendTicketRequest(request)
        do {
            return try FeedbackDateCodec.makeJSONDecoder().decode(
                ChallengeResponseV2.self,
                from: data
            )
        } catch {
            throw FeedbackSubmissionError.invalidResponse
        }
    }

    private func makeTicketRequest(
        path: String,
        method: String,
        body: Data?,
        queryItems: [URLQueryItem]
    ) throws -> URLRequest {
        guard var components = URLComponents(
            url: ticketAPIBaseURL,
            resolvingAgainstBaseURL: false
        ) else {
            throw FeedbackSubmissionError.invalidResponse
        }
        var basePath = components.path
        while basePath.hasSuffix("/") { basePath.removeLast() }
        components.path = basePath + path
        components.queryItems = queryItems.isEmpty ? nil : queryItems
        guard let url = components.url else {
            throw FeedbackSubmissionError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = 20
        let snapshot = FeedbackEnvironmentCollector.collectSnapshot(bundle: bundle)
        request.setValue(
            "GoCo/\(snapshot.appVersion) (\(snapshot.platform); build \(snapshot.appBuild))",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(snapshot.platform, forHTTPHeaderField: "X-GoCo-Platform")
        request.setValue(
            bundle.bundleIdentifier ?? GoCoIdentity.releaseBundleIdentifier,
            forHTTPHeaderField: "X-GoCo-Bundle"
        )
        return request
    }

    private func applyDeviceHeaders(
        to request: inout URLRequest,
        identity: FeedbackDeviceIdentity
    ) {
        request.setValue("Bearer \(identity.token)", forHTTPHeaderField: "Authorization")
        request.setValue(identity.deviceID, forHTTPHeaderField: "X-GoCo-Device-ID")
    }

    private func applySignedHeaders(
        to request: inout URLRequest,
        identity: FeedbackDeviceIdentity,
        challenge: ChallengeResponseV2,
        timestamp: String,
        signature: String,
        powSolution: FeedbackPoWSolution?
    ) {
        applyDeviceHeaders(to: &request, identity: identity)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(challenge.challengeID, forHTTPHeaderField: "X-GoCo-Challenge-Id")
        request.setValue(timestamp, forHTTPHeaderField: "X-GoCo-Timestamp")
        request.setValue(signature, forHTTPHeaderField: "X-GoCo-Signature")
        if let powSolution {
            request.setValue(powSolution.nonce, forHTTPHeaderField: "X-GoCo-PoW-Nonce")
            request.setValue(powSolution.hashHex, forHTTPHeaderField: "X-GoCo-PoW-Hash")
            request.setValue(String(powSolution.bits), forHTTPHeaderField: "X-GoCo-PoW-Bits")
        }
    }

    private func sendTicketRequest(_ request: URLRequest) async throws -> Data {
        let startedAt = Date()
        let host = request.url?.host ?? "-"
        let path = request.url?.path ?? "-"
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch let urlError as URLError where Self.isNetworkUnavailable(urlError) {
            GoCoRunLog.warning(
                .network,
                "反馈接口网络异常 host=\(host) path=\(path) code=\(urlError.errorCode) \(GoCoRunLog.describe(urlError)) elapsedMs=\(GoCoRunLog.elapsedMS(since: startedAt))"
            )
            throw FeedbackSubmissionError.networkUnavailable
        } catch {
            GoCoRunLog.warning(
                .network,
                "反馈接口请求失败 host=\(host) path=\(path) \(GoCoRunLog.describe(error)) elapsedMs=\(GoCoRunLog.elapsedMS(since: startedAt))"
            )
            throw FeedbackSubmissionError.networkUnavailable
        }
        guard let http = response as? HTTPURLResponse else {
            GoCoRunLog.warning(.network, "反馈接口响应无效（非 HTTP） host=\(host) path=\(path)")
            throw FeedbackSubmissionError.invalidResponse
        }
        if (200...299).contains(http.statusCode) {
            return data
        }
        let message = Self.parseErrorMessage(from: data)
        GoCoRunLog.warning(
            .network,
            "反馈接口 HTTP 失败 host=\(host) path=\(path) status=\(http.statusCode) elapsedMs=\(GoCoRunLog.elapsedMS(since: startedAt))"
        )
        if http.statusCode == 429 {
            let retryAfter = http.value(forHTTPHeaderField: "Retry-After")
                .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            throw FeedbackSubmissionError.rateLimited(retryAfterSeconds: retryAfter)
        }
        if http.statusCode == 503 {
            throw FeedbackSubmissionError.serviceUnavailable(message)
        }
        throw FeedbackSubmissionError.serverRejected(
            statusCode: http.statusCode,
            message: message
        )
    }

    private var ticketAPIBaseURL: URL {
        let suffix = "/v1/feedback"
        guard endpointURL.path.hasSuffix(suffix),
              var components = URLComponents(
                  url: endpointURL,
                  resolvingAgainstBaseURL: false
              ) else {
            return endpointURL
        }
        components.path = String(endpointURL.path.dropLast(suffix.count))
        if components.path == "/" { components.path = "" }
        return components.url ?? endpointURL
    }

    private func redactedOptional(_ value: String?) -> String? {
        guard let normalized = normalizedOptional(value) else { return nil }
        return FeedbackTextSanitizer.redact(normalized)
    }

    private func normalizedOptional(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private func loadOrCreateClientID() -> String {
        clientIDLock.lock()
        defer { clientIDLock.unlock() }
        if let existing = userDefaults.string(forKey: Self.clientIDDefaultsKey),
           !existing.isEmpty {
            return existing
        }
        let generated = UUID().uuidString.lowercased()
        userDefaults.set(generated, forKey: Self.clientIDDefaultsKey)
        return generated
    }

    private static func isNetworkUnavailable(_ error: URLError) -> Bool {
        switch error.code {
        case .notConnectedToInternet,
             .networkConnectionLost,
             .timedOut,
             .cannotFindHost,
             .cannotConnectToHost,
             .dnsLookupFailed,
             .dataNotAllowed,
             .internationalRoamingOff:
            return true
        default:
            return false
        }
    }

    private static func parseErrorMessage(from data: Data) -> String {
        struct ErrorEnvelope: Decodable {
            let error: String?
            let message: String?
        }
        guard let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: data) else {
            return ""
        }
        return (envelope.error ?? envelope.message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private struct SubmitIssuePayloadV2: Encodable {
    let deviceID: String
    let type: String
    let category: String
    let title: String
    let detail: String
    let reproductionSteps: String?
    let expectedBehavior: String?
    let actualBehavior: String?
    let extraContext: String?
    let environment: FeedbackEnvironmentSnapshot
    let submittedAt: String
    let logs: [String]

    private enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case type
        case category
        case title
        case detail
        case reproductionSteps = "reproduction_steps"
        case expectedBehavior = "expected_behavior"
        case actualBehavior = "actual_behavior"
        case extraContext = "extra_context"
        case environment
        case submittedAt = "submitted_at"
        case logs
    }
}

private struct SubmitCommentPayloadV2: Encodable {
    let body: String
}

private struct PushRegistrationPayload: Encodable, Sendable {
    let token: String
    let platform: FeedbackPushPlatform
    let environment: FeedbackPushEnvironment
}

private struct ChallengeResponseV2: Decodable, Sendable {
    let challengeID: String
    let clientSecret: String
    let nonce: String
    let powBits: Int
    let powSalt: String?
    let expiresAt: Date

    private enum CodingKeys: String, CodingKey {
        case challengeID = "challenge_id"
        case clientSecret = "client_secret"
        case nonce
        case powBits = "pow_bits"
        case powSalt = "pow_salt"
        case expiresAt = "expires_at"
    }
}

private struct SubmitIssueResponseV2: Decodable {
    let issueNumber: Int
    let ticketToken: String
    let publicURL: URL?
    let status: String?

    private enum CodingKeys: String, CodingKey {
        case issueNumber = "issue_number"
        case ticketToken = "ticket_token"
        case publicURL = "public_url"
        case status
    }
}

private struct SubmitCommentResponseV2: Decodable {
    let comment: FeedbackComment?
}

private struct IssueTimelineEventResponseV2: Decodable {
    let id: String
    let type: FeedbackTimelineEventKind
    let actor: String
    let createdAt: Date
    let commit: FeedbackReferencedCommit?

    private enum CodingKeys: String, CodingKey {
        case id
        case type
        case actor
        case createdAt = "created_at"
        case commit
    }

    func makeTimelineEvent() -> FeedbackTimelineEvent? {
        guard type == .referencedCommit, let commit else { return nil }
        return .referencedCommit(
            id: id,
            actor: actor,
            createdAt: createdAt,
            commit: commit
        )
    }
}

private struct IssueStatusResponseV2: Decodable {
    let issueNumber: Int
    let status: String?
    let title: String
    let updatedAt: Date
    let labels: [String]
    let publicURL: URL?
    let closed: Bool
    let comments: [FeedbackComment]
    let timelineEvents: [IssueTimelineEventResponseV2]

    private enum CodingKeys: String, CodingKey {
        case issueNumber = "issue_number"
        case status
        case title
        case updatedAt = "updated_at"
        case labels
        case publicURL = "public_url"
        case closed
        case comments
        case timelineEvents = "timeline_events"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        issueNumber = try container.decode(Int.self, forKey: .issueNumber)
        status = try container.decodeIfPresent(String.self, forKey: .status)
        title = try container.decode(String.self, forKey: .title)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        labels = try container.decodeIfPresent([String].self, forKey: .labels) ?? []
        publicURL = try container.decodeIfPresent(URL.self, forKey: .publicURL)
        closed = try container.decodeIfPresent(Bool.self, forKey: .closed) ?? false
        comments = try container.decodeIfPresent([FeedbackComment].self, forKey: .comments) ?? []
        timelineEvents = try container.decodeIfPresent(
            [IssueTimelineEventResponseV2].self,
            forKey: .timelineEvents
        ) ?? []
    }
}
