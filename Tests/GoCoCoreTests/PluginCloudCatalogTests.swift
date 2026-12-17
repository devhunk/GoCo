#if canImport(JavaScriptCore)
import Foundation
import Testing
@testable import GoCoMusicKit

@Suite("Plugin cloud catalog")
struct PluginCloudCatalogTests {
    private typealias Catalog = PluginCloudCatalog
    private let index = "https://plugins.example.org/catalog.json"
    private let package = Catalog.Package(
        version: "1.2.0", digest: String(repeating: "a", count: 64),
        asset: String(repeating: "b", count: 64), states: ["radio": .enabled, "words": .enabled]
    )

    private func roundTrip(_ catalog: Catalog) throws -> Catalog {
        try Catalog.decode(JSONEncoder().encode(catalog))
    }

    @Test func independentDeviceEditsConvergePerSource() throws {
        let base = Catalog(packages: ["music": package])
        var phone = base
        phone.packages["music"]?.states["radio"] = .disabled
        phone.indexes.insert(index)
        var tablet = base
        tablet.packages["music"]?.states["words"] = .matchOnly
        tablet.packages["extra"] = .init(
            version: "1.0.0", digest: String(repeating: "c", count: 64),
            asset: String(repeating: "d", count: 64), states: ["extra": .enabled]
        )
        let result = phone.merging(local: tablet, base: base, deletions: [], keep: [])
        #expect(result == tablet.merging(local: phone, base: base, deletions: [], keep: []))
        #expect(result.packages["music"]?.states == ["radio": .disabled, "words": .matchOnly])
        #expect(result.packages["extra"] == tablet.packages["extra"])
        #expect(result.indexes == [index])
        #expect(try roundTrip(result) == result)
        #expect(result.merging(local: result, base: result, deletions: [], keep: []) == result)
    }

    @Test func sameSourceConflictPrefersLocalEditOnlyWithKnownBase() {
        let base = Catalog(packages: ["music": package])
        var remote = base
        remote.packages["music"]?.states["radio"] = .matchOnly
        var local = base
        local.packages["music"]?.asset = ""
        local.packages["music"]?.states["radio"] = .disabled
        let initial = remote.merging(local: local, base: Catalog(), deletions: [], keep: [])
        #expect(initial == remote)
        let updated = remote.merging(local: local, base: base, deletions: [], keep: [])
        #expect(updated.packages["music"]?.states["radio"] == .disabled)
        #expect(updated.packages["music"]?.asset == package.asset)
    }

    @Test func differentDigestsNeverMixSourceStatesOrAssets() {
        let older = Catalog(packages: ["music": package])
        let newerPackage = Catalog.Package(
            version: "1.10.0", digest: String(repeating: "e", count: 64),
            asset: String(repeating: "f", count: 64), states: ["new": .matchOnly]
        )
        let newer = Catalog(packages: ["music": newerPackage])
        #expect(older.merging(local: newer, base: older, deletions: [], keep: []) == newer)
        #expect(newer.merging(local: older, base: older, deletions: [], keep: []) == newer)
        #expect(newer.merging(local: older, base: older, deletions: [], keep: ["music"]) == older)
        var conflict = newer
        conflict.packages["music"]?.version = package.version
        #expect(conflict.merging(local: older, base: older, deletions: [], keep: []) == conflict)
    }

    @Test func deletedItemsStayDeletedUntilKeptOrIntentionallyReinstalled() throws {
        let before = Catalog(packages: ["music": package], indexes: [index])
        let deleted: Set<String> = ["music", Catalog.indexID(index)]
        let after = before.merging(local: Catalog(), base: before, deletions: deleted, keep: [])
        #expect(after == Catalog(removed: deleted))
        #expect(try roundTrip(after) == after)
        #expect(after.merging(local: before, base: before, deletions: [], keep: []) == after)
        let kept = after.merging(local: before, base: before, deletions: [], keep: ["music"])
        #expect(kept == Catalog(packages: before.packages, removed: [Catalog.indexID(index)]))
        #expect(after.merging(local: before, base: after, deletions: [], keep: []) == before)
    }

    @Test func absentLocalItemsDoNotImplyDeletion() {
        let remote = Catalog(packages: ["music": package], indexes: [index])
        #expect(remote.merging(local: Catalog(), base: remote, deletions: [], keep: []) == remote)
    }

    @Test(arguments: [
        "https://user@plugins.example.org/catalog", "https://user:pass@plugins.example.org/catalog",
        "https://plugins.example.org/catalog?key=private", "https://plugins.example.org/catalog#secret",
        "file:///private/catalog.json", "http://plugins.example.org/catalog", "/catalog.json"
    ])
    func unsafeIndexesAreFilteredAndRejectedOnImport(address: String) throws {
        #expect([index, address].filter(Catalog.safeIndex) == [index])
        #expect(throws: SyncError.self) { _ = try roundTrip(Catalog(indexes: [address])) }
    }

    @Test func onlyPortableFieldsRoundTrip() throws {
        let catalog = Catalog(packages: ["music": package], indexes: [index])
        var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(package)) as? [String: Any])
        #expect(Set(fields.keys) == ["version", "digest", "asset", "states"])
        for name in ["approvedDigest", "legacyGrants", "origin", "pinnedKey", "credentials", "cookies", "storage"] {
            fields[name] = "local-only"
        }
        let input = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 1, "packages": ["music": fields], "indexes": [index], "removed": []
        ] as [String: Any])
        let decoded = try Catalog.decode(input)
        #expect(decoded == catalog)
        let output = String(decoding: try JSONEncoder().encode(decoded), as: UTF8.self)
        #expect(!output.contains("local-only"))
    }

    @Test func rejectsContradictoryOrMalformedRecords() throws {
        let catalog = Catalog(packages: ["music": package], indexes: [index])
        for id in ["music", Catalog.indexID(index)] {
            var conflict = catalog
            conflict.removed.insert(id)
            #expect(throws: SyncError.self) { _ = try roundTrip(conflict) }
        }
        #expect(throws: SyncError.self) { _ = try roundTrip(Catalog(packages: ["../music": package])) }
        var invalid = package
        invalid.version = "unknown"
        #expect(throws: SyncError.self) { try invalid.validate() }
        invalid = package
        invalid.states["bad/source"] = .enabled
        #expect(throws: SyncError.self) { try invalid.validate() }
        for hash in ["", String(repeating: "A", count: 64), String(repeating: "z", count: 64), String(repeating: "0", count: 63)] {
            invalid = package
            invalid.asset = hash
            #expect(throws: SyncError.self) { try invalid.validate() }
            invalid = package
            invalid.digest = hash
            #expect(throws: SyncError.self) { try invalid.validate() }
        }
    }

    @Test func rejectsFutureSchemaAndOversizedPayload() throws {
        var catalog = Catalog()
        catalog.schemaVersion += 1
        #expect(throws: SyncError.self) { _ = try roundTrip(catalog) }
        var oversized = try JSONEncoder().encode(Catalog())
        oversized.append(Data(repeating: 0x20, count: 800 * 1024))
        #expect(throws: SyncError.self) { _ = try Catalog.decode(oversized) }
    }
}
#endif
