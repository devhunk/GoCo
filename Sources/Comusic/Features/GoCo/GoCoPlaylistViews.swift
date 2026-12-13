#if os(iOS)
import ComusicMusicKit
import SwiftUI

/// Reads and edits GoCo's own playlists. The store is the source of truth;
/// the bridge only carries a copy to the watch, so a playlist exists and
/// remains editable whether or not a watch is paired.
@MainActor
final class GoCoPlaylistModel: ObservableObject {
    @Published private(set) var playlists: [GoCoPlaylist] = []
    @Published private(set) var records: [LocalTrackRecord] = []

    private let store = GoCoPlaylistStore.shared
    private let library = LocalTrackLibrary.shared
    /// Whether edits follow through to the watch as they happen, or wait for
    /// the next foreground / launch (`syncDirtyPlaylists`).
    private let updateWatch: Bool

    init(updateWatch: Bool = true) {
        self.updateWatch = updateWatch
    }

    func reload() async {
        playlists = await store.all()
        records = await library.all()
    }

    func recordsByID() -> [Int: LocalTrackRecord] {
        Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
    }

    func record(for trackID: Int) -> LocalTrackRecord? {
        records.first { $0.id == trackID }
    }

    /// A new playlist starts empty; the detail screen then adds songs in the
    /// order the user picks them.
    @discardableResult
    func create(name: String) async -> GoCoPlaylist? {
        let created = await store.create(name: name)
        await reload()
        return created
    }

    func rename(_ playlist: GoCoPlaylist, to name: String) async {
        let renamed = await store.rename(id: playlist.id, to: name)
        await reload()
        // The name is part of the manifest: follow the rename to the watch.
        if let renamed, renamed.name != playlist.name {
            await followUp(playlistID: playlist.id, sendsAudio: false)
        }
    }

    func delete(_ playlist: GoCoPlaylist) async {
        await store.delete(id: playlist.id)
        await reload()
        // Nothing on the watch should still be queued, and the watch's copy
        // of the membership goes with it; the audio it already stores stays.
        // Tasks that exist only because of this playlist leave the queue too:
        // another playlist still wanting a track keeps it.
        WatchCompanionBridge.shared.cancelQueuedTransfers(playlistID: playlist.id)
        await WatchCompanionBridge.shared.sendPlaylistDeletion(playlistID: playlist.id)
    }

    /// Add, remove and reorder all follow through to the watch without the
    /// user asking: the whole membership is re-sent whenever it changed, and
    /// the audio behind new members is queued at playlist priority.
    func add(_ record: LocalTrackRecord, to playlist: GoCoPlaylist) async {
        await add([record], to: playlist)
    }

    /// Adds a multi-select batch and follows it with exactly one push, not
    /// one per song.
    func add(_ records: [LocalTrackRecord], to playlist: GoCoPlaylist) async {
        guard !records.isEmpty else { return }
        let members = records.map(GoCoPlaylistMember.init(record:))
        await store.addMembers(id: playlist.id, members)
        await reload()
        await followUp(playlistID: playlist.id)
    }

    func remove(_ member: GoCoPlaylistMember, from playlist: GoCoPlaylist) async {
        await store.removeMembers(id: playlist.id, trackIDs: [member.trackID])
        await reload()
        // A member taken out of this playlist does not need to finish its
        // transfer; its slot goes back to the members that remain.
        WatchCompanionBridge.shared.noteMemberRemoved(trackID: member.trackID, from: playlist.id)
        await followUp(playlistID: playlist.id, sendsAudio: false)
    }

    func move(_ playlist: GoCoPlaylist, from source: IndexSet, to destination: Int) async {
        guard let sourceIndex = source.first else { return }
        await store.moveMember(id: playlist.id, from: sourceIndex, to: destination)
        await reload()
        // A reorder changes only the manifest: every member's audio is
        // already queued or stored.
        await followUp(playlistID: playlist.id, sendsAudio: false)
    }

    func refresh() async {
        await reload()
    }

    func playlist(id: Int) -> GoCoPlaylist? {
        playlists.first { $0.id == id }
    }

