import XCTest

final class InstaBlogWebsitePublishingUITests: InstaBlogUITestCase {
    @MainActor
    func testWebContactEmailPersistsInServerSettings() throws {
        let app = makeApp()
        app.launchEnvironment["INSTABLOG_UI_TEST_WEBSITE_ACCOUNT"] = UUID().uuidString
        app.launchArguments += ["-ui-testing-seed-website-publishing", "-ui-testing-open-tab=settings"]
        app.launch()
        let configure = app.buttons["Configure web server"]
        XCTAssertTrue(configure.waitForExistence(timeout: uiLoadTimeout))
        configure.tap()
        let contact = app.textFields["Web contact email"]
        XCTAssertTrue(contact.waitForExistence(timeout: uiLoadTimeout))
        XCTAssertGreaterThan(contact.frame.midY, app.secureTextFields["Website publishing key"].frame.midY)
        XCTAssertLessThan(contact.frame.midY, app.textFields["Website blog title"].frame.midY)
        contact.tap()
        contact.typeText("first@example.com,second@example.org")
        app.buttons["Save"].tap()
        XCTAssertTrue(configure.waitForExistence(timeout: uiLoadTimeout))
        configure.tap()
        XCTAssertTrue(contact.waitForExistence(timeout: uiLoadTimeout))
        XCTAssertEqual(contact.value as? String, "first@example.com, second@example.org")
        let preview = XCTAttachment(screenshot: app.screenshot())
        preview.name = "Web contact email settings"
        preview.lifetime = .keepAlways
        add(preview)
    }

