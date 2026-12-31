#if os(iOS)
import GoCoMusicKit
import SwiftUI
import UIKit

struct GoCoFeedbackView: View {
    @ObservedObject private var model = FeedbackCenterModel.shared
    @ObservedObject private var deviceMessages = FeedbackDeviceMessageManager.shared
    @ObservedObject private var push = FeedbackPushManager.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var didTrackOpen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
        Form {
            Section {
                NavigationLink {
                    GoCoFeedbackComposeView()
                } label: {
                    Label("新建反馈", systemImage: "square.and.pencil")
                        .font(.body.weight(.semibold))
                }
                .accessibilityIdentifier("feedback.compose")
            } footer: {
                Text("提交问题或建议，并在应用内追踪处理进度、回复和关联提交。")
            }

            if showsNotificationPrompt {
                Section {
                    notificationPromptRow
                } footer: {
                    Text("开启后可在回复或解决时收到提醒。")
                }
                .transition(.opacity)
            }

            Section {
                if model.tickets.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "tray")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                        Text(model.isRefreshing ? "正在刷新…" : "暂无反馈记录")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .contentTransition(reduceMotion ? .identity : .opacity)
                            .animation(reduceMotion ? nil : AppAnimation.quick, value: model.isRefreshing)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .transition(.opacity)
                } else {
                    ForEach(model.tickets) { ticket in
                        NavigationLink {
                            GoCoFeedbackDetailView(ticket: ticket)
                        } label: {
                            FeedbackTicketRow(ticket: ticket)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                withAnimation(reduceMotion ? nil : AppAnimation.standard) {
                                    model.deleteTicket(ticket)
                                }
                            } label: {
                                Label("从列表移除", systemImage: "trash")
                            }
                        }
                    }
                }
            } header: {
                HStack {
                    Text("我的反馈")
                    Spacer()
                    if model.tickets.count > 0 {
                        Text("\(model.tickets.count) 条")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .animation(reduceMotion ? nil : AppAnimation.quick, value: model.tickets.count)
                            .transition(.opacity)
                    }
                }
                .textCase(nil)
            } footer: {
                Text("反馈内容保存于开发者私有仓库，请勿填写密码或验证码。")
            }
        }
        .pageFormStyle()
        .nativeTabBarScrolling()
        .refreshable {
            await model.refreshAll()
        }
        .navigationTitle("问题反馈")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await model.refreshAll() }
                } label: {
                    ZStack {
                        ProgressView()
                            .opacity(model.isRefreshing ? 1 : 0)
                        Image(systemName: "arrow.clockwise")
                            .opacity(model.isRefreshing ? 0 : 1)
                    }
                    .animation(reduceMotion ? nil : AppAnimation.quick, value: model.isRefreshing)
                }
                .disabled(model.isRefreshing)
                .accessibilityLabel("刷新反馈")
            }
        }
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: model.tickets.isEmpty)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: model.tickets.map(\.id))
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: showsNotificationPrompt)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: push.authorizationStatus)
        .onAppear {
            guard !didTrackOpen else { return }
            didTrackOpen = true
            TelemetryManager.shared.track(.feedbackFunnel, properties: [
                "action": .string("center_opened"),
            ])
        }
        .task {
            model.reload()
            await push.refreshRegistrationIfAuthorized()
            await deviceMessages.checkMessages()
            _ = deviceMessages.presentIfPossible()
            await model.refreshTicketsOnLaunch()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                Task { await push.refreshRegistrationIfAuthorized() }
            }
        }
        .sheet(item: deviceMessageBinding) { message in
            NavigationStack {
                GoCoDeviceMessageView(message: message, manager: deviceMessages)
            }
        }
    }

    @ViewBuilder
    private var notificationPromptRow: some View {
        switch push.authorizationStatus {
        case .notDetermined:
            Button {
                Task { await push.requestAuthorizationAndRegister() }
            } label: {
                Label("开启回复提醒", systemImage: "bell.badge")
            }
        case .denied:
            Button {
                openNotificationSettings()
            } label: {
                HStack {
                    Label("通知已关闭", systemImage: "bell.slash")
                    Spacer(minLength: 8)
                    Text("在系统设置中开启")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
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

    private func openNotificationSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        openURL(url)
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

private struct FeedbackTicketRow: View {
    let ticket: FeedbackTicket
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle()
                    .fill(statusColor.opacity(0.14))
                Image(systemName: ticket.lastKnownStatus.systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(statusColor)
                    .modifier(PlayerSymbolTransition(symbol: ticket.lastKnownStatus.systemImage))
            }
            .frame(width: 32, height: 32)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("#\(ticket.issueNumber)")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(ticket.category.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(ticket.lastKnownStatus.title)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(statusColor)
                        .contentTransition(reduceMotion ? .identity : .opacity)
                }
                Text(ticket.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                if let date = ticket.lastKnownUpdatedAt ?? ticket.lastCheckedAt {
                    Text(date.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 3)
        .animation(reduceMotion ? nil : AppAnimation.standard, value: ticket.lastKnownStatus)
    }

    private var statusColor: Color {
        switch ticket.lastKnownStatus {
        case .triage: return .blue
        case .inProgress: return Theme.accent
        case .blocked: return .orange
        case .resolved: return .green
        case .closed: return .secondary
        case .unknown: return .gray
        }
    }
}
#endif