    /// Pushes the edited membership to the watch. `sendsAudio: false` is for
    /// changes to order, name or a removal: the manifest goes, but every
    /// member's audio is already queued or stored.
    private func followUp(playlistID: Int, sendsAudio: Bool = true) async {
        guard let updated = playlist(id: playlistID) else { return }
        if updateWatch {
            await WatchCompanionBridge.shared.pushPlaylistToWatch(updated, includeAudio: sendsAudio)
        } else {
            // The watch sees this edit at the next foreground or launch; only
            // the membership travels now, and the edit stays marked so the
            // catch-up cannot miss it if that queued delivery is lost.
            let bridge = WatchCompanionBridge.shared
            let refreshed = await bridge.manifestForWatch(updated)
            bridge.sendPlaylistManifest(refreshed, markDelivered: false)
            bridge.markPlaylistDirty(playlistID)
        }
    }
}

/// The playlist list: create, open, delete, and hand a playlist to the watch.
public struct GoCoPlaylistListView: View {
    @ObservedObject private var bridge = WatchCompanionBridge.shared
    @StateObject private var model = GoCoPlaylistModel()
    @State private var isNamingNew = false
    @State private var newName = ""
    @State private var confirmDeletion: GoCoPlaylist?
    /// Playlists pinned for transfer priority. Pinned audio goes ahead of
    /// ordinary playlists; pinning never changes the playlist's version.
    @State private var pinnedIDs: Set<Int> = []

    public init() {}

