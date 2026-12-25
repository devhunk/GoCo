import GoCoMusicKit
import SwiftUI

private extension FeedbackCategory {
    var accentTint: Color {
        switch self {
        case .playback: return Theme.accent
        case .syncOffline: return .blue
        case .searchLyrics: return .purple
        case .accountPlugin: return .orange
        case .suggestion: return .yellow
        case .other: return .gray
        }
    }
}

struct GoCoFeedbackView: View {
    #if os(iOS)
    @ObservedObject private var bridge = WatchCompanionBridge.shared
    @ObservedObject private var cloud = CloudSyncEngine.shared
    #endif

    @Environment(\.colorScheme) private var colorScheme
    @State private var category: FeedbackCategory = .playback
    @State private var selectedPrompts: Set<String> = []
    @State private var note: String = ""
    @State private var includeRunLog: Bool = true
    @State private var logSizeBytes: Int = 0
    @State private var isSubmitting = false
    @State private var submittedIssueNumber: Int?
    @State private var errorMessage: String?

    private let aboutInfo = AppAboutInfo()

    private let twoColumnGrid = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
    ]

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

    private var logSizeDescription: String {
        ByteCountFormatter.string(fromByteCount: Int64(max(0, logSizeBytes)), countStyle: .file)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let issueNumber = submittedIssueNumber {
                    submittedSuccessCard(issueNumber: issueNumber)
                } else {
                    categorySection
                    promptsSection
                    noteSection
                    diagnosticsSection
                    submitSection
                }
            }
            .frame(maxWidth: 544)
            .padding(.horizontal, 18)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.LikedMusic.groupedBackground(colorScheme).ignoresSafeArea())
        .navigationTitle("问题反馈")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            logSizeBytes = await GoCoRunLog.fileSizeBytes()
        }
    }

    // MARK: - Sections

    private var categorySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("问题类型")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            LazyVGrid(columns: twoColumnGrid, spacing: 10) {
                ForEach(FeedbackCategory.allCases) { item in
                    let isSelected = category == item
                    Button {
                        if category != item {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                category = item
                                selectedPrompts.removeAll()
                            }
                        }
                    } label: {
                        HStack(spacing: 10) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(item.accentTint.opacity(isSelected ? 0.22 : 0.14))
                                Image(systemName: item.systemImage)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(item.accentTint)
                            }
                            .frame(width: 32, height: 32)
                            .accessibilityHidden(true)

                            Text(item.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)

                            Spacer(minLength: 0)

                            if isSelected {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.subheadline)
                                    .foregroundStyle(Theme.accent)
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            isSelected
                                ? Theme.LikedMusic.selection(colorScheme)
                                : Theme.LikedMusic.surface(colorScheme),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(
                                    isSelected ? Theme.accent : Color.primary.opacity(0.06),
                                    lineWidth: isSelected ? 1.5 : 1
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
    }

    private var promptsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("常见现象")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("可选标签，支持多选")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(columns: twoColumnGrid, spacing: 8) {
                ForEach(category.quickPrompts, id: \.self) { prompt in
                    let isSelected = selectedPrompts.contains(prompt)
                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            if isSelected {
                                selectedPrompts.remove(prompt)
                            } else {
                                selectedPrompts.insert(prompt)
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .font(.caption2.weight(.bold))
                            }
                            Text(prompt)
                                .font(.caption.weight(isSelected ? .semibold : .medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .foregroundStyle(isSelected ? .white : .primary)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .padding(.horizontal, 10)
                        .background(
                            isSelected ? Theme.accent : Color.secondary.opacity(0.12),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
        .padding(16)
        .background(
            Theme.LikedMusic.surface(colorScheme),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
    }

    private var noteSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("问题描述")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(composedMessage.count)/\(FeedbackService.maxMessageLength)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(
                        composedMessage.count > FeedbackService.maxMessageLength
                            ? .red
                            : .secondary
                    )
            }

            TextField(
                "请描述遇到的问题、复现步骤或建议（必填）",
                text: $note,
                axis: .vertical
            )
            .lineLimit(4...8)
            .textFieldStyle(.plain)
            .padding(12)
            .background(
                Color.secondary.opacity(0.08),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
        }
        .padding(16)
        .background(
            Theme.LikedMusic.surface(colorScheme),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
    }

    private var diagnosticsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: $includeRunLog) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("附带脱敏运行日志")
                        .font(.subheadline.weight(.semibold))
                    Text("当前约 \(logSizeDescription) · 自动脱敏，仅提交至开发者私有仓库")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .tint(Theme.accent)

            Divider()

            HStack(spacing: 6) {
                Image(systemName: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("\(FeedbackPlatform.current.displayName) · 版本 \(aboutInfo.version)（构建 \(aboutInfo.build)）")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(
            Theme.LikedMusic.surface(colorScheme),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
    }

    private var submitSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let errorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(
                    Color.red.opacity(0.10),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
            }

            Button {
                Task { await submitFeedback() }
            } label: {
                HStack(spacing: 8) {
                    if isSubmitting {
                        ProgressView()
                            .tint(.white)
                        Text("正在提交…")
                    } else {
                        Text("提交反馈")
                            .fontWeight(.semibold)
                    }
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(
                    Theme.accent,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
                .opacity(canSubmit ? 1 : 0.45)
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit)
        }
    }

    private func submittedSuccessCard(issueNumber: Int) -> some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(Color.green.opacity(0.14))
                    .frame(width: 72, height: 72)
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(.green)
            }
            .padding(.top, 8)

            Text("反馈已收到")
                .font(.title3.weight(.bold))

            Text("已记录编号 #\(issueNumber)")
                .font(.subheadline.monospacedDigit().weight(.semibold))
                .foregroundStyle(.green)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.green.opacity(0.12), in: Capsule())

            Text("感谢反馈，我们会尽快查看并改进。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 12) {
                Button {
                    Platform.copyToPasteboard(string: "#\(issueNumber)")
                    ToastCenter.shared.show("已复制反馈编号：#\(issueNumber)")
                } label: {
                    Label("复制编号", systemImage: "doc.on.doc")
                        .frame(minHeight: 32)
                }
                .buttonStyle(.bordered)

                Button {
                    submittedIssueNumber = nil
                    selectedPrompts.removeAll()
                    note = ""
                    errorMessage = nil
                } label: {
                    Text("继续反馈")
                        .frame(minHeight: 32)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
            }
            .padding(.top, 4)
            .padding(.bottom, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(24)
        .background(
            Theme.LikedMusic.surface(colorScheme),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
    }

    @MainActor
    private func submitFeedback() async {
        guard canSubmit else { return }
        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }

        #if os(iOS)
        let extraContext: [String: String] = [
            "watchReachable": bridge.isReachable ? "yes" : "no",
            "cloudSyncEnabled": cloud.isEnabled ? "yes" : "no",
        ]
        #else
        let extraContext: [String: String] = [:]
        #endif

        do {
            let response = try await FeedbackService.shared.submit(
                category: category,
                message: composedMessage,
                includeRunLog: includeRunLog,
                extraContext: extraContext
            )
            submittedIssueNumber = response.issueNumber
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
