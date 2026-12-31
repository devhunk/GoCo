import CoreImage.CIFilterBuiltins
import SwiftUI

struct NeteaseLoginSheet: View {
    /// Adds the scanned account to the list instead of signing in on the shared session.
    var addsAccount = false
    /// Reported to the switcher so it holds still while the account is saved.
    @Binding var isBusy: Bool
    /// Called once the account is saved; nil dismisses the presenting sheet.
    var onDone: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Phase: Hashable {
        case loading
        case waiting          // 801
        case scanned(String)  // 802, nickname
        case expired          // 800
        case success
        case failed(String)
    }

    private enum Method: String, CaseIterable, Identifiable {
        case qr
        case sms

        var id: String { rawValue }

        var title: String {
            switch self {
            case .qr: return String(localized: "扫码")
            case .sms: return String(localized: "短信验证码")
            }
        }
    }

    private enum SMSActivity: Equatable {
        case sendingCode
        case signingIn
    }

    private enum Field: Hashable {
        case phone
        case code
    }

    @State private var method: Method = .qr
    @State private var phase: Phase = .loading
    @State private var qrImage: PlatformImage?
    @State private var unikey: String?
    @State private var pollTask: Task<Void, Never>?
    @State private var phone = ""
    @State private var smsCode = ""
    @State private var smsMessage: String?
    @State private var codeSent = false
    @State private var resendDate: Date?
    @State private var smsActivity: SMSActivity?
    @State private var smsCompleted = false
    @State private var smsTask: Task<Void, Never>?
    @FocusState private var focus: Field?
    /// Holds the new account's cookies while adding, so the active session is never touched.
    @State private var isolatedClient = NeteaseClient(configuration: .ephemeral, persistsCookies: false)