    public var body: some View {
        List {
            if model.playlists.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("还没有歌单", systemImage: "music.note.list")
                            .font(.headline)
                        Text("把本地导入的歌曲排成歌单，再把整个顺序传到手表。清单会先到，音频随后补上。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                }
            } else {
                Section {
                    ForEach(model.playlists) { playlist in
                        NavigationLink {
                            GoCoPlaylistDetailView(playlistID: playlist.id)
                        } label: {
                            row(playlist)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                confirmDeletion = playlist
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                            Button {
                                Task { await send(playlist) }
                            } label: {
                                Label("传到手表", systemImage: "applewatch.radiowaves.left.and.right")
                            }
                            .tint(.indigo)
                        }
                        .swipeActions(edge: .leading) {
                            Button {
                                Task { await togglePin(playlist) }
                            } label: {
                                Label(pinnedIDs.contains(playlist.id) ? "取消优先" : "优先传输",
                                      systemImage: pinnedIDs.contains(playlist.id) ? "pin.slash" : "pin")
                            }
                            .tint(.orange)
                        }
                    }
                } header: {
                    Text("歌单 · \(model.playlists.count)")
                } footer: {
                    Text("歌单按你排列的顺序传到手表；同一首歌出现在多个歌单时，手表只保存一份音频。")
                        .font(.caption)
                }
            }
        }
        .navigationTitle("歌单")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    newName = ""
                    isNamingNew = true
                } label: {
                    Label("新建歌单", systemImage: "plus")
                }
            }
        }
        .task {
            await model.reload()
            pinnedIDs = await GoCoPlaylistStore.shared.pinnedPlaylistIDs()
        }
        .alert("新建歌单", isPresented: $isNamingNew) {
            TextField("歌单名称", text: $newName)
            Button("创建") {
                let name = newName
                Task {
                    await model.create(name: name)
                }
            }
            Button("取消", role: .cancel) {}
        }
        .alert("删除歌单？", isPresented: Binding(
            get: { confirmDeletion != nil },
            set: { if !$0 { confirmDeletion = nil } }
        ), presenting: confirmDeletion) { playlist in
            Button("删除", role: .destructive) {
                confirmDeletion = nil
                Task { await model.delete(playlist) }
            }
            Button("取消", role: .cancel) { confirmDeletion = nil }
        } message: { playlist in
            Text("「\(playlist.name)」会从本机删除；手表上已保存的音频与歌单副本不受影响。")
        }
    }

    private func row(_ playlist: GoCoPlaylist) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if pinnedIDs.contains(playlist.id) {
                    Image(systemName: "pin.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .accessibilityLabel("优先传输")
                }
                Text(playlist.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
            }
            HStack(spacing: 6) {
                Text("\(playlist.members.count) 首")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let status = bridge.playlistStatuses[playlist.id] {
                    Text("· 已在手表 \(status.readyCount)/\(status.memberCount)")
                        .font(.caption)
                        .foregroundStyle(status.readyCount == status.memberCount ? .green : .secondary)
                } else if let sent = bridge.sentPlaylistVersions[playlist.id] {
                    Text(sent < playlist.version ? "· 有改动未传" : "· 已传到手表")
                        .font(.caption)
                        .foregroundStyle(sent < playlist.version ? .orange : .secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func send(_ playlist: GoCoPlaylist) async {
        await model.reload()
        guard let refreshed = model.playlist(id: playlist.id) else { return }
        await bridge.pushPlaylistToWatch(refreshed)
    }

    private func togglePin(_ playlist: GoCoPlaylist) async {
        let pinned = !pinnedIDs.contains(playlist.id)
        _ = await GoCoPlaylistStore.shared.setPinned(pinned, id: playlist.id)
        pinnedIDs = await GoCoPlaylistStore.shared.pinnedPlaylistIDs()
        await bridge.notePinnedPlaylistsChanged()
    }
}

/// One playlist: ordered members, add from the local library, reorder,
/// remove, and send the manifest (plus the audio behind each member) to the
/// watch.
public struct GoCoPlaylistDetailView: View {
    @ObservedObject private var bridge = WatchCompanionBridge.shared
    @StateObject private var model = GoCoPlaylistModel()
    @State private var isAddingSongs = false
    @State private var isRenaming = false
    @State private var renameText = ""
    @State private var sendMessage: String?

    private let playlistID: Int

    public init(playlistID: Int) {
        self.playlistID = playlistID
    }

    private var playlist: GoCoPlaylist? {
        model.playlist(id: playlistID)
    }

    public var body: some View {
        List {
            if let playlist {
                Section {
                    header(playlist)
                }

                Section {
                    ForEach(playlist.members) { member in
                        memberRow(member)
                    }
                    .onDelete { offsets in
                        Task {
                            for index in offsets where playlist.members.indices.contains(index) {
                                await model.remove(playlist.members[index], from: playlist)
                            }
                        }
                    }
                    .onMove { source, destination in
                        Task { await model.move(playlist, from: source, to: destination) }
                    }
                } header: {
                    Text("歌曲 · \(playlist.members.count)")
                } footer: {
                    Text("拖动可调整顺序。不在本机的成员会保留位置，但它的音频不会传到手表。")
                        .font(.caption)
                }
            } else {
                Section {
                    Text("歌单已被删除。")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(playlist?.name ?? "歌单")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                EditButton()
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button {
                        isAddingSongs = true
                    } label: {
                        Label("添加歌曲", systemImage: "plus")
                    }
                    .disabled(model.records.isEmpty)
                    Button {
                        renameText = playlist?.name ?? ""
                        isRenaming = true
                    } label: {
                        Label("重命名", systemImage: "pencil")
                    }
                    Button {
                        Task { await send() }
                    } label: {
                        Label("传到手表", systemImage: "applewatch.radiowaves.left.and.right")
                    }
                } label: {
                    Label("更多", systemImage: "ellipsis.circle")
                }
            }
        }
        .task { await model.reload() }
        .sheet(isPresented: $isAddingSongs) {
            GoCoAddSongsSheet(records: model.records) { selected in
                Task {
                    guard let playlist else { return }
                    await model.add(selected, to: playlist)
                }
            }
        }
        .alert("重命名歌单", isPresented: $isRenaming) {
            TextField("歌单名称", text: $renameText)
            Button("保存") {
                guard let playlist else { return }
                Task { await model.rename(playlist, to: renameText) }
            }
            Button("取消", role: .cancel) {}
        }
        .alert("传到手表", isPresented: Binding(
            get: { sendMessage != nil },
            set: { if !$0 { sendMessage = nil } }
        )) {
            Button("好", role: .cancel) { sendMessage = nil }
        } message: {
            Text(sendMessage ?? "")
        }
    }

    private func header(_ playlist: GoCoPlaylist) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                Task { await send() }
            } label: {
                Label("传到手表", systemImage: "applewatch.radiowaves.left.and.right")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!bridge.isPaired || !bridge.isWatchAppInstalled)

            if let status = bridge.playlistStatuses[playlist.id] {
                if status.version < playlist.version {
                    Text("手表上还是旧版本，再次传到手表即可更新。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else {
                    Text("已在手表 \(status.readyCount)/\(status.memberCount) 首可播")
                        .font(.caption)
                        .foregroundStyle(status.readyCount == status.memberCount ? .green : .secondary)
                }
            } else if bridge.sentPlaylistVersions[playlist.id] != nil {
                Text("已传到手表，等待手表确认可播数量。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("歌单清单会先传到手表，音频随后按顺序发送。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    /// Each member explains itself with the bridge's readiness: ready,
    /// transferring (with progress), or the exact reason it is not playable —
    /// plus the one next step that reason allows.
    private func memberRow(_ member: GoCoPlaylistMember) -> some View {
        let record = model.record(for: member.trackID)
        let readiness = bridge.watchReadiness(
            trackID: member.trackID,
            title: member.title,
            artist: member.artistNames,
            localAssetHash: record?.contentHash
        )
        return HStack(spacing: 12) {
            ZStack {
                Color.secondary.opacity(0.15)
                Image(systemName: record == nil ? "questionmark" : "music.note")
                    .foregroundStyle(.secondary)
            }
            .frame(width: 40, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(member.title)
                    .font(.subheadline)
                    .lineLimit(2)
                Text(member.artistNames.isEmpty ? "未知歌手" : member.artistNames)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let reasonText = readiness.reason.shortText {
                    Text(reasonText + (readiness.detail.map { " · \($0)" } ?? ""))
                        .font(.caption2)
                        .foregroundStyle(readiness.reason.isReady ? .green : .orange)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            statusIcon(for: readiness)
            if let action = readiness.reason.actionText, readiness.reason != .watchUnavailable {
                Button(action) { performMemberAction(member, readiness: readiness) }
                    .font(.caption2)
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
            }
        }
    }

    @ViewBuilder
    private func statusIcon(for readiness: WatchTrackReadiness) -> some View {
        switch readiness.reason {
        case .ready:
            Image(systemName: "applewatch")
                .font(.caption)
                .foregroundStyle(.green)
        case .transferring, .awaitingConfirmation:
            ProgressView(value: readiness.progress ?? 0)
                .frame(width: 40)
        case .noLocalFile, .notQueued:
            Image(systemName: readiness.reason.symbolName)
                .font(.caption)
                .foregroundStyle(.orange)
        default:
            Image(systemName: readiness.reason.symbolName)
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }

    private func performMemberAction(_ member: GoCoPlaylistMember, readiness: WatchTrackReadiness) {
        switch readiness.reason {
        case .insufficientSpace:
            Task { await bridge.requestWatchCleanup() }
        case .watchUnavailable:
            bridge.activate()
        default:
            if bridge.transferTasks.failures.contains(where: { $0.trackID == member.trackID }) {
                bridge.retryFailedTransfers(trackIDs: [member.trackID])
            } else if let record = model.record(for: member.trackID) {
                // Not queued (or evicted): send just this member now.
                bridge.pushLocalTracksToWatch(trackIDs: [record.id])
            }
        }
    }

    private func send() async {
        await model.reload()
        guard let refreshed = model.playlist(id: playlistID) else { return }
        await bridge.pushPlaylistToWatch(refreshed)
        if !bridge.isPaired || !bridge.isWatchAppInstalled {
            sendMessage = "没有可用的配对手表，歌单只保存在 iPhone。"
        } else {
            sendMessage = "已把「\(refreshed.name)」的清单与本地歌曲发给手表。"
        }
    }
}

/// A plain multi-select list over the imports, with a search field. Pick the
/// songs to append to a playlist; they are added in the order shown.
private struct GoCoAddSongsSheet: View {
    let records: [LocalTrackRecord]
    let onPick: ([LocalTrackRecord]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selection: Set<Int> = []
    @State private var query = ""

    private var filtered: [LocalTrackRecord] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return records }
        return records.filter {
            $0.track.name.localizedCaseInsensitiveContains(trimmed)
                || $0.track.artistNames.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(filtered) { record in
                    Button {
                        if selection.contains(record.id) {
                            selection.remove(record.id)
                        } else {
                            selection.insert(record.id)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: selection.contains(record.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selection.contains(record.id) ? Color.accentColor : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(record.track.name)
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                   .lineLimit(2)
                                Text(record.track.artistNames.isEmpty ? "未知歌手" : record.track.artistNames)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: "搜索已导入的歌曲")
            .navigationTitle("添加歌曲")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("添加 \(selection.count) 首") {
                        // Add in list order, so the membership order is
                        // predictable rather than depending on tap order.
                        let chosen = filtered.filter { selection.contains($0.id) }
                        onPick(chosen)
                        dismiss()
                    }
                    .disabled(selection.isEmpty)
                }
            }
        }
    }
}
#endif
