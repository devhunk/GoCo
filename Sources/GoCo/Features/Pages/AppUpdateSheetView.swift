#if os(iOS)
import GoCoMusicKit
import SwiftUI

struct AppUpdateSheetView: View {
    let release: AppReleaseInfo
    let currentVersion: String
    let distributionChannel: String
    var onPostpone: () -> Void
    var onSkip: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var didTrackShown = false

    private var actionLinks: [AppUpdateActionLink] {
        release.orderedActionLinks(preferredDistributionChannel: distributionChannel)
    }

    private var notesText: String {
        let trimmed = release.notes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? String(localized: "包含功能改进与问题修复。") : trimmed
    }

    private var formattedPublishedDate: String? {
        guard let publishedAt = release.publishedAt else { return nil }
        return publishedAt.formatted(date: .abbreviated, time: .omitted)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: Theme.Spacing.largeSection) {
                        header
                        notesCard
                    }
                    .padding(.horizontal, Theme.Spacing.page)
                    .padding(.vertical, Theme.Spacing.largeSection)
                    .frame(maxWidth: .infinity)
                }

                Divider()

                actionFooter
                    .padding(.horizontal, Theme.Spacing.page)
                    .padding(.top, 14)
                    .padding(.bottom, 16)
            }
            .navigationTitle("发现新版本")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        trackUpdatePrompt(action: "postponed", channel: distributionChannel)
                        onPostpone()
                        dismiss()
                    }
                }
            }
        }
        .onAppear {
            guard !didTrackShown else { return }
            didTrackShown = true
            trackUpdatePrompt(action: "shown", channel: distributionChannel)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("update.sheet")
    }

    private var header: some View {
        VStack(spacing: 10) {
            AppIconImage(cornerRadius: 16)
                .frame(width: 68, height: 68)
                .accessibilityHidden(true)

            Text("发现新版本")
                .font(.title3.weight(.bold))

            Text("v\(currentVersion) → v\(release.version)")
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(Theme.accent)

            if let dateText = formattedPublishedDate {
                Text("发布于 \(dateText)")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var notesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title = release.title?.trimmingCharacters(in: .whitespacesAndNewlines),
               !title.isEmpty,
               title != release.tagName {
                Text(verbatim: title)
                    .font(.subheadline.weight(.semibold))
            } else {
                Text("更新内容")
                    .font(.subheadline.weight(.semibold))
            }

            renderedNotes
                .font(Theme.Typography.secondary)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .transition(.opacity)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
        )
        .animation(reduceMotion ? nil : AppAnimation.standard, value: notesText)
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
        )
    }

    @ViewBuilder
    private var renderedNotes: some View {
        if let attributed = try? AttributedString(
            markdown: notesText,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        ) {
            Text(attributed)
        } else {
            Text(verbatim: notesText)
        }
    }

    private var actionFooter: some View {
        VStack(spacing: 10) {
            // Action buttons follow the release's available channels.
            if actionLinks.isEmpty {
                Text("请前往 TestFlight 更新至最新版本")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.bottom, 2)

                Button {
                    trackUpdatePrompt(action: "clicked_update", channel: "testflight")
                    openURL(AppReleaseInfo.testFlightAppURL) { accepted in
                        if !accepted {
                            ToastCenter.shared.show(String(localized: "请手动打开 TestFlight 更新 GoCo"))
                        }
                    }
                } label: {
                    Label("打开 TestFlight", systemImage: "airplane")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .accessibilityIdentifier("update.primaryButton")
            } else {
                ForEach(Array(actionLinks.enumerated()), id: \.element.id) { index, link in
                    if index == 0 {
                        Button {
                            trackUpdatePrompt(action: "clicked_update", channel: Self.telemetryChannel(for: link.channel))
                            openURL(link.url)
                        } label: {
                            Label(link.buttonTitle, systemImage: link.systemImage)
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.accent)
                        .accessibilityIdentifier("update.primaryButton")
                    } else {
                        Button {
                            trackUpdatePrompt(action: "clicked_update", channel: Self.telemetryChannel(for: link.channel))
                            openURL(link.url)
                        } label: {
                            Label(link.buttonTitle, systemImage: link.systemImage)
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }

            HStack(spacing: 20) {
                Button("稍后提醒") {
                    trackUpdatePrompt(action: "postponed", channel: distributionChannel)
                    onPostpone()
                    dismiss()
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("update.postponeButton")

                Button("跳过此版本") {
                    onSkip()
                    dismiss()
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("update.skipButton")
            }
            .padding(.top, 2)
        }
        .animation(reduceMotion ? nil : AppAnimation.standard, value: actionLinks.map(\.id))
    }

    private func trackUpdatePrompt(action: String, channel: String) {
        TelemetryManager.shared.track(.updatePrompt, properties: [
            "action": .string(action),
            "target_version": .string(release.version),
            "update_channel": .string(Self.normalizedTelemetryChannel(channel)),
        ])
    }

    private static func normalizedTelemetryChannel(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "appstore", "app_store": return "appstore"
        case "testflight": return "testflight"
        default: return "none"
        }
    }

    private static func telemetryChannel(for channel: AppUpdateChannel) -> String {
        switch channel {
        case .appStore: return "appstore"
        case .testFlight: return "testflight"
        }
    }
}
#endif
