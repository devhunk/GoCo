import GoCoMusicKit
import SwiftUI

#if os(iOS)
extension Notification.Name {
    static let gocoPlaylistsDidChange = Notification.Name("goco.playlists.didChange")
}

/// Adds the current track to a playlist owned by GoCo. Platform playlists stay
/// in the existing account picker so the two membership models never blur.
struct GoCoAddToPlaylistSheet: View {
    let track: Track

    @EnvironmentObject private var toast: ToastCenter
    @Environment(\.dismiss) private var dismiss
    @State private var playlists: [GoCoPlaylist] = []
    @State private var member: GoCoPlaylistMember?
    @State private var query = ""
    @State private var newName = ""
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var showsSaveError = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var filtered: [GoCoPlaylist] {
        playlists.filter {
            query.isEmpty || $0.name.localizedStandardContains(query)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if member != nil {
                        HStack(spacing: 12) {
                            GoCoPlaylistArtwork(url: track.album.picUrl.flatMap(URL.init(string:)))
                                .frame(width: 48, height: 48)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(track.name).font(.headline).lineLimit(2)
                                Text(track.artistNames).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    } else if isLoading {
                        ProgressView("正在读取歌曲…")
                    } else {
                        Text("找不到本地文件，请重新导入后再添加到播放列表。")
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    HStack {
                        TextField("新播放列表名称", text: $newName)
                            .disabled(member == nil || isSaving)
                            .onSubmit(createPlaylist)
                        Button("创建", action: createPlaylist)
                            .disabled(trimmedNewName.isEmpty || member == nil || isSaving)
                    }
                } footer: {
                    Text("添加后仍需在“传输”中选择并传输至 Apple Watch；待手表接收并确认后，即视为完成同步。")
                }

                Section {
                    ForEach(filtered) { playlist in
                        Button {
                            toggleMembership(in: playlist)
                        } label: {
                            HStack(spacing: 12) {
                                GoCoPlaylistArtwork(url: coverURL(for: playlist))
                                    .frame(width: 44, height: 44)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(playlist.name).foregroundStyle(.primary)
                                    Text("\(playlist.members.count) 首")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                        .contentTransition(reduceMotion ? .identity : .numericText())
                                }
                                Spacer()
                                SelectionCheckmarkIcon(isSelected: containsCurrentTrack(playlist), size: 22,
                                                       selectedColor: .accentColor)
                                    .opacity(containsCurrentTrack(playlist) ? 1 : 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .animation(reduceMotion ? nil : AppAnimation.snappy, value: containsCurrentTrack(playlist))
                        .disabled(member == nil || isSaving)
                        .accessibilityLabel(containsCurrentTrack(playlist)
                            ? "从“\(playlist.name)”移除"
                            : "添加到“\(playlist.name)”")
                    }
                } header: {
                    HStack {
                        Text("GoCo 播放列表")
                        Spacer()
                        if playlists.count > 6 {
                            TextField("搜索", text: $query)
                                .textFieldStyle(.roundedBorder)
                                .frame(maxWidth: 150)
                        }
                    }
                } footer: {
                    if playlists.isEmpty, !isLoading {
                        Text("尚无 GoCo 播放列表，可在上方新建。")
                    }
                }
            }
            .navigationTitle("添加到 GoCo 播放列表")
            .alert("无法保存播放列表", isPresented: $showsSaveError) {
                Button("好", role: .cancel) {}
            } message: {
                Text("请稍后重试。")
            }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .overlay {
                if isSaving {
                    ProgressView().controlSize(.regular)
                        .padding(16)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .animation(reduceMotion ? nil : AppAnimation.standard, value: isSaving)
            .animation(reduceMotion ? nil : AppAnimation.standard, value: filtered.map(\.id))
            .loadingCrossfade(isLoading)
            .task {
                await load()
            }
        }
    }

    private var trimmedNewName: String {
        newName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func load() async {
        if track.isGoCoLocal {
            if let record = await LocalTrackLibrary.shared.record(for: track.id) {
                let url = record.audioURL(in: LocalTrackLibrary.shared.directory)
                if FileManager.default.fileExists(atPath: url.path) {
                    member = GoCoPlaylistMember(record: record)
                }
            }
        } else {
            member = GoCoPlaylistMember(platformTrack: track)
        }
        playlists = await GoCoPlaylistStore.shared.all()
        isLoading = false
    }

    private func matchesMember(_ existing: GoCoPlaylistMember, target: GoCoPlaylistMember) -> Bool {
        if let lhs = existing.stableKey, let rhs = target.stableKey {
            return lhs == rhs
        }
        return existing.trackID == target.trackID
    }

    private func containsCurrentTrack(_ playlist: GoCoPlaylist) -> Bool {
        guard let member else { return false }
        return playlist.members.contains { matchesMember($0, target: member) }
    }

    private func coverURL(for playlist: GoCoPlaylist) -> URL? {
        playlist.members.lazy.compactMap {
            $0.platformTrack?.album.picUrl.flatMap(URL.init(string:))
        }.first
    }

    private func createPlaylist() {
        guard let member, !trimmedNewName.isEmpty, !isSaving else { return }
        isSaving = true
        Task {
            guard let created = await GoCoPlaylistStore.shared.createIfPossible(
                name: trimmedNewName,
                members: [member]
            ) else {
                isSaving = false
                showsSaveError = true
                return
            }
            let bridge = WatchCompanionBridge.shared
            if bridge.isPaired && bridge.isWatchAppInstalled {
                await bridge.pushPlaylistToWatch(created, includeAudio: false)
            } else {
                bridge.markPlaylistDirty(created.id)
            }
            withAnimation(reduceMotion ? nil : AppAnimation.standard) {
                playlists.insert(created, at: 0)
            }
            AppHaptics.notification(.success)
            newName = ""
            isSaving = false
            NotificationCenter.default.post(name: .gocoPlaylistsDidChange, object: nil)
            toast.show(String(localized: "已添加到“\(created.name)”"))
        }
    }

    private func toggleMembership(in playlist: GoCoPlaylist) {
        guard let member, !isSaving else { return }
        isSaving = true
        let removing = containsCurrentTrack(playlist)
        Task {
            let previous = await GoCoPlaylistStore.shared.playlist(id: playlist.id)
            let updated: GoCoPlaylist?
            let didChange: Bool
            var removedTrackIDs: Set<Int> = []
            if removing {
                let targetIDs = Set((previous?.members ?? []).filter { matchesMember($0, target: member) }.map(\.trackID))
                if let previous, !targetIDs.isEmpty {
                    updated = await GoCoPlaylistStore.shared.removeMembers(
                        id: playlist.id,
                        trackIDs: targetIDs
                    )
                    if let updated {
                        let beforeIDs = Set(previous.members.map(\.trackID))
                        let afterIDs = Set(updated.members.map(\.trackID))
                        removedTrackIDs = beforeIDs.subtracting(afterIDs)
                        didChange = !removedTrackIDs.isEmpty
                    } else {
                        didChange = false
                    }
                } else {
                    updated = previous
                    didChange = false
                }
            } else {
                updated = await GoCoPlaylistStore.shared.addMembers(
                    id: playlist.id,
                    [member]
                )
                if let updated {
                    let beforeCount = previous?.members.count ?? playlist.members.count
                    didChange = updated.members.count != beforeCount
                } else {
                    didChange = false
                }
            }
            guard let updated else {
                isSaving = false
                showsSaveError = true
                return
            }
            if let index = playlists.firstIndex(where: { $0.id == updated.id }) {
                withAnimation(reduceMotion ? nil : AppAnimation.snappy) {
                    playlists[index] = updated
                }
            }
            if didChange {
                AppHaptics.selection()
                let bridge = WatchCompanionBridge.shared
                if removing {
                    for trackID in removedTrackIDs {
                        bridge.noteMemberRemoved(trackID: trackID, from: updated.id)
                    }
                }
                bridge.markPlaylistDirty(updated.id)
                if bridge.isPaired && bridge.isWatchAppInstalled {
                    await bridge.pushPlaylistToWatch(updated, includeAudio: false)
                }
                NotificationCenter.default.post(name: .gocoPlaylistsDidChange, object: nil)
                toast.show(removing
                    ? String(localized: "已从“\(playlist.name)”移除")
                    : String(localized: "已添加到“\(playlist.name)”"))
            }
            isSaving = false
        }
    }
}

private struct GoCoPlaylistArtwork: View {
    let url: URL?

    var body: some View {
        AsyncImage(url: url) { phase in
            if case .success(let image) = phase {
                image.resizable().scaledToFill()
            } else {
                ZStack {
                    Color.accentColor.opacity(0.16)
                    Image(systemName: "music.note.list")
                        .foregroundStyle(.tint)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityHidden(true)
    }
}
#endif
