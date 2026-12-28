import Foundation

public struct FeedbackSyncSnapshot: Codable, Equatable, Sendable {
    public let identityToken: String
    public let deviceID: String
    public let tickets: [FeedbackTicket]
    public let updatedAt: Date

    public init(
        identityToken: String,
        deviceID: String,
        tickets: [FeedbackTicket],
        updatedAt: Date = Date()
    ) {
        self.identityToken = identityToken
        self.deviceID = deviceID
        self.tickets = tickets
        self.updatedAt = updatedAt
    }
}
