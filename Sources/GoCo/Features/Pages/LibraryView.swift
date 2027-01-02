#if os(iOS)
import SwiftUI
#if os(iOS)
import GoCoMusicKit
import UniformTypeIdentifiers
#endif

// The same library page is used by phone tabs and compact windows.

struct LibraryView: View {
    @Binding var showLogin: Bool
    @Environment(\.openDestination) private var openDestination
    @Environment(\.openGuideTab) private var openGuideTab
    @Environment(\.openGuideDestination) private var openGuideDestination
    @EnvironmentObject private var account: AccountStore
    @ObservedObject private var aggregate = AggregateMode.shared
    @ObservedObject private var downloads = DownloadManager.shared
    @ObservedObject private var recentHistory = LocalPlaybackHistory.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showSettings = false
    @State private var selectedAccountProvider: MusicProvider?
    #if os(iOS)
    @State private var localRecords: [LocalTrackRecord] = []
    @StateObject private var fileImporter = FilePicker()
    private let importer = LocalAudioImporter()
    #endif

    var phoneLayout = PhonePageLayout()
    private var isPhone: Bool { phoneLayout.isEnabled }

    var body: some View {
        Group {
            if isPhone {
                phonePage
            } else {
                tabletPage
            }
        }
        .textCase(nil)
        .appTabRootNavigationTitle(String(localized: "资料库"))
        .panelRefresh(key: "ios-library:\(account.sessionRevision):\(account.libraryRevision):\(SidebarResources.playbackRevision)") { force in
            #if os(iOS)
            localRecords = await LocalTrackLibrary.shared.all()
            #endif
            await LocalPlaybackHistory.shared.load()
            async let saved: Void = AggregateCollections.shared.refresh(force: force)
            await refresh(force: force)
            await saved
        }
        #if os(iOS)
        .filePickerHost(fileImporter)
        .task {
            localRecords = await LocalTrackLibrary.shared.all()
            await LocalPlaybackHistory.shared.load()
        }
        .onAppear {
            Task { localRecords = await LocalTrackLibrary.shared.all() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .gocoLocalLibraryDidChange).receive(on: DispatchQueue.main)) { _ in
            Task { localRecords = await LocalTrackLibrary.shared.all() }
        }
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("设置")
            }
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                SettingsView()
                    .navigationTitle("设置")
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") {
                                showSettings = false
                            }
                        }
                    }
            }
            .environment(\.openDestination, { destination in
                showSettings = false
                openDestination(destination)
            })
            .environment(\.openGuideTab, { tab in
                showSettings = false
                openGuideTab(tab)
            })
            .environment(\.openGuideDestination, { destination in
                showSettings = false
                openGuideDestination(destination)
            })
        }
    }

    private func refresh(force: Bool) async {
        if account.provider.supports(.profileStatistics), account.authenticatedAccountID != nil {
            if isPhone { await account.refreshSublists(force: force) }
            return
        }
        await account.refreshLibrary(force: force)
        if account.provider.supports(.collectionArtists) { await account.refreshSublists(force: force) }
    }

    private var phonePage: some View {
        ProfileDetailPage() {
            // Its own stack, so the title can lift it; same spacing as the page's.
            VStack(alignment: .leading, spacing: Theme.Spacing.largeSection) {
                AppTabRootTitleHeader(pageGapBelow: Theme.Spacing.component)
                if account.provider.supports(.accountSync) { SyncedLoginButtons() }
                phoneStatusBanner
                    .padding(.horizontal, phoneLayout.contentInset)
                phoneNavigationList
                    .padding(.horizontal, phoneLayout.contentInset)
                phoneContentSections
                PlayerClearanceSpacer()
            }
            .appTabRootTitleLift()
        }
    }

    private struct LibraryNavRow: Identifiable {
        let id: String
        let title: String
        let icon: String
        let count: Int?
        let action: () -> Void
    }

    private var phoneNavRows: [LibraryNavRow] {
        var rows: [LibraryNavRow] = []
        #if os(iOS)
        rows.append(LibraryNavRow(
            id: "library.row.localMusic",
            title: String(localized: "本地音乐"),
            icon: "music.note.house",
            count: localRecords.count,
            action: { openDestination(.localMusic) }
        ))
        #endif
        rows.append(LibraryNavRow(
            id: "library.row.downloads",
            title: String(localized: "已下载"),
            icon: "arrow.down.circle",
            count: downloads.downloadedTracks.count,
            action: { openPhoneShortcut(.downloaded, requiresLogin: false) }
        ))
        rows.append(LibraryNavRow(
            id: "library.row.recents",
            title: String(localized: "最近播放"),
            icon: "clock",
            count: recentHistory.records.count,
            action: { openPhoneShortcut(.recents, requiresLogin: false) }
        ))
        if !aggregate.providers.isEmpty {
            rows.append(LibraryNavRow(
                id: "library.row.collections",
                title: String(localized: "我的收藏"),
                icon: "star",
                count: nil,
                action: { openPhoneShortcut(.collections, requiresLogin: false) }
            ))
        }
        if aggregate.hasCloud {
            rows.append(LibraryNavRow(
                id: "library.row.cloud",
                title: String(localized: "音乐云盘"),
                icon: "icloud",
                count: nil,
                action: { openPhoneShortcut(.cloud) }
            ))
        }
        if account.provider.supports(.playRanking) {
            rows.append(LibraryNavRow(
                id: "library.row.playRanking",
                title: String(localized: "播放排行"),
                icon: "chart.bar",
                count: nil,
                action: { openPhoneShortcut(.playRanking) }
            ))
        }
        return rows
    }

    private var phoneStatusBanner: some View {
        LibraryPhoneStatusBanner(
            entries: LibraryAccountEntry.enabled,
            selection: $selectedAccountProvider,
            loginProvider: aggregate.order.first(where: { $0.supports(.login) }),
            onOpenSettings: { showSettings = true },
            onLogin: { showLogin = true },
            onManagePlugins: { openDestination(.plugins) }
        )
    }

    private var phoneNavigationList: some View {
        let rows = phoneNavRows
        return VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                Button(action: row.action) {
                    HStack(spacing: Theme.Spacing.control) {
                        Image(systemName: row.icon)
                            .font(.system(size: 20, weight: .regular))
                            .foregroundStyle(Theme.accent)
                            .frame(width: 28, alignment: .center)
                        Text(row.title)
                            .font(.body)
                            .foregroundStyle(.primary)
                        Spacer()
                        if let count = row.count, count > 0 {
                            Text("\(count)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .contentTransition(reduceMotion ? .identity : .numericText())
                                .transition(.opacity)
                        }
                        DisclosureChevron()
                    }
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                    .animation(reduceMotion ? nil : AppAnimation.snappy, value: row.count)
                }
                .buttonStyle(.rowPress)
                .accessibilityIdentifier(row.id)

                if index < rows.count - 1 {
                    Divider()
                        .padding(.leading, 40)
                }
            }
        }
        .contentCrossfade(on: rows.map(\.id))
    }

    @ViewBuilder
    private var phoneContentSections: some View {
        Group {
            if !aggregate.providers.isEmpty {
                AggregateLibrarySections()
                    .transition(.opacity)
            } else {
                #if os(iOS)
                if localRecords.isEmpty {
                    localEmptyOnboardingCard
                        .padding(.horizontal, phoneLayout.contentInset)
                        .transition(.opacity)
                } else {
                    recentlyAddedLocalSection
                        .padding(.horizontal, phoneLayout.contentInset)
                        .transition(.opacity)
                }
                #endif
            }
        }
        .contentCrossfade(on: aggregate.providers.isEmpty)
        .contentCrossfade(on: localRecords.isEmpty)
    }

    #if os(iOS)
    private var localEmptyOnboardingCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.control) {
            Text("开始建立你的资料库")
                .font(.headline)
            Text("导入本地 MP3、M4A 或 FLAC 文件即可离线收听并传输至 Apple Watch，或安装插件以接入在线音乐。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack(spacing: Theme.Spacing.control) {
                Button(action: presentLocalImport) {
                    Label("导入本地音乐", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .accessibilityIdentifier("library.emptyImport")

                Button {
                    openDestination(.plugins)
                } label: {
                    Label("插件", systemImage: "puzzlepiece.extension")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("library.emptyPlugins")
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.Spacing.component)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground).opacity(0.65),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
        )
    }

    private var recentlyAddedLocalSection: some View {
        let recent = Array(localRecords.sorted { $0.addedAt > $1.addedAt }.prefix(6))
        let columns = [
            GridItem(.flexible(), spacing: 14),
            GridItem(.flexible(), spacing: 14)
        ]
        return VStack(alignment: .leading, spacing: Theme.Spacing.control) {
            Button {
                openDestination(.localMusic)
            } label: {
                HStack(spacing: Theme.Spacing.tight) {
                    Text("最近添加")
                        .font(Theme.Typography.sectionTitle.weight(.semibold))
                        .foregroundStyle(.primary)
                    DisclosureChevron()
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.headerPress)

            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(recent) { record in
                    Button {
                        AppHaptics.lightImpact()
                        PlayerService.shared.play(tracks: recent.map(\.track), source: .none, startAt: record.track)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            GoCoCover(url: record.artworkURL(in: LocalTrackLibrary.shared.directory))
                                .aspectRatio(1, contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous))
                            Text(record.track.name)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(record.track.artistNames)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.cardPress)
                }
            }
        }
    }
    #endif

    private var tabletPage: some View {
        List {
            Section {
                if account.provider.supports(.accountSync) { SyncedLoginButtons() }
                accountHeader
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 16, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }

            if !aggregate.providers.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: Theme.Spacing.section) { AggregateLibrarySections() }
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }

            #if os(iOS)
            Section {
                localMusicSection
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            #endif

            Section {
                PlayerClearanceSpacer()
                    .listRowBackground(Color.clear)
            }
        }
    }

    private var accountHeader: some View {
        LibraryAccountHeader(
            entries: LibraryAccountEntry.enabled,
            loginProvider: aggregate.order.first(where: { $0.supports(.login) }),
            hasCloud: aggregate.hasCloud,
            onLogin: { showLogin = true },
            onManagePlugins: { showSettings = true },
            onCloud: { openPhoneShortcut(.cloud) },
            onRecents: { openPhoneShortcut(.recents, requiresLogin: false) },
            onDownloads: { openPhoneShortcut(.downloaded, requiresLogin: false) }
        ) {
            profileMoreActions
        }
    }

    #if os(iOS)
    private var localMusicSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.control) {
            HStack {
                Button {
                    openDestination(.localMusic)
                } label: {
                    HStack(spacing: Theme.Spacing.tight) {
                        Text(localRecords.isEmpty ? "本地音乐" : "本地音乐（\(localRecords.count)）")
                            .font(Theme.Typography.sectionTitle.weight(.semibold))
                            .foregroundStyle(.primary)
                        DisclosureChevron()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.headerPress)
                .accessibilityIdentifier("library.tablet.localMusic")
                Spacer()
                Button(action: presentLocalImport) {
                    Label("导入", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                }
                .buttonStyle(.pressable)
            }
            if localRecords.isEmpty {
                Text("支持导入 MP3、M4A 或 FLAC 文件，无需账户即可收听并传输至 Apple Watch。")
                    .font(Theme.Typography.secondary)
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
            } else {
                VStack(spacing: 1) {
                    ForEach(localRecords.prefix(5)) { record in
                        HStack(spacing: Theme.Spacing.control) {
                            Button {
                                AppHaptics.lightImpact()
                                let tracks = localRecords.map(\.track)
                                PlayerService.shared.play(tracks: tracks, source: .none, startAt: record.track)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(record.track.name)
                                        .font(Theme.Typography.trackTitle)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(record.track.artistNames)
                                        .font(Theme.Typography.secondary)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.rowPress)

                            Button {
                                AppHaptics.lightImpact()
                                Task {
                                    await WatchCompanionBridge.shared.enqueueTracksForWatch([record.track])
                                    ToastCenter.shared.show(String(localized: "已将“\(record.track.name)”加入 Apple Watch 传输队列"))
                                }
                            } label: {
                                Image(systemName: "applewatch.and.arrow.forward")
                                    .foregroundStyle(Theme.accent)
                                    .frame(minWidth: 32, minHeight: 32)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("传输至 Apple Watch：\(record.track.name)")
                        }
                        .padding(.vertical, 8)
                    }
                    if localRecords.count > 5 {
                        Button {
                            openDestination(.localMusic)
                        } label: {
                            HStack {
                                Text("查看全部 \(localRecords.count) 首")
                                    .font(Theme.Typography.secondary.weight(.medium))
                                    .foregroundStyle(Theme.accent)
                                Spacer()
                                DisclosureChevron()
                            }
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.rowPress)
                    }
                }
                .transition(.opacity)
            }
        }
        .contentCrossfade(on: localRecords.isEmpty)
    }

    private func presentLocalImport() {
        let types = [UTType.mp3, .mpeg4Audio] + [UTType(filenameExtension: "flac")].compactMap { $0 }
        fileImporter.present(types, asCopy: true, allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            Task {
                var importedCount = 0
                for url in urls {
                    guard let format = LocalAudioImporter.format(for: url),
                          let imported = try? await importer.importFile(at: url) else { continue }
                    await LocalTrackLibrary.shared.recordImport(imported, format: format)
                    importedCount += 1
                }
                localRecords = await LocalTrackLibrary.shared.all()
                AppHaptics.importCompleted(imported: importedCount, total: urls.count)
                if importedCount > 0 {
                    NotificationCenter.default.post(name: .gocoLocalLibraryDidChange, object: nil)
                    ToastCenter.shared.show(String(localized: "已导入 \(importedCount) 首本地音乐"))
                }
            }
        }
    }
    #endif

    private func openPhoneShortcut(_ destination: Destination, requiresLogin: Bool = true) {
        if requiresLogin && !account.hasAuthCookie {
            showLogin = true
        } else {
            openDestination(destination)
        }
    }

    @ViewBuilder
    private var profileMoreActions: some View {
        if !aggregate.providers.isEmpty {
            Button { openPhoneShortcut(.collections, requiresLogin: false) } label: {
                Label("我的收藏", systemImage: "star")
            }
        }
        if account.provider.supports(.playRanking), isPhone {
            Button { openPhoneShortcut(.playRanking) } label: {
                Label("播放排行", systemImage: "chart.bar")
            }
        }
    }
}

private struct LibraryPhoneStatusBanner: View {
    let entries: [LibraryAccountEntry]
    @Binding var selection: MusicProvider?
    let loginProvider: MusicProvider?
    let onOpenSettings: () -> Void
    let onLogin: () -> Void
    let onManagePlugins: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var current: LibraryAccountEntry? {
        entries.first { $0.provider == selection } ?? entries.first
    }

    var body: some View {
        Group {
            if let current {
                signedInBanner(current)
                    .transition(.opacity)
            } else if let loginProvider {
                loginBanner(loginProvider)
                    .transition(.opacity)
            } else {
                noPluginsBanner
                    .transition(.opacity)
            }
        }
        .contentCrossfade(on: current?.provider)
        .contentCrossfade(on: loginProvider != nil)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.thinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
                )
        }
        .accessibilityIdentifier("library.statusBanner")
    }

    private func signedInBanner(_ current: LibraryAccountEntry) -> some View {
        HStack(spacing: Theme.Spacing.control) {
            avatarStack
            Button(action: onOpenSettings) {
                HStack(spacing: Theme.Spacing.control) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(current.nickname)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(entries.count > 1
                             ? "\(current.provider.name) · \(String(localized: "共 \(entries.count) 个账户"))"
                             : current.provider.name)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .id(current.provider)
                    .transition(.opacity)
                    Spacer(minLength: 4)
                    DisclosureChevron()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.rowPress)
        }
    }

    private func loginBanner(_ provider: MusicProvider) -> some View {
        Button(action: onLogin) {
            HStack(spacing: Theme.Spacing.control) {
                PlatformMark(provider: provider, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("登录\(provider.name)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("同步播放列表、收藏与播放记录")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text("登录")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Theme.accent, in: Capsule())
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.cardPress)
    }

    private var noPluginsBanner: some View {
        Button(action: onManagePlugins) {
            HStack(spacing: Theme.Spacing.control) {
                Image(systemName: "puzzlepiece.extension")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 34, height: 34)
                    .background(Theme.accent.opacity(0.12), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text("插件扩展")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("安装插件以连接在线音乐平台")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text("安装插件")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                DisclosureChevron()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.cardPress)
    }

    private var avatarStack: some View {
        let side: CGFloat = 36
        let step: CGFloat = 10
        let maxBehind = 2
        let behind = min(max(entries.count - 1, 0), maxBehind)
        let activeIndex = entries.firstIndex { $0.provider == current?.provider } ?? 0

        return ZStack(alignment: .leading) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { offset, entry in
                let depth = (offset - activeIndex + entries.count) % entries.count
                if depth <= behind {
                    CachedAsyncImage(url: entry.avatarURL.flatMap(URL.init(string:))) {
                        ZStack {
                            Color.secondary.opacity(0.2)
                            Image(systemName: "person.fill")
                                .font(.system(size: side * 0.45))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: side, height: side)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(.background, lineWidth: depth == 0 ? 0 : 1.5))
                    .offset(x: CGFloat(depth) * step)
                    .zIndex(Double(entries.count - depth))
                }
            }
        }
        .frame(width: side + CGFloat(behind) * step, height: side, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture {
            guard entries.count > 1 else {
                onOpenSettings()
                return
            }
            let nextIndex = (activeIndex + 1) % entries.count
            withAnimation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.85)) {
                selection = entries[nextIndex].provider
            }
        }
    }
}
#endif
