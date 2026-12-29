#if targetEnvironment(simulator)
import XCTest

final class MeetingFlowTests: XCTestCase {
    @MainActor func testStatsFoldersAndTasks() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-HlasSimulatedCapture", "-HlasMeetingFixture", "-introComplete", "YES", "-mode", "local"]
        app.launch()
        func shot(_ name: String) {
            let item = XCTAttachment(screenshot: app.screenshot())
            item.name = name
            item.lifetime = .keepAlways
            add(item)
        }
        XCTAssertTrue(app.buttons["Přehled"].waitForExistence(timeout: 5))
        sleep(2)
        shot("23-dashboard")
        app.buttons["Přehled"].tap()
        XCTAssertTrue(app.staticTexts["Nadiktovaná slova"].waitForExistence(timeout: 4))
        shot("24-stats")
        app.buttons["Nahrávky"].tap()
        XCTAssertTrue(app.buttons["Přepsat ze Souborů"].waitForExistence(timeout: 3))
        shot("25-record")
        app.buttons["Zápisy"].tap()
        let example = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Nový web'")).firstMatch
        XCTAssertTrue(example.waitForExistence(timeout: 4))
        shot("26-library")
        example.tap()
        XCTAssertTrue(app.staticTexts["Hlavní body"].waitForExistence(timeout: 4))
        // The iPhone app writes no summaries, so it must not show an empty section.
        XCTAssertFalse(app.staticTexts["Shrnutí"].exists)
        shot("27-notes")
        app.swipeUp()
        app.buttons["Splnit"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Vrátit"].firstMatch.exists)
        shot("28-tasks")
    }
}
#endif
