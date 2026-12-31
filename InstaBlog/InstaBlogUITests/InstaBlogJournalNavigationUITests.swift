import XCTest
import UIKit

final class InstaBlogJournalNavigationUITests: InstaBlogUITestCase {
    @MainActor
    func testLaunchShowsExpandedJournalAboveSearchAtTheTop() {
        let app = makeApp()
        app.launch()
        let firstCard = card(withAccessibilityIdentifier: "Journal blog item card", in: app)
        XCTAssertTrue(firstCard.waitForExistence(timeout: uiLoadTimeout))
        let title = app.staticTexts["Journal trip title"]
        let field = app.textFields["Search"]
        XCTAssertEqual(title.label, "Journal")
        let initialFieldY = field.frame.midY
        let menu = app.buttons["Show menu"]
        if menu.exists {
            XCTAssertGreaterThanOrEqual(initialFieldY - 22, menu.frame.maxY)
        }
        XCTAssertGreaterThanOrEqual(initialFieldY - 22, title.frame.maxY)
        app.swipeDown()
        XCTAssertEqual(field.frame.midY, initialFieldY, accuracy: 2, "The Journal should already be at its top edge on launch.")
    }

    @MainActor
    func testSubmittingSearchKeepsJournalMarginsAndCentersItsFloatingTitle() {
        let app = makeApp()
        app.launch()
        let field = app.textFields["Search"]
        let card = card(withAccessibilityIdentifier: "Journal blog item card", in: app)
        XCTAssertTrue(field.waitForExistence(timeout: uiLoadTimeout))
        XCTAssertTrue(card.waitForExistence(timeout: uiLoadTimeout))
        let fieldLeft = field.frame.minX
        let cardFrame = card.frame

        field.tap()
        field.typeText("Camargue\n")
        XCTAssertTrue(app.buttons["Clear search"].waitForExistence(timeout: uiLoadTimeout))
        XCTAssertEqual(field.frame.minX, fieldLeft, accuracy: 2, "Search field horizontal position")
        XCTAssertEqual(card.frame.minX, cardFrame.minX, accuracy: 2, "DayPost leading edge")
        XCTAssertEqual(card.frame.maxX, cardFrame.maxX, accuracy: 2, "DayPost trailing edge")
        XCTAssertEqual(card.frame.midX, app.frame.midX, accuracy: 2, "DayPost centre")

        app.swipeUp()
        let title = app.staticTexts["Journal trip title"]
        XCTAssertTrue(waitForPredicate(NSPredicate(format: "label == %@", "Camargue"), on: title))
        XCTAssertEqual(title.frame.midX, app.frame.midX, accuracy: 2)
    }

    @MainActor
    func testLongFloatingSearchTitleUsesAvailableJournalWidth() {
        let app = makeApp()
        app.launchArguments.append("-ui-testing-collapsed-journal-header")
        app.launch()

        let field = app.textFields["Search"]
        XCTAssertTrue(field.waitForExistence(timeout: uiLoadTimeout))
        field.tap()
        let query = String(repeating: "A long journal search ", count: 8) + "today"
        field.typeText(query + "\n")

        let title = app.staticTexts["Journal trip title"]
        XCTAssertTrue(waitForPredicate(NSPredicate(format: "label == %@", query), on: title))
        let menu = app.buttons["Show menu"]
        let leadingEdge = menu.exists ? menu.frame.maxX + 8 : app.frame.minX + 18
        XCTAssertGreaterThanOrEqual(title.frame.minX, leadingEdge - 2)
        let availableWidth = app.frame.maxX - 18 - leadingEdge
        XCTAssertGreaterThanOrEqual(title.frame.width, availableWidth - 16)
    }