    @MainActor
    func testSavingAndClearingContactUpdatesPublishedWebsite() async throws {
        guard let server = ProcessInfo.processInfo.environment["INSTABLOG_WEBSITE_TEST_SERVER"] else {
            throw XCTSkip("Local publishing integration server is not configured.")
        }
        let app = makeApp()
        let blogID = UUID()
        app.launchEnvironment["INSTABLOG_UI_TEST_BLOG_ID"] = blogID.uuidString
        app.launchEnvironment["INSTABLOG_UI_TEST_WEBSITE_ACCOUNT"] = UUID().uuidString
        app.launchArguments += ["-ui-testing-seed-website-publishing", "-ui-testing-open-tab=settings"]
        app.launch()
        configureServer(server, in: app)
        let serverURL = try XCTUnwrap(URL(string: server))
        let blogURL = serverURL.appending(path: "blogs/\(blogID.uuidString.lowercased())/")
        let configure = app.buttons["Configure web server"]
        for address in ["first@example.com,second@example.org", ""] {
            configure.tap()
            let field = app.textFields["Web contact email"]
            XCTAssertTrue(field.waitForExistence(timeout: uiLoadTimeout))
            field.tap()
            if address.isEmpty {
                let saved = try XCTUnwrap(field.value as? String)
                XCTAssertEqual(saved, "first@example.com, second@example.org")
                field.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).tap()
                field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: saved.count))
                XCTAssertFalse((field.value as? String ?? "").contains("@"))
            } else {
                field.typeText(address)
            }
            app.buttons["Save"].tap()
            XCTAssertTrue(configure.waitForExistence(timeout: uiLoadTimeout))
            let (data, response) = try await URLSession.shared.data(from: blogURL)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let expected = address.isEmpty ? "#contact-error" : "mailto:" + address
            XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("href=\"\(expected)\">Contact us</a>"))
        }
    }

    @MainActor
    func testNewPhotoPostCanChooseWebPublicationBeforeSaving() throws {
        let app = makeApp()
        app.launchArguments += ["-ui-testing-seed-photo-post-draft", "-ui-testing-open-compose"]
        app.launch()

        let control = app.switches["Publish to web"]
        XCTAssertTrue(app.textViews["BlogItem blog text"].waitForExistence(timeout: uiLoadTimeout))
        for _ in 0..<3 where !control.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(control.isHittable)
        XCTAssertEqual(control.value as? String, "0")
        control.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertEqual(control.value as? String, "1")
    }

    @MainActor
    func testSaveUpdatesWebsiteTitleBeforeAnyPost() async throws {
        guard let server = ProcessInfo.processInfo.environment["INSTABLOG_WEBSITE_TEST_SERVER"] else {
            throw XCTSkip("Local publishing integration server is not configured.")
        }
        let app = makeApp()
        let blogID = UUID()
        app.launchEnvironment["INSTABLOG_UI_TEST_BLOG_ID"] = blogID.uuidString
        app.launchEnvironment["INSTABLOG_UI_TEST_WEBSITE_ACCOUNT"] = UUID().uuidString
        app.launchArguments += ["-ui-testing-seed-website-publishing", "-ui-testing-open-tab=settings"]
        app.launch()
        let name = "Save test " + UUID().uuidString
        configureServer(server, in: app, title: name)
        let serverURL = try XCTUnwrap(URL(string: server))
        let blogURL = serverURL.appending(path: "blogs/\(blogID.uuidString.lowercased())/")
        let (data, response) = try await URLSession.shared.data(from: blogURL)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let page = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(page.contains("<h1>\(name)</h1>"), "Expected the saved title on \(blogURL)")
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
        XCTAssertEqual(gradient.label, "My Blog")

        let newTitle = "Scotland & the Isles"
        replaceDefaultTitle(in: title, with: newTitle, app: app)
        XCTAssertEqual(gradient.label, newTitle)
        app.buttons["Save"].tap()

        XCTAssertTrue(configure.waitForExistence(timeout: uiLoadTimeout))
        configure.tap()
        XCTAssertTrue(title.waitForExistence(timeout: uiLoadTimeout))
        XCTAssertEqual(title.value as? String, newTitle)
        XCTAssertEqual(gradient.label, newTitle)
    }

    @MainActor
    func testPublishAndWithdrawFromDetail() throws {
        guard let server = ProcessInfo.processInfo.environment["INSTABLOG_WEBSITE_TEST_SERVER"] else {
            throw XCTSkip("Local publishing integration server is not configured.")
        }
        let app = makeApp()
        app.launchEnvironment["INSTABLOG_UI_TEST_WEBSITE_ACCOUNT"] = UUID().uuidString
        let arguments = app.launchArguments + ["-ui-testing-seed-inline-editing"]
        app.launchArguments = arguments + ["-ui-testing-open-tab=settings"]
        app.launch()
        configureServer(server, in: app)
        app.terminate()
        app.launchEnvironment["INSTABLOG_UI_TEST_SHARED_SERVER_ADDRESS"] = server
        app.launchArguments = arguments + ["-ui-testing-open-detail"]
        app.launch()
        let control = app.switches["Publish to web"]
        XCTAssertTrue(control.waitForExistence(timeout: uiLoadTimeout))
        let handle = control.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5))
        handle.tap()
        XCTAssertTrue(waitForPredicate(NSPredicate(format: "value == '1' AND enabled == true"), on: control, timeout: 30))
        handle.tap()
        XCTAssertTrue(waitForPredicate(NSPredicate(format: "value == '0' AND enabled == true"), on: control, timeout: 30))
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
            replaceDefaultTitle(in: field, with: title, app: app)
            // Editing the title can scroll the Server section above the visible form.
            app.collectionViews.firstMatch.swipeDown()
        }
        let address = app.textFields["Website server address"]
        XCTAssertTrue(waitForPredicate(NSPredicate(format: "hittable == true"), on: address))
        address.tap()
        XCTAssertTrue(waitForPredicate(NSPredicate(format: "hasKeyboardFocus == true"), on: address))
        // Both fields are replaced explicitly so a previous run can be retried.
        if let value = address.value as? String, value.hasPrefix("http") {
            address.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count))
        }
        address.typeText(server)
        XCTAssertEqual(address.value as? String, server)
        let key = app.secureTextFields["Website publishing key"]
        key.tap()
        if let value = key.value as? String, value != "Publishing key" {
            key.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count))
        }
        key.typeText("test-publishing-key")
        tapDismissingSavePassword(app.buttons["Save"], revealing: settings, in: app)
    }

    @MainActor
    private func replaceDefaultTitle(in field: XCUIElement, with title: String, app: XCUIApplication) {
        let defaultTitle = "My Blog"
        XCTAssertEqual(field.value as? String, defaultTitle)
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: uiLoadTimeout))
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: defaultTitle.count))
        field.typeText(title)
        XCTAssertEqual(field.value as? String, title)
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
