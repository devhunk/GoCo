import GoCoMusicKit
import SwiftUI

struct WatchFeedbackView: View {
    @ObservedObject private var model = FeedbackCenterModel.shared
    @ObservedObject private var deviceMessages = FeedbackDeviceMessageManager.shared
    @ObservedObject private var push = FeedbackPushManager.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var didTrackOpen = false

    var body: some View {
        List {
            Section {
                NavigationLink {
                    WatchFeedbackCategoryView()
                } label: {
                    WatchHomeListRow(
                        title: "新建反馈",
                        subtitle: "提交问题或建议",
                        systemImage: "square.and.pencil",
                        tint: WatchTheme.accent
                    )
                }
            }

            Section("系统通知") {
                switch push.authorizationStatus {
                case .notDetermined:
                    Button {
                        Task { await push.requestAuthorizationAndRegister() }
                    } label: {
                        Label("开启工单推送", systemImage: "bell.badge")
                    }
                case .denied:
                    Text("请在 Apple Watch 的“设置 > 通知”中允许 GoCo 通知。")
                        .font(.caption)
                        .foregroundStyle(WatchTheme.secondaryText)
                case .authorized, .provisional:
                    if push.isRemotePushActive {
                        Label("工单推送已开启", systemImage: "bell.badge.fill")
                            .foregroundStyle(.green)
                    } else {
                        Button {
                            Task { await push.prepareForFeedbackUpdates() }
                        } label: {
                            Label("正在开启，点此重试", systemImage: "bell.badge")
                        }
                    }
                }
            }

            Section("我的反馈") {
                if model.tickets.isEmpty {
                    Text(model.isRefreshing ? "正在刷新…" : "暂无反馈记录")
                        .font(.caption)
                        .foregroundStyle(WatchTheme.secondaryText)
                } else {
                    ForEach(model.tickets) { ticket in
                        NavigationLink {
                            WatchFeedbackTicketDetailView(ticket: ticket)
                        } label: {
                            WatchFeedbackTicketRow(ticket: ticket)
                        }
                    }
                }
            }
        }
        .watchLibraryBackground()
        .navigationTitle("反馈助手")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await model.refreshAll() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(model.isRefreshing || model.tickets.isEmpty)
                .accessibilityLabel("刷新反馈")
            }
        }
        .task {
            model.reload()
            await push.refreshRegistrationIfAuthorized()
            await deviceMessages.checkMessages()
            _ = deviceMessages.presentIfPossible()
            await model.refreshTicketsOnLaunch()
        }
        .onAppear {
            guard !didTrackOpen else { return }
            didTrackOpen = true
            TelemetryManager.shared.track(.feedbackFunnel, properties: [
                "action": .string("center_opened"),
            ])
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await push.refreshRegistrationIfAuthorized() }
            }
        }
        .sheet(item: deviceMessageBinding) { message in
            NavigationStack {
                WatchFeedbackDeviceMessageView(
                    message: message,
                    manager: deviceMessages
                )
            }
        }
    }

    private var deviceMessageBinding: Binding<FeedbackDeviceMessage?> {
        Binding(
            get: { deviceMessages.currentMessage },
            set: { value in
                if value == nil {
                    deviceMessages.postpone()
                }
            }
        )
    }
}

private struct WatchFeedbackTicketRow: View {
    let ticket: FeedbackTicket

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: ticket.lastKnownStatus.systemImage)
                .font(.caption)
                .foregroundStyle(statusColor)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text("#\(ticket.issueNumber) · \(ticket.lastKnownStatus.title)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(statusColor)
                Text(ticket.title)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(WatchTheme.primaryText)
                    .lineLimit(2)
            }
        }
    }

    private var statusColor: Color {
        switch ticket.lastKnownStatus {
        case .triage: return .blue
        case .inProgress: return WatchTheme.accent
        case .blocked: return .orange
        case .resolved: return WatchTheme.connected
        case .closed, .unknown: return WatchTheme.secondaryText
        }
    }
}

struct WatchFeedbackCategoryView: View {
    var body: some View {
        List {
            Section {
                ForEach(FeedbackCategory.allCases) { item in
                    NavigationLink {
                        WatchFeedbackComposeView(category: item)
                    } label: {
                        WatchHomeListRow(
                            title: item.title,
                            subtitle: item.shortSubtitle,
                            systemImage: item.systemImage,
                            tint: item.watchFeedbackTint
                        )
                    }
                }
            } footer: {
                Text("选择分类后填写问题详情")
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
            }
        }
        .watchLibraryBackground()
        .navigationTitle("问题类型")
    }
}

private extension FeedbackCategory {
    var watchFeedbackTint: Color {
        switch self {
        case .playback: return WatchTheme.accent
        case .syncOffline: return .blue
        case .searchLyrics: return .purple
        case .accountPlugin: return .orange
        case .suggestion: return .yellow
        case .other: return .gray
        }
    }
}
