#if os(iOS)
import GoCoMusicKit
import SwiftUI

/// TestFlight-safe entitlement management page.
/// Contains no payment links, QR codes, or pricing information.
struct SponsorEntitlementView: View {
    var gateReason: SponsorGateReason? = nil
    var showsNavigationTitle: Bool = true

    @ObservedObject private var sponsor = SponsorEntitlementManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var activationCode = ""
    @State private var pendingReplaceCode: String?
    @State private var isRedeeming = false
    @State private var isStartingTrial = false
    @State private var unbindingDeviceID: String?
    @State private var pendingUnbindDevice: SponsorBoundDevice?
    @State private var actionError: String?
    @State private var actionSuccess: String?
    @State private var copiedSubscriberID = false
    @State private var copiedQQGroup = false
    @State private var subscriberCopyResetTask: Task<Void, Never>?
    @State private var qqCopyResetTask: Task<Void, Never>?

    private var statusText: String {
        SponsorStatusPresentation.label(
            for: sponsor.status,
            daysRemaining: sponsor.daysRemaining,
            trialDays: max(1, sponsor.config.newUserTrialDays),
            clockTampered: sponsor.clockTampered
        )
    }

    private var statusColor: Color {
        SponsorStatusPresentation.color(for: sponsor.status, clockTampered: sponsor.clockTampered)
    }

    private var statusSymbol: String {
        SponsorStatusPresentation.symbol(for: sponsor.status, clockTampered: sponsor.clockTampered)
    }

    private var isBusy: Bool {
        isRedeeming || isStartingTrial || sponsor.isRefreshing || unbindingDeviceID != nil
    }

