import XCTest

final class InstaBlogWebsitePublishingUITests: InstaBlogUITestCase {
    @MainActor
    func testPublishToLocalServerAndRepostUnchanged() throws {
        guard let server = ProcessInfo.processInfo.environment["INSTABLOG_WEBSITE_TEST_SERVER"] else {
            throw XCTSkip("Local publishing integration server is not configured.")
        }
        let app = makeApp()
        app.launchArguments.append(contentsOf: [
            "-ui-testing-seed-website-publishing", "-ui-testing-open-tab=settings",
            "-ui-testing-reference-date", "2026-06-20T12:00:00Z"
        ])
        app.launch()
        let settings = app.buttons["Configure website"]
        XCTAssertTrue(settings.waitForExistence(timeout: uiLoadTimeout))
        settings.tap()
        XCTAssertTrue(app.navigationBars["Configure website"].waitForExistence(timeout: uiLoadTimeout))
        let address = app.textFields["Website server address"]
        XCTAssertTrue(address.waitForExistence(timeout: uiLoadTimeout))
        address.tap()
        // Both fields are replaced explicitly so a previous run can be retried.
        if let value = address.value as? String, value.hasPrefix("http") {
            address.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count))
        }
        address.typeText(server)
        let key = app.secureTextFields["Website publishing key"]
        key.tap()
        if let value = key.value as? String, value != "Publishing key" {
            key.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count))
        }
        key.typeText("test-publishing-key")
        app.buttons["Save"].tap()
        let notNow = app.buttons["Not Now"]
        if notNow.waitForExistence(timeout: 3) {
            notNow.tap()
            XCTAssertTrue(waitForPredicate(NSPredicate(format: "exists == false"), on: notNow))
        }
        if app.buttons["Show menu"].exists {
            app.buttons["Show menu"].tap()
        }
        app.buttons["Share"].tap()
        let generate = app.buttons["Generate shared post"]
        XCTAssertTrue(generate.waitForExistence(timeout: uiLoadTimeout))
        XCTAssertFalse(app.buttons["Configure website"].exists)
        XCTAssertFalse(app.buttons["Website publishing"].exists)
        generate.tap()
        let post = app.buttons["Post to website"]
        XCTAssertTrue(post.waitForExistence(timeout: uiLoadTimeout))
        XCTAssertTrue(app.webViews.staticTexts["A quiet morning in the harbour before the day's notes."].waitForExistence(timeout: uiLoadTimeout))
        // iOS can defer this system sheet until the preview has appeared.
        if notNow.waitForExistence(timeout: 3) {
            notNow.tap()
            XCTAssertTrue(waitForPredicate(NSPredicate(format: "exists == false"), on: notNow))
        }
        XCTAssertTrue(waitForPredicate(NSPredicate(format: "isHittable == true"), on: post))
        let preview = XCTAttachment(screenshot: app.screenshot())
        preview.name = "Website publishing preview"
        preview.lifetime = .keepAlways
        add(preview)
        post.tap()
        let result = app.alerts["Website updated"]
        XCTAssertTrue(result.waitForExistence(timeout: 30))
        result.buttons["Done"].tap()
        post.tap()
        XCTAssertTrue(result.waitForExistence(timeout: 30))
        XCTAssertTrue(result.staticTexts["0 added, 0 updated, 1 unchanged."].exists)
        result.buttons["Done"].tap()
        app.buttons["Cancel"].tap()

        app.buttons["Yesterday"].tap()
        generate.tap()
        XCTAssertTrue(post.waitForExistence(timeout: uiLoadTimeout))
        post.tap()
        XCTAssertTrue(result.waitForExistence(timeout: 30))
        XCTAssertTrue(result.staticTexts["1 added, 0 updated, 0 unchanged."].exists)
        result.buttons["Done"].tap()
        app.buttons["Cancel"].tap()

        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "End date,")).firstMatch.tap()
        let day20 = app.datePickers.buttons.matching(
            NSPredicate(format: "label CONTAINS %@ OR label == %@", "20 June", "20")
        ).firstMatch
        XCTAssertTrue(day20.waitForExistence(timeout: uiLoadTimeout))
        day20.tap()
        XCTAssertTrue(generate.waitForExistence(timeout: uiLoadTimeout))
        generate.tap()
        XCTAssertTrue(post.waitForExistence(timeout: uiLoadTimeout))
        post.tap()
        XCTAssertTrue(result.waitForExistence(timeout: 30))
        XCTAssertTrue(result.staticTexts["0 added, 0 updated, 2 unchanged."].exists)
        result.buttons["Done"].tap()
    }

    @MainActor
    func testPreviewOffersCopyPostAndEmailWithoutPreviewTitle() throws {
        let app = makeApp()
        app.launchArguments.append(contentsOf: [
            "-ui-testing-seed-share-email", "-ui-testing-open-tab=share",
            "-ui-testing-reference-date", "2026-06-20T12:00:00Z"
        ])
        app.launch()
        let generate = app.buttons["Generate shared post"]
        XCTAssertTrue(generate.waitForExistence(timeout: uiLoadTimeout))
        generate.tap()
        let post = app.buttons["Post to website"]
        XCTAssertTrue(post.waitForExistence(timeout: uiLoadTimeout))
        XCTAssertTrue(post.isEnabled)
        XCTAssertTrue(app.buttons["Copy"].exists)
        XCTAssertTrue(app.buttons["Email"].exists)
        XCTAssertFalse(app.staticTexts["Preview"].exists)
        XCTAssertLessThan(app.buttons["Copy"].frame.midX, post.frame.midX)
        XCTAssertLessThan(post.frame.midX, app.buttons["Email"].frame.midX)
    }
}
