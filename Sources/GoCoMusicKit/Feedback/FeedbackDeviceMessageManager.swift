import Combine
import Foundation

@MainActor
public final class FeedbackDeviceMessageManager: ObservableObject {
    public static let shared = FeedbackDeviceMessageManager()

    @Published public private(set) var currentMessage: FeedbackDeviceMessage?
    @Published public private(set) var hasPendingMessage = false
    @Published public private(set) var isSubmitting = false
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var isClosed = false

    private let endpointURL: URL
    private let transport: FeedbackTransport
    private let identityStore: FeedbackDeviceIdentityStore
    private var pendingMessage: FeedbackDeviceMessage?
    private var didCheck = false
    private var didPresent = false

    public init(
        endpointURL: URL = GoCoIdentity.feedbackEndpointURL,
        transport: FeedbackTransport = URLSessionFeedbackTransport(),
        identityStore: FeedbackDeviceIdentityStore = .shared
    ) {
        self.endpointURL = endpointURL
        self.transport = transport
        self.identityStore = identityStore
    }

    public func checkMessages() async {
        guard !didCheck else { return }
        didCheck = true
        do {
            let request = try await makeRequest(path: "/v1/device-messages", method: "GET")
            let (data, response) = try await transport.send(request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return
            }
            let messages = try FeedbackDateCodec.makeJSONDecoder().decode(
                [FeedbackDeviceMessage].self,
                from: data
            )
            pendingMessage = messages.first
            hasPendingMessage = pendingMessage != nil
        } catch {
            // A failed private-message check must not interrupt normal app startup.
        }
    }

    @discardableResult
    public func presentIfPossible() -> Bool {
        guard !didPresent, currentMessage == nil, let pendingMessage else {
            return false
        }
        didPresent = true
        errorMessage = nil
        isClosed = false
        currentMessage = pendingMessage
        return true
    }

    public func postpone() {
        guard !isSubmitting else { return }
        currentMessage = nil
    }

    public func respond(
        answers: [FeedbackDeviceMessageAnswer],
        dismissed: Bool = false
    ) async {
        guard let message = currentMessage, !isSubmitting, !isClosed else { return }
        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }
        do {
            let payload = DeviceMessageReplyPayload(
                answers: answers,
                dismissed: dismissed
            )
            let body = try JSONEncoder().encode(payload)
            var request = try await makeRequest(
                path: "/v1/device-messages/\(message.key)/responses",
                method: "POST"
            )
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let (_, response) = try await transport.send(request)
            guard let http = response as? HTTPURLResponse else {
                throw DeviceMessageTransportError.unavailable
            }
            if http.statusCode == 404 || http.statusCode == 410 {
                isClosed = true
                throw DeviceMessageTransportError.closed
            }
            guard (200...299).contains(http.statusCode) else {
                throw DeviceMessageTransportError.unavailable
            }
            pendingMessage = nil
            hasPendingMessage = false
            currentMessage = nil
        } catch {
            errorMessage = (error as? DeviceMessageTransportError)?.errorDescription
                ?? "无法发送回答，请稍后重试"
        }
    }

    public func declineCurrentMessage() async {
        await respond(answers: [], dismissed: true)
    }

    private func makeRequest(path: String, method: String) async throws -> URLRequest {
        let identity = try await identityStore.identity()
        guard var components = URLComponents(url: endpointURL, resolvingAgainstBaseURL: false) else {
            throw DeviceMessageTransportError.unavailable
        }
        if components.path.hasSuffix("/v1/feedback") {
            components.path = String(components.path.dropLast("/v1/feedback".count))
        }
        while components.path.hasSuffix("/") { components.path.removeLast() }
        components.path += path
        guard let url = components.url else {
            throw DeviceMessageTransportError.unavailable
        }
        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
            timeoutInterval: 20
        )
        request.httpMethod = method
        request.setValue("Bearer \(identity.token)", forHTTPHeaderField: "Authorization")
        request.setValue(identity.deviceID, forHTTPHeaderField: "X-GoCo-Device-ID")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }
}

private struct DeviceMessageReplyPayload: Encodable {
    let answers: [FeedbackDeviceMessageAnswer]
    let dismissed: Bool
}

private enum DeviceMessageTransportError: LocalizedError {
    case unavailable
    case closed

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "无法发送回答，请稍后重试"
        case .closed:
            return "这条留言已关闭，回答未发送"
        }
    }
}
