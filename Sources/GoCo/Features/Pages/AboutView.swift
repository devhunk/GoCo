#if os(iOS)
import SwiftUI

/// Product information, updates, project links and notices, shown inline in
/// Settings. `licensesRoute` is pushed on the hosting stack, which differs per
/// platform; the disclaimer sheet is hosted on the Form by the caller.
struct AboutSections<LicensesRoute: Hashable>: View {
    let licensesRoute: LicensesRoute
    @Binding var showsGuide: Bool
    @Binding var showsDisclaimer: Bool
    @Binding var showsSponsor: Bool
    @Binding var manualUpdateRelease: AppReleaseInfo?
    @ObservedObject private var updateManager = AppUpdateManager.shared
    @State private var copiedQQGroup = false
    @State private var manualCheckMessage: String?
    private let info = AppAboutInfo()

    var body: some View {
        Section {
            AboutHeader(info: info)

            Group {
                LabeledContent { Text(info.version) } label: { Label("版本", systemImage: "number") }
                LabeledContent { Text(info.build) } label: { Label("构建号", systemImage: "hammer") }
                if let commit = info.commit {
                    LabeledContent { Text(commit) } label: { Label("提交", systemImage: "arrow.triangle.branch") }
                }
                LabeledContent { Text(info.developer) } label: { Label("开发者", systemImage: "person") }
            }
            .textSelection(.enabled)

            Button {
                manualCheckMessage = nil
                Task {
                    let outcome = await updateManager.checkManually()
                    switch outcome {
                    case .updateAvailable(let release):
                        manualCheckMessage = nil
                        manualUpdateRelease = release
                    case .upToDate:
                        manualCheckMessage = String(localized: "当前已是最新版本（\(info.version)）")
                    case .failed(let message):
                        manualCheckMessage = message
                    }
                }
            } label: {
                HStack(spacing: 12) {
                    Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    if updateManager.isChecking {
                        ProgressView()
                            .controlSize(.small)
                    } else if let update = updateManager.availableUpdate {
                        Text("新版本 \(update.version)")
                            .font(.subheadline)
                            .foregroundStyle(Theme.accent)
                            .monospacedDigit()
                        DisclosureChevron()
                    } else {
                        DisclosureChevron()
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(updateManager.isChecking)
            .accessibilityIdentifier("about.checkUpdates")

            if updateManager.isChecking {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在检查更新…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("about.updateStatus")
            } else if let manualCheckMessage {
                Text(manualCheckMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("about.updateStatus")
            }

            if let url = info.repositoryURL {
                AboutLinkRow(title: "开源仓库", systemImage: "chevron.left.forwardslash.chevron.right",
                             detail: info.repository, url: url)
            }

            Button {
                Platform.copyToPasteboard(string: info.qqGroup)
                ToastCenter.shared.show(String(localized: "已拷贝 QQ 群号：\(info.qqGroup)"))
                withAnimation { copiedQQGroup = true }
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.5))
                    withAnimation { copiedQQGroup = false }
                }
            } label: {
                HStack(spacing: 12) {
                    Label("QQ 交流群", systemImage: "bubble.left.and.bubble.right")
                    Spacer(minLength: 8)
                    if copiedQQGroup {
                        Label("已拷贝", systemImage: "checkmark")
                            .font(.subheadline)
                            .foregroundStyle(.green)
                    } else {
                        Text(info.qqGroup)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Image(systemName: "doc.on.doc")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("about.qqGroup")

            NavigationLink(value: licensesRoute) {
                HStack {
                    Label("开源协议", systemImage: "doc.text")
                    Spacer(minLength: 8)
                    Text("GNU AGPL v3.0")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .pageFormNavigationRow()
            .accessibilityIdentifier("about.license")

            Button {
                showsSponsor = true
            } label: {
                HStack {
                    Label {
                        Text("赞助支持")
                            .foregroundStyle(.primary)
                    } icon: {
                        Image(systemName: "heart.fill")
                            .foregroundStyle(.pink)
                    }
                    Spacer(minLength: 8)
                    DisclosureChevron()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("about.sponsor")

            Button {
                showsGuide = true
            } label: {
                Label("使用指南", systemImage: "sparkles.rectangle.stack")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("about.guide")

            Button {
                showsDisclaimer = true
            } label: {
                Label("免责声明", systemImage: "exclamationmark.shield")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } header: {
            Text("关于")
        } footer: {
            VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                Text("\(info.name) 以 GNU AGPL v3.0 开源，使用并参考了多个开源项目。")
                Text("\(info.name) 是非官方的第三方客户端，与各音乐平台无关。音乐内容与数据均来自当前选择的音乐平台，版权归原权利人所有。")
            }
        }
    }
}

struct SponsorView: View {
    private enum SponsorChannel: String, CaseIterable, Identifiable {
        case wechat
        case alipay

        var id: String { rawValue }

        var label: String {
            switch self {
            case .wechat: String(localized: "微信赞赏")
            case .alipay: String(localized: "支付宝")
            }
        }

        var assetName: String {
            switch self {
            case .wechat: "SponsorWeChat"
            case .alipay: "SponsorAlipay"
            }
        }

        var tip: String {
            switch self {
            case .wechat: String(localized: "存储图片，或在微信中扫描赞赏码。")
            case .alipay: String(localized: "存储图片，或在支付宝中扫描赞赏码。")
            }
        }

        var shareTitle: String {
            switch self {
            case .wechat: String(localized: "GoCo 微信赞赏码")
            case .alipay: String(localized: "GoCo 支付宝收款码")
            }
        }
    }

    @State private var channel: SponsorChannel = .wechat
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Theme.Spacing.largeSection) {
                    Picker("赞赏方式", selection: $channel) {
                        ForEach(SponsorChannel.allCases) { item in
                            Text(item.label).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 280)

                    Image(channel.assetName)
                        .resizable()
                        .scaledToFit()
                        .padding(16)
                        .frame(maxWidth: 280)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                        )
                        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)

                    VStack(spacing: Theme.Spacing.tight) {
                        Text(channel.tip)
                            .font(Theme.Typography.secondary)
                            .foregroundStyle(.secondary)
                        Text("感谢支持 GoCo 的持续开发与维护。")
                            .font(Theme.Typography.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .multilineTextAlignment(.center)

                    #if os(iOS)
                    if let uiImage = UIImage(named: channel.assetName) {
                        let shareImage = Image(uiImage: uiImage)
                        ShareLink(item: shareImage, preview: SharePreview(channel.shareTitle, image: shareImage)) {
                            Label("存储或共享赞赏码", systemImage: "square.and.arrow.up")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.accent)
                        .frame(maxWidth: 280)
                    }
                    #endif
                }
                .padding(.horizontal, Theme.Spacing.page)
                .padding(.vertical, Theme.Spacing.largeSection)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("赞助支持")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

private struct AboutHeader: View {
    let info: AppAboutInfo

    var body: some View {
        VStack(spacing: 10) {
            AppIconImage()
                .frame(width: 72, height: 72)
                .accessibilityHidden(true)
            Text(info.name)
                .font(.title2.bold())
            Text("多平台音乐客户端")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}

/// Also the sidebar's identity mark.
struct AppIconImage: View {
    var cornerRadius: CGFloat = 16

    var body: some View {
        #if os(macOS)
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .scaledToFit()
        #else
        if let icon = Self.primaryIcon {
            Image(uiImage: icon)
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            Image(systemName: "music.note")
                .font(.system(size: 40, weight: .semibold))
                .foregroundStyle(.tint)
        }
        #endif
    }

    #if os(iOS)
    private static let primaryIcon: UIImage? = {
        for key in ["CFBundleIcons", "CFBundleIcons~ipad"] {
            guard let icons = Bundle.main.object(forInfoDictionaryKey: key) as? [String: Any],
                  let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
                  let name = (primary["CFBundleIconFiles"] as? [String])?.last,
                  let image = UIImage(named: name) else { continue }
            return image
        }
        return nil
    }()
    #endif
}

private struct AboutLinkRow: View {
    let title: LocalizedStringKey
    let systemImage: String
    let detail: String?
    let url: URL

    var body: some View {
        Link(destination: url) {
            HStack(spacing: 12) {
                Label(title, systemImage: systemImage)
                Spacer(minLength: 8)
                if let detail {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Image(systemName: "arrow.up.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text(url.absoluteString))
    }
}

/// GoCo's own licenses plus the acknowledgement index from ThirdPartyNotices.
struct OpenSourceLicensesView: View {
    private let info = AppAboutInfo()
    private let groups = BundledLegalDocument.thirdPartyNotices.text.map(ThirdPartyNotices.parse) ?? []
    @State private var document: BundledLegalDocument?
    @Environment(\.openURL) private var openURL

    var body: some View {
        Form {
            Group {
                Section {
                    documentRow(.license, title: LocalizedStringKey(GoCoIdentity.displayName), license: "GNU AGPL v3.0")
                    documentRow(.copying, title: "GNU GPL v3.0", license: "LGPL 引用的通用条款")
                    documentRow(.thirdPartyNotices, title: "第三方声明", license: "完整的引用说明与修改记录")
                } header: {
                    Text("许可证")
                }

                ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                    Section(LocalizedStringKey(group.title)) {
                        ForEach(Array(group.entries.enumerated()), id: \.offset) { _, entry in
                            ProjectRow(entry: entry)
                        }
                    }
                }

                if groups.isEmpty, let url = info.fileURL("ThirdPartyNotices/README.md") {
                    Section("致谢") {
                        AboutLinkRow(title: "在 GitHub 查看第三方声明", systemImage: "doc.text.magnifyingglass", detail: nil, url: url)
                    }
                }

                Section {
                    Text("感谢以上开源项目及其作者。各项目的许可证以其仓库中的文本为准。")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .pageFormRows()
        }
        .pageFormStyle()
        .nativeTabBarScrolling()
        .navigationTitle("开源许可与致谢")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .sheet(item: $document) { LegalDocumentSheet(document: $0) }
    }

    private func documentRow(_ doc: BundledLegalDocument, title: LocalizedStringKey, license: LocalizedStringKey) -> some View {
        Button {
            if doc.bundleURL != nil {
                document = doc
            } else if let url = info.fileURL(doc.rawValue) {
                openURL(url)
            }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                    Text(license)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct ProjectRow: View {
    let entry: ThirdPartyNoticeEntry

    var body: some View {
        if let url = entry.url {
            Link(destination: url) { content(showsArrow: true) }
                .buttonStyle(.plain)
        } else {
            content(showsArrow: false)
        }
    }

    private func content(showsArrow: Bool) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: entry.name)
                if let license = entry.license {
                    Text(LocalizedStringKey(license))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if showsArrow {
                Image(systemName: "arrow.up.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
    }
}

private struct LegalDocumentSheet: View {
    let document: BundledLegalDocument
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(verbatim: document.text ?? "")
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle(Text(verbatim: document.rawValue))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 520)
        #endif
    }
}
#endif