    @EnvironmentObject private var account: AccountStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: Theme.Spacing.component) {
            Picker("登录方式", selection: $method) {
                ForEach(Method.allCases) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal)
            .disabled(isBusy || smsActivity == .signingIn)
            .accessibilityIdentifier("neteaseLoginMethod")

            Group {
                if method == .qr {
                    qrSection
                        .transition(.opacity)
                } else {
                    smsSection
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: method)
        }
        .onChange(of: phase) { _ in syncBusy() }
        .onChange(of: smsActivity) { _ in syncBusy() }
        .onChange(of: smsCompleted) { _ in syncBusy() }
        .onChange(of: method) { selected in
            smsTask?.cancel()
            smsTask = nil
            smsActivity = nil
            if selected == .qr {
                resumeIfStopped()
            } else {
                pollTask?.cancel()
                pollTask = nil
            }
        }
        // SwiftUI may run onDisappear/onAppear around an app switch: keep the
        // code the user may have just screenshotted instead of issuing a new one.
        .onAppear { resumeIfStopped() }
        .onDisappear {
            pollTask?.cancel()
            smsTask?.cancel()
            if !smsCompleted, phase != .success {
                smsActivity = nil
                isBusy = false
            }
        }
        // Coming back from the NetEase app (single-device flow): if polling
        // died while we were in the background, pick it up again.
        .qrLoginLifecycle(isPending: method == .qr && unikey != nil) { resumeIfStopped() }
    }

    // MARK: - QR

    private var qrSection: some View {
        VStack(spacing: Theme.Spacing.section) {
            Text("使用网易云音乐 App 扫码登录")
                .font(Theme.Typography.caption)
                .foregroundStyle(.secondary)

            LoginQRCodeFrame(image: qrImage, obscuresImage: overlayVisible) {
                if overlayVisible {
                    VStack(spacing: Theme.Spacing.small) {
                        switch phase {
                        case .expired:
                            Image(systemName: "arrow.clockwise.circle.fill")
                                .font(.system(size: 34))
                                .foregroundStyle(Theme.accent)
                            Text("二维码已过期")
                                .font(Theme.Typography.caption.weight(.medium))
                            Button("刷新") {
                                startLogin()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Theme.accent)
                            .controlSize(.small)
                        case .scanned(let nickname):
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 34))
                                .foregroundStyle(.green)
                            Text("已扫码")
                                .font(Theme.Typography.body.weight(.semibold))
                            Text("\(nickname)，请在手机上确认")
                                .font(Theme.Typography.caption)
                                .foregroundStyle(.secondary)
                        default:
                            EmptyView()
                        }
                    }
                    .padding(Theme.Spacing.control)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.92)))
                }
            }
            .animation(reduceMotion ? nil : AppAnimation.standard, value: overlayVisible)

            Group {
                switch phase {
                case .loading:
                    Text("正在获取二维码…")
                case .waiting:
                    Text("打开网易云音乐 App，扫一扫登录")
                case .scanned:
                    Text("等待手机确认…")
                case .expired:
                    Text("二维码已过期，请刷新")
                case .success:
                    Text("登录成功")
                case .failed(let message):
                    Text(message).foregroundStyle(Theme.accent)
                }
            }
            .font(Theme.Typography.caption)
            .foregroundStyle(.secondary)
            .id(phase)
            .transition(.opacity)
            .animation(reduceMotion ? nil : AppAnimation.quick, value: phase)

            #if os(iOS)
            Text("如果只有一台设备，请截屏二维码，在网易云音乐 App 中从相册扫描识别，然后返回这里。")
                .font(Theme.Typography.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, Theme.Layout.contentInset)
            #endif
        }
    }

    private var overlayVisible: Bool {
        switch phase {
        case .expired, .scanned: return true
        default: return false
        }
    }

    // MARK: - SMS

    private var normalizedPhone: String? {
        NeteaseAPI.mainlandPhone(phone)
    }

    private var normalizedCode: String? {
        NeteaseAPI.smsCode(smsCode)
    }

    private var smsSection: some View {
        VStack(spacing: Theme.Spacing.component) {
            HStack(spacing: Theme.Spacing.small) {
                Text(verbatim: "+86")
                    .font(Theme.Typography.body.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField("手机号", text: $phone)
                    .textFieldStyle(.plain)
                    .font(Theme.Typography.body)
                    .focused($focus, equals: .phone)
                    .accessibilityIdentifier("neteaseLoginPhone")
                    #if os(iOS)
                    .keyboardType(.phonePad)
                    .textContentType(.telephoneNumber)
                    #endif
            }
            .frame(minHeight: 44)
            .padding(.horizontal, Theme.Spacing.control)
            .background(.quaternary.opacity(0.4),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            HStack(spacing: Theme.Spacing.small) {
                TextField("验证码", text: $smsCode)
                    .textFieldStyle(.plain)
                    .font(Theme.Typography.body)
                    .focused($focus, equals: .code)
                    .onSubmit(signInWithSMS)
                    .accessibilityIdentifier("neteaseLoginSMSCode")
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
                    #endif
                if let resendDate, resendDate > Date() {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        sendCodeButton(
                            wait: max(0, Int(resendDate.timeIntervalSince(context.date).rounded(.up)))
                        )
                    }
                    .task(id: resendDate) {
                        let remaining = resendDate.timeIntervalSinceNow
                        if remaining > 0 {
                            try? await Task.sleep(for: .seconds(remaining))
                        }
                        guard !Task.isCancelled, self.resendDate == resendDate else { return }
                        self.resendDate = nil
                    }
                } else {
                    sendCodeButton(wait: 0)
                }
            }
            .frame(minHeight: 44)
            .padding(.horizontal, Theme.Spacing.control)
            .background(.quaternary.opacity(0.4),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            if codeSent, smsMessage == nil {
                Text("验证码已发送")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
            }

            if let smsMessage {
                Text(smsMessage)
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.accent)
                    .multilineTextAlignment(.center)
                    .transition(.opacity)
            }

            Button(action: signInWithSMS) {
                Group {
                    if smsActivity == .signingIn {
                        ProgressView().controlSize(.small)
                            .transition(.opacity)
                    } else if smsCompleted {
                        Text("登录成功")
                            .transition(.opacity)
                    } else {
                        Text("登录")
                            .transition(.opacity)
                    }
                }
                .font(Theme.Typography.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(
                    Capsule().fill(canSignIn
                        ? AnyShapeStyle(Theme.accentGradient)
                        : AnyShapeStyle(Color.secondary.opacity(0.25)))
                )
                .contentShape(Capsule())
                .animation(reduceMotion ? AppAnimation.quick : AppAnimation.quick, value: smsActivity)
                .animation(reduceMotion ? AppAnimation.quick : AppAnimation.quick, value: smsCompleted)
                .animation(reduceMotion ? nil : AppAnimation.quick, value: canSignIn)
            }
            .buttonStyle(.pressable)
            .disabled(!canSignIn)
            .accessibilityIdentifier("neteaseLoginSMSSubmit")

            Text("仅支持中国大陆手机号。平台可能要求先完成安全验证；若未收到验证码，请改用扫码登录。")
                .font(Theme.Typography.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, Theme.Layout.contentInset)
        }
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: codeSent && smsMessage == nil)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: smsMessage)
    }

    private var canSignIn: Bool {
        normalizedPhone != nil
            && normalizedCode != nil
            && smsActivity == nil
            && !smsCompleted
            && !isBusyForQR
    }

    private var isBusyForQR: Bool {
        phase == .success
    }

    private func sendCodeButton(wait: Int) -> some View {
        let enabled = normalizedPhone != nil
            && smsActivity == nil
            && !smsCompleted
            && wait <= 0
        return Button {
            sendSMSCode()
        } label: {
            Group {
                if smsActivity == .sendingCode {
                    ProgressView().controlSize(.small)
                        .transition(.opacity)
                } else if wait > 0 {
                    Text("\(wait) 秒后重发")
                        .monospacedDigit()
                        .contentTransition(reduceMotion ? .identity : .numericText())
                        .animation(reduceMotion ? nil : AppAnimation.quick, value: wait)
                        .transition(.opacity)
                } else {
                    Text("获取验证码")
                        .transition(.opacity)
                }
            }
            .font(Theme.Typography.body.weight(.medium))
            .foregroundStyle(enabled ? Theme.accent : Color.secondary)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .animation(reduceMotion ? AppAnimation.quick : AppAnimation.quick, value: smsActivity)
            .animation(reduceMotion ? AppAnimation.quick : AppAnimation.quick, value: wait > 0)
            .animation(reduceMotion ? nil : AppAnimation.quick, value: enabled)
        }
        .buttonStyle(.pressable)
        .disabled(!enabled)
        .accessibilityLabel(Text(wait > 0 ? "\(wait) 秒后可重新获取验证码" : "获取验证码"))
        .accessibilityIdentifier("neteaseSendSMSCode")
    }

    private func sendSMSCode() {
        guard !isBusyForQR, smsActivity == nil, !smsCompleted else { return }
        guard let phone = normalizedPhone else {
            smsMessage = String(localized: "请输入 11 位中国大陆手机号")
            return
        }
        self.phone = phone
        codeSent = false
        smsMessage = nil
        focus = .code
        smsActivity = .sendingCode
        smsTask?.cancel()
        smsTask = Task {
            do {
                let seconds: Int
                if addsAccount {
                    seconds = try await NeteaseAPI.sendSMSCode(
                        phone: phone,
                        countryCode: "86",
                        using: isolatedClient
                    )
                } else {
                    seconds = try await NeteaseAPI.sendSMSCode(
                        phone: phone,
                        countryCode: "86"
                    )
                }
                guard !Task.isCancelled else { return }
                resendDate = Date().addingTimeInterval(TimeInterval(min(max(seconds, 1), 600)))
                codeSent = true
                smsActivity = nil
            } catch {
                guard !Task.isCancelled else { return }
                smsActivity = nil
                smsMessage = error.localizedDescription
            }
        }
    }

    private func signInWithSMS() {
        guard !isBusyForQR, smsActivity == nil, !smsCompleted else { return }
        guard let phone = normalizedPhone, let code = normalizedCode else {
            smsMessage = String(localized: "请输入手机号和短信验证码")
            return
        }
        focus = nil
        self.phone = phone
        smsCode = code
        smsMessage = nil
        smsActivity = .signingIn
        smsTask?.cancel()
        smsTask = Task {
            do {
                if addsAccount {
                    try await NeteaseAPI.loginCellphone(
                        phone: phone,
                        captcha: code,
                        countryCode: "86",
                        using: isolatedClient
                    )
                    let credentials = isolatedClient.authenticationCookies()
                    let item = try await QRLoginForeground.retrying {
                        try await MusicAccountManager.shared.addAccount(
                            provider: .netease,
                            credentials: credentials,
                            nickname: ""
                        )
                    }
                    guard !Task.isCancelled else { return }
                    smsCompleted = true
                    smsActivity = nil
                    ToastCenter.shared.show(MusicAccountManager.shared.addedMessage(for: item))
                    done()
                } else {
                    try await NeteaseAPI.loginCellphone(
                        phone: phone,
                        captcha: code,
                        countryCode: "86"
                    )
                    guard !Task.isCancelled else { return }
                    smsCompleted = true
                    smsActivity = nil
                    AggregateMode.shared.setEnabled(true, provider: .netease)
                    await account.bootstrap()
                    ToastCenter.shared.show(String(localized: "欢迎回来，\(account.profile?.nickname ?? "")"))
                    done()
                }
            } catch {
                guard !Task.isCancelled else { return }
                smsActivity = nil
                smsCompleted = false
                smsMessage = error.localizedDescription
            }
        }
    }

    private func syncBusy() {
        isBusy = phase == .success || smsCompleted || smsActivity == .signingIn
    }

    /// Starts (or resumes) the QR login. Polling tolerates transient network
    /// errors (the app being backgrounded while the user scans) instead of
    /// giving up on the first failure.
    private func startLogin(reusingKey: Bool = false) {
        pollTask?.cancel()
        let existingKey = reusingKey ? unikey : nil
        if existingKey == nil {
            phase = .loading
            qrImage = nil
        } else {
            phase = .waiting
        }
        pollTask = Task {
            do {
                let key: String
                if let existingKey {
                    key = existingKey
                } else {
                    key = addsAccount ? try await NeteaseAPI.qrKey(using: isolatedClient) : try await NeteaseAPI.qrKey()
                    unikey = key
                    qrImage = Self.generateQR(from: NeteaseAPI.qrLoginURL(unikey: key))
                    phase = .waiting
                }

                var consecutiveErrors = 0
                while !Task.isCancelled {
                    try await QRLoginForeground.pause(seconds: 1.2)
                    let check: NeteaseAPI.QRCheckResponse
                    do {
                        let client = addsAccount ? isolatedClient : nil
                        check = try await QRLoginForeground.request {
                            if let client { return try await NeteaseAPI.qrCheck(unikey: key, using: client) }
                            return try await NeteaseAPI.qrCheck(unikey: key)
                        }
                        consecutiveErrors = 0
                    } catch {
                        consecutiveErrors += 1
                        if consecutiveErrors >= 15 { throw error }
                        continue
                    }
                    switch check.code {
                    case 800:
                        phase = .expired
                        unikey = nil
                        return
                    case 801:
                        if case .waiting = phase {} else { phase = .waiting }
                    case 802:
                        phase = .scanned(check.nickname ?? "")
                    case 803 where addsAccount:
                        // The code is used up now: never fall back to polling it.
                        unikey = nil
                        let credentials = isolatedClient.authenticationCookies()
                        let item = try await QRLoginForeground.retrying {
                            try await MusicAccountManager.shared.addAccount(
                                provider: .netease, credentials: credentials, nickname: check.nickname ?? "")
                        }
                        phase = .success
                        ToastCenter.shared.show(MusicAccountManager.shared.addedMessage(for: item))
                        done()
                        return
                    case 803:
                        unikey = nil
                        phase = .success
                        try await QRLoginForeground.wait()
                        AggregateMode.shared.setEnabled(true, provider: .netease)
                        await account.bootstrap()
                        ToastCenter.shared.show(String(localized: "欢迎回来，\(account.profile?.nickname ?? "")"))
                        done()
                        return
                    default:
                        break
                    }
                }
            } catch {
                if !Task.isCancelled {
                    phase = .failed(error.localizedDescription)
                }
            }
        }
    }

    /// Restarts polling on the current code when the loop is not running.
    private func resumeIfStopped() {
        guard method == .qr else { return }
        if case .failed = phase { startLogin(reusingKey: true); return }
        if pollTask == nil || pollTask?.isCancelled == true { startLogin(reusingKey: true) }
    }

    private static func generateQR(from string: String) -> PlatformImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        let context = CIContext(options: [.useSoftwareRenderer: true])
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        #if os(macOS)
        return NSImage(cgImage: cgImage, size: NSSize(width: 180, height: 180))
        #elseif os(iOS)
        return UIImage(cgImage: cgImage)
        #endif
    }

    private func done() {
        if let onDone { onDone() } else { dismiss() }
    }
}
