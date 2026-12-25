import GoCoMusicKit
import SwiftUI

struct GoCoFeedbackView: View {
    #if os(iOS)
    @ObservedObject private var bridge = WatchCompanionBridge.shared
    @ObservedObject private var cloud = CloudSyncEngine.shared
    #endif

    @State private var category: FeedbackCategory = .playback
    @State private var message: String = ""
    @State private var contact: String = ""
    @State private var includeRunLog: Bool = true
    @State private var logSizeBytes: Int = 0
    @State private var isSubmitting = false
    @State private var submittedIssueNumber: Int?
    @State private var errorMessage: String?

    private var trimmedMessage: String {
        message.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var logSizeDescription: String {
        ByteCountFormatter.string(fromByteCount: Int64(max(0, logSizeBytes)), countStyle: .file)
    }

    var body: some View {
        Form {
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
            }

            Section {
                TextField("请描述遇到的问题、复现步骤或建议", text: $message, axis: .vertical)
                    .lineLimit(4...8)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(category.quickPrompts, id: \.self) { prompt in
                            Button {
                                appendQuickPrompt(prompt)
                            } label: {
                                Text(prompt)
                                    .font(.caption)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(Color.secondary.opacity(0.14), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("问题描述")
            } footer: {
                Text("\(message.count)/\(FeedbackService.maxMessageLength)")
                    .monospacedDigit()
                    .foregroundStyle(
                        message.count > FeedbackService.maxMessageLength
                            ? .red
                            : .secondary
                    )
            }

            Section {
                TextField("微信 / QQ / 邮箱（选填）", text: $contact)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
            } header: {
                Text("联系方式（选填）")
            } footer: {
                Text("仅用于在需要进一步确认问题时联系你。")
            }

            Section {
                Toggle("附带运行日志", isOn: $includeRunLog)
                if includeRunLog {
                    LabeledContent("当前日志大小", value: logSizeDescription)
                }
            } header: {
                Text("诊断信息")
            } footer: {
                Text("提交时会自动附带设备型号、系统版本、App 版本与尾部脱敏运行日志，仅提交至开发者私有仓库。")
            }

            Section {
                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }

                Button {
                    Task { await submitFeedback() }
                } label: {
                    HStack(spacing: 8) {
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
                    .frame(minHeight: 28)
                }
                .disabled(trimmedMessage.isEmpty || isSubmitting || message.count > FeedbackService.maxMessageLength)
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .navigationTitle("问题反馈")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            logSizeBytes = await GoCoRunLog.fileSizeBytes()
        }
    }

    private func submittedSection(issueNumber: Int) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Label("反馈已提交（#\(issueNumber)）", systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.green)

                Text("感谢你的反馈，已记录反馈编号 #\(issueNumber)。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                HStack(spacing: 12) {
                    Button {
                        Platform.copyToPasteboard(string: "#\(issueNumber)")
                        ToastCenter.shared.show("已复制反馈编号：#\(issueNumber)")
                    } label: {
                        Label("复制编号", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.bordered)

                    Button("继续反馈") {
                        submittedIssueNumber = nil
                        errorMessage = nil
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(.vertical, 4)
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
