#if os(iOS)
import CoreImage.CIFilterBuiltins
import GoCoMusicKit
import SwiftUI

@MainActor
struct PluginLoginSheet: View {
    let provider: MusicProvider
    var addsAccount = false
    @Binding var isBusy: Bool
    var onDone: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var pluginInterface = PluginInterface.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Method: String, CaseIterable, Identifiable {
        case qr, sms, web
        var id: String { rawValue }
        var title: String {
            switch self {
            case .qr: "扫码"
            case .sms: "短信验证码"
            case .web: "网页登录"
            }
        }
    }

    @State private var method: Method?
    @State private var qrImage: PlatformImage?
    @State private var qrKey: String?
    @State private var channel: String?
    @State private var status = "正在准备登录…"
    @State private var error: String?
    @State private var isWorking = false
    @State private var phone = ""
    @State private var code = ""
    @State private var resendSeconds = 0
    @State private var polling = UUID()
    @State private var completed = false
    @State private var signingIn: PluginPlatformAdapter?

    private static let maxTransientFailures = 15

    private var adapter: PluginPlatformAdapter? {
        PluginManager.shared.adapter(for: provider)
    }

    private var activeChannel: (id: String, name: String, prompt: String?, singleDeviceHint: String?)? {
        guard let channels = adapter?.qrChannels, !channels.isEmpty else { return nil }
        return channels.first { $0.id == channel } ?? channels.first
    }

    private var methods: [Method] {
        guard let adapter else { return [] }
        var result: [Method] = []
        if adapter.supportsQRLogin { result.append(.qr) }
        if adapter.supportsSMSLogin { result.append(.sms) }
        if adapter.supportsWebLogin { result.append(.web) }
        return result
    }

