import Combine
import Foundation

@MainActor
public final class FeedbackCenterModel: ObservableObject {
    public static let shared = FeedbackCenterModel()

    @Published public private(set) var tickets: [FeedbackTicket] = []
    @Published public private(set) var isRefreshing = false
    @Published public private(set) var lastRefreshError: String?

    private let service: FeedbackService

    public init(service: FeedbackService = .shared) {
        self.service = service
        self.tickets = FeedbackTicketStore.loadTickets(directory: service.ticketDirectory)
    }

    public func reload() {
        tickets = FeedbackTicketStore.loadTickets(directory: service.ticketDirectory)
    }

    @discardableResult
    public func submit(
        draft: FeedbackDraft,
        includeRunLog: Bool,
        extraContext: [String: String] = [:],
        rawLogOverride: String? = nil
    ) async throws -> FeedbackTicket {
        let ticket = try await service.submit(
            draft: draft,
            includeRunLog: includeRunLog,
            extraContext: extraContext,
            rawLogOverride: rawLogOverride
        )
        reload()
        return ticket
    }

    @discardableResult
    public func fetchStatus(ticket: FeedbackTicket) async throws -> FeedbackStatusSnapshot {
        let snapshot = try await service.fetchStatus(ticket: ticket)
        reload()
        return snapshot
    }

    public func submitComment(ticket: FeedbackTicket, body: String) async throws {
        _ = try await service.submitComment(ticket: ticket, body: body)
        _ = try? await service.fetchStatus(ticket: ticket)
        reload()
    }

    public func deleteTicket(_ ticket: FeedbackTicket) {
        service.deleteTicket(issueNumber: ticket.issueNumber)
        reload()
    }

    public func refreshAll() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        lastRefreshError = nil
        defer { isRefreshing = false }
        await service.refreshAllTickets()
        reload()
        if tickets.isEmpty {
            lastRefreshError = "当前没有可刷新的反馈记录"
        }
    }

    public func refreshTicketsOnLaunch() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        await service.refreshTicketsOnLaunch()
        reload()
    }

    public func makeSyncSnapshot(limit: Int = 6) async -> FeedbackSyncSnapshot? {
        await service.makeSyncSnapshot(limit: limit)
    }

    public func applySyncSnapshot(_ snapshot: FeedbackSyncSnapshot) async -> FeedbackSyncSnapshot? {
        let canonical = await service.applySyncSnapshot(snapshot)
        reload()
        return canonical
    }
}
