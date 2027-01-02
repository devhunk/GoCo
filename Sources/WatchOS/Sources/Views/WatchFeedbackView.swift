import GoCoMusicKit
import SwiftUI

struct WatchFeedbackView: View {
    @ObservedObject private var model = FeedbackCenterModel.shared
    @ObservedObject private var deviceMessages = FeedbackDeviceMessageManager.shared
    @ObservedObject private var push = FeedbackPushManager.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var didTrackOpen = false

    private var showsNotificationPrompt: Bool {
        switch push.authorizationStatus {
        case .notDetermined, .denied:
            return true
        case .authorized, .provisional:
            return !push.isRemotePushActive
        @unknown default:
            return true
        }
    }

    var body: some View {
        List {
            Section {
                NavigationLink {
                    WatchFeedbackCategoryView()
                } label: {
                    Label("新建反馈", systemImage: "square.and.pencil")
                        .font(.headline)
                        .foregroundStyle(WatchTheme.accent)
                }
                .accessibilityHint("提交问题或建议")
            }

            if showsNotificationPrompt {
                Section {
                    notificationPrompt
                } footer: {
                    Text("开启后可在回复或解决时收到提醒。")
                        .font(.caption2)
                        .foregroundStyle(WatchTheme.secondaryText)
                }
            }

            Section {
                if let errorMessage = model.lastRefreshError, !model.tickets.isEmpty {
                    Text(errorMessage)
                        .font(.caption2)
                        .foregroundStyle(.red)
                }
                if model.tickets.isEmpty {
                    Text(model.isRefreshing ? "正在刷新…" : "暂无反馈记录")
                        .font(.caption)
                        .foregroundStyle(WatchTheme.secondaryText)
                        .contentTransition(.opacity)
                } else {
                    ForEach(model.tickets) { ticket in
                        NavigationLink {
                            WatchFeedbackTicketDetailView(ticket: ticket)
                        } label: {
                            WatchFeedbackTicketRow(ticket: ticket)
                        }
                    }
                }
            } header: {
                Text("我的反馈")
            } footer: {
                Text("反馈内容保存于开发者私有仓库，请勿填写密码或验证码。")
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
            }
        }
        .watchLibraryBackground()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: push.authorizationStatus)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: push.isRemotePushActive)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.tickets.isEmpty)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.tickets.map { "\($0.id):\($0.lastKnownStatus.rawValue)" })
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.isRefreshing)
        .navigationTitle("问题反馈")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await model.refreshAll() }
                } label: {
                    ZStack {
                        if model.isRefreshing {
                            ProgressView()
                                .transition(.opacity)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .transition(.opacity)
                        }
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.isRefreshing)
                }
                .disabled(model.isRefreshing)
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

    @ViewBuilder
    private var notificationPrompt: some View {
        switch push.authorizationStatus {
        case .notDetermined:
            Button {
                Task { await push.requestAuthorizationAndRegister() }
            } label: {
                Label("开启回复提醒", systemImage: "bell.badge")
            }
        case .denied:
            Label("通知已关闭，可在系统设置中开启", systemImage: "bell.slash")
                .font(.caption)
                .foregroundStyle(WatchTheme.secondaryText)
        case .authorized, .provisional:
            Button {
                Task { await push.prepareForFeedbackUpdates() }
            } label: {
                Label("回复提醒未开启，轻点重试", systemImage: "bell.badge")
            }
        @unknown default:
            EmptyView()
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
                .frame(width: 18)
                .accessibilityHidden(true)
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
        .accessibilityElement(children: .combine)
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
                        Label(item.title, systemImage: item.systemImage)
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
