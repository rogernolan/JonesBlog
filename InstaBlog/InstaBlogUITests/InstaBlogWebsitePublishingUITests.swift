import XCTest

final class InstaBlogWebsitePublishingUITests: InstaBlogUITestCase {
    @MainActor
    func testSaveUpdatesWebsiteTitleBeforeAnyPost() async throws {
        guard let server = ProcessInfo.processInfo.environment["INSTABLOG_WEBSITE_TEST_SERVER"] else {
            throw XCTSkip("Local publishing integration server is not configured.")
        }
        let app = makeApp()
        app.launchEnvironment["INSTABLOG_UI_TEST_WEBSITE_ACCOUNT"] = UUID().uuidString
        app.launchArguments += ["-ui-testing-seed-website-publishing", "-ui-testing-open-tab=settings"]
        app.launch()
        let name = "Save test " + UUID().uuidString
        configureServer(server, in: app, title: name)
        // Use an isolated server for this test so its root opens this blog.
        let url = try XCTUnwrap(URL(string: server))
        let (data, response) = try await URLSession.shared.data(from: url)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let page = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(page.contains("<h1>\(name)</h1>") || page.contains(">\(name)</a>"))
    }

    @MainActor
    func testBlogTitleUpdatesGradientAndPersistsWithoutServerSettings() throws {
        let app = makeApp()
        app.launchEnvironment["INSTABLOG_UI_TEST_WEBSITE_ACCOUNT"] = UUID().uuidString
        app.launchArguments.append(contentsOf: ["-ui-testing-seed-website-publishing", "-ui-testing-open-tab=settings"])
        app.launch()

        let configure = app.buttons["Configure web server"]
        XCTAssertTrue(configure.waitForExistence(timeout: uiLoadTimeout))
        configure.tap()
        let title = app.textFields["Website blog title"]
        let gradient = app.staticTexts["Website gradient title"]
        XCTAssertTrue(title.waitForExistence(timeout: uiLoadTimeout))
        XCTAssertEqual(title.value as? String, "My Blog")
        XCTAssertEqual(gradient.label, "My Blog")

        let newTitle = "Scotland & the Isles"
        title.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: uiLoadTimeout))
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).tap()
        title.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "My Blog".count))
        title.typeText(newTitle)
        XCTAssertEqual(gradient.label, newTitle)
        app.buttons["Save"].tap()

        XCTAssertTrue(configure.waitForExistence(timeout: uiLoadTimeout))
        configure.tap()
        XCTAssertTrue(title.waitForExistence(timeout: uiLoadTimeout))
        XCTAssertEqual(title.value as? String, newTitle)
        XCTAssertEqual(gradient.label, newTitle)
    }

    @MainActor
    func testPublishToLocalServerAndRepostUnchanged() throws {
        guard let server = ProcessInfo.processInfo.environment["INSTABLOG_WEBSITE_TEST_SERVER"] else {
            throw XCTSkip("Local publishing integration server is not configured.")
        }
        let app = makeApp()
        app.launchEnvironment["INSTABLOG_UI_TEST_WEBSITE_ACCOUNT"] = "ui-test-publishing"
        app.launchArguments.append(contentsOf: [
            "-ui-testing-seed-website-publishing", "-ui-testing-open-tab=settings",
            "-ui-testing-reference-date", "2026-06-20T12:00:00Z"
        ])
        app.launch()
        configureServer(server, in: app)
        let share = app.buttons["Share"]
        if app.buttons["Show menu"].exists {
            tapDismissingSavePassword(app.buttons["Show menu"], revealing: share, in: app)
        }
        let generate = app.buttons["Generate shared post"]
        tapDismissingSavePassword(share, revealing: generate, in: app)
        XCTAssertFalse(app.buttons["Configure web server"].exists)
        XCTAssertFalse(app.buttons["Website publishing"].exists)
        let post = app.buttons["Post to website"]
        tapDismissingSavePassword(generate, revealing: post, in: app)
        XCTAssertTrue(app.webViews.staticTexts["A quiet morning in the harbour before the day's notes."].waitForExistence(timeout: uiLoadTimeout))
        dismissSavePasswordIfPresent(using: savePasswordDismissButton(in: app))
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
    func testPostingDisablesPreviewActionsUntilUploadFinishes() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["INSTABLOG_WEBSITE_TEST_SLOW_POST"] == "1",
              let server = environment["INSTABLOG_WEBSITE_TEST_SERVER"] else {
            throw XCTSkip("A local server that delays the first upload is required.")
        }
        let app = makeApp()
        app.launchEnvironment["INSTABLOG_UI_TEST_WEBSITE_ACCOUNT"] = UUID().uuidString
        let arguments = app.launchArguments + [
            "-ui-testing-seed-website-publishing",
            "-ui-testing-reference-date", "2026-06-20T12:00:00Z"
        ]
        app.launchArguments = arguments + ["-ui-testing-open-tab=settings"]
        app.launch()
        configureServer(server, in: app)

        app.terminate()
        app.launchEnvironment["INSTABLOG_UI_TEST_SHARED_SERVER_ADDRESS"] = server
        app.launchArguments = arguments + ["-ui-testing-open-tab=share"]
        app.launch()
        let generate = app.buttons["Generate shared post"]
        XCTAssertTrue(generate.waitForExistence(timeout: uiLoadTimeout))
        let post = app.buttons["Post to website"]
        tapDismissingSavePassword(generate, revealing: post, in: app)

        post.tap()
        XCTAssertTrue(waitForPredicate(NSPredicate(format: "isEnabled == false"), on: post))
        let otherActions = ["Cancel", "Copy", "Email"].map { app.buttons[$0] }
        for button in otherActions {
            XCTAssertTrue(button.exists)
            XCTAssertFalse(button.isEnabled)
        }

        let result = app.alerts["Website updated"]
        XCTAssertTrue(result.waitForExistence(timeout: 30))
        result.buttons["Done"].tap()
        for button in otherActions + [post] {
            XCTAssertTrue(button.isEnabled)
        }
    }

    @MainActor
    func testPreviewOffersCopyAndEmailWithoutServerSettings() throws {
        let app = makeApp()
        app.launchEnvironment["INSTABLOG_UI_TEST_WEBSITE_ACCOUNT"] = UUID().uuidString
        app.launchArguments.append(contentsOf: [
            "-ui-testing-seed-share-email", "-ui-testing-open-tab=share",
            "-ui-testing-reference-date", "2026-06-20T12:00:00Z"
        ])
        app.launch()
        let generate = app.buttons["Generate shared post"]
        XCTAssertTrue(generate.waitForExistence(timeout: uiLoadTimeout))
        generate.tap()
        XCTAssertTrue(app.buttons["Copy"].waitForExistence(timeout: uiLoadTimeout))
        XCTAssertTrue(app.buttons["Email"].exists)
        XCTAssertFalse(app.staticTexts["Preview"].exists)
        XCTAssertFalse(app.buttons["Post to website"].exists)
        XCTAssertLessThan(app.buttons["Copy"].frame.midX, app.buttons["Email"].frame.midX)
    }

    @MainActor
    private func configureServer(_ server: String, in app: XCUIApplication, title: String? = nil) {
        let settings = app.buttons["Configure web server"]
        XCTAssertTrue(settings.waitForExistence(timeout: uiLoadTimeout))
        settings.tap()
        XCTAssertTrue(app.navigationBars["Configure web server"].waitForExistence(timeout: uiLoadTimeout))
        XCTAssertTrue(app.buttons["Replace header image"].exists)
        XCTAssertTrue(app.buttons["Delete header image"].exists)
        if let title {
            let field = app.textFields["Website blog title"]
            field.tap()
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).tap()
            let previous = field.value as? String ?? ""
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count))
            field.typeText(title)
        }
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
        tapDismissingSavePassword(app.buttons["Save"], revealing: settings, in: app)
    }

    @MainActor
    private func tapDismissingSavePassword(
        _ button: XCUIElement,
        revealing destination: XCUIElement,
        in app: XCUIApplication
    ) {
        let notNow = savePasswordDismissButton(in: app)
        dismissSavePasswordIfPresent(using: notNow)
        button.tap()
        let destinationOrPrompt = NSPredicate { _, _ in
            destination.exists || notNow.exists
        }
        XCTAssertTrue(waitForPredicate(destinationOrPrompt, on: app))
        if dismissSavePasswordIfPresent(using: notNow), !destination.exists {
            button.tap()
        }
        XCTAssertTrue(destination.waitForExistence(timeout: uiLoadTimeout))
    }

    @MainActor
    private func savePasswordDismissButton(in app: XCUIApplication) -> XCUIElement {
        // The system can present this as a sheet or an alert after navigation has started.
        app.descendants(matching: .any)
            .matching(identifier: "Save Password?")
            .buttons["Not Now"]
            .firstMatch
    }

    @MainActor
    @discardableResult
    private func dismissSavePasswordIfPresent(using notNow: XCUIElement) -> Bool {
        guard notNow.exists else { return false }
        notNow.tap()
        XCTAssertTrue(notNow.waitForNonExistence(timeout: uiLoadTimeout))
        return true
    }
}
