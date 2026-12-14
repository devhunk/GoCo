#if os(iOS)
import GoCoMusicKit
import SwiftUI

@MainActor
struct GoCoSelectionSheet: View {
    @Binding var selected: [GoCoPickerTrack]
    let canSend: Bool
    let encoding: WatchTransferEncoding
    let transfer: ([GoCoPickerTrack]) async throws -> Void
    let save: ([GoCoPickerTrack], String) async throws -> Void
    let play: ([GoCoPickerTrack]) -> Void
    let finish: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var isNaming = false
    @State private var playlistName = ""
    @State private var isWorking = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if selected.isEmpty {
                    Text("待传歌曲已清空")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(selected) { item in
                        GoCoSelectedTrackRow(item: item)
                    }
                    .onDelete { selected.remove(atOffsets: $0) }
                    .onMove { selected.move(fromOffsets: $0, toOffset: $1) }
                }
            }
            .scrollContentBackground(.hidden)
            .background(GoCoShelfStyle.background)
            .safeAreaInset(edge: .bottom, spacing: 0) { actions }
            .navigationTitle("待传 · \(selected.count) 首")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }.disabled(isWorking)
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        play(selected)
                    } label: {
                        Image(systemName: "play.fill")
                    }
                    .accessibilityLabel("播放全部已选歌曲")
                    .disabled(selected.isEmpty || isWorking)
                    EditButton().disabled(selected.isEmpty || isWorking)
                }
            }
            .alert("新建歌单", isPresented: $isNaming) {
                TextField("歌单名称", text: $playlistName)
                    .textInputAutocapitalization(.never)
                Button("保存") { savePlaylist() }
                    .disabled(playlistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("取消", role: .cancel) {}
            }
        }
        .interactiveDismissDisabled(isWorking)
    }

    private var storageEstimate: String {
        if let bitRate = encoding.bitRate {
            let duration = selected.map(\.track.duration).filter { $0.isFinite && $0 > 0 }.reduce(0, +)
            if duration > 0 {
                let bytes = Int64(duration * Double(bitRate) / 8)
                return "已知时长约占 \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"
            }
        } else {
            let knownBytes = selected.compactMap(\.localByteCount).reduce(0, +)
            if knownBytes > 0 {
                let prefix = selected.allSatisfy { $0.localByteCount != nil } ? "原件约占" : "已知本地原件约"
                return "\(prefix) \(ByteCountFormatter.string(fromByteCount: knownBytes, countStyle: .file))"
            }
        }
        return "准备文件后确认容量"
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 9) {
            if !selected.isEmpty {
                Text("\(encoding.displayName) · \(storageEstimate)")
                    .font(.caption)
                    .foregroundStyle(GoCoShelfStyle.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if !canSend {
                    Text("配对并安装手表端 GoCo 后可传送歌曲。")
                        .font(.caption)
                        .foregroundStyle(GoCoShelfStyle.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if isWorking {
                ProgressView("正在提交")
                    .font(.footnote)
            }

            if dynamicType.isAccessibilitySize {
                VStack(spacing: 6) { actionButtons }
            } else {
                HStack(spacing: 8) { actionButtons }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(GoCoShelfStyle.background)
    }

    @ViewBuilder
    private var actionButtons: some View {
        Button {
            playlistName = ""
            isNaming = true
        } label: {
            Text("保存为歌单")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(GoCoShelfStyle.surface, in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .foregroundStyle(GoCoShelfStyle.ink)
        .disabled(selected.isEmpty || isWorking)

        Button {
            submitTransfer()
        } label: {
            Label("传到手表", systemImage: "applewatch")
                .font(.subheadline.weight(.bold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(GoCoShelfStyle.background)
                .background(GoCoShelfStyle.accent, in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .disabled(!canSend || selected.isEmpty || isWorking)
        .opacity(canSend && !selected.isEmpty ? 1 : 0.4)
        .accessibilityIdentifier("goco.transfer")
    }

    private func submitTransfer() {
        let items = selected
        submit("已将 \(items.count) 首歌曲加入传输。手表入库后，进度会在手表管理中更新。") {
            try await transfer(items)
        }
    }

    private func savePlaylist() {
        let name = playlistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let items = selected
        submit("已保存歌单「\(name)」。") {
            try await save(items, name)
        }
    }

    private func submit(_ success: String, operation: @escaping () async throws -> Void) {
        guard !selected.isEmpty, !isWorking else { return }
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do {
                try await operation()
                selected.removeAll()
                finish(success)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

struct GoCoSelectedTrackRow: View {
    let item: GoCoPickerTrack

    var body: some View {
        HStack(spacing: 9) {
            GoCoCover(url: item.artworkURL)
                .frame(width: 35, height: 35)
                .clipShape(RoundedRectangle(cornerRadius: 5))
            VStack(alignment: .leading, spacing: 3) {
                Text(item.track.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                Text(item.track.artistNames.isEmpty
                     ? item.sourceName
                     : "\(item.track.artistNames) · \(item.sourceName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

@MainActor
struct GoCoPickerPlaylistSheet: View {
    let playlist: GoCoPickerPlaylist
    @ObservedObject var model: GoCoPickerModel
    @Binding var selection: [GoCoPickerTrack]
    let play: ([GoCoPickerTrack], GoCoPickerTrack?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var tracks: [GoCoPickerTrack] = []
    @State private var loading = true
    @State private var working = false
    @State private var following: Bool
    @State private var confirmDelete = false
    @State private var isRenaming = false
    @State private var editedTitle = ""
    @State private var displayTitle: String
    @State private var error: String?
    @State private var statusNotice: String?

    init(
        playlist: GoCoPickerPlaylist,
        model: GoCoPickerModel,
        selection: Binding<[GoCoPickerTrack]>,
        play: @escaping ([GoCoPickerTrack], GoCoPickerTrack?) -> Void
    ) {
        self.playlist = playlist
        self.model = model
        self._selection = selection
        self.play = play
        self._following = State(initialValue: playlist.isFollowed)
        self._displayTitle = State(initialValue: playlist.title)
    }

    private var pickedIDs: Set<String> { Set(selection.map(\.id)) }
    private var allPicked: Bool { !tracks.isEmpty && tracks.allSatisfy { pickedIDs.contains($0.id) } }

    var body: some View {
        NavigationStack {
            List {
                if loading {
                    ProgressView("正在加载歌单")
                }
                if let error {
                    Text(error).font(.footnote).foregroundStyle(.orange)
                    if tracks.isEmpty {
                        Button("重试") { Task { await load() } }
                    }
                }
                if let statusNotice {
                    Text(statusNotice).font(.footnote).foregroundStyle(GoCoShelfStyle.accent)
                }
                if tracks.isEmpty && error == nil && !loading {
                    Text("歌单里还没有歌曲").foregroundStyle(.secondary)
                }
                Section {
                    ForEach(tracks) { track in
                        playlistRow(track)
                            .moveDisabled(!playlist.isEditable || working)
                            .deleteDisabled(!playlist.isEditable || working)
                    }
                    .onMove(perform: move)
                    .onDelete(perform: deleteMembers)
                } header: {
                    if !tracks.isEmpty { Text("\(tracks.count) 首") }
                }
            }
            .scrollContentBackground(.hidden)
            .background(GoCoShelfStyle.background)
            .navigationTitle(displayTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    if playlist.isEditable {
                        EditButton().disabled(working || tracks.isEmpty)
                    }
                    Menu {
                        Button(allPicked ? "取消全选" : "全选", systemImage: "checkmark.circle") {
                            changeWholeSelection()
                        }
                        .disabled(tracks.isEmpty)

                        Button("播放全部", systemImage: "play.fill") {
                            play(tracks, tracks.first)
                        }
                        .disabled(tracks.isEmpty)

                        if playlist.isEditable {
                            Button("传到手表", systemImage: "applewatch") {
                                sendPlaylistToWatch()
                            }
                            .disabled(working || tracks.isEmpty)

                            Button("重命名", systemImage: "pencil") {
                                editedTitle = displayTitle
                                isRenaming = true
                            }
                            .disabled(working)

                            if following {
                                Button("同步平台更新", systemImage: "arrow.triangle.2.circlepath") {
                                    syncFollowed()
                                }
                                .disabled(working)

                                Button("取消跟随", systemImage: "xmark.circle") {
                                    unfollowPlaylist()
                                }
                                .disabled(working)
                            }
                        }

                        if playlist.canFollow {
                            Button(following ? "已跟随" : "跟随平台歌单", systemImage: "arrow.triangle.2.circlepath") {
                                followPlaylist()
                            }
                            .disabled(working || following)
                        }
                        if playlist.isEditable {
                            Button("删除歌单", systemImage: "trash", role: .destructive) {
                                confirmDelete = true
                            }
                            .disabled(working)
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("歌单操作")
                }
            }
            .alert("重命名歌单", isPresented: $isRenaming) {
                TextField("歌单名称", text: $editedTitle)
                    .textInputAutocapitalization(.never)
                Button("保存") { renamePlaylist() }
                    .disabled(editedTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("取消", role: .cancel) {}
            }
            .confirmationDialog("删除歌单？", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("删除歌单", role: .destructive) { removePlaylist() }
            }
        }
        .task { await load() }
        .interactiveDismissDisabled(working)
    }

    private func playlistRow(_ item: GoCoPickerTrack) -> some View {
        HStack(spacing: 3) {
            let picked = pickedIDs.contains(item.id)
            Button {
                if picked { selection.removeAll { $0.id == item.id } }
                else { selection.append(item) }
            } label: {
                HStack(spacing: 5) {
                    GoCoSelectedTrackRow(item: item)
                        .foregroundStyle(GoCoShelfStyle.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: picked ? "checkmark.circle.fill" : "plus.circle")
                        .foregroundStyle(picked ? GoCoShelfStyle.accent : GoCoShelfStyle.muted)
                        .frame(width: 32, height: 44)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(picked ? .isSelected : [])
            .accessibilityHint(picked ? "从待传歌曲移除" : "添加到待传歌曲")

            GoCoPlayerButton(symbol: "play.fill", title: "播放\(item.track.name)") {
                play(tracks, item)
            }
        }
    }

    private func load() async {
        loading = true
        error = nil
        tracks = await model.load(playlist)
        if tracks.isEmpty { error = model.error }
        loading = false
    }

    private func changeWholeSelection() {
        let ids = Set(tracks.map(\.id))
        let picked = pickedIDs
        if allPicked { selection.removeAll { ids.contains($0.id) } }
        else { selection.append(contentsOf: tracks.filter { !picked.contains($0.id) }) }
    }

    private func move(_ indices: IndexSet, _ destination: Int) {
        guard !working else { return }
        let prior = tracks
        tracks.move(fromOffsets: indices, toOffset: destination)
        let reordered = tracks
        perform {
            do { try await model.reorder(playlist, tracks: reordered) }
            catch {
                tracks = prior
                throw error
            }
        }
    }

    private func deleteMembers(_ offsets: IndexSet) {
        guard playlist.isEditable, !working else { return }
        let removed = offsets.map { tracks[$0] }
        let prior = tracks
        tracks.remove(atOffsets: offsets)
        perform {
            do {
                for item in removed {
                    try await model.removeMember(item, from: playlist)
                }
            } catch {
                tracks = prior
                throw error
            }
        }
    }

    private func sendPlaylistToWatch() {
        perform {
            try await model.sendPlaylistToWatch(playlist)
            statusNotice = "已将「\(displayTitle)」加入传表队列"
        }
    }

    private func renamePlaylist() {
        let next = editedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !next.isEmpty else { return }
        perform {
            try await model.rename(playlist, to: next)
            displayTitle = next
        }
    }

    private func syncFollowed() {
        guard case .goco(let goco) = playlist.kind else { return }
        perform {
            let changed = try await model.syncFollowedPlaylist(goco)
            if changed {
                tracks = await model.load(playlist)
                statusNotice = "已同步平台最新曲目"
            } else {
                statusNotice = "歌单已是最新"
            }
        }
    }

    private func unfollowPlaylist() {
        perform {
            try await model.unfollow(playlist)
            following = false
            statusNotice = "已取消跟随平台更新"
        }
    }

    private func followPlaylist() {
        perform {
            try await model.follow(playlist)
            following = true
            statusNotice = "已跟随平台歌单"
        }
    }

    private func removePlaylist() {
        perform {
            try await model.remove(playlist)
            dismiss()
        }
    }

    private func perform(_ operation: @escaping () async throws -> Void) {
        guard !working else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do { try await operation() }
            catch { self.error = error.localizedDescription }
        }
    }
}
#endif
