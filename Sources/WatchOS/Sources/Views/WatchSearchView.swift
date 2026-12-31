import GoCoMusicKit
import SwiftUI

struct WatchAggregatedSearchView: View {
    let provider: MusicProvider?
    @EnvironmentObject private var coordinator: WatchPlaybackCoordinator
    @EnvironmentObject private var catalog: WatchMusicCatalogService
    @EnvironmentObject private var offlineManager: WatchOfflineManager
    @EnvironmentObject private var router: WatchNavigationRouter
    @ObservedObject private var downloader = WatchOfflineDownloadCoordinator.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var inputText = ""
    @State private var submittedQuery = ""
    @State private var searchNonce = 0
    @State private var results: [Track] = []
    @State private var hotKeywords: [String] = []
    @State private var isSearching = false
    @State private var hasLoadedHotKeywords = false
    @State private var errorMessage: String?
    @State private var hapticTrigger = 0
    @State private var boundaryHapticTrigger = 0

    var body: some View {
        List {
            if !submittedQuery.isEmpty {
                searchResultsSection
                    .transition(.opacity)
            } else {
                Group {
                    if !catalog.searchHistory.isEmpty {
                        historyChipsSection
                            .transition(.opacity)
                    }
                    if !hotKeywords.isEmpty {
                        hotKeywordsSection
                            .transition(.opacity)
                    }
                    if catalog.searchHistory.isEmpty && hotKeywords.isEmpty && hasLoadedHotKeywords {
                        Section {
                            Text("轻点搜索框以听写、随手写或键入关键词")
                                .font(.footnote)
                                .foregroundStyle(WatchTheme.secondaryText)
                                .listRowBackground(Color.clear)
                        }
                        .transition(.opacity)
                    }
                }
            }
        }
        .watchLibraryBackground()
        .navigationTitle(provider?.name ?? "搜索")
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: submittedQuery.isEmpty)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: isSearching)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: results.isEmpty)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: catalog.searchHistory.isEmpty)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: Array(catalog.searchHistory.prefix(8)))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: hotKeywords.isEmpty)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: hasLoadedHotKeywords)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: catalog.lastWarning)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                WatchNowPlayingToolbarButton()
            }
        }
        .searchable(text: $inputText, prompt: "艺人、歌曲")
        .onSubmit(of: .search) {
            submitSearch(inputText)
        }
        .task(id: inputText) {
            let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                if !submittedQuery.isEmpty || !results.isEmpty || errorMessage != nil {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        submittedQuery = ""
                        results = []
                        errorMessage = nil
                    }
                }
                return
            }
            guard trimmed != submittedQuery else { return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, trimmed != submittedQuery else { return }
            submittedQuery = trimmed
        }
        .sensoryFeedback(.selection, trigger: hapticTrigger)
        .sensoryFeedback(.impact(weight: .light), trigger: boundaryHapticTrigger)
        .task {
            if provider == nil { hotKeywords = await catalog.fetchHotKeywords(limit: 8) }
            hasLoadedHotKeywords = true
        }
        .task(id: "\(submittedQuery)|\(searchNonce)") {
            await performSearch()
        }
    }

    // MARK: - Search History Chips

    private var historyChipsSection: some View {
        Section {
            WatchKeywordChipsGrid(keywords: Array(catalog.searchHistory.prefix(8)), isHighlighted: true) { keyword in
                hapticTrigger += 1
                inputText = keyword
                submitSearch(keyword)
            }
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            .listRowBackground(Color.clear)

            Button("清空搜索历史", role: .destructive) {
                hapticTrigger += 1
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    catalog.clearSearchHistory()
                }
            }
            .font(.caption2)
        } header: {
            Text("最近搜索")
        }
    }

    // MARK: - Hot Keyword Chips

    private var hotKeywordsSection: some View {
        Section("热门搜索") {
            WatchKeywordChipsGrid(keywords: hotKeywords, isHighlighted: false) { keyword in
                hapticTrigger += 1
                inputText = keyword
                submitSearch(keyword)
            }
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            .listRowBackground(Color.clear)
        }
    }

    // MARK: - Aggregated Track Results

    private var searchResultsSection: some View {
        Section("搜索结果") {
            if provider == nil, let warning = catalog.lastWarning, !isSearching {
                Text(warning)
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
                    .transition(.opacity)
            }

            if isSearching {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .transition(.opacity)
                    .accessibilityLabel("正在聚合搜索")
            } else if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(WatchTheme.secondaryText)
                    .transition(.opacity)
                Button("重试") {
                    searchNonce += 1
                }
                .transition(.opacity)
            } else if results.isEmpty {
                Text("未找到与“\(submittedQuery)”相关的结果")
                    .font(.footnote)
                    .foregroundStyle(WatchTheme.secondaryText)
                    .transition(.opacity)
            } else {
                ForEach(Array(results.enumerated()), id: \.element.id) { index, track in
                    Button {
                        hapticTrigger += 1
                        coordinator.play(results, startingAt: index, onWatch: true)
                        router.openNowPlaying(subPage: .controls)
                    } label: {
                        WatchTrackRowView(
                            track: track,
                            isCurrent: coordinator.currentTrack?.id == track.id,
                            showsProvider: true,
                            isOffline: offlineManager.isOffline(track),
                            downloadProgress: offlineManager.activeDownloads[track.id]
                        )
                    }
                    .watchTrackOfflineActions(
                        track: track,
                        isOffline: offlineManager.isOffline(track),
                        onDownload: { Task { await downloader.downloadTrack(track) } },
                        onRemove: { Task { await offlineManager.removeTrack(trackID: track.id) } }
                    )
                    .onAppear {
                        if index == 0 || index == results.count - 1 {
                            boundaryHapticTrigger += 1
                        }
                    }
                }
            }
        }
    }

    // MARK: - Search Execution

    private func submitSearch(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if submittedQuery == trimmed {
            searchNonce += 1
        } else {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                submittedQuery = trimmed
            }
        }
    }

    private func performSearch() async {
        let query = submittedQuery
        guard !query.isEmpty else {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                results = []
                errorMessage = nil
                isSearching = false
            }
            return
        }

        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            isSearching = true
            errorMessage = nil
            results = []
        }
        let startedAt = Date()
        defer {
            if !Task.isCancelled {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    isSearching = false
                }
            }
        }

        do {
            let tracks = try await catalog.search(query: query, provider: provider)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                results = tracks
            }
            let latencyMs = max(0, Int((Date().timeIntervalSince(startedAt) * 1_000).rounded()))
            let failedCount = provider == nil ? catalog.searchFailedProviders.count : 0
            trackSearchExecuted(
                resultStatus: tracks.isEmpty ? "empty" : "hit",
                failedProviderCount: failedCount,
                latencyMs: latencyMs
            )
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                errorMessage = error.localizedDescription
            }
            let latencyMs = max(0, Int((Date().timeIntervalSince(startedAt) * 1_000).rounded()))
            trackSearchExecuted(
                resultStatus: "error",
                failedProviderCount: provider == nil ? max(catalog.searchFailedProviders.count, 1) : 1,
                latencyMs: latencyMs
            )
        }
    }

    private func trackSearchExecuted(
        resultStatus: String,
        failedProviderCount: Int,
        latencyMs: Int
    ) {
        var properties: [String: TelemetryValue] = [
            "scope": .string(provider == nil ? "all" : "single_platform"),
            "search_tab": .string("songs"),
            "result_status": .string(resultStatus),
            "failed_provider_count": .int(max(0, failedProviderCount)),
            "latency_bucket": .string(TelemetryBuckets.latency(ms: latencyMs)),
        ]
        if let provider {
            properties["target_platform"] = .string(provider.rawValue)
        }
        TelemetryManager.shared.track(.searchExecuted, properties: properties)
    }
}

// MARK: - Keyword Chip Grid

private struct WatchKeywordChipsGrid: View {
    let keywords: [String]
    let isHighlighted: Bool
    let onSelect: (String) -> Void

    private let columns = [
        GridItem(.adaptive(minimum: 64), spacing: 6)
    ]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
            ForEach(keywords, id: \.self) { keyword in
                Button {
                    onSelect(keyword)
                } label: {
                    Text(keyword)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(WatchTheme.primaryText)
                        .lineLimit(1)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity)
                        .background(
                            isHighlighted ? WatchTheme.accent.opacity(0.22) : WatchTheme.secondarySurface,
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("搜索关键词 \(keyword)")
                .accessibilityHint("立即搜索")
            }
        }
    }
}
