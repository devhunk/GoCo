import SwiftUI

struct SyncedLoginButtons: View {
    @ObservedObject private var sync = SyncService.shared
    @ObservedObject private var account = AccountStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var onStart: () -> Void = {}
    var onFinished: (Bool) -> Void = { _ in }

    var body: some View {
        Group {
            if sync.enabled, sync.connected, account.isBootstrapped, account.authenticatedAccountID == nil {
                ForEach(sync.logins) { record in
                    if let login = record.payload {
                        Button {
                            signIn(with: record)
                        } label: {
                            HStack {
                                Image(systemName: "icloud")
                                Text("以 \(login.nickname) 身份登录").lineLimit(1)
                                if sync.importingLogin {
                                    ProgressView()
                                        .controlSize(.small)
                                        .transition(.opacity)
                                }
                            }
                            .animation(reduceMotion ? AppAnimation.quick : AppAnimation.quick, value: sync.importingLogin)
                        }
                        .buttonStyle(.bordered)
                        .disabled(sync.importingLogin)
                        .transition(.opacity)
                    }
                }
                if !sync.logins.isEmpty {
                    Text("在已连接的设备间同步登录状态")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                        .transition(.opacity)
                }
            }
        }
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: sync.logins.map(\.id))
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: sync.enabled && sync.connected && account.isBootstrapped && account.authenticatedAccountID == nil)
    }

    private func signIn(with record: SyncRecord<SyncedLogin>) {
        onStart()
        Task {
            do {
                let signedIn = try await sync.importLogin(record)
                onFinished(signedIn)
                if let error = sync.errorMessage { ToastCenter.shared.show(error) }
            } catch is CancellationError {
                onFinished(false)
            } catch {
                onFinished(false)
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }
}
