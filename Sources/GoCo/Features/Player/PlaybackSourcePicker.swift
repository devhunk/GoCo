#if os(iOS)
import SwiftUI

/// 音源优选: the platform's own tiers beside every custom source's answers
/// for the song that is playing. Picking one moves playback there at the
/// current position; the best is marked, and can be applied automatically.
struct PlaybackSourcePicker: View {
    let track: Track
    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var settings = SettingsManager.shared
    @ObservedObject private var network = PlaybackNetworkMonitor.shared
    @StateObject private var search: DownloadSourceSearch
    @State private var official: [AudioQualityOption] = []
    @State private var officialState = OfficialState.loading
    @State private var plugins: [AudioSourceID] = []
    @State private var pluginTiers: [AudioSourceID: PluginTiers] = [:]
    @State private var reloadID = UUID()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum PluginTiers: Equatable, Sendable {
        case loaded([AudioQualityOption])
        case failed(String)
    }
    @Environment(\.dismiss) private var dismiss

    private enum OfficialState: Equatable { case loading, loaded, failed(String) }

    private enum Best: Equatable {
        case official(AudioQuality)
        case custom(CustomSourcePin, AudioQuality)
        case plugin(AudioSourceID, AudioQuality)
    }

    init(track: Track) {
        self.track = track
        _search = StateObject(wrappedValue: DownloadSourceSearch(track: track))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.name).font(.headline).lineLimit(2)
                        Text(currentDescription).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                    .padding(.vertical, 2)
                }
                Section {
                    qualityPicker(title: String(localized: "Wi-Fi"), cellular: false)
                    qualityPicker(title: String(localized: "蜂窝网络"), cellular: true)
                } header: {
                    Text("期望音质")
                } footer: {
                    Text("根据当前网络使用对应音质。更改当前网络的音质将无缝切换正在播放的歌曲；切换网络仅影响下一首歌曲。优先请求目标音质，若音源仅支持较低音质则自动降级播放，失败时保持原音质。")
                }
                Section {
                    Toggle("播放时自动选择", isOn: Binding(
                        get: { settings.autoPreferSource },
                        set: { settings.autoPreferSource = $0; AppHaptics.selection() }
                    ))
                    Button { if let best { apply(best) } } label: {
                        SourceOptionLabel(title: String(localized: "切换至最佳音源"), detail: bestDescription,
                                          isLoading: isComparing, isAvailable: best != nil && !isPlaying(best))
                    }
                    .disabled(best == nil || isComparing || isPlaying(best))
                } header: {
                    Text("自动选择")
                } footer: {
                    Text("开启后，播放每首歌曲时将比对官方音源与自定义音源；若自定义音源提供更高音质则自动切换。已下载歌曲不受影响。")
                }
                officialSection
                ForEach(plugins, id: \.self) { pluginSection($0) }
                CustomSourceSections(search: search, bestPin: bestPin, currentPin: currentPin) { pin, _ in
                    choose(.custom(pin))
                }
            }
            .pageFormRows()
            .pageFormStyle()
            .navigationTitle("音源偏好")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { reload() } label: { Label("重新查询", systemImage: "arrow.clockwise") }
                        .disabled(isComparing)
                        .help("重新查询")
                }
            }
            .disabled(player.isSwitchingAudioQuality)
            .overlay {
                if player.isSwitchingAudioQuality {
                    ProgressView("正在切换音源…")
                        .padding(16)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }
            }
            .animation(reduceMotion ? nil : AppAnimation.snappy, value: player.isSwitchingAudioQuality)
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 560, minHeight: 560, idealHeight: 680)
        #endif
        .task { reload() }
        .task(id: reloadID) { await loadPluginTiers() }
        .onReceive(NotificationCenter.default.publisher(for: PluginSourceDirectory.didChange)) { _ in
            reloadPlugins()
        }
        .onDisappear { search.cancel() }
        .onChange(of: player.currentTrack?.id) { id in
            if id != track.id { dismiss() }
        }
    }

    // MARK: - Official

    private func qualityPicker(title: String, cellular: Bool) -> some View {
        let isActive = (network.kind == .cellular) == cellular
        let selection = cellular
            ? settings.cellularPlaybackQuality
            : settings.wifiPlaybackQuality
        return Picker(selection: Binding(
            get: { selection },
            set: { setQuality($0, cellular: cellular) }
        )) {
            ForEach(PlaybackQualityLevel.allCases) { level in
                Text(level.title).tag(level)
            }
        } label: {
            HStack(spacing: 8) {
                Text(title)
                if isActive {
                    Text("当前网络")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tint)
                }
            }
        }
        .accessibilityValue(selection.title)
    }

    private func setQuality(_ level: PlaybackQualityLevel, cellular: Bool) {
        AppHaptics.selection()
        let isActive = (network.kind == .cellular) == cellular
        if isActive {
            Task {
                await player.switchAudioQuality(
                    to: level.quality,
                    alwaysHighest: level == .highest
                )
            }
        } else if cellular {
            settings.cellularPlaybackQuality = level
        } else {
            settings.wifiPlaybackQuality = level
        }
    }

    @ViewBuilder
    private var officialSection: some View {
        Section {
            switch officialState {
            case .loading:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在获取音质…").foregroundStyle(.secondary)
                }
            case .failed(let reason):
                Text(reason).font(.callout).foregroundStyle(.secondary)
            case .loaded:
                if official.isEmpty {
                    Text("官方音源无可用音质").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(official) { option in
                    Button { choose(.official(option.quality)) } label: {
                        SourceOptionLabel(title: option.title, detail: option.detail, isAvailable: option.isPlayable,
                                          isBest: best == .official(option.quality),
                                          isCurrent: isCurrentOfficial(option.quality))
                    }
                    .disabled(!option.isPlayable)
                }
            }
        } header: {
            Text("官方音源 · \(track.provider.name)")
        }
        .animation(reduceMotion ? nil : AppAnimation.standard, value: officialState)
    }

    private func loadOfficial() async {
        officialState = .loading
        official = []
        guard DownloadManager.shared.network.connected else {
            officialState = .failed(String(localized: "没有网络连接"))
            return
        }
        do {
            let options = AudioQualityOption.unified(try await NeteaseAPI.songAudioQualityOptions(id: track.id))
            guard !Task.isCancelled else { return }
            official = options
            officialState = .loaded
        } catch {
            guard !Task.isCancelled else { return }
            officialState = .failed(PlaybackFailure.describe(error))
        }
    }

    // MARK: - Plugin sources

    private func reloadPlugins() {
        plugins = PluginSourceDirectory.shared.audioSources
            .compactMap(AudioSourceID.init(rawValue:))
            .filter { $0 != AudioSourceID(platform: track.provider) }
        pluginTiers = [:]
        reloadID = UUID()
    }

    private func pluginSection(_ id: AudioSourceID) -> some View {
        Section {
            switch pluginTiers[id] {
            case nil:
                ProgressView("正在获取音质…")
            case .failed(let reason):
                Text(reason).font(.callout).foregroundStyle(.secondary)
            case .loaded(let options):
                if options.isEmpty {
                    // The SDK permits a source with getAudioSource only.
                    Button("按当前音质偏好播放") { choose(.plugin(id, settings.preferredPlaybackQuality)) }
                }
                ForEach(options) { option in
                    Button { choose(.plugin(id, option.quality)) } label: {
                        SourceOptionLabel(title: option.title, detail: option.detail, isAvailable: option.isPlayable,
                                          isBest: best == .plugin(id, option.quality),
                                          isCurrent: isPlaying(.plugin(id, option.quality)))
                    }
                    .disabled(!option.isPlayable)
                }
            }
        } header: {
            Text("插件音源 · \(id.displayName)")
        }
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: pluginTiers[id])
    }

    private func loadPluginTiers() async {
        let query = UnblockQuery(track: track)
        let request = reloadID
        await withTaskGroup(of: (AudioSourceID, PluginTiers).self) { group in
            for id in plugins {
                group.addTask {
                    do {
                        return (id, .loaded(try await UnblockResolver.pluginQualityOptions(for: query, source: id)))
                    } catch {
                        return (id, .failed(PlaybackFailure.describe(error)))
                    }
                }
            }
            for await (id, result) in group {
                guard !Task.isCancelled, reloadID == request else { return }
                pluginTiers[id] = result
            }
        }
    }

    // MARK: - Current and best

    private var isCurrentTrack: Bool { player.currentTrack?.id == track.id }

    private var currentPin: CustomSourcePin? {
        guard isCurrentTrack, player.currentUnblockSourceID == .custom,
              let pinned = player.pinnedSource, pinned.trackID == track.id else { return nil }
        return pinned.pin
    }

    /// The served tier; a restored song that has not loaded yet still shows the badge's tier.
    private var servedQuality: AudioQuality? {
        if let served = player.servedQuality.flatMap(AudioQuality.init(rawValue:)) { return served }
        if case .quality(let level)? = player.audioQualityBadgeState { return AudioQuality(rawValue: level) }
        return nil
    }

    private func isCurrentOfficial(_ quality: AudioQuality) -> Bool {
        guard isCurrentTrack, player.currentUnblockSourceID == nil, !player.playsDownloadedCopy, let servedQuality else { return false }
        return DownloadSourceSearch.rank(servedQuality) == DownloadSourceSearch.rank(quality)
    }

    private var currentDescription: String {
        guard isCurrentTrack else { return "" }
        let quality = servedQuality.map { AudioQualityOption.unifiedTitle(quality: $0) } ?? String(localized: "未知音质")
        if player.playsDownloadedCopy { return String(localized: "当前：已下载的文件 · \(quality)") }
        if let pin = currentPin {
            return String(localized: "当前：\(pin.sourceName) · \(CustomSourcePin.platformName(pin.platform)) · \(quality)")
        }
        if let source = player.currentUnblockSourceID {
            return String(localized: "当前：\(source.displayName) · \(quality)")
        }
        return String(localized: "当前：官方音源 · \(quality)")
    }

    private var isComparing: Bool {
        search.isSearching || officialState == .loading || plugins.contains { pluginTiers[$0] == nil }
    }

    /// The highest tier on offer; the platform's own stream wins a tie.
    private var best: Best? {
        guard !isComparing else { return nil }
        var result: Best?
        var highest = Int.min
        func consider(_ choice: Best, _ quality: AudioQuality) {
            let rank = DownloadSourceSearch.rank(quality)
            if rank > highest { result = choice; highest = rank }
        }
        for option in official where option.isPlayable {
            consider(.official(option.quality), option.servedQuality)
        }
        if let custom = search.best {
            consider(.custom(custom.pin, custom.found.quality), custom.found.quality)
        }
        for id in plugins {
            guard case .loaded(let options) = pluginTiers[id] else { continue }
            for option in options where option.isPlayable {
                consider(.plugin(id, option.quality), option.servedQuality)
            }
        }
        return result
    }

    private var bestPin: CustomSourcePin? {
        if case .custom(let pin, _)? = best { return pin }
        return nil
    }

    private var bestDescription: String {
        if isComparing { return String(localized: "正在比对可用音源…") }
        switch best {
        case .official(let quality)?:
            return String(localized: "官方音源 · \(AudioQualityOption.unifiedTitle(quality: quality))")
        case .plugin(let id, let quality)?:
            return "\(id.displayName) · \(quality.displayName)"
        case .custom(let pin, let quality)?:
            return String(localized: "\(pin.sourceName) · \(CustomSourcePin.platformName(pin.platform)) · \(AudioQualityOption.unifiedTitle(quality: quality))")
        case nil:
            return String(localized: "没有可用的音源")
        }
    }

    private func isPlaying(_ best: Best?) -> Bool {
        switch best {
        case .official(let quality)?: return isCurrentOfficial(quality)
        case .custom(let pin, _)?: return currentPin == pin
        case .plugin(let id, let quality)?:
            return isCurrentTrack && player.currentUnblockSourceID == id && servedQuality == quality
        case nil: return false
        }
    }

    // MARK: - Actions

    private func reload() {
        reloadPlugins()
        search.start()
        Task { await loadOfficial() }
    }

    private func apply(_ best: Best) {
        switch best {
        case .official(let quality): choose(.official(quality))
        case .custom(let pin, _): choose(.custom(pin))
        case .plugin(let id, let quality): choose(.plugin(id, quality))
        }
    }

    private func choose(_ choice: PlaybackSourceChoice) {
        guard isCurrentTrack else { return }
        AppHaptics.lightImpact()
        Task { await player.switchSource(to: choice) }
    }
}
#endif
