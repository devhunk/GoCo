import GoCoMusicKit
import SwiftUI

struct WatchFeedbackView: View {
    @EnvironmentObject private var companionClient: WatchCompanionClient
    @EnvironmentObject private var offlineManager: WatchOfflineManager
    @EnvironmentObject private var accountStore: WatchAccountStore
    @EnvironmentObject private var coordinator: WatchPlaybackCoordinator

    @State private var category: FeedbackCategory = .playback
    @State private var message: String = ""
    @State private var contact: String = ""
    @State private var includeRunLog: Bool = true
    @State private var isSubmitting = false
    @State private var submittedIssueNumber: Int?
    @State private var errorMessage: String?
    @State private var hapticTrigger = 0

    private var trimmedMessage: String {
        message.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        List {
            if let issueNumber = submittedIssueNumber {
                submittedSection(issueNumber: issueNumber)
            }

            Section("问题类型") {
                Picker("类型", selection: $category) {
                    ForEach(FeedbackCategory.allCases) { item in
                        Label(item.title, systemImage: item.systemImage)
                            .tag(item)
                    }
                }
                .pickerStyle(.navigationLink)
                .accessibilityLabel("问题类型")
                .accessibilityValue(category.title)
            }

            Section {
                TextField("轻点听写、涂鸦或输入", text: $message)
                    .accessibilityLabel("问题描述")

                ForEach(category.quickPrompts, id: \.self) { prompt in
                    Button {
                        hapticTrigger += 1
                        appendQuickPrompt(prompt)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "plus.circle")
                                .font(.caption2)
                                .foregroundStyle(WatchTheme.accent)
                            Text(prompt)
                                .font(.caption)
                                .foregroundStyle(WatchTheme.primaryText)
                            Spacer(minLength: 0)
                        }
                    }
                    .accessibilityHint("点击追加到问题描述")
                }
            } header: {
                Text("问题描述")
            } footer: {
                Text("\(message.count)/\(FeedbackService.maxMessageLength)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(
                        message.count > FeedbackService.maxMessageLength
                            ? .red
                            : WatchTheme.secondaryText
                    )
            }

            Section {
                TextField("微信 / QQ / 邮箱", text: $contact)
                    .accessibilityLabel("联系方式，选填")
            } header: {
                Text("联系方式（选填）")
            } footer: {
                Text("选填，方便需要时联系你。")
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
            }

            Section {
                Toggle("附带运行日志", isOn: $includeRunLog)
                    .accessibilityHint("开启后将附带已脱敏的尾部运行日志，仅开发者可见")
            } header: {
                Text("诊断信息")
            } footer: {
                Text("手表连网即可直连提交，日志已脱敏且仅开发者可见。")
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
            }

            Section {
                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption2)
                        .foregroundStyle(.red)
                }

                Button {
                    hapticTrigger += 1
                    Task { await submitFeedback() }
                } label: {
                    HStack(spacing: 6) {
                        Spacer(minLength: 0)
                        if isSubmitting {
                            ProgressView()
                            Text("正在提交…")
                        } else {
                            Text("提交反馈")
                                .fontWeight(.semibold)
                        }
                        Spacer(minLength: 0)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(WatchTheme.accent)
                .disabled(trimmedMessage.isEmpty || isSubmitting || message.count > FeedbackService.maxMessageLength)
                .listRowBackground(Color.clear)
            }
        }
        .watchLibraryBackground()
        .navigationTitle("问题反馈")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                WatchNowPlayingToolbarButton()
            }
        }
        .sensoryFeedback(.selection, trigger: hapticTrigger)
    }

    private func submittedSection(issueNumber: Int) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Label("反馈已提交（#\(issueNumber)）", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(WatchTheme.connected)
                Text("感谢你的反馈，已记录编号 #\(issueNumber)。")
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
                Button("继续反馈") {
                    hapticTrigger += 1
                    submittedIssueNumber = nil
                    errorMessage = nil
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.vertical, 2)
        }
    }

    private func appendQuickPrompt(_ prompt: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            message = prompt
            return
        }
        if trimmed.contains(prompt) {
            return
        }
        let separator = trimmed.hasSuffix("，") || trimmed.hasSuffix(",") || trimmed.hasSuffix("。") ? "" : "，"
        let candidate = "\(trimmed)\(separator)\(prompt)"
        if candidate.count <= FeedbackService.maxMessageLength {
            message = candidate
        }
    }

    @MainActor
    private func submitFeedback() async {
        guard !isSubmitting else { return }
        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }

        let platforms = accountStore.signedInProviders.map(\.rawValue).sorted().joined(separator: ",")
        let extraContext: [String: String] = [
            "iphoneReachable": companionClient.isReachable ? "yes" : "no",
            "offlineTrackCount": String(offlineManager.items.count),
            "signedInPlatforms": platforms.isEmpty ? "none" : platforms,
            "speakerPlaybackMode": coordinator.speakerPlaybackMode.rawValue,
        ]

        do {
            let response = try await FeedbackService.shared.submit(
                category: category,
                message: message,
                contact: contact,
                includeRunLog: includeRunLog,
                extraContext: extraContext
            )
            submittedIssueNumber = response.issueNumber
            message = ""
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
