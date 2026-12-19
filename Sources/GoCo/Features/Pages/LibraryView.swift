import SwiftUI
#if os(iOS)
import GoCoMusicKit
import UniformTypeIdentifiers
#endif

// The same library page is used by phone tabs and compact windows.

struct LibraryView: View {
    @Binding var showLogin: Bool
    @Environment(\.openDestination) private var openDestination
    @EnvironmentObject private var account: AccountStore
    @ObservedObject private var aggregate = AggregateMode.shared
    @State private var showSettings = false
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
        .appTabRootNavigationTitle(String(localized: "音乐库"))
        .panelRefresh(key: "ios-library:\(account.sessionRevision):\(account.libraryRevision):\(SidebarResources.playbackRevision)") { force in
            #if os(iOS)
            localRecords = await LocalTrackLibrary.shared.all()
            #endif
            async let saved: Void = AggregateCollections.shared.refresh(force: force)
            await refresh(force: force)
            await saved
        }
        #if os(iOS)
        .filePickerHost(fileImporter)
        .task {
            localRecords = await LocalTrackLibrary.shared.all()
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
            VStack(alignment: .leading, spacing: Theme.Spacing.section) {
                // The section spacing, then the account header's top padding.
                AppTabRootTitleHeader(pageGapBelow: Theme.Spacing.section + Theme.Spacing.component)
                if account.provider.supports(.accountSync) { SyncedLoginButtons() }
                accountHeader
                    .padding(.horizontal, phoneLayout.contentInset)
                    .padding(.top, Theme.Spacing.component)
                if !aggregate.providers.isEmpty { AggregateLibrarySections() }
                #if os(iOS)
                localMusicSection
                    .padding(.horizontal, phoneLayout.contentInset)
                #endif
                PlayerClearanceSpacer()
            }
            .appTabRootTitleLift()
        }
    }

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
                Text(localRecords.isEmpty ? "本地音乐" : "本地音乐（\(localRecords.count)）")
                    .font(Theme.Typography.sectionTitle.weight(.semibold))
                Spacer()
                Button(action: presentLocalImport) {
                    Label("导入", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                }
                .buttonStyle(.plain)
            }
            if localRecords.isEmpty {
                Text("支持导入 MP3、M4A、FLAC，无需账号即可收听与传表。")
                    .font(Theme.Typography.secondary)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 1) {
                    ForEach(localRecords.prefix(5)) { record in
                        Button {
                            let tracks = localRecords.map(\.track)
                            PlayerService.shared.play(tracks: tracks, source: .none, startAt: record.track)
                        } label: {
                            HStack(spacing: Theme.Spacing.control) {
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
                                Spacer()
                                Image(systemName: "applewatch.and.arrow.forward")
                                    .foregroundStyle(Theme.accent)
                                    .onTapGesture {
                                        Task {
                                            await WatchCompanionBridge.shared.enqueueTracksForWatch([record.track])
                                            ToastCenter.shared.show(String(localized: "已将「\(record.track.name)」加入传表队列"))
                                        }
                                    }
                            }
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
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
                if importedCount > 0 {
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
