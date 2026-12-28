import XCTest

final class InstaBlogLocationMapUITests: InstaBlogUITestCase {
    @MainActor
    func testLocationOpensMapSheetAndReturnsToJournal() {
        let app = makeApp()
        app.launch()
        openSeededTripJournal(in: app)
        let location = app.buttons.matching(
            NSPredicate(format: "label == %@", "Pont de Gau")
        ).firstMatch
        XCTAssertTrue(location.waitForExistence(timeout: uiLoadTimeout))
        location.tap()
        let mapTitle = app.navigationBars["Pont de Gau"]
        XCTAssertTrue(mapTitle.waitForExistence(timeout: uiLoadTimeout))
        mapTitle.buttons["Done"].tap()
        XCTAssertTrue(waitForPredicate(NSPredicate(format: "exists == false"), on: mapTitle))
        XCTAssertTrue(location.exists)
    }
}
