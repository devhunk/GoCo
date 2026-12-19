import XCTest

final class GoCoUITests: XCTestCase {
    @MainActor
    func testFourTabMainWindowAndPluginSettings() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()

        // Accept disclaimer if shown on fresh launch; no forced login should block entry.
        let agreeButton = app.buttons["同意并继续"]
        if agreeButton.waitForExistence(timeout: 3) {
            agreeButton.tap()
        }

        // Verify all 4 bottom tabs exist and are reachable.
        for tabTitle in ["推荐", "探索", "传输", "音乐库"] {
            let tab = app.tabBars.buttons[tabTitle].exists
                ? app.tabBars.buttons[tabTitle]
                : app.buttons[tabTitle]
            XCTAssertTrue(tab.waitForExistence(timeout: 8), "Missing bottom tab: \(tabTitle)")
        }

        // Open Transfer tab and verify Watch status & local import controls.
        let transferTab = app.tabBars.buttons["传输"].exists ? app.tabBars.buttons["传输"] : app.buttons["传输"]
        transferTab.tap()
        XCTAssertTrue(app.navigationBars["传输"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["goco.transfer.import"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["goco.transfer.settings"].waitForExistence(timeout: 5))

        // Open Library -> Settings and verify Plugins, Accounts, and Apple Watch Sync.
        let libraryTab = app.tabBars.buttons["音乐库"].exists ? app.tabBars.buttons["音乐库"] : app.buttons["音乐库"]
        libraryTab.tap()
        let settingsButton = app.buttons["设置"]
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 5))
        settingsButton.tap()

        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["插件"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["账号管理"].waitForExistence(timeout: 5))

        let watchSyncRow = app.staticTexts["Apple Watch 同步"]
        let formContainer: XCUIElement = {
            let collection = app.collectionViews["settingsForm"]
            if collection.exists { return collection }
            let table = app.tables["settingsForm"]
            if table.exists { return table }
            let scroll = app.scrollViews["settingsForm"]
            if scroll.exists { return scroll }
            return app
        }()
        for _ in 0..<6 where !watchSyncRow.exists {
            formContainer.swipeUp()
        }
        XCTAssertTrue(watchSyncRow.exists)

        app.buttons["完成"].tap()
    }
}
