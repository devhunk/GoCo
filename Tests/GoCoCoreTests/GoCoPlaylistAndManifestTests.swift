import Foundation
import Testing
@testable import GoCoCore
@testable import GoCoMusicKit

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

    @Test("One unreadable playlist preserves its neighbors, pins, original snapshot and reserved ID")
    func recoverPartialIndex() async throws {
        let (store, root) = makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = await store.create(name: "第一份", members: [makeMember(1), makeMember(2)])
        let second = await store.create(name: "第二份")
        let damaged = await store.create(name: "损坏")
        await store.setPinned(true, id: first.id)
        await store.setPinned(true, id: damaged.id)
        let index = root.appendingPathComponent("playlists.json")
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [String: Any])
        var rows = try #require(json["playlists"] as? [[String: Any]])
        rows[0]["version"] = "invalid"
        json["playlists"] = [rows[1], rows[0], rows[2]]
        json["nextSequence"] = 1
        let original = try JSONSerialization.data(withJSONObject: json)
        try original.write(to: index)

        let recovered = GoCoPlaylistStore(directory: root)
        #expect(await recovered.all() == [second, first])
        #expect(await recovered.pinnedPlaylistIDs() == Set([first.id]))
        let created = try #require(await recovered.createIfPossible(name: "新增"))
        #expect(created.id == -4)
        let reloaded = GoCoPlaylistStore(directory: root)
        #expect(await reloaded.all() == [created, second, first])
        #expect(await reloaded.isPinned(id: first.id))
        let backups = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("playlists-unreadable-") }
        #expect(backups.count == 1)
        let backup = try #require(backups.first)
        #expect(try Data(contentsOf: backup) == original)
    }

    @Test("A legacy index without pins remains readable without recovery")
    func legacyIndexWithoutPins() async throws {
        let (store, root) = makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = await store.create(name: "旧歌单")
        let index = root.appendingPathComponent("playlists.json")
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [String: Any])
        json.removeValue(forKey: "pinnedPlaylistIDs")
        let original = try JSONSerialization.data(withJSONObject: json)
        try original.write(to: index)
        let reloaded = GoCoPlaylistStore(directory: root)
        #expect(await reloaded.all() == [first])
        #expect(await reloaded.pinnedPlaylistIDs().isEmpty)
        #expect(try Data(contentsOf: index) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["playlists.json"])
    }

    @Test("A temporary read or write failure cannot replace an existing index or advance the sequence")
    func retryAfterIndexFailure() async throws {
        let (store, root) = makeStore()
        let files = FileManager.default
        defer { try? files.removeItem(at: root) }
        let first = await store.create(name: "已保存")
        let index = root.appendingPathComponent("playlists.json")
        let saved = root.appendingPathComponent("saved.json")
        try files.moveItem(at: index, to: saved)
        try files.createDirectory(at: index, withIntermediateDirectories: false)
        let reopened = GoCoPlaylistStore(directory: root)
        #expect(await reopened.createIfPossible(name: "读取失败") == nil)
        #expect(await store.createIfPossible(name: "写入失败") == nil)
        #expect(await store.delete(id: first.id) == false)
        #expect(await store.all() == [first])
        try files.removeItem(at: index)
        try files.moveItem(at: saved, to: index)
        #expect(await reopened.all() == [first])
        let next = try #require(await reopened.createIfPossible(name: "重试"))
        #expect(next.id == -2)
        #expect(await GoCoPlaylistStore(directory: root).all() == [next, first])
        #expect(await reopened.delete(id: first.id))
        #expect(await GoCoPlaylistStore(directory: root).all() == [next])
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
        let committed = try await store.saveArtwork(from: lateCover, trackID: 1, fileName: "1-cover.jpg", expectedAssetHash: "aac256-a")
        let lateItem = try await store.item(trackID: 1)
        let lateURL = await store.artworkFileURL(for: try #require(lateItem))
        var published = try #require(committed)
        #expect(published == lateItem)
        #expect(published.fileName == item?.fileName)
        #expect(published.artworkFileName != item?.artworkFileName)
        #expect(store.storedArtworkURL(for: published) == lateURL)
        published.artworkFileName = "../audio/1.m4a"
        #expect(store.storedArtworkURL(for: published) == nil)
        #expect(try Data(contentsOf: try #require(lateURL)) == Data(repeating: 0x11, count: 200))

        // A cover for another version is ignored and leaves the current one.
        let staged = try await store.saveArtwork(from: lateCover, trackID: 1, fileName: "1-cover.jpg", expectedAssetHash: "aac256-OTHER")
        #expect(staged == nil)
        let unchanged = await store.artworkFileURL(for: try #require(try await store.item(trackID: 1)))
        #expect(try Data(contentsOf: try #require(unchanged)) == Data(repeating: 0x11, count: 200))

        // Re-importing a new version without a cover keeps the stored one.
        try await storeAudio(store, id: 1, hash: "aac256-b")
        let kept = await store.artworkFileURL(for: try #require(try await store.item(trackID: 1)))
        #expect(kept != nil)
    }

    @Test("Cross-device Track identity projects 64-bit IDs to 32-bit Watch IDs and resolves back")
    func crossDeviceTrackIdentityRoundTrip() throws {
        // Large NetEase track ID > Int32.max
        let largeNetease = makeTrack(id: 5_123_456_789, name: "Large NetEase")
        let projectedNetease = largeNetease.projectedForWatch()
        #expect(Int32(exactly: projectedNetease.id) != nil)
        #expect(projectedNetease.watchIdentityKey == "netease:song:5123456789")
        #expect(projectedNetease.resolvedForCurrentDevice().id == 5_123_456_789)

        // Non-NetEase (QQ) 56-bit negative ID
        let qqSong = ProviderSong(
            id: -9_876_543_210,
            name: "QQ Song",
            artists: "Artist",
            album: "Album",
            coverURL: nil,
            duration: 210,
            source: .qq,
            qqMid: "0039MnYb0qxYhV"
        )
        let qqTrack = Track(
            id: PlatformMusicAPI.deviceIdentifier(key: "qq:song:0039MnYb0qxYhV"),
            song: qqSong,
            artists: [ArtistRef(id: 0, name: "Artist")],
            album: AlbumRef(id: 0, name: "Album", picUrl: nil)
        )
        let projectedQQ = qqTrack.projectedForWatch()
        #expect(Int32(exactly: projectedQQ.id) != nil)
        #expect(projectedQQ.watchIdentityKey == "qq:song:0039MnYb0qxYhV")
        #expect(projectedQQ.resolvedForCurrentDevice().id == qqTrack.id)

        // Local SHA-256 track
        let hash = String(repeating: "ab", count: 32)
        let localID = Track.identifier(forContentHash: hash)
        let localTrack = Track.local(id: localID, title: "Local", artist: "Me", duration: 120, watchIdentityKey: "local:\(hash)")
        let projectedLocal = localTrack.projectedForWatch(localContentHash: hash)
        #expect(projectedLocal.isGoCoLocal)
        #expect(projectedLocal.id == localID)
        #expect(projectedLocal.resolvedForCurrentDevice().id == localID)
    }

    @Test("Followed playlist diff detects reorder-only vs add/remove and preserves previous list on incomplete fetch")
    func followedPlaylistDiffAndPreservation() async throws {
        let m1 = makeMember(1, title: "One")
        let m2 = makeMember(2, title: "Two")
        let m3 = makeMember(3, title: "Three")

        let reorder = GoCoFollowedPlaylistDiff.compute(
            previousTitle: "Daily",
            previousMembers: [m1, m2],
            fetchedTitle: "Daily",
            fetchedMembers: [m2, m1]
        )
        #expect(reorder.hasChanges)
        #expect(reorder.manifestOnly)
        #expect(!reorder.needsAudioSync)

        let added = GoCoFollowedPlaylistDiff.compute(
            previousTitle: "Daily",
            previousMembers: [m1, m2],
            fetchedTitle: "Daily",
            fetchedMembers: [m2, m3]
        )
        #expect(added.hasChanges)
        #expect(!added.manifestOnly)
        #expect(added.needsAudioSync)
        #expect(added.added.map(\.trackID) == [3])
        #expect(added.removed.map(\.trackID) == [1])

        let incomplete = GoCoFollowedPlaylistDiff.compute(
            previousTitle: "Daily",
            previousMembers: [m1, m2],
            fetchedTitle: "Daily",
            fetchedMembers: []
        )
        #expect(incomplete.isIncompleteSnapshot)
        #expect(!incomplete.hasChanges)

        let (store, root) = makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let created = await store.create(
            name: "Followed",
            members: [m1, m2],
            followedSource: GoCoFollowedPlaylist(provider: .netease, playlistID: 42, accountID: "u1")
        )
        let unchanged = await store.refreshFollowed(id: created.id, title: "Followed", members: [])
        #expect(unchanged?.version == created.version)
        #expect((await store.playlist(id: created.id))?.members.map(\.trackID) == [1, 2])
    }

    @Test("applyPlaylistManifest removes playlist tag from tracks dropped in newer manifest version")
    func applyPlaylistManifestClearsRemovedPlaylistTag() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("watch-manifest-tag-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = makeStore(at: root)

        try await storeAudio(store, id: 1, hash: "h1")
        try await storeAudio(store, id: 2, hash: "h2")

        func manifest(_ version: Int, _ ids: [Int]) -> WatchPlaylistManifest {
            WatchPlaylistManifest(
                playlistID: -9,
                kind: .goCo,
                name: "Tag Test",
                version: version,
                members: ids.enumerated().map { idx, id in
                    WatchPlaylistMember(trackID: id, provider: nil, assetHash: "h\(id)", title: "T\(id)", artistNames: "A", position: idx)
                },
                isTruncated: false,
                updatedAt: Date()
            )
        }

        _ = try await store.applyPlaylistManifest(manifest(1, [1, 2]))
        #expect((try await store.item(trackID: 1))?.playlistIDs.contains(-9) == true)
        #expect((try await store.item(trackID: 2))?.playlistIDs.contains(-9) == true)

        _ = try await store.applyPlaylistManifest(manifest(2, [1]))
        #expect((try await store.item(trackID: 1))?.playlistIDs.contains(-9) == true)
        #expect((try await store.item(trackID: 2))?.playlistIDs.contains(-9) == false)
    }

    @Test("WatchOfflineInventorySummary decodes legacy JSON without storedTracks and new JSON with storedTracks")
    func inventorySummaryBackwardCompatibility() throws {
        let legacyJSON = #"{"storedHashes":{"1":"abc"},"usedBytes":1024,"availableBytes":2048,"updatedAt":0}"#
        let legacy = try JSONDecoder().decode(WatchOfflineInventorySummary.self, from: Data(legacyJSON.utf8))
        #expect(legacy.storedHashes == [1: "abc"])
        #expect(legacy.storedTracks == nil)

        let summary = WatchOfflineInventorySummary(
            storedHashes: [1: "abc"],
            usedBytes: 1024,
            availableBytes: 2048,
            storedTracks: [WatchStoredTrackSummary(trackID: 1, title: "Song", artist: "Artist", sourceName: "local", byteCount: 1024)]
        )
        let encoded = try JSONEncoder().encode(summary)
        let decoded = try JSONDecoder().decode(WatchOfflineInventorySummary.self, from: encoded)
        #expect(decoded.storedTracks?.count == 1)
        #expect(decoded.storedTracks?.first?.title == "Song")
    }

    @Test("Negative watch free space is clamped to zero")
    func inventorySummaryClampsNegativeAvailableBytes() throws {
        let negativeJSON = #"{"storedHashes":{},"usedBytes":0,"availableBytes":-146165760,"updatedAt":0}"#
        let decoded = try JSONDecoder().decode(WatchOfflineInventorySummary.self, from: Data(negativeJSON.utf8))
        #expect(decoded.availableBytes == 0)

        let constructed = WatchOfflineInventorySummary(
            storedHashes: [:], usedBytes: 0, availableBytes: -146165760)
        #expect(constructed.availableBytes == 0)
        #expect(!WatchCapacityPrecheck.fits(10_000_000, in: constructed.availableBytes))
    }

    @Test("Fresh-path file write before isExcludedFromBackup succeeds")
    func freshPathExcludeFromBackupWriteOrder() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("goco-checkpoint-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("playback-checkpoint.json")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: file, options: .atomic)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = file
        try mutable.setResourceValues(values)
        let readValues = try file.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(readValues.isExcludedFromBackup == true)
    }
}
