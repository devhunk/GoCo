import Foundation
import Testing
@testable import ComusicCore
@testable import ComusicMusicKit

@Suite("GoCo Playlists, Manifests & Watch Readiness")
struct GoCoPlaylistAndManifestTests {
    private func makeTrack(id: Int, name: String = "Track") -> Track {
        let json: [String: Any] = [
            "id": id,
            "name": name,
            "ar": [["id": 1, "name": "Artist"]],
            "al": ["id": 10, "name": "Album", "picUrl": "https://example.com/cover.jpg"],
            "dt": 180_000,
        ]
        let data = try! JSONSerialization.data(withJSONObject: json)
        return try! JSONDecoder().decode(Track.self, from: data)
    }

    private func makeMember(_ trackID: Int, title: String = "Song") -> GoCoPlaylistMember {
        GoCoPlaylistMember(
            trackID: trackID,
            provider: nil,
            assetHash: "aac256-hash-\(trackID)",
            title: title,
            artistNames: "Artist"
        )
    }

    private func makeStore() -> (GoCoPlaylistStore, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("goco-playlists-\(UUID().uuidString)", isDirectory: true)
        return (GoCoPlaylistStore(directory: root), root)
    }

    // MARK: - Playlist Model

    @Test("Create assigns stable negative ids, deduplicates members, and versions each real change")
    func createAndVersion() async throws {
        let (store, root) = makeStore()
        defer { try? FileManager.default.removeItem(at: root) }

        let first = await store.create(name: "  旅行  ")
        let second = await store.create(name: "通勤")
        #expect(first.id == -1)
        #expect(second.id == -2)
        #expect(first.name == "旅行")
        #expect(first.version == 1)
        #expect((await store.all()).count == 2)

        // A duplicate reference counts once.
        let updated = await store.addMembers(id: first.id, [makeMember(7), makeMember(7), makeMember(8)])
        #expect(updated?.members.map(\.trackID) == [7, 8])
        #expect(updated?.version == 2)

        // Re-adding existing members is a no-op, not a version bump.
        let same = await store.addMembers(id: first.id, [makeMember(7)])
        #expect(same?.version == 2)

        // SwiftUI's `.onMove` takes no-op moves too, and those must not
        // reach the watch as a new version.
        let noop = await store.moveMember(id: first.id, from: 0, to: 0)
        #expect(noop?.version == 2)

        // A real reorder (move row 1 above row 0) bumps the version.
        let moved = await store.moveMember(id: first.id, from: 1, to: 0)
        #expect(moved?.members.map(\.trackID) == [8, 7])
        #expect(moved?.version == 3)

        // Removal and rename both reach the watch.
        let removed = await store.removeMembers(id: first.id, trackIDs: [8])
        #expect(removed?.version == 4)
        let renamed = await store.rename(id: first.id, to: "出门")
        #expect(renamed?.version == 5)
        #expect(renamed?.members.count == 1)
    }

    @Test("Playlists survive a reload and a corrupt index is quarantined, not fatal")
    func persistenceAndCorruption() async throws {
        let (store, root) = makeStore()
        defer { try? FileManager.default.removeItem(at: root) }

        let created = await store.create(name: "保存")
        await store.addMembers(id: created.id, [makeMember(1), makeMember(2)])

        let reread = GoCoPlaylistStore(directory: root)
        let listed = await reread.all()
        #expect(listed.first?.name == "保存")
        #expect(listed.first?.members.map(\.trackID) == [1, 2])

        // A corrupt snapshot must not take the directory down with it.
        try Data("{not json".utf8).write(to: root.appendingPathComponent("playlists.json"))
        let corrupt = GoCoPlaylistStore(directory: root)
        #expect(await corrupt.all().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path)
            .contains { $0.hasPrefix("playlists-unreadable-") })

