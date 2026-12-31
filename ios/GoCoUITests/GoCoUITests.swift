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

        let skipButton = app.buttons["onboarding.skip"]
        if skipButton.waitForExistence(timeout: 3) {
            skipButton.tap()
        }

        // Verify all 4 bottom tabs exist and are reachable.
        for tabTitle in ["主页", "浏览", "传输", "资料库"] {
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

        // Open Library, verify core rows and Local Music secondary page.
        let libraryTab = app.tabBars.buttons["资料库"].exists ? app.tabBars.buttons["资料库"] : app.buttons["资料库"]
        libraryTab.tap()
        let localMusicRow = app.buttons["library.row.localMusic"].exists
            ? app.buttons["library.row.localMusic"]
            : app.staticTexts["本地音乐"]
        XCTAssertTrue(localMusicRow.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["已下载"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["最近播放"].waitForExistence(timeout: 5))
        localMusicRow.tap()
        XCTAssertTrue(app.navigationBars["本地音乐"].waitForExistence(timeout: 5))
        app.navigationBars["本地音乐"].buttons["资料库"].tap()
        XCTAssertTrue(localMusicRow.waitForExistence(timeout: 5))

        let settingsButton = app.buttons["设置"]
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 5))
        settingsButton.tap()

        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["插件"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["账户"].waitForExistence(timeout: 5))

        let formContainer: XCUIElement = {
            let collection = app.collectionViews["settingsForm"]
            if collection.exists { return collection }
            let table = app.tables["settingsForm"]
            if table.exists { return table }
            let scroll = app.scrollViews["settingsForm"]
            if scroll.exists { return scroll }
            return app
        }()

        // Open Storage secondary page and verify its contents, then return to Settings.
        let storageRow = app.buttons["settingsStorageLink"].exists
            ? app.buttons["settingsStorageLink"]
            : app.staticTexts["存储空间"]
        for _ in 0..<6 where !storageRow.exists {
            formContainer.swipeUp()
        }
        XCTAssertTrue(storageRow.exists)
        storageRow.tap()
        XCTAssertTrue(app.navigationBars["存储空间"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["storageManageDownloads"].waitForExistence(timeout: 5))
        app.navigationBars["存储空间"].buttons["设置"].tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))

        let watchSyncRow = app.staticTexts["Apple Watch 同步"]
        for _ in 0..<6 where !watchSyncRow.exists {
            formContainer.swipeUp()
        }
        XCTAssertTrue(watchSyncRow.exists)

        app.buttons["完成"].tap()
    }

    @MainActor
    func testOnboardingGuideFullFlowAndReviewEntry() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
            "-ResetOnboardingGuide",
        ]
        app.launch()

        let agreeButton = app.buttons["同意并继续"]
        if agreeButton.waitForExistence(timeout: 8) {
            agreeButton.tap()
        }

        let primary = app.buttons["onboarding.primary"]
        XCTAssertTrue(primary.waitForExistence(timeout: 5))
        // Welcome -> Plugins
        primary.tap()

        // Plugins -> Sign in
        XCTAssertTrue(primary.waitForExistence(timeout: 3))
        primary.tap()

        // Sign in -> Explore
        XCTAssertTrue(primary.waitForExistence(timeout: 3))
        primary.tap()

        // Explore -> Transfer via secondary button (primary jumps to search tab).
        let exploreContinue = app.buttons["继续了解 Apple Watch"]
        XCTAssertTrue(exploreContinue.waitForExistence(timeout: 5))
        exploreContinue.tap()

        // Transfer -> Library via secondary button.
        let transferContinue = app.buttons["继续"].firstMatch
        XCTAssertTrue(transferContinue.waitForExistence(timeout: 5))
        transferContinue.tap()

        // Library -> Finish.
        let startUsing = app.buttons["开始使用"]
        XCTAssertTrue(startUsing.waitForExistence(timeout: 5))
        startUsing.tap()

        // Relaunch without reset: guide should not appear automatically again.
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.terminate()
        app.launch()
        XCTAssertFalse(app.buttons["同意并继续"].waitForExistence(timeout: 2))
        XCTAssertFalse(app.buttons["onboarding.skip"].waitForExistence(timeout: 2))

        // Settings -> About -> 新手向导 review entry.
        let libraryTab = app.tabBars.buttons["资料库"].exists ? app.tabBars.buttons["资料库"] : app.buttons["资料库"]
        XCTAssertTrue(libraryTab.waitForExistence(timeout: 8))
        libraryTab.tap()

        let settingsButton = app.buttons["设置"]
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 5))
        settingsButton.tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))

        let formContainer: XCUIElement = {
            if app.collectionViews["settingsForm"].exists { return app.collectionViews["settingsForm"] }
            if app.tables["settingsForm"].exists { return app.tables["settingsForm"] }
            return app
        }()
        let guideRow = app.buttons["about.guide"]
        for _ in 0..<8 where !guideRow.exists {
            formContainer.swipeUp()
        }
        XCTAssertTrue(guideRow.exists)
        guideRow.tap()

        XCTAssertTrue(app.staticTexts["开始使用"].waitForExistence(timeout: 5) || primary.waitForExistence(timeout: 5))
        let closeButton = app.buttons["关闭"]
        XCTAssertTrue(closeButton.waitForExistence(timeout: 5))
        closeButton.tap()
    }
}




extension GoCoUITests {
    @MainActor
    func testTempStorageDialogTap() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let agreeButton = app.buttons["同意并继续"]
        if agreeButton.waitForExistence(timeout: 2) { agreeButton.tap() }
        let skipButton = app.buttons["onboarding.skip"]
        if skipButton.waitForExistence(timeout: 2) { skipButton.tap() }
        let libraryTab = app.tabBars.buttons["资料库"].exists ? app.tabBars.buttons["资料库"] : app.buttons["资料库"]
        libraryTab.tap()
        app.buttons["设置"].tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))
        let form = app.collectionViews["settingsForm"].exists ? app.collectionViews["settingsForm"] : app.tables["settingsForm"]
        let storageRow = app.buttons["settingsStorageLink"].exists ? app.buttons["settingsStorageLink"] : app.staticTexts["存储空间"]
        for _ in 0..<8 where !storageRow.exists { form.swipeUp() }
        storageRow.tap()
        XCTAssertTrue(app.navigationBars["存储空间"].waitForExistence(timeout: 5))
        let del = app.buttons["删除 图片缓存"]
        XCTAssertTrue(del.waitForExistence(timeout: 3))
        Thread.sleep(forTimeInterval: 2)
        del.tap()
        Thread.sleep(forTimeInterval: 3)
        // Also test normal .alert? No, just cancel
        let cancel = app.buttons["取消"]
        if cancel.exists { cancel.tap() }
        Thread.sleep(forTimeInterval: 1)
    }
}
