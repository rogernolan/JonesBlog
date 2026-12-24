//
//  InstaBlogUITestsLaunchTests.swift
//  InstaBlogUITests
//
//  Created by Roger Nolan on 14/06/2026.
//

import UIKit
import XCTest

final class InstaBlogUITestsLaunchTests: XCTestCase {

    override class var runsForEachTargetApplicationUIConfiguration: Bool {
        true
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testLaunch() throws {
        let app = XCUIApplication()
        // XCTest can reuse this runner for editor tests after the landscape launch.
        defer {
            if UIDevice.current.userInterfaceIdiom == .pad {
                XCUIDevice.shared.orientation = .portrait
            }
        }
        app.launchArguments.append("-ui-testing-in-memory-database")
        app.launch()

        XCTAssertTrue(app.buttons["Journal"].waitForExistence(timeout: 10))

        // Insert steps here to perform after app launch but before taking a screenshot,
        // such as logging into a test account or navigating somewhere in the app
        // XCUIAutomation Documentation
        // https://developer.apple.com/documentation/xcuiautomation

        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Launch Screen"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
