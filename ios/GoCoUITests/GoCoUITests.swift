import XCTest

final class GoCoUITests: XCTestCase {
    @MainActor
    func testPhoneOpensAtMusicSelectionAndSheets() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()

        let search = app.textFields["goco.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["goco.watch"].exists)
        XCTAssertTrue(app.buttons["goco.settings"].exists)

        let providers = app.buttons["goco.providers"]
        XCTAssertTrue(providers.exists)
        providers.tap()
        for provider in ["网易云音乐", "QQ 音乐", "酷狗音乐", "汽水音乐", "波点音乐"] {
            XCTAssertTrue(app.buttons[provider].exists, "Missing music provider: \(provider)")
        }
        app.buttons["网易云音乐"].tap()

        // Filter pills are visible and tappable
        for label in ["全部", "我喜欢", "歌单", "本地"] {
            let pill = app.buttons[label]
            XCTAssertTrue(pill.exists, "Missing filter pill: \(label)")
        }
        app.buttons["本地"].tap()
        XCTAssertTrue(app.buttons["goco.import"].waitForExistence(timeout: 5))

        // Open Watch management sheet and dismiss
        app.buttons["goco.watch"].tap()
        XCTAssertTrue(app.navigationBars["手表"].waitForExistence(timeout: 5))
        app.buttons["完成"].tap()

        // Open Settings sheet and dismiss
        app.buttons["goco.settings"].tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["账号管理"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.state, .runningForeground)

        app.staticTexts["账号管理"].tap()
        XCTAssertTrue(app.navigationBars["账号管理"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["同步账号到手表"].exists)
        app.staticTexts["网易云音乐"].tap()
        XCTAssertTrue(app.navigationBars["网易云音乐"].waitForExistence(timeout: 5))
        let login = app.staticTexts["登录网易云音乐"]
        XCTAssertTrue(login.exists)
        login.tap()
        XCTAssertTrue(app.staticTexts["添加音乐平台账号"].waitForExistence(timeout: 5))
        app.buttons["取消"].tap()
        app.navigationBars["网易云音乐"].buttons["账号管理"].tap()
        app.navigationBars["账号管理"].buttons["设置"].tap()

        app.staticTexts["存储空间"].tap()
        XCTAssertTrue(app.navigationBars["存储空间"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["已下载音乐"].exists)
        XCTAssertTrue(app.buttons["goco.storage.clearCache"].exists)
        app.navigationBars["存储空间"].buttons["设置"].tap()

        app.staticTexts["关于 GoCo"].tap()
        XCTAssertTrue(app.navigationBars["关于 GoCo"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["检查更新"].exists)
        app.staticTexts["开源许可与致谢"].tap()
        XCTAssertTrue(app.navigationBars["开源许可与致谢"].waitForExistence(timeout: 5))
        app.navigationBars["开源许可与致谢"].buttons["关于 GoCo"].tap()
        app.navigationBars["关于 GoCo"].buttons["设置"].tap()
        app.buttons["完成"].tap()

        // Search input works in-place
        search.tap()
        search.typeText("GoCo")
        XCTAssertEqual(search.value as? String, "GoCo")
    }
}
