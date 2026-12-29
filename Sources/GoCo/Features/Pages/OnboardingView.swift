#if os(iOS)
import SwiftUI

/// First-launch guide in one sheet: the disclaimer, then platform sign-in.
/// `steps` holds only what this user still needs (see `FirstLaunchOnboarding`).
struct OnboardingView: View {
    enum Step: Hashable { case disclaimer, signIn }

    var steps: [Step] = [.disclaimer, .signIn]
    /// Called when the disclaimer is accepted, before moving on.
    var onAcceptDisclaimer: () -> Void = {}
    /// Quits the app on first launch.
    var onDeclineDisclaimer: (() -> Void)? = nil
    var onFinish: () -> Void

    @ObservedObject private var account = AccountStore.shared
    @ObservedObject private var manager = MusicAccountManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isSavingLogin = false
    @State private var index = 0

    private var current: Step { steps.indices.contains(index) ? steps[index] : .signIn }

    private var stepTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .asymmetric(insertion: .move(edge: .trailing), removal: .move(edge: .leading)).combined(with: .opacity)
    }

    var body: some View {
        VStack(spacing: 0) {
            if steps.count > 1 {
                HStack(spacing: 6) {
                    ForEach(steps.indices, id: \.self) { i in
                        Capsule()
                            .fill(i == index ? Theme.accent : Color.secondary.opacity(0.3))
                            .frame(width: i == index ? 18 : 6, height: 6)
                    }
                }
                .padding(.top, 14)
                .animation(reduceMotion ? nil : .spring(duration: 0.3), value: index)
                .accessibilityElement()
                .accessibilityLabel("第 \(index + 1) 步，共 \(steps.count) 步")
            }
            ZStack {
                switch current {
                case .disclaimer:
                    DisclaimerView(onAgree: {
                        guard current == .disclaimer else { return }
                        onAcceptDisclaimer()
                        advance(from: .disclaimer)
                    }, onDecline: onDeclineDisclaimer)
                    .allowsHitTesting(current == .disclaimer)
                    .zIndex(current == .disclaimer ? 1 : 0)
                    .transition(stepTransition)
                case .signIn:
                    signInPage
                        .allowsHitTesting(current == .signIn)
                        .zIndex(current == .signIn ? 1 : 0)
                        .transition(stepTransition)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
        #if os(macOS)
        .frame(width: 480, height: 640)
        #endif
        .interactiveDismissDisabled()
        // Signing in activates the new account; the guide is done.
        .onChange(of: account.isLoggedIn) { loggedIn in
            guard loggedIn, current == .signIn else { return }
            onFinish()
        }
    }

    private func advance(from expected: Step) {
        guard current == expected else { return }
        if index + 1 < steps.count {
            withAnimation(reduceMotion ? nil : .spring(duration: 0.4)) { index += 1 }
        } else {
            onFinish()
        }
    }

    /// The same platform switcher and QR as the login sheet, inline under the welcome.
    private var signInPage: some View {
        ScrollView {
            VStack(spacing: 0) {
                appIcon
                    .resizable()
                    .scaledToFit()
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
                    .accessibilityHidden(true)
                Text("欢迎使用 \(GoCoIdentity.displayName)")
                    .font(.system(size: 26, weight: .bold))
                    .padding(.top, 14)
                Text("登录音乐平台账号，同步歌单、每日推荐和会员音质。之后可在设置中添加更多账号并随时切换。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
                    .padding(.horizontal, 8)

                // Adds the scanned account; signing in flips isLoggedIn, which finishes the guide.
                if let first = MusicProvider.allCases.first(where: { $0.supports(.login) }) {
                    PlatformLoginPanel(initialProvider: first, addsAccount: true,
                                       isBusy: $isSavingLogin, onDone: onFinish)
                        .frame(maxWidth: 340)
                        .padding(.top, 20)
                        .disabled(manager.isSwitching)
                }

                Button("稍后再说", action: onFinish)
                    .buttonStyle(.plain)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 20)
                    .disabled(isSavingLogin)
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .frame(maxWidth: 440)
            .frame(maxWidth: .infinity)
        }
    }

    private var appIcon: Image {
        #if os(macOS)
        Image(nsImage: NSApplication.shared.applicationIconImage)
        #else
        if let image = UIImage(named: "GoCoLogo") {
            Image(uiImage: image)
        } else {
            Image(systemName: "opticaldisc.fill")
        }
        #endif
    }
}

/// Presents the first-launch guide: the disclaimer until its current version is
/// accepted (every user), and the sign-in step only for users without any account.
struct FirstLaunchOnboarding: ViewModifier {
    // Shared instance: on iOS this modifier sits outside the window's environmentObject injection.
    @ObservedObject private var account = AccountStore.shared
    @AppStorage("onboarding.completed") private var completed = false
    @AppStorage(Disclaimer.acceptedVersionKey) private var acceptedDisclaimer = 0
    @State private var steps: [OnboardingView.Step] = []
    @State private var isPresented = false

    func body(content: Content) -> some View {
        content
            .task {
                guard !GoCoPaths.isOfflineUITest else { return }
                // Existing users (saved accounts or an active session) skip the sign-in step.
                if !completed, account.hasAuthCookie || !MusicAccountManager.shared.accounts.isEmpty {
                    completed = true
                }
                var pending: [OnboardingView.Step] = []
                if acceptedDisclaimer < Disclaimer.version { pending.append(.disclaimer) }
                if !completed && MusicProvider.allCases.contains(where: { $0.supports(.login) }) {
                    pending.append(.signIn)
                }
                steps = pending
                isPresented = !pending.isEmpty
            }
            .sheet(isPresented: $isPresented) {
                OnboardingView(steps: steps,
                               onAcceptDisclaimer: { acceptedDisclaimer = Disclaimer.version },
                               onDeclineDisclaimer: declineHandler,
                               onFinish: { completed = true; isPresented = false })
                    .environmentObject(account)
            }
    }

    /// Declining quits. iOS has no public quit API: return to the Home Screen
    /// first (the system suspend animation), then exit. The disclaimer stays
    /// unaccepted, so it is shown again on next launch.
    private var declineHandler: (() -> Void)? {
        #if os(macOS)
        return { NSApplication.shared.terminate(nil) }
        #else
        return {
            UIApplication.shared.perform(#selector(NSXPCConnection.suspend))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { exit(0) }
        }
        #endif
    }
}
#endif
