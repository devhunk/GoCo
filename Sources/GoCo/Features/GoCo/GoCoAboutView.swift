#if os(iOS)
import GoCoMusicKit
import SwiftUI

struct GoCoAboutView: View {
    @ObservedObject private var settings = SettingsManager.shared
    @ObservedObject private var updater = IOSUpdater.shared
    @State private var showsDisclaimer = false
    private let info = AppAboutInfo()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                identityCard
                updateControls
                informationCard
            }
            .frame(maxWidth: 544)
            .padding(.horizontal, 18)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity)
        }
        .background(GoCoShelfStyle.background.ignoresSafeArea())
        .foregroundStyle(GoCoShelfStyle.ink)
        .navigationTitle("关于 GoCo")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $updater.showSheet) {
            IOSUpdaterSheet()
        }
        .sheet(isPresented: $showsDisclaimer) {
            DisclaimerView()
        }
    }

    private var identityCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            AppIconImage(cornerRadius: 18)
                .frame(width: 68, height: 68)
                .tint(GoCoShelfStyle.background)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 5) {
                Text(info.name)
                    .font(.largeTitle.weight(.heavy))
                    .accessibilityAddTraits(.isHeader)
                Text("版本 \(info.version) · 构建 \(info.build)")
                    .font(.footnote.monospacedDigit())
            }
        }
        .foregroundStyle(GoCoShelfStyle.background)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(22)
        .background(GoCoShelfStyle.accent, in: RoundedRectangle(cornerRadius: 22))
        .textSelection(.enabled)
    }

    private var updateControls: some View {
        VStack(spacing: 0) {
            Button {
                updater.check(interactive: true)
            } label: {
                actionLabel("检查更新", symbol: "arrow.clockwise", trailing: "chevron.right")
            }
            .buttonStyle(.plain)

            Divider().padding(.horizontal, 16)

            Toggle("启动时自动检查更新", isOn: $settings.autoCheckUpdates)
                .tint(GoCoShelfStyle.accent)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
        }
        .background(GoCoShelfStyle.surface, in: RoundedRectangle(cornerRadius: 16))
    }

    private var informationCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 0) {
                LabeledContent("开发者", value: info.developer)
                    .padding(16)
                    .textSelection(.enabled)
                if let commit = info.commit {
                    Divider().padding(.horizontal, 16)
                    LabeledContent("提交", value: commit)
                        .padding(16)
                        .textSelection(.enabled)
                }

                externalLink("官网", symbol: "globe", url: info.websiteURL)
                externalLink("GitHub 仓库", symbol: "chevron.left.forwardslash.chevron.right", url: info.repositoryURL)
                externalLink("版本发布", symbol: "shippingbox", url: info.releasesURL)
                externalLink("问题反馈", symbol: "bubble.left", url: info.issuesURL)
                externalLink("交流群", symbol: "person.2", url: info.communityURL)

                Divider().padding(.horizontal, 16)
                NavigationLink {
                    OpenSourceLicensesView()
                } label: {
                    actionLabel("开源许可与致谢", symbol: "doc.text", trailing: "chevron.right")
                }
                .buttonStyle(.plain)

                Divider().padding(.horizontal, 16)
                Button {
                    showsDisclaimer = true
                } label: {
                    actionLabel("免责声明", symbol: "exclamationmark.shield", trailing: "chevron.right")
                }
                .buttonStyle(.plain)
            }
            .background(GoCoShelfStyle.surface, in: RoundedRectangle(cornerRadius: 16))

            Text("\(info.name) 以 GNU AGPL v3.0 开源。音乐内容由各音乐平台提供，版权归原权利人所有。")
                .font(.footnote)
                .foregroundStyle(GoCoShelfStyle.muted)
                .padding(.horizontal, 4)
        }
    }

    @ViewBuilder
    private func externalLink(_ title: LocalizedStringKey, symbol: String, url: URL?) -> some View {
        if let url {
            Divider().padding(.horizontal, 16)
            Link(destination: url) {
                actionLabel(title, symbol: symbol, trailing: "arrow.up.right")
            }
            .buttonStyle(.plain)
        }
    }

    private func actionLabel(_ title: LocalizedStringKey, symbol: String, trailing: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .frame(width: 22)
                .foregroundStyle(GoCoShelfStyle.accent)
                .accessibilityHidden(true)
            Text(title)
            Spacer(minLength: 8)
            Image(systemName: trailing)
                .font(.caption.weight(.semibold))
                .foregroundStyle(GoCoShelfStyle.muted)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}
#endif
