import Foundation
import Testing
import UIKit
@testable import GoCoCore
@testable import GoCoMusicKit

@Suite("GoCo iOS core smoke tests")
struct GoCoIOSCoreSmokeTests {
    @Test func identityUsesGoCoNamespace() {
        #expect(GoCoIdentity.namespace(for: "com.iodevo.goco") == "com.iodevo.goco")
        #expect(GoCoIdentity.namespace(for: "com.iodevo.goco.dev") == "com.iodevo.goco.dev")
    }

    @Test @MainActor func iosMainWindowCanBeConstructed() {
        let window = IOSMainWindow()
        _ = window.body
    }
}