    var body: some View {
        VStack(spacing: Theme.Spacing.section) {
            if methods.count > 1 {
                Picker("登录方式", selection: Binding(
                    get: { method ?? methods.first ?? .qr },
                    set: { method = $0 }
                )) {
                    ForEach(methods) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
            }

            Group {
                if adapter == nil {
                    Text("插件未启用。请先在“设置”>“插件”中启用。")
                        .font(.footnote).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                } else if methods.isEmpty {
                    Text("此插件未提供登录方式。").foregroundStyle(.secondary)
                } else {
                    content
                        .id(method)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .trailing)))
                }
            }
            .animation(reduceMotion ? nil : AppAnimation.standard, value: method)
            if let error {
                Text(error).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
                    .padding(.horizontal)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : AppAnimation.standard, value: error)
        .task {
            guard let adapter else { return }
            signingIn = adapter
            pluginInterface.beginLogin(adapter)
            channel = adapter.qrChannels.first?.id
            if method == nil { method = methods.first }
            else if method == .qr { await startQR() }
        }
        .onChange(of: method) { value in
            guard let value else { return }
            if value == .qr { Task { await startQR() } }
            else {
                polling = UUID()
                if let key = qrKey, let signingIn { Task { await signingIn.cancelQR(key: key) } }
                qrKey = nil
            }
        }
        .onChange(of: isWorking) { isBusy = $0 }
        .onDisappear {
            guard let adapter = signingIn else { return }
            pluginInterface.endLogin(adapter)
            signingIn = nil
            polling = UUID()
            if let key = qrKey { Task { await adapter.cancelQR(key: key) } }
            if !completed { Task { await adapter.cancelLogin() } }
        }
        .qrLoginLifecycle(isPending: method == .qr && qrKey != nil) {
            guard method == .qr, let key = qrKey, let adapter = signingIn, !isWorking else { return }
            pollQR(key: key, adapter: adapter)
        }
        .sheet(item: Binding(get: { pluginOverlay }, set: { value in
            guard value == nil else { return }
            pluginInterface.webSession?.cancel()
            pluginInterface.page?.dismiss()
        })) { overlay in
            switch overlay {
            case .web(let session):
                PluginWebSessionView(session: session)
                    .interactiveDismissDisabled()
            case .page(let page):
                PluginWebPageView(page: page)
            }
        }
    }

    private enum PluginOverlay: Identifiable {
        case web(PluginWebSession)
        case page(PluginWebPage)

        var id: String {
            switch self {
            case .web(let session): "web-\(session.id)"
            case .page(let page): "page-\(page.id)"
            }
        }
    }

    private var pluginOverlay: PluginOverlay? {
        if let page = pluginInterface.page { return .page(page) }
        if let session = pluginInterface.webSession, session.isOverSignIn { return .web(session) }
        return nil
    }

    @ViewBuilder
    private var content: some View {
        switch method ?? .qr {
        case .qr:
            VStack(spacing: Theme.Spacing.component) {
                if let channels = adapter?.qrChannels, channels.count > 1 {
                    Picker("扫码渠道", selection: Binding(
                        get: { channel ?? channels[0].id },
                        set: { channel = $0
                            Task { await startQR() }
                        }
                    )) {
                        ForEach(channels, id: \.id) { item in
                            Text(item.name).tag(item.id)
                        }
                    }
                    .disabled(isWorking)
                }
                LoginQRCodeFrame(image: qrImage) { EmptyView() }
                Text(status).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .contentTransition(reduceMotion ? .identity : .opacity)
                    .animation(reduceMotion ? nil : AppAnimation.quick, value: status)
                #if os(iOS)
                if let hint = activeChannel?.singleDeviceHint, !hint.isEmpty {
                    Text(hint)
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, Theme.Layout.contentInset)
                        .transition(.opacity)
                }
                #endif
                Button("刷新二维码") { Task { await startQR() } }
                    .buttonStyle(.pressable).font(.footnote).foregroundStyle(Theme.accent)
                    .disabled(isWorking)
            }
            .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: channel)
            .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: activeChannel?.singleDeviceHint)
        case .sms:
            VStack(spacing: Theme.Spacing.component) {
                TextField("手机号", text: $phone)
                    .textFieldStyle(.roundedBorder)
                    #if os(iOS)
                    .keyboardType(.phonePad)
                    #endif
                HStack {
                    TextField("验证码", text: $code)
                        .textFieldStyle(.roundedBorder)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                    Button {
                        Task { await sendCode() }
                    } label: {
                        Text(resendSeconds > 0 ? "\(resendSeconds) 秒" : "发送验证码")
                            .monospacedDigit()
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .animation(reduceMotion ? nil : AppAnimation.quick, value: resendSeconds)
                    }
                    .disabled(resendSeconds > 0 || phone.trimmingCharacters(in: .whitespaces).isEmpty || isWorking)
                }
                Button {
                    Task { await smsLogin() }
                } label: {
                    HStack(spacing: 6) {
                        if isWorking {
                            ProgressView()
                                .controlSize(.small)
                                .transition(.opacity)
                        }
                        Text("登录")
                    }
                    .animation(reduceMotion ? AppAnimation.quick : AppAnimation.quick, value: isWorking)
                }
                .buttonStyle(.borderedProminent)
                .disabled(phone.isEmpty || code.isEmpty || isWorking)
            }
            .padding(.horizontal)
        case .web:
            VStack(spacing: Theme.Spacing.component) {
                Text("将打开 \(provider.name) 的登录网页，并由插件读取登录结果。")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button {
                    Task { await webLogin() }
                } label: {
                    HStack(spacing: 6) {
                        if isWorking {
                            ProgressView()
                                .controlSize(.small)
                                .transition(.opacity)
                        }
                        Text("打开网页登录")
                    }
                    .animation(reduceMotion ? AppAnimation.quick : AppAnimation.quick, value: isWorking)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isWorking)
            }
            .padding(.horizontal)
        }
    }

    private func startQR() async {
        guard let adapter, !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        error = nil
        polling = UUID()
        if let key = qrKey { await adapter.cancelQR(key: key) }
        qrImage = nil
        qrKey = nil
        status = "正在获取二维码…"
        do {
            let value = try await adapter.createQR(channel: channel)
            guard method == .qr, signingIn === adapter else { return }
            guard let key = value["key"]?.string else { throw MusicProviderError.missingTrack }
            qrKey = key
            if let base64 = value["imageBase64"]?.string, let data = Data(base64Encoded: base64) {
                qrImage = PlatformImage(data: data)
            } else if let url = value["url"]?.string {
                qrImage = Self.qrImage(url)
            }
            status = value["prompt"]?.string ?? activeChannel?.prompt ?? "请使用 \(provider.name) App 扫码并确认"
            pollQR(key: key, adapter: adapter)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func pollQR(key: String, adapter: PluginPlatformAdapter) {
        let token = UUID()
        polling = token
        Task { @MainActor in
            var failures = 0
            while !Task.isCancelled, polling == token {
                do {
                    try await QRLoginForeground.pause(seconds: 3)
                } catch {
                    return
                }
                guard polling == token else { return }
                do {
                    let value = try await QRLoginForeground.request { try await adapter.checkLogin(key: key) }
                    guard polling == token, signingIn === adapter else { return }
                    failures = 0
                    switch value["status"]?.string {
                    case "waiting":
                        status = value["prompt"]?.string ?? activeChannel?.prompt ?? "等待扫码"
                    case "scanned":
                        status = "已扫码，请在对应 App 中确认"
                    case "expired":
                        status = "二维码已过期，请刷新"
                        qrKey = nil
                        return
                    case "confirmed":
                        qrKey = nil
                        let credentials = value["credentials"]?.object?.compactMapValues(\.string) ?? [:]
                        await finish(credentials: credentials, nickname: value["nickname"]?.string ?? "")
                        return
                    case "error":
                        qrKey = nil
                        error = value["message"]?.string ?? "登录失败"
                        return
                    default:
                        status = activeChannel?.prompt ?? "等待扫码"
                    }
                } catch is CancellationError {
                    return
                } catch {
                    failures += 1
                    if failures >= Self.maxTransientFailures { self.error = error.localizedDescription; return }
                }
            }
        }
    }

    private func sendCode() async {
        let digits = phone.filter(\.isNumber)
        guard let adapter, !isWorking, !digits.isEmpty else { return }
        isWorking = true
        defer { isWorking = false }
        error = nil
        do {
            resendSeconds = try await adapter.sendSmsCode(phone: digits, countryCode: "86") ?? 60
            Task { @MainActor in
                while resendSeconds > 0 {
                    try? await Task.sleep(for: .seconds(1))
                    resendSeconds -= 1
                }
            }
        } catch is CancellationError {
        } catch let err as PluginError where err.code == "cancelled" {
        } catch { self.error = error.localizedDescription }
    }

    private func smsLogin() async {
        let digits = phone.filter(\.isNumber)
        guard let adapter, !isWorking, !digits.isEmpty else { return }
        isWorking = true
        defer { isWorking = false }
        error = nil
        do {
            let result = try await adapter.smsLogin(phone: digits, countryCode: "86", code: code)
            await finish(credentials: result.credentials, nickname: result.nickname ?? "")
        } catch is CancellationError {
        } catch let err as PluginError where err.code == "cancelled" {
        } catch { self.error = error.localizedDescription }
    }

    private func webLogin() async {
        guard let adapter, !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        error = nil
        do {
            let result = try await adapter.webLogin()
            await finish(credentials: result.credentials, nickname: result.nickname ?? "")
        } catch is CancellationError {
        } catch let err as PluginError where err.code == "cancelled" {
        } catch { self.error = error.localizedDescription }
    }

    private func finish(credentials: [String: String], nickname: String) async {
        guard let signingIn, signingIn === adapter, pluginInterface.loginAdapter === signingIn else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let name = nickname.isEmpty ? "\(provider.name)用户" : nickname
            if addsAccount {
                let item = try await MusicAccountManager.shared.addAccount(provider: provider, credentials: credentials, nickname: name)
                ToastCenter.shared.show(MusicAccountManager.shared.addedMessage(for: item))
            } else {
                try await MusicAccountManager.shared.saveAndActivate(provider: provider, credentials: credentials, nickname: name)
            }
            completed = true
            if let onDone { onDone() } else { dismiss() }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private static func qrImage(_ value: String) -> PlatformImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(value.utf8)
        guard let output = filter.outputImage?.transformed(by: .init(scaleX: 8, y: 8)),
              let cg = CIContext(options: [.useSoftwareRenderer: true]).createCGImage(output, from: output.extent) else { return nil }
        #if os(macOS)
        return NSImage(cgImage: cg, size: NSSize(width: 200, height: 200))
        #else
        return UIImage(cgImage: cg)
        #endif
    }
}
#endif
