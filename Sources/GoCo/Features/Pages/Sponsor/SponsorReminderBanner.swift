#if os(iOS)
import GoCoMusicKit
import SwiftUI

enum SponsorStatusPresentation {
    static func label(for status: SponsorEntitlementStatus, daysRemaining: Int?, trialDays: Int, clockTampered: Bool) -> String {
        if clockTampered {
            return "离线宽限已到期"
        }
        switch status {
        case .free:
            return "免费版"
        case .trial:
            let days = max(1, daysRemaining ?? trialDays)
            return "\(days)天体验中"
        case .legacyGrace:
            return "老用户过渡中"
        case .active:
            return "赞助有效"
        case .offlineExpired:
            return "离线宽限已到期"
        case .expired:
            return "已到期"
        case .revoked:
            return "已吊销"
        }
    }

    static func color(for status: SponsorEntitlementStatus, clockTampered: Bool) -> Color {
        if clockTampered { return .orange }
        switch status {
        case .active:
            return Theme.accent
        case .trial, .legacyGrace:
            return .blue
        case .offlineExpired, .expired:
            return .orange
        case .revoked:
            return .red
        case .free:
            return .secondary
        }
    }

    static func symbol(for status: SponsorEntitlementStatus, clockTampered: Bool) -> String {
        if clockTampered { return "clock.badge.exclamationmark" }
        switch status {
        case .active:
            return "checkmark.seal.fill"
        case .trial, .legacyGrace:
            return "sparkles"
        case .offlineExpired:
            return "wifi.exclamationmark"
        case .expired:
            return "clock.badge.xmark"
        case .revoked:
            return "xmark.shield.fill"
        case .free:
            return "lock.shield"
        }
    }

    static func reasonTitle(for reason: SponsorGateReason) -> String {
        switch reason {
        case .plugins:
            return "在线插件功能需启用权益"
        case .iCloudSync:
            return "iCloud 云同步需启用权益"
        case .downloadedTrack:
            return "已下载的在线曲目已锁定"
        case .watchAccountSync:
            return "手表在线账户同步需启用权益"
        case .watchLocalTransfer:
            return "手表音乐传输需启用权益"
        }
    }

    static func reasonSubtitle(for reason: SponsorGateReason) -> String {
        switch reason {
        case .plugins:
            return "本地音乐导入与播放始终免费。启用权益后可使用在线插件、跨平台搜索与每日推荐。"
        case .iCloudSync:
            return "本地资料库管理始终免费。启用权益后可通过 iCloud 同步账户、歌单顺序与播放进度。"
        case .downloadedTrack:
            return "已下载文件已安全保留，不会被删除。本地导入音乐仍可免费播放，启用权益后即可继续播放。"
        case .watchAccountSync:
            return "本地音乐传输至 Apple Watch 仍可免费使用。同步在线账户与插件目录需启用权益。"
        case .watchLocalTransfer:
            return "当前云控策略暂需启用权益后传输歌曲。手表端已有曲目不会被删除。"
        }
    }

    static func formattedDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    static func formattedDay(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}

/// Compact inline reminder shown at the top of Settings when `reminderMessage != nil`.
struct SponsorReminderBanner: View {
    let message: String
    var isWarning: Bool = false

    private var tint: Color {
        isWarning ? .orange : Theme.accent
    }

    var body: some View {
        HStack(spacing: Theme.Spacing.control) {
            Image(systemName: isWarning ? "exclamationmark.triangle.fill" : "clock.badge.exclamationmark")
                .font(.body.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: Theme.Spacing.micro) {
                Text(message)
                    .font(Theme.Typography.secondary.weight(.medium))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("轻点查看权益状态与激活码")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
        }
        .padding(.vertical, Theme.Spacing.micro)
    }
}

/// Reusable locked-state card used in plugins, home, search, downloads, and Watch sync views.
/// Never triggers network payment flows or deletes existing user data.
struct SponsorLockedCard: View {
    let reason: SponsorGateReason
    var title: String? = nil
    var subtitle: String? = nil
    var compact: Bool = false
    var onUnlock: (() -> Void)? = nil

    @ObservedObject private var sponsor = SponsorEntitlementManager.shared
    @State private var isStartingTrial = false
    @State private var trialError: String?