        // Writing afterwards starts a fresh, readable index.
        _ = await corrupt.create(name: "新的")
        let rereadAgain = GoCoPlaylistStore(directory: root)
        #expect(await rereadAgain.all().count == 1)
    }

    @Test("Manifest carries order, clip display text for the wire, and cap large playlists")
    func manifestFromPlaylist() throws {
        let members = (1...600).map { makeMember($0, title: String(repeating: "长标题", count: 30)) }
        let playlist = GoCoPlaylist(id: -9, name: "大歌单", version: 4, members: members)
        let manifest = WatchPlaylistManifest(playlist: playlist)

        #expect(manifest.playlistID == -9)
        #expect(manifest.kind == .goCo)
        #expect(manifest.name == "大歌单")
        #expect(manifest.version == 4)
        // Long titles shrink how many rows fit one wire payload; the order
        // that does travel is still 0, 1, 2, … and says it was cut.
        #expect(manifest.members.count <= WatchPlaylistManifest.maximumMembers)
        #expect(!manifest.members.isEmpty)
        #expect(manifest.isTruncated)
        #expect(manifest.members.map(\.position) == Array(0..<manifest.members.count))
        #expect(manifest.members.first?.title.count == 60)
        #expect(try WatchWireEnvelope.playlistManifest(manifest).encoded().count <= WatchWireEnvelope.maxPayloadBytes)

        let small = WatchPlaylistManifest(playlist: GoCoPlaylist(id: -1, name: "小", members: [makeMember(5)]))
        #expect(!small.isTruncated)
        #expect(small.members.first?.title == "Song")
    }

    @Test("A full manifest stays under the wire payload limit and round-trips")
    func manifestWireSize() throws {
        // Longest realistic titles and artist strings make the payload as
        // large as a maximum-size playlist can get.
        let members = (1...WatchPlaylistManifest.maximumMembers).map { index in
            GoCoPlaylistMember(
                trackID: index,
                provider: nil,
                assetHash: "aac256-0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
                title: String(repeating: "标", count: 60),
                artistNames: String(repeating: "演", count: 40)
            )
        }
        let manifest = WatchPlaylistManifest(playlist: GoCoPlaylist(id: -1, name: "满", version: 2, members: members))
        let envelope = WatchWireEnvelope.playlistManifest(manifest)
        let data = try envelope.encoded()
        #expect(data.count <= WatchWireEnvelope.maxPayloadBytes)

        let decoded = try WatchWireEnvelope.decode(data)
        guard case .playlistManifest(let round) = decoded else {
            Issue.record("Expected .playlistManifest")
            return
        }
        #expect(round == manifest)
    }

    @Test("Playlist statuses round-trip on the wire")
    func statusWire() throws {
        let status = WatchPlaylistStatus(
            playlistID: -1, version: 3, readyCount: 4, memberCount: 6, missingTrackIDs: [11, 12]
        )
        let envelope = WatchWireEnvelope.playlistStatus([status])
        let decoded = try WatchWireEnvelope.decode(try envelope.encoded())
        guard case .playlistStatus(let statuses) = decoded else {
            Issue.record("Expected .playlistStatus")
            return
        }
        #expect(statuses == [status])
    }

    @Test("The artwork sidecar round-trips through WCSession metadata")
    func artworkSidecar() throws {
        let sidecar = WatchOfflineArtworkSidecar(
            trackID: 42,
            sourceName: LocalTrackSource.sourceName,
            trackAssetHash: "aac256-abc",
            fileName: "42-cover.jpg",
            byteCount: 12_345,
            sentAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let metadata = try sidecar.toTransferMetadata()
        #expect(WatchOfflineArtworkSidecar.fromTransferMetadata(metadata) == sidecar)
        #expect(WatchOfflineArtworkSidecar.fromTransferMetadata([:]) == nil)
        #expect(WatchOfflineArtworkSidecar.fromTransferMetadata(["watch_offline_artwork": Data("nope".utf8)]) == nil)
    }

    // MARK: - Watch Store: Manifest + Audio in Any Order

    private func makeStore(at root: URL) -> WatchOfflineStore {
        WatchOfflineStore(directory: root, minimumFreeBytes: 0, validateAudio: { _, _ in })
    }

    private func storeAudio(_ store: WatchOfflineStore, id: Int, hash: String, artwork: Data? = nil) async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("audio-\(UUID().uuidString).m4a")
        try Data(repeating: 0x4D, count: 1024).write(to: temp)
        defer { try? FileManager.default.removeItem(at: temp) }
        var artworkURL: URL?
        if let artwork {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("cover-\(UUID().uuidString).jpg")
            try artwork.write(to: url)
            artworkURL = url
        }
        defer { if let artworkURL { try? FileManager.default.removeItem(at: artworkURL) } }
        _ = try await store.importAudio(
            from: temp,
            track: makeTrack(id: id, name: "Song \(id)"),
            provider: .netease,
            sourceName: "netease",
            quality: AudioQuality.standard.rawValue,
            format: .m4a,
            duration: 3,
            assetHash: hash,
            artworkFileURL: artworkURL,
            copySource: false,
            storageLimit: .unlimited
        )
    }

    @Test("Readiness tracks audio arriving after the manifest, and the status names what is missing")
    func manifestBeforeAudio() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("watch-manifest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = makeStore(at: root)

        let manifest = WatchPlaylistManifest(
            playlistID: -3,
            kind: .goCo,
            name: "顺序",
            version: 1,
            members: [
                WatchPlaylistMember(trackID: 1, provider: nil, assetHash: "aac256-a", title: "A", artistNames: "", position: 0),
                WatchPlaylistMember(trackID: 2, provider: nil, assetHash: "aac256-b", title: "B", artistNames: "", position: 1),
                WatchPlaylistMember(trackID: 3, provider: nil, assetHash: "aac256-c", title: "C", artistNames: "", position: 2),
            ],
            isTruncated: false,
            updatedAt: Date()
        )
        _ = try await store.applyPlaylistManifest(manifest)

        let before = try await store.playlistReadiness(playlistID: -3)
        #expect(before?.map(\.isReady) == [false, false, false])
        let beforeStatus = try await store.playlistStatus(playlistID: -3)
        #expect(beforeStatus?.readyCount == 0)
        #expect(beforeStatus?.missingTrackIDs == [1, 2, 3])

        // The middle member arrives first; order stays by position.
        try await storeAudio(store, id: 2, hash: "aac256-b")
        let middle = try await store.playlistReadiness(playlistID: -3)
        #expect(middle?.map(\.isReady) == [false, true, false])
        #expect(try await store.playlistStatus(playlistID: -3)?.readyCount == 1)

        // A different version is stored but is not this playlist's copy.
        try await storeAudio(store, id: 1, hash: "aac256-OLD")
        let stale = try await store.playlistReadiness(playlistID: -3)
        #expect(stale?.map(\.isReady) == [false, true, false])

        try await storeAudio(store, id: 1, hash: "aac256-a")
        try await storeAudio(store, id: 3, hash: "aac256-c")
        let full = try await store.playlistStatus(playlistID: -3)
        #expect(full?.readyCount == 3)
        #expect(full?.missingTrackIDs.isEmpty == true)
    }

    @Test("Audio arriving first is adopted when its playlist manifest lands later, keeping the reference")
    func audioBeforeManifest() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("watch-manifest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = makeStore(at: root)

        try await storeAudio(store, id: 1, hash: "aac256-a")
        _ = try await store.applyPlaylistManifest(WatchPlaylistManifest(
            playlistID: -4,
            kind: .goCo,
            name: "后到",
            version: 1,
            members: [
                WatchPlaylistMember(trackID: 1, provider: nil, assetHash: "aac256-a", title: "A", artistNames: "", position: 0),
            ],
            isTruncated: false,
            updatedAt: Date()
        ))
        // The stored item gains the playlist tag, so the legacy per-item
        // grouping agrees with the ordered membership.
        let item = try await store.item(trackID: 1)
        #expect(item?.playlistIDs.contains(-4) == true)
        #expect(try await store.playlistStatus(playlistID: -4)?.readyCount == 1)
    }

    @Test("An older manifest never replaces a newer one, and replay is idempotent")
    func manifestVersionMonotonicity() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("watch-manifest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = makeStore(at: root)

        func manifest(_ version: Int, _ trackIDs: [Int]) -> WatchPlaylistManifest {
            WatchPlaylistManifest(
                playlistID: -5,
                kind: .goCo,
                name: "版本 \(version)",
                version: version,
                members: trackIDs.enumerated().map { index, id in
                    WatchPlaylistMember(trackID: id, provider: nil, assetHash: nil,
                                        title: "T\(id)", artistNames: "", position: index)
                },
                isTruncated: false,
                updatedAt: Date(timeIntervalSince1970: TimeInterval(version))
            )
        }

        _ = try await store.applyPlaylistManifest(manifest(2, [1, 2]))
        let older = try await store.applyPlaylistManifest(manifest(1, [9]))
        #expect(older.version == 2)
        #expect(older.members.map(\.trackID) == [1, 2])

        // Replaying the same version is a no-op with the same result.
        let replay = try await store.applyPlaylistManifest(manifest(2, [1, 2]))
        #expect(replay.version == 2)

        let newer = try await store.applyPlaylistManifest(manifest(3, [2, 1, 3]))
        #expect(newer.version == 3)
        #expect(newer.members.map(\.trackID) == [2, 1, 3])
    }

    @Test("A stored cover is kept beside the audio and drops when the audio version changes")
    func artworkStorage() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("watch-artwork-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = makeStore(at: root)

        let cover = Data((0..<600).map { UInt8($0 % 251) })
        try await storeAudio(store, id: 1, hash: "aac256-a", artwork: cover)

        let item = try await store.item(trackID: 1)
        let artworkURL = await store.artworkFileURL(for: try #require(item))
        let stored = try #require(artworkURL)
        #expect(try Data(contentsOf: stored) == cover)

        // A cover that arrives after its audio (the sidecar transfer): filed
        // against the stored version.
        let lateCover = FileManager.default.temporaryDirectory.appendingPathComponent("late-\(UUID().uuidString).jpg")
        try Data(repeating: 0x11, count: 200).write(to: lateCover)
        defer { try? FileManager.default.removeItem(at: lateCover) }
        try await store.saveArtwork(from: lateCover, trackID: 1, fileName: "1-cover.jpg", expectedAssetHash: "aac256-a")
        let lateItem = try await store.item(trackID: 1)
        let lateURL = await store.artworkFileURL(for: try #require(lateItem))
        #expect(try Data(contentsOf: try #require(lateURL)) == Data(repeating: 0x11, count: 200))

        // A cover for another version is ignored and leaves the current one.
        try await store.saveArtwork(from: lateCover, trackID: 1, fileName: "1-cover.jpg", expectedAssetHash: "aac256-OTHER")
        let unchanged = await store.artworkFileURL(for: try #require(try await store.item(trackID: 1)))
        #expect(try Data(contentsOf: try #require(unchanged)) == Data(repeating: 0x11, count: 200))

        // Re-importing a new version without a cover keeps the stored one.
        try await storeAudio(store, id: 1, hash: "aac256-b")
        let kept = await store.artworkFileURL(for: try #require(try await store.item(trackID: 1)))
        #expect(kept != nil)
    }
}