    @MainActor
    func testJournalSearchSubmitsAndClears() {
        let app = makeApp()
        app.launch()
        let field = app.textFields["Search"]
        XCTAssertTrue(field.waitForExistence(timeout: uiLoadTimeout))
        field.tap()
        field.typeText("no-such-journal-entry")
        let newestDay = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "DAY 2 OF")).firstMatch
        XCTAssertTrue(newestDay.exists)
        field.typeText("\n")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@", "No Results"))
            .firstMatch.waitForExistence(timeout: uiLoadTimeout))
        app.buttons["Clear search"].tap()
        XCTAssertTrue(newestDay.waitForExistence(timeout: uiLoadTimeout))

        field.tap()
        field.typeText("bouilla\n")
        XCTAssertTrue(newestDay.waitForExistence(timeout: uiLoadTimeout))
        app.swipeUp()
        XCTAssertTrue(waitForPredicate(NSPredicate(format: "label == %@", "bouilla"), on: app.staticTexts["Journal trip title"]))
    }

    @MainActor
    func testJournalHeaderLeadingPositionMatchesDeviceLayout() throws {
        let app = makeApp()
        app.launch()

        let title = app.staticTexts["Journal trip title"]
        XCTAssertTrue(title.waitForExistence(timeout: uiLoadTimeout))

        let menuButton = app.buttons["Show menu"]
        if menuButton.exists {
            XCTAssertGreaterThanOrEqual(
                title.frame.minX,
                menuButton.frame.maxX,
                "The iPad journal title should leave room for the menu button."
            )
        } else {
            XCTAssertEqual(
                title.frame.minX,
                app.frame.minX + 18,
                accuracy: 2,
                "The iPhone journal title should have no leading action offset."
            )
        }
    }

    @MainActor
    func testJournalHeaderCollapsePreservesDeviceSpecificPositioning() throws {
        let expandedApp = makeApp()
        expandedApp.launch()

        let expandedTitle = expandedApp.staticTexts["Journal trip title"]
        XCTAssertTrue(expandedTitle.waitForExistence(timeout: uiLoadTimeout))
        let expandedWidth = expandedTitle.frame.width
        expandedApp.terminate()

        let app = makeApp()
        app.launchArguments.append("-ui-testing-collapsed-journal-header")
        app.launch()

        let title = app.staticTexts["Journal trip title"]
        XCTAssertTrue(title.waitForExistence(timeout: uiLoadTimeout))
        XCTAssertLessThan(
            title.frame.width,
            expandedWidth - 20,
            "Expected the journal title to use its collapsed width."
        )

        let menuButton = app.buttons["Show menu"]
        if menuButton.exists {
            XCTAssertGreaterThanOrEqual(
                title.frame.minX,
                menuButton.frame.maxX,
                "The collapsing iPad title should continue to leave room for the menu button."
            )
        } else {
            XCTAssertEqual(
                title.frame.midX,
                app.frame.midX,
                accuracy: 3,
                "The collapsed iPhone title should be centered with symmetric action reservations."
            )
        }
    }

    @MainActor
    func testJournalOpensAtLatestDay() throws {
        let app = makeApp()
        app.launch()
        openSeededTripJournal(in: app)

        let latestDay = app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@", "DAY 2 OF")
        ).firstMatch
        XCTAssertTrue(latestDay.waitForExistence(timeout: uiLoadTimeout))
    }

    @MainActor
    func testEditedPostRemainsOnItsJournalDayAfterReload() throws {
        let app = makeApp()
        app.launchArguments.append("-ui-testing-open-detail")
        app.launch()

        let updatedText = " Edited after journal reload."
        let editor = app.textViews["BlogItem blog text"]
        XCTAssertTrue(editor.waitForExistence(timeout: uiLoadTimeout))
        editor.tap()
        editor.typeText(updatedText)
        app.buttons["Save"].tap()

        let updatedCard = journalCard(containing: updatedText, in: app)
        XCTAssertTrue(updatedCard.waitForExistence(timeout: uiLoadTimeout))
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "DAY 2 OF")).firstMatch.exists,
            "Expected the edited post to remain on its original journal day."
        )
    }

    @MainActor
    func testCurrentTripOpensInsideTripsNavigation() throws {
        try XCTSkipIf(
            UIDevice.current.userInterfaceIdiom == .pad,
            "iPad uses sidebar navigation rather than the iPhone Trips tab."
        )

        let app = makeApp()
        app.launch()
        openSeededTripJournal(in: app)

        XCTAssertTrue(app.staticTexts["Journal trip title"].waitForExistence(timeout: uiLoadTimeout))
        XCTAssertTrue(app.buttons["Trip actions"].exists)
        XCTAssertTrue(app.buttons["Back"].exists)
    }

    @MainActor
    func testTripJournalHeaderBackButtonReturnsToTrips() throws {
        try XCTSkipIf(
            UIDevice.current.userInterfaceIdiom == .pad,
            "iPad uses sidebar navigation rather than the iPhone Trips tab."
        )

        let app = makeApp()
        app.launchArguments.append("-ui-testing-historical-trip")
        app.launch()
        openSeededTripJournal(in: app)

        XCTAssertTrue(app.staticTexts["Journal trip title"].waitForExistence(timeout: uiLoadTimeout))
        XCTAssertTrue(app.buttons["Trip actions"].exists)

        let backButton = app.buttons["Back"]
        XCTAssertTrue(backButton.exists)
        backButton.tap()

        XCTAssertTrue(app.staticTexts["Trips"].waitForExistence(timeout: uiLoadTimeout))
        XCTAssertFalse(app.staticTexts["Journal trip title"].exists)
    }

    @MainActor
    func testJournalTitleAnimatesFromJournalToTopmostTrip() throws {
        let app = makeApp()
        app.launch()

        let title = app.staticTexts["Journal trip title"]
        XCTAssertTrue(title.waitForExistence(timeout: uiLoadTimeout))
        XCTAssertEqual(title.label, "Journal")

        app.swipeUp(velocity: .fast)

        XCTAssertTrue(
            waitForPredicate(
                NSPredicate(format: "label CONTAINS %@", "Provence by Train"),
                on: title
            ),
            "Expected the compact Journal title to transition to the topmost trip."
        )
    }

    @MainActor
    func testJournalTitleRemainsTripWhileScrollingThroughLongDay() throws {
        let app = makeApp()
        app.launch()

        let title = app.staticTexts["Journal trip title"]
        XCTAssertTrue(title.waitForExistence(timeout: uiLoadTimeout))

        app.swipeUp(velocity: .fast)
        XCTAssertTrue(
            waitForPredicate(
                NSPredicate(format: "label CONTAINS %@", "Provence by Train"),
                on: title
            )
        )

        app.swipeUp(velocity: .slow)

        XCTAssertTrue(
            waitForPredicate(
                NSPredicate(format: "label CONTAINS %@", "Provence by Train"),
                on: title
            ),
            "Expected the trip title to remain while later entries from the same long day are topmost."
        )
    }

    @MainActor
    func testClosedTripShowsOldestEntryOnOpenAndAfterEachSortChange() {
        let app = makeApp()
        app.launchArguments.append("-ui-testing-historical-trip")
        app.launch()
        openSeededTripJournal(in: app)

        let oldest = journalCard(containing: "The first train south", in: app)
        let visible = NSPredicate(format: "hittable == true")
        XCTAssertTrue(waitForPredicate(visible, on: oldest))
        for order in ["Newest first", "Oldest first"] {
            app.buttons["Trip actions"].tap()
            app.buttons[order].tap()
            XCTAssertTrue(waitForPredicate(visible, on: oldest), order)
        }
    }

    @MainActor
    func testReturningToJournalAndReselectingItShowsNewestEntry() {
        let app = makeApp()
        app.launchArguments.append("-ui-testing-journal-scroll-regression")
        app.launch()

        let newest = journalCard(containing: "Journal scroll regression entry 23", in: app)
        let visible = NSPredicate(format: "hittable == true")
        XCTAssertTrue(waitForPredicate(visible, on: newest))
        for switchAway in [true, false] {
            app.swipeUp(velocity: .fast)
            XCTAssertTrue(waitForPredicate(NSPredicate(format: "hittable == false"), on: newest))
            if switchAway {
                selectSection("Trips", in: app)
                XCTAssertTrue(waitForPredicate(visible, on: app.buttons["Create trip"]))
            }
            selectSection("Journal", in: app)
            XCTAssertTrue(waitForPredicate(visible, on: newest))
        }
    }

    @MainActor
    private func selectSection(_ title: String, in app: XCUIApplication) {
        if UIDevice.current.userInterfaceIdiom == .pad {
            app.buttons["Show menu"].tap()
        }
        let section = app.buttons[title]
        XCTAssertTrue(waitForPredicate(NSPredicate(format: "hittable == true"), on: section))
        section.tap()
    }

    @MainActor
    func testJournalCanBeManuallyScrolledBackToNewestEntry() throws {
        let app = makeApp()
        app.launchArguments.append("-ui-testing-journal-scroll-regression")
        app.launch()

        let newestCard = journalCard(containing: "Journal scroll regression entry 23", in: app)
        let oldestCardInLongDay = journalCard(containing: "Journal scroll regression entry 0", in: app)
        XCTAssertTrue(newestCard.waitForExistence(timeout: uiLoadTimeout))

        for _ in 0..<12 {
            if oldestCardInLongDay.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        XCTAssertTrue(oldestCardInLongDay.waitForExistence(timeout: uiLoadTimeout))
        XCTAssertTrue(
            oldestCardInLongDay.isHittable,
            "Expected to reach the earliest entry in the long Journal day."
        )

        for _ in 0..<12 {
            if newestCard.isHittable { break }
            app.swipeDown(velocity: .slow)
        }

        XCTAssertTrue(
            waitForPredicate(NSPredicate(format: "hittable == true"), on: newestCard),
            "Repeated manual upward scrolling should return to the newest Journal entry."
        )
    }

    @MainActor
    func testJournalCanScrollBackAcrossGalleryDays() throws {
        let app = makeApp()
        app.launchArguments.append("-ui-testing-journal-gallery-scroll")
        app.launch()

        assertCanScrollBackAcrossGalleryDays(in: app)
    }

    @MainActor
    func testTripCanScrollBackAcrossGalleryDays() throws {
        let app = makeApp()
        app.launchArguments.append("-ui-testing-journal-gallery-scroll")
        app.launch()
        openSeededTripJournal(in: app)

        assertCanScrollBackAcrossGalleryDays(in: app)
    }

    @MainActor
    private func assertCanScrollBackAcrossGalleryDays(in app: XCUIApplication) {
        let newestCard = journalCard(containing: "Gallery scroll day 24 entry 2", in: app)
        let oldestCard = journalCard(containing: "Gallery scroll day 19 entry 0", in: app)
        let newestDay = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "DAY 6 OF")
        ).firstMatch
        XCTAssertTrue(newestCard.waitForExistence(timeout: uiLoadTimeout))
        XCTAssertTrue(newestCard.isHittable)
        XCTAssertTrue(newestDay.isHittable)

        // Cross multiple lazy day boundaries twice so galleries are recreated on return.
        for _ in 0..<2 {
            for _ in 0..<32 {
                if oldestCard.isHittable { break }
                app.swipeUp(velocity: .fast)
            }
            XCTAssertTrue(oldestCard.isHittable, "Expected to reach the oldest gallery-test day.")

            for _ in 0..<32 {
                if newestDay.isHittable { break }
                app.swipeDown(velocity: .slow)
            }
            XCTAssertTrue(
                waitForPredicate(NSPredicate(format: "hittable == true"), on: newestDay),
                "Manual scrolling must reach the newest day header after crossing gallery days."
            )
            XCTAssertTrue(newestCard.isHittable)
        }
    }

    @MainActor
    func testDetailHidesAppTabBar() throws {
        try XCTSkipIf(
            UIDevice.current.userInterfaceIdiom == .pad,
            "iPad uses a sidebar and floating compose control rather than the iPhone tab bar."
        )

        let app = makeApp()
        app.launchArguments.append("-ui-testing-open-detail")
        app.launch()

        let blogText = app.textViews["BlogItem blog text"]
        XCTAssertTrue(blogText.waitForExistence(timeout: uiLoadTimeout))
        XCTAssertTrue(
            waitForPredicate(NSPredicate(format: "hittable == false"), on: app.buttons["Journal"])
        )
        XCTAssertFalse(app.buttons["Trips"].isHittable)
        XCTAssertFalse(app.buttons["New BlogItem"].isHittable)
    }
}