    private var qqGroup: String {
        sponsor.config.communityQQGroup.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var shouldShowNotice: Bool {
        !sponsor.config.unlockNoticeTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !sponsor.config.unlockNoticeBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var deviceLimitDevices: [SponsorBoundDevice]? {
        guard let pending = sponsor.pendingDeviceLimitDevices, !pending.isEmpty else { return nil }
        return pending
    }

    var body: some View {
        Form {
            Group {
                if let gateReason {
                    gateReasonSection(gateReason)
                }

                if sponsor.clockTampered {
                    clockTamperedSection
                }

                if shouldShowNotice {
                    remoteNoticeSection
                }

                statusSection

                if sponsor.canStartNewUserTrial {
                    trialSection
                }

                activationCodeSection

                if let deviceLimitDevices {
                    deviceLimitSection(deviceLimitDevices)
                }

                if !sponsor.boundDevices.isEmpty && deviceLimitDevices == nil {
                    boundDevicesSection
                }

                if sponsor.config.showUnlockCommunityHint && !qqGroup.isEmpty {
                    communitySection
                }
            }
            .pageFormRows()
        }
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: sponsor.status)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: sponsor.clockTampered)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: sponsor.boundDevices.map(\.id))
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: deviceLimitDevices?.map(\.id))
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: actionError)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: actionSuccess)
        .pageFormStyle()
        .modifier(OptionalSponsorNavigationTitle(enabled: showsNavigationTitle))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .refreshable {
            await sponsor.refreshNow()
        }
        .confirmationDialog(
            "要解绑此设备吗？",
            isPresented: Binding(
                get: { pendingUnbindDevice != nil },
                set: { if !$0 { pendingUnbindDevice = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingUnbindDevice
        ) { device in
            Button(device.isCurrent ? "解绑当前设备" : "解绑", role: .destructive) {
                unbind(device)
            }
            Button("取消", role: .cancel) {}
        } message: { device in
            if device.isCurrent {
                Text("解绑后当前设备将释放名额，在线功能需重新验证激活码。")
            } else {
                Text("解绑“\(device.deviceName)”后，该设备将释放名额。")
            }
        }
        .onDisappear {
            subscriberCopyResetTask?.cancel()
            subscriberCopyResetTask = nil
            qqCopyResetTask?.cancel()
            qqCopyResetTask = nil
        }
    }

    // MARK: - Sections

    private func gateReasonSection(_ reason: SponsorGateReason) -> some View {
        Section {
            VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                HStack(spacing: Theme.Spacing.small) {
                    Image(systemName: sponsor.hasActiveEntitlement ? "checkmark.seal.fill" : "lock.shield.fill")
                        .foregroundStyle(sponsor.hasActiveEntitlement ? Theme.accent : .secondary)
                    Text(sponsor.hasActiveEntitlement ? "权益已启用" : SponsorStatusPresentation.reasonTitle(for: reason))
                        .font(Theme.Typography.body.weight(.semibold))
                }
                Text(sponsor.hasActiveEntitlement
                     ? "你可以返回继续使用对应功能。"
                     : SponsorStatusPresentation.reasonSubtitle(for: reason))
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, Theme.Spacing.micro)
        }
    }

    private var clockTamperedSection: some View {
        Section {
            HStack(alignment: .top, spacing: Theme.Spacing.control) {
                Image(systemName: "clock.badge.exclamationmark")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                    Text("系统时间异常")
                        .font(Theme.Typography.body.weight(.semibold))
                        .foregroundStyle(.orange)
                    Text("检测到设备时间早于上次验证记录。请检查“设置”>“通用”>“日期与时间”，联网校准后轻点下方“刷新状态”。")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, Theme.Spacing.micro)
        }
    }

    private var remoteNoticeSection: some View {
        let title = sponsor.config.unlockNoticeTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let bodyText = sponsor.config.unlockNoticeBody.trimmingCharacters(in: .whitespacesAndNewlines)
        return Section {
            VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                if !title.isEmpty {
                    Text(title)
                        .font(Theme.Typography.body.weight(.semibold))
                }
                if !bodyText.isEmpty {
                    Text(bodyText)
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, Theme.Spacing.micro)
        }
    }

    private var statusSection: some View {
        Section {
            HStack(spacing: Theme.Spacing.control) {
                Label {
                    Text("当前状态")
                } icon: {
                    Image(systemName: statusSymbol)
                        .foregroundStyle(statusColor)
                }
                Spacer(minLength: 8)
                Text(statusText)
                    .font(Theme.Typography.secondary.weight(.semibold))
                    .foregroundStyle(statusColor)
            }

            if let expiresAt = sponsor.expiresAt {
                LabeledContent("到期时间") {
                    Text(SponsorStatusPresentation.formattedDate(expiresAt))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            if let subscriberID = sponsor.subscriberID, !subscriberID.isEmpty {
                Button {
                    copySubscriberID(subscriberID)
                } label: {
                    HStack(spacing: Theme.Spacing.control) {
                        Label("订阅编号", systemImage: "person.text.rectangle")
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        if copiedSubscriberID {
                            Label("已拷贝", systemImage: "checkmark")
                                .font(Theme.Typography.secondary)
                                .foregroundStyle(.green)
                        } else {
                            HStack(spacing: 6) {
                                Text(subscriberID)
                                    .font(.system(.subheadline, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Image(systemName: "doc.on.doc")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("sponsor.subscriberID")
            }

            Button {
                AppHaptics.lightImpact()
                actionError = nil
                actionSuccess = nil
                Task {
                    await sponsor.refreshNow()
                    if let err = sponsor.lastError, !err.isEmpty {
                        actionError = err
                    } else {
                        actionSuccess = "状态已更新"
                    }
                }
            } label: {
                HStack(spacing: Theme.Spacing.small) {
                    Label(sponsor.isRefreshing ? "正在刷新状态…" : "刷新状态", systemImage: "arrow.clockwise")
                        .foregroundStyle(.primary)
                    Spacer()
                    if sponsor.isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                .contentShape(Rectangle())
            }
            .disabled(isBusy)
            .accessibilityIdentifier("sponsor.refresh")

            if let actionSuccess, !actionSuccess.isEmpty {
                Label(actionSuccess, systemImage: "checkmark.circle.fill")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.green)
            }

            if let error = actionError ?? (actionSuccess == nil ? sponsor.lastError : nil), !error.isEmpty {
                Text(error)
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("权益状态")
        } footer: {
            if sponsor.subscriberID != nil {
                Text("如需续期或核对权益记录，可将上方订阅编号反馈给开发者。")
            } else {
                Text("本地导入与播放始终免费，已安装插件与已下载文件不会被删除。")
            }
        }
    }

    private var trialSection: some View {
        let days = max(1, sponsor.config.newUserTrialDays)
        return Section {
            Button {
                startTrial()
            } label: {
                HStack {
                    Spacer()
                    if isStartingTrial {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text("开启 \(days) 天免费体验")
                        .font(Theme.Typography.body.weight(.semibold))
                    Spacer()
                }
                .foregroundStyle(Theme.accent)
            }
            .disabled(isBusy)
            .accessibilityIdentifier("sponsor.startTrial")
        } header: {
            Text("免费体验")
        } footer: {
            Text("每台设备或账户仅限领取一次，体验期间可使用全部在线与同步功能。")
        }
    }

    private var activationCodeSection: some View {
        Section {
            TextField("GOCO-XXXX-XXXX-XXXX", text: $activationCode)
                .font(.system(.body, design: .monospaced))
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit {
                    if !trimmedCode.isEmpty && !isBusy {
                        redeem(replaceDeviceID: nil)
                    }
                }
                .accessibilityIdentifier("sponsor.codeInput")

            Button {
                redeem(replaceDeviceID: nil)
            } label: {
                HStack {
                    Spacer()
                    if isRedeeming {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(isRedeeming ? "正在验证…" : "验证激活码")
                        .font(Theme.Typography.body.weight(.semibold))
                    Spacer()
                }
                .foregroundStyle(.white)
                .padding(.vertical, 6)
                .background(
                    (trimmedCode.isEmpty || isBusy) ? Color.secondary.opacity(0.35) : Theme.accent,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.standard, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .disabled(trimmedCode.isEmpty || isBusy)
            .accessibilityIdentifier("sponsor.redeemButton")
        } header: {
            Text("输入激活码")
        } footer: {
            Text("输入激活码后可在本机解锁赞助权益，同一激活码支持多设备管理与自助解绑。")
        }
    }

    private func deviceLimitSection(_ devices: [SponsorBoundDevice]) -> some View {
        Section {
            Text("已达到设备数量上限（最多 \(sponsor.maxDevices) 台）。请选择一台旧设备进行替换并继续激活。")
                .font(Theme.Typography.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)

            ForEach(devices) { device in
                HStack(alignment: .center, spacing: Theme.Spacing.control) {
                    VStack(alignment: .leading, spacing: Theme.Spacing.micro) {
                        HStack(spacing: 6) {
                            Text(device.deviceName.isEmpty ? "未命名设备" : device.deviceName)
                                .font(Theme.Typography.body.weight(.medium))
                                .lineLimit(1)
                            if device.isCurrent {
                                currentDeviceBadge
                            }
                        }
                        Text(deviceSubtitle(device))
                            .font(Theme.Typography.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Button("替换") {
                        replaceDeviceAndContinue(device.deviceID)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .controlSize(.small)
                    .disabled(isBusy)
                }
                .padding(.vertical, Theme.Spacing.micro)
            }
        } header: {
            Text("选择要替换的设备")
        }
    }

    private var boundDevicesSection: some View {
        Section {
            ForEach(sponsor.boundDevices) { device in
                HStack(alignment: .center, spacing: Theme.Spacing.control) {
                    VStack(alignment: .leading, spacing: Theme.Spacing.micro) {
                        HStack(spacing: 6) {
                            Text(device.deviceName.isEmpty ? "未命名设备" : device.deviceName)
                                .font(Theme.Typography.body.weight(.medium))
                                .lineLimit(1)
                            if device.isCurrent {
                                currentDeviceBadge
                            }
                        }
                        Text(deviceSubtitle(device))
                            .font(Theme.Typography.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text("最近活跃：\(SponsorStatusPresentation.formattedDay(device.lastSeenAt))")
                            .font(Theme.Typography.caption)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 8)
                    if unbindingDeviceID == device.deviceID {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Button("解绑", role: .destructive) {
                            pendingUnbindDevice = device
                        }
                        .buttonStyle(.borderless)
                        .font(Theme.Typography.secondary)
                        .disabled(isBusy)
                    }
                }
                .padding(.vertical, Theme.Spacing.micro)
            }
        } header: {
            Text("已绑定设备（\(sponsor.boundDevices.count)/\(sponsor.maxDevices)）")
        } footer: {
            Text("更换设备时可在此自助解绑旧设备以释放名额。")
        }
    }

    private var communitySection: some View {
        Section {
            Button {
                copyQQGroup(qqGroup)
            } label: {
                HStack(spacing: Theme.Spacing.control) {
                    Label("QQ 交流群", systemImage: "bubble.left.and.bubble.right")
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    if copiedQQGroup {
                        Label("已拷贝", systemImage: "checkmark")
                            .font(Theme.Typography.secondary)
                            .foregroundStyle(.green)
                    } else {
                        HStack(spacing: 6) {
                            Text(qqGroup)
                                .font(.system(.subheadline, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Image(systemName: "doc.on.doc")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("sponsor.qqGroup")
        } header: {
            Text("社区与反馈")
        } footer: {
            Text("激活或使用过程中如有疑问，可在交流群联系开发者反馈。")
        }
    }

    private var currentDeviceBadge: some View {
        Text("本机")
            .font(Theme.Typography.badge)
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Theme.accent.opacity(0.14), in: Capsule())
    }

    private var trimmedCode: String {
        activationCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    private func deviceSubtitle(_ device: SponsorBoundDevice) -> String {
        [device.osVersion, device.appVersion]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    // MARK: - Actions

    private func redeem(replaceDeviceID: String?) {
        let code = (replaceDeviceID != nil ? (pendingReplaceCode ?? trimmedCode) : trimmedCode)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        guard !code.isEmpty, !isBusy else { return }
        AppHaptics.lightImpact()
        actionError = nil
        actionSuccess = nil
        isRedeeming = true
        Task {
            defer { isRedeeming = false }
            do {
                try await sponsor.redeem(code: code, replaceDeviceID: replaceDeviceID)
                pendingReplaceCode = nil
                activationCode = ""
                actionSuccess = "权益已激活"
                AppHaptics.notification(.success)
                ToastCenter.shared.show("赞助权益已激活")
            } catch SponsorAPIError.deviceLimitReached(_, _, let message) {
                pendingReplaceCode = code
                actionError = message.isEmpty ? "已达到设备数量上限，请选择一台旧设备替换" : message
                AppHaptics.notification(.warning)
            } catch {
                actionError = error.localizedDescription
                AppHaptics.notification(.error)
            }
        }
    }

    private func replaceDeviceAndContinue(_ deviceID: String) {
        if let code = pendingReplaceCode, !code.isEmpty {
            redeem(replaceDeviceID: deviceID)
            return
        }
        guard !isBusy else { return }
        AppHaptics.lightImpact()
        actionError = nil
        actionSuccess = nil
        Task {
            await sponsor.refreshNow(replaceDeviceID: deviceID)
            if let err = sponsor.lastError, !err.isEmpty {
                actionError = err
                AppHaptics.notification(.error)
            } else {
                actionSuccess = "已替换设备并刷新状态"
                AppHaptics.notification(.success)
            }
        }
    }

    private func startTrial() {
        guard !isBusy else { return }
        AppHaptics.lightImpact()
        actionError = nil
        actionSuccess = nil
        isStartingTrial = true
        Task {
            defer { isStartingTrial = false }
            do {
                try await sponsor.startNewUserTrial()
                actionSuccess = "已开启 \(max(1, sponsor.config.newUserTrialDays)) 天免费体验"
                AppHaptics.notification(.success)
                ToastCenter.shared.show(actionSuccess ?? "已开启免费体验")
            } catch {
                actionError = error.localizedDescription
                AppHaptics.notification(.error)
            }
        }
    }

    private func unbind(_ device: SponsorBoundDevice) {
        guard !isBusy else { return }
        AppHaptics.lightImpact()
        actionError = nil
        actionSuccess = nil
        unbindingDeviceID = device.deviceID
        Task {
            defer { unbindingDeviceID = nil }
            do {
                try await sponsor.unbindDevice(device.deviceID)
                actionSuccess = "已解绑设备"
                AppHaptics.notification(.success)
            } catch {
                actionError = error.localizedDescription
                AppHaptics.notification(.error)
            }
        }
    }

    private func copySubscriberID(_ value: String) {
        Platform.copyToPasteboard(string: value)
        AppHaptics.selection()
        ToastCenter.shared.show("已拷贝订阅编号")
        subscriberCopyResetTask?.cancel()
        withAnimation(reduceMotion ? AppAnimation.quick : AppAnimation.standard) {
            copiedSubscriberID = true
        }
        subscriberCopyResetTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? AppAnimation.quick : AppAnimation.standard) {
                copiedSubscriberID = false
            }
            subscriberCopyResetTask = nil
        }
    }

    private func copyQQGroup(_ value: String) {
        Platform.copyToPasteboard(string: value)
        AppHaptics.selection()
        ToastCenter.shared.show("已拷贝 QQ 交流群号")
        qqCopyResetTask?.cancel()
        withAnimation(reduceMotion ? AppAnimation.quick : AppAnimation.standard) {
            copiedQQGroup = true
        }
        qqCopyResetTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? AppAnimation.quick : AppAnimation.standard) {
                copiedQQGroup = false
            }
            qqCopyResetTask = nil
        }
    }
}

private struct OptionalSponsorNavigationTitle: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.navigationTitle("赞助权益")
        } else {
            content
        }
    }
}
#endif
