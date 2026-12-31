#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

struct SyncSettingsSection: View {
    @ObservedObject private var sync = SyncService.shared
    @EnvironmentObject private var fileImporter: FilePicker
    @State private var connectionError: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var errorMessage: String? { connectionError ?? sync.errorMessage }

    var body: some View {
        Section("iCloud") {
            VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                Toggle("同步", isOn: Binding(
                    get: { sync.enabled },
                    set: { enabled in
                        Task {
                            connectionError = nil
                            if enabled {
                                do { if try await !sync.enable() { pickDirectory() } }
                                catch is CancellationError { return }
                                catch { connectionError = error.localizedDescription }
                            } else { await sync.disable() }
                        }
                    }
                ))
                Text("在设备间接续播放，并同步设置与登录账户。开启后请选择 iCloud 云盘中的同一个文件夹。")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.secondary)
            }
            if !sync.connected, sync.enabled || errorMessage != nil {
                Button("重新连接") {
                    pickDirectory()
                }
                #if os(macOS)
                .controlSize(.small)
                #endif
                .transition(.opacity)
            }
            if let error = errorMessage {
                Text(error).font(Theme.Typography.caption).foregroundStyle(.red)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? AppAnimation.quick : .easeInOut(duration: 0.25), value: !sync.connected && (sync.enabled || errorMessage != nil))
        .animation(reduceMotion ? AppAnimation.quick : .easeInOut(duration: 0.25), value: errorMessage)
    }

    private func pickDirectory() {
        fileImporter.present([.folder]) { result in
            switch result {
            case .success(let directories):
                guard let directory = directories.first else { return }
                connectionError = nil
                Task { await sync.connect(to: directory) }
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled {
                    connectionError = error.localizedDescription
                }
            }
        }
    }
}
#endif
