#if os(iOS)
import GoCoMusicKit
import SwiftUI

@MainActor
struct GoCoSettingsView: View {
    @ObservedObject private var bridge = WatchCompanionBridge.shared
    @ObservedObject private var cloud = CloudSyncEngine.shared
    @StateObject private var customSourcesPresentation = CustomSourcesPresentation()
    @StateObject private var fileImporter = FilePicker()
    @State private var editMode: EditMode = .inactive

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    GoCoAccountsView()
                } label: {
                    Label("账号管理", systemImage: "person.crop.circle")
                }
                NavigationLink {
                    GoCoStorageView()
                } label: {
                    Label("存储空间", systemImage: "internaldrive")
                }
                NavigationLink {
                    PluginsView()
                } label: {
                    PluginSettingsLabel()
                }
                NavigationLink {
                    GoCoAboutView()
                } label: {
                    Label("关于 GoCo", systemImage: "info.circle")
                }
            }

            watchSyncAndQualitySection

            CustomSourcesSection(presentation: customSourcesPresentation)
        }
        .environmentObject(fileImporter)
        .environment(\.editMode, $editMode)
        .modifier(CustomSourcesPresenter(presentation: customSourcesPresentation))
        .filePickerHost(fileImporter)
        .onDisappear { SettingsReordering.shared.target = nil }
        .onAppear {
            bridge.activate()
            if cloud.isEnabled {
                Task { _ = await cloud.checkAvailability() }
            }
        }
    }

    private var watchSyncAndQualitySection: some View {
        Section {
            Picker("传表音质", selection: Binding(
                get: { bridge.syncConfig.qualityPolicy.transferEncoding },
                set: { encoding in
                    bridge.updateSyncConfig { $0.qualityPolicy.transferEncoding = encoding }
                }
            )) {
                ForEach(WatchTransferEncoding.allCases) { encoding in
                    Text(encoding.displayName).tag(encoding)
                }
            }

            Picker("手表 Wi‑Fi 播放音质", selection: Binding(
                get: { bridge.syncConfig.qualityPolicy.wifiQuality },
                set: { quality in
                    bridge.updateSyncConfig { $0.qualityPolicy.wifiQuality = quality }
                }
            )) {
                Text("标准").tag(AudioQuality.standard)
                Text("较高").tag(AudioQuality.higher)
                Text("极高").tag(AudioQuality.exhigh)
            }

            Picker("手表离线下载音质", selection: Binding(
                get: { bridge.syncConfig.qualityPolicy.offlineDownloadQuality },
                set: { quality in
                    bridge.updateSyncConfig { $0.qualityPolicy.offlineDownloadQuality = quality }
                }
            )) {
                Text("标准（省空间）").tag(AudioQuality.standard)
                Text("较高（均衡）").tag(AudioQuality.higher)
                Text("极高").tag(AudioQuality.exhigh)
            }

            Picker("手表离线缓存上限", selection: Binding(
                get: { bridge.syncConfig.storageLimit },
                set: { limit in
                    bridge.updateSyncConfig { $0.storageLimit = limit }
                }
            )) {
                ForEach(WatchStorageLimit.allCases) { limit in
                    Text(limit.displayName).tag(limit)
                }
            }

            if cloud.isEnabled {
                Toggle(isOn: Binding(
                    get: { bridge.syncConfig.iCloudAutoSyncEnabled },
                    set: { enabled in
                        bridge.updateSyncConfig { $0.iCloudAutoSyncEnabled = enabled }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("iCloud 同步")
                        Text("使用 GoCo 独立容器同步账号、歌单与播放进度")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                LabeledContent("同步方式", value: "WatchConnectivity")
            }
        } header: {
            Text("传表与音质")
        } footer: {
            Text("默认以 AAC 256 kbps 传表并附带 300×300 封面，可切换为 128 kbps 或原件直传。")
        }
    }
}
#endif
