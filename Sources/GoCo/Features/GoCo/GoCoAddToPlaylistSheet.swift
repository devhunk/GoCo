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
                        Text("本地文件已不存在，请重新导入后再加入歌单")
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    HStack {
                        TextField("新歌单名称", text: $newName)
                            .disabled(member == nil || isSaving)
                            .onSubmit(createPlaylist)
                        Button("创建", action: createPlaylist)
                            .disabled(trimmedNewName.isEmpty || member == nil || isSaving)
                    }
                } footer: {
                    Text("加入后仍需在 GoCo 首页选择并传表，手表收到音频并回执后才算已装好。")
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
                                }
                                Spacer()
                                SelectionCheckmarkIcon(isSelected: containsCurrentTrack(playlist), size: 22,
                                                       selectedColor: .accentColor)
                                    .opacity(containsCurrentTrack(playlist) ? 1 : 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .animation(reduceMotion ? nil : AppAnimation.snappy, value: containsCurrentTrack(playlist))
                        .disabled(member == nil || isSaving)
                        .accessibilityLabel(containsCurrentTrack(playlist)
                            ? "从 \(playlist.name) 移除"
                            : "加入 \(playlist.name)")
                    }
                } header: {
                    HStack {
                        Text("GoCo 歌单")
                        Spacer()
                        if playlists.count > 6 {
                            TextField("搜索", text: $query)
                                .textFieldStyle(.roundedBorder)
                                .frame(maxWidth: 150)
                        }
                    }
                } footer: {
                    if playlists.isEmpty, !isLoading {
                        Text("还没有 GoCo 歌单，可在上方新建。")
                    }
                }
            }
            .navigationTitle("加入 GoCo 歌单")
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

    private func containsCurrentTrack(_ playlist: GoCoPlaylist) -> Bool {
        guard let member else { return false }
        return playlist.members.contains { existing in
            if let lhs = existing.stableKey, let rhs = member.stableKey {
                return lhs == rhs
            }
            return existing.trackID == member.trackID
        }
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
            let created = await GoCoPlaylistStore.shared.create(
                name: trimmedNewName,
                members: [member]
            )
            let bridge = WatchCompanionBridge.shared
            if bridge.isPaired && bridge.isWatchAppInstalled {
                await bridge.pushPlaylistToWatch(created, includeAudio: false)
            } else {
                bridge.markPlaylistDirty(created.id)
            }
            withAnimation(reduceMotion ? nil : AppAnimation.standard) {
                playlists.insert(created, at: 0)
            }
            newName = ""
            isSaving = false
            NotificationCenter.default.post(name: .gocoPlaylistsDidChange, object: nil)
            toast.show(String(localized: "已加入“\(created.name)”"))
        }
    }

    private func toggleMembership(in playlist: GoCoPlaylist) {
        guard let member, !isSaving else { return }
        isSaving = true
        let removing = containsCurrentTrack(playlist)
        Task {
            let updated = removing
                ? await GoCoPlaylistStore.shared.removeMembers(
                    id: playlist.id,
                    trackIDs: [member.trackID]
                )
                : await GoCoPlaylistStore.shared.addMembers(
                    id: playlist.id,
                    [member]
                )
            if let updated, let index = playlists.firstIndex(where: { $0.id == updated.id }) {
                withAnimation(reduceMotion ? nil : AppAnimation.snappy) {
                    playlists[index] = updated
                }
            }
            if let updated {
                let bridge = WatchCompanionBridge.shared
                if removing {
                    bridge.noteMemberRemoved(trackID: member.trackID, from: updated.id)
                }
                bridge.markPlaylistDirty(updated.id)
                if bridge.isPaired && bridge.isWatchAppInstalled {
                    await bridge.pushPlaylistToWatch(updated, includeAudio: false)
                }
            }
            isSaving = false
            NotificationCenter.default.post(name: .gocoPlaylistsDidChange, object: nil)
            toast.show(removing
                ? String(localized: "已从“\(playlist.name)”移除")
                : String(localized: "已加入“\(playlist.name)”"))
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