    var body: some View {
        VStack(alignment: compact ? .leading : .center, spacing: Theme.Spacing.control) {
            if compact {
                HStack(alignment: .top, spacing: Theme.Spacing.control) {
                    iconBadge(size: 36, iconSize: 17)
                    VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                        Text(title ?? SponsorStatusPresentation.reasonTitle(for: reason))
                            .font(Theme.Typography.body.weight(.semibold))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(subtitle ?? SponsorStatusPresentation.reasonSubtitle(for: reason))
                            .font(Theme.Typography.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
            } else {
                iconBadge(size: 52, iconSize: 24)
                VStack(spacing: Theme.Spacing.small) {
                    Text(title ?? SponsorStatusPresentation.reasonTitle(for: reason))
                        .font(Theme.Typography.cardTitle)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)
                    Text(subtitle ?? SponsorStatusPresentation.reasonSubtitle(for: reason))
                        .font(Theme.Typography.secondary)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if sponsor.clockTampered {
                Label("检测到系统时间异常，请联网校准后在“赞助权益”中刷新。", systemImage: "clock.badge.exclamationmark")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let trialError, !trialError.isEmpty {
                Text(trialError)
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            actionButtons
        }
        .padding(compact ? Theme.Spacing.control : Theme.Spacing.component)
        .frame(maxWidth: .infinity, alignment: compact ? .leading : .center)
        .background(
            Color.secondary.opacity(0.08),
            in: RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous)
        )
    }

    private func iconBadge(size: CGFloat, iconSize: CGFloat) -> some View {
        Image(systemName: sponsor.clockTampered ? "clock.badge.exclamationmark" : "lock.shield.fill")
            .font(.system(size: iconSize, weight: .semibold))
            .foregroundStyle(sponsor.clockTampered ? Color.orange : Theme.accent)
            .frame(width: size, height: size)
            .background(
                (sponsor.clockTampered ? Color.orange : Theme.accent).opacity(0.14),
                in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            )
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var actionButtons: some View {
        let unlockAction = onUnlock ?? { sponsor.requestGateUI(reason) }
        if compact {
            HStack(spacing: Theme.Spacing.small) {
                Button("输入激活码", action: unlockAction)
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .controlSize(.small)
                if sponsor.canStartNewUserTrial {
                    trialButton(controlSize: .small, prominent: false)
                }
            }
        } else {
            VStack(spacing: Theme.Spacing.small) {
                if sponsor.canStartNewUserTrial {
                    trialButton(controlSize: .regular, prominent: true)
                    Button("输入激活码", action: unlockAction)
                        .buttonStyle(.bordered)
                        .tint(Theme.accent)
                } else {
                    Button("输入激活码", action: unlockAction)
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.accent)
                }
            }
            .frame(maxWidth: 260)
        }
    }

    private func trialButton(controlSize: ControlSize, prominent: Bool) -> some View {
        Group {
            if prominent {
                Button(action: startTrial) {
                    trialButtonLabel
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .controlSize(controlSize)
            } else {
                Button(action: startTrial) {
                    trialButtonLabel
                }
                .buttonStyle(.bordered)
                .tint(Theme.accent)
                .controlSize(controlSize)
            }
        }
        .disabled(isStartingTrial || sponsor.isRefreshing)
    }

    private var trialButtonLabel: some View {
        HStack(spacing: 6) {
            if isStartingTrial {
                ProgressView()
                    .controlSize(.small)
            }
            Text("开启 \(max(1, sponsor.config.newUserTrialDays)) 天免费体验")
                .lineLimit(1)
        }
    }

    private func startTrial() {
        guard !isStartingTrial else { return }
        AppHaptics.lightImpact()
        trialError = nil
        isStartingTrial = true
        Task {
            defer { isStartingTrial = false }
            do {
                try await sponsor.startNewUserTrial()
                AppHaptics.notification(.success)
                ToastCenter.shared.show("已开启 \(max(1, sponsor.config.newUserTrialDays)) 天免费体验")
            } catch {
                AppHaptics.notification(.error)
                trialError = error.localizedDescription
            }
        }
    }
}
#endif
