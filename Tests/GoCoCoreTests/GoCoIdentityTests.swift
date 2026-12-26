import Foundation
import Testing
@testable import GoCoCore
@testable import GoCoMusicKit

@Suite("GoCo product isolation")
struct GoCoIdentityTests {
    @Test func releasesAndDevelopmentHaveSeparateNamespaces() {
        #expect(GoCoIdentity.namespace(for: "com.iodevo.goco") == "com.iodevo.goco")
        #expect(GoCoIdentity.namespace(for: "com.iodevo.goco.watchkitapp") == "com.iodevo.goco")
        #expect(GoCoIdentity.namespace(for: "com.iodevo.goco.widgets") == "com.iodevo.goco")
        #expect(GoCoIdentity.namespace(for: "com.iodevo.goco.dev") == "com.iodevo.goco.dev")
        #expect(GoCoIdentity.namespace(for: "com.iodevo.goco.dev.watchkitapp.widgets") == "com.iodevo.goco.dev")
        #expect(GoCoIdentity.syncDirectoryName(for: "com.iodevo.goco") == "GoCo")
        #expect(GoCoIdentity.syncDirectoryName(for: "com.iodevo.goco.dev") == "GoCo Dev")
        // Fail-closed: a bundle identifier the product table does not know gets
        // its own namespace instead of being folded into the release one, and a
        // process with no identifier at all is never the release namespace.
        #expect(GoCoIdentity.namespace(for: "com.example.other.dev") == "com.example.other.dev")
        #expect(GoCoIdentity.namespace(for: nil) == "com.iodevo.goco.tests")
        #expect(GoCoPaths.applicationSupport.lastPathComponent == GoCoIdentity.namespace)
        #expect(GoCoPaths.imageCache.path.contains(GoCoIdentity.namespace + "/images"))
    }

    @Test func requestEncryptionRetainsUpstreamProtocolConstants() {
        let result = NeteaseCrypto.weapi(payload: Data("{}".utf8))
        #expect(result["params"] == "5mw8zRQyOCBTOQT0PwAPQxLmYc/qef/kC0BeaiRwIKA=")
        #expect(result["encSecKey"]?.count == 256)
    }
}
