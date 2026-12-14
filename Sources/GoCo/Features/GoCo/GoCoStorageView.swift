#if os(iOS)
import GoCoMusicKit
import SwiftUI

@MainActor
struct GoCoStorageView: View {
    @ObservedObject private var settings = SettingsManager.shared
    @StateObject private var model = StorageSpaceModel()
    @State private var confirmsCleanup = false
    @State private var isCleaning = false
    @State private var cleanupMessage: String?

    private var cacheCategories: [StorageCategory] { [.musicCache, .imageCache] }

    private var cacheBytes: Int64? {
        let sizes = cacheCategories.compactMap(bytes(for:))
        guard sizes.count == cacheCategories.count else { return nil }
        return sizes.reduce(0, +)
    }

    private var cacheLimit: Binding<Int> {
        Binding(
            get: { settings.audioCacheAutomatic ? 0 : settings.audioCacheSizeMB },
            set: { limit in
                if limit > 0 { settings.audioCacheSizeMB = limit }
                settings.audioCacheAutomatic = limit == 0
            }
        )
    }

    private var cacheLimitOptions: [Int] {
        Set([500, 1_000, 2_000, 5_000, 10_000, settings.audioCacheSizeMB]).filter { $0 > 0 }.sorted()
    }

    var body: some View {
        List {
            Section {
                usageRow(model.snapshot?.partial == true ? "已统计占用" : "GoCo 占用",
                         bytes: model.snapshot?.appBytes)
                usageRow("已下载音乐", bytes: bytes(for: .downloads))
                usageRow("播放和图片缓存", bytes: cacheBytes)
            }

            Section {
                Button {
                    confirmsCleanup = true
                } label: {
                    if isCleaning {
                        HStack {
                            Text("正在清理缓存")
                            Spacer()
                            ProgressView()
                        }
                    } else {
                        Label("清理缓存", systemImage: "trash")
                    }
                }
                .disabled(isCleaning || model.isLoading || !cacheCategories.contains { (bytes(for: $0) ?? 0) > 0 })
                .accessibilityIdentifier("goco.storage.clearCache")

                if let message = cleanupMessage ?? model.message {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.updatesFrequently)
                } else if model.isLoading, !isCleaning {
                    ProgressView("正在统计")
                        .font(.footnote)
                }
            }

            Section {
                DisclosureGroup("下载与缓存选项") {
                    Picker("下载音质", selection: $settings.downloadQuality) {
                        ForEach(DownloadQuality.allCases) { quality in
                            Text(quality.displayName).tag(quality)
                        }
                    }
                    Toggle("播放缓存", isOn: $settings.enableAudioCache)
                    if settings.enableAudioCache {
                        Picker("缓存上限", selection: cacheLimit) {
                            Text("自动").tag(0)
                            ForEach(cacheLimitOptions, id: \.self) { limit in
                                Text(ByteCountFormatter.string(fromByteCount: Int64(limit) * 1_000_000, countStyle: .file)).tag(limit)
                            }
                        }
                    }
                }
                .disabled(isCleaning)
            }
        }
        .scrollContentBackground(.hidden)
        .background(GoCoShelfStyle.background)
        .navigationTitle("存储空间")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.reload() }
        .onChange(of: settings.enableAudioCache ? cacheLimit.wrappedValue : -1) { limit in
            Task {
                if limit >= 0 {
                    let effectiveLimit = await settings.effectiveAudioCacheSizeMB(refresh: true)
                    try? await AudioCache.shared.enforce(maximumSizeMB: effectiveLimit)
                }
                await DownloadManager.shared.refreshCachedTracks()
                await model.reload()
            }
        }
        .confirmationDialog("清理播放和图片缓存？", isPresented: $confirmsCleanup, titleVisibility: .visible) {
            Button("清理缓存", role: .destructive) { Task { await cleanCaches() } }
            Button("取消", role: .cancel) {}
        }
    }

    private func usageRow(_ title: LocalizedStringKey, bytes: Int64?) -> some View {
        LabeledContent(title) {
            Text(bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—")
                .monospacedDigit()
        }
    }

    private func bytes(for category: StorageCategory) -> Int64? {
        guard let snapshot = model.snapshot, !snapshot.unavailableCategories.contains(category) else { return nil }
        return snapshot[category]
    }

    private func cleanCaches() async {
        guard !isCleaning, !model.isLoading else { return }
        isCleaning = true
        cleanupMessage = nil
        defer { isCleaning = false }

        var messages: [String] = []
        let categories = cacheCategories.filter { (bytes(for: $0) ?? 0) > 0 }
        for category in categories {
            await model.clear(category)
            if let message = model.message, !messages.contains(message) {
                messages.append(message)
            }
        }
        cleanupMessage = messages.isEmpty ? nil : messages.joined(separator: "。")
    }
}
#endif
