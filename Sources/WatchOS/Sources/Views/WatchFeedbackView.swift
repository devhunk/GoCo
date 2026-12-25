import GoCoMusicKit
import SwiftUI

private extension FeedbackCategory {
    var watchTint: Color {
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

struct WatchFeedbackView: View {
    var body: some View {
        List {
            Section {
                ForEach(FeedbackCategory.allCases) { item in
                    NavigationLink {
                        WatchFeedbackDetailView(category: item)
                    } label: {
                        WatchHomeListRow(
                            title: item.title,
                            subtitle: item.shortSubtitle,
                            systemImage: item.systemImage,
                            tint: item.watchTint
                        )
                    }
                }
            } footer: {
                Text("选择分类后输入描述问题")
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
            }
        }
        .watchLibraryBackground()
        .navigationTitle("问题反馈")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                WatchNowPlayingToolbarButton()
            }
        }
    }
}

struct WatchFeedbackDetailView: View {
    let category: FeedbackCategory

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var companionClient: WatchCompanionClient
    @EnvironmentObject private var offlineManager: WatchOfflineManager
    @EnvironmentObject private var accountStore: WatchAccountStore
    @EnvironmentObject private var coordinator: WatchPlaybackCoordinator

    @State private var selectedPrompts: Set<String> = []
    @State private var note: String = ""
    @State private var includeRunLog: Bool = true
    @State private var isSubmitting = false
    @State private var submittedIssueNumber: Int?
    @State private var errorMessage: String?
    @State private var selectionHaptic = 0
    @State private var successHaptic = 0
    @State private var errorHaptic = 0

    private var trimmedNote: String {
        note.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var composedMessage: String {
        FeedbackMessageComposer.compose(
            orderedPrompts: category.quickPrompts,
            selectedPrompts: selectedPrompts,
            note: note
        )
    }

    private var canSubmit: Bool {
        !trimmedNote.isEmpty
            && composedMessage.count <= FeedbackService.maxMessageLength
            && !isSubmitting
    }

    var body: some View {
        Group {
            if let issueNumber = submittedIssueNumber {
                submittedSuccessView(issueNumber: issueNumber)
            } else {
                feedbackForm
            }
        }
        .watchLibraryBackground()
        .navigationTitle(category.title)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                WatchNowPlayingToolbarButton()
            }
        }
        .sensoryFeedback(.selection, trigger: selectionHaptic)
        .sensoryFeedback(.success, trigger: successHaptic)
        .sensoryFeedback(.error, trigger: errorHaptic)
    }

    private var feedbackForm: some View {
        List {
            Section {
                TextField("轻点语音听写或输入", text: $note)
                    .accessibilityLabel("问题描述，必填，支持语音听写或输入")
            } header: {
                Text("问题描述")
            } footer: {
                if composedMessage.count > FeedbackService.maxMessageLength {
                    Text("内容已超出 \(FeedbackService.maxMessageLength) 字上限")
                        .font(.caption2)
                        .foregroundStyle(.red)
                } else {
                    Text("必填")
                        .font(.caption2)
                        .foregroundStyle(WatchTheme.secondaryText)
                }
            }

            Section("常见现象（选填）") {
                ForEach(category.quickPrompts, id: \.self) { prompt in
                    let isSelected = selectedPrompts.contains(prompt)
                    Button {
                        selectionHaptic += 1
                        if isSelected {
                            selectedPrompts.remove(prompt)
                        } else {
                            selectedPrompts.insert(prompt)
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.body)
                                .foregroundStyle(isSelected ? category.watchTint : WatchTheme.secondaryText)
                            Text(prompt)
                                .font(.footnote.weight(isSelected ? .semibold : .regular))
                                .foregroundStyle(WatchTheme.primaryText)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(isSelected ? category.watchTint.opacity(0.22) : WatchTheme.listRowSurface)
                    )
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }

            Section {
                Toggle("附带脱敏日志", isOn: $includeRunLog)
                    .accessibilityHint("开启后将附带已脱敏的尾部运行日志，仅开发者可见")

                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.red)
                }

                Button {
                    selectionHaptic += 1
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
                .disabled(!canSubmit)
                .listRowBackground(Color.clear)
            } footer: {
                Text("日志已脱敏。")
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
            }
        }
    }

    private func submittedSuccessView(issueNumber: Int) -> some View {
        ScrollView {
            VStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(WatchTheme.connected)
                    .padding(.top, 6)

                Text("反馈已收到")
                    .font(.headline)
                    .foregroundStyle(WatchTheme.primaryText)

                Text("#\(issueNumber)")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(WatchTheme.connected)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(WatchTheme.connected.opacity(0.18), in: Capsule())

                VStack(spacing: 8) {
                    Button("完成") {
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(WatchTheme.accent)

                    Button("再提一条") {
                        selectionHaptic += 1
                        submittedIssueNumber = nil
                        selectedPrompts.removeAll()
                        note = ""
                        errorMessage = nil
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 8)
            .padding(.bottom, 12)
        }
    }

    @MainActor
    private func submitFeedback() async {
        guard canSubmit else { return }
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
                message: composedMessage,
                includeRunLog: includeRunLog,
                extraContext: extraContext
            )
            submittedIssueNumber = response.issueNumber
            successHaptic += 1
        } catch {
            errorMessage = error.localizedDescription
            errorHaptic += 1
        }
    }
}
