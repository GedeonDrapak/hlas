#if targetEnvironment(simulator)
import XCTest

final class WelcomeTests: XCTestCase {
    @MainActor private func start() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(cs)", "-mode", "local", "-HlasSimulatedCapture", "-HlasResetIntro", "-keyboardUsed", "NO"]
        app.launch()
        XCTAssertTrue(app.buttons["Začít"].waitForExistence(timeout: 7))
        return app
    }

    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    @MainActor func testWelcomeToFirstTake() {
        let app = start()
        sleep(3)
        shot(app, "19-hello")
        app.buttons["Začít"].tap()
        XCTAssertTrue(app.buttons["Vlastní API klíč"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Hlas Cloud"].exists)
        shot(app, "20-choice")
        app.buttons["Vlastní API klíč"].tap()
        XCTAssertTrue(app.secureTextFields["GeminiKey"].waitForExistence(timeout: 4))
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["Pokračovat"].tap()
        XCTAssertTrue(app.buttons["Vybrat jazyky"].waitForExistence(timeout: 3))
        shot(app, "21-languages")
        app.buttons["Potvrdit jazyk"].tap()
        XCTAssertTrue(app.buttons["Zkusit první diktát"].waitForExistence(timeout: 3))
        shot(app, "22-try")
        app.buttons["Zkusit první diktát"].tap()
        XCTAssertTrue(app.buttons["Zastavit"].waitForExistence(timeout: 4))
        shot(app, "21-first-take")
        app.buttons["Zastavit"].tap()
        XCTAssertTrue(app.buttons["Kopírovat"].waitForExistence(timeout: 4))
        shot(app, "22-result")
    }

    @MainActor func testKeyboardOrSkip() {
        let app = start()
        app.buttons["Nastavit klávesnici"].tap()
        XCTAssertTrue(app.buttons["Hlas už mám v seznamu"].waitForExistence(timeout: 4))
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["Přeskočit"].tap()
        XCTAssertTrue(app.buttons["Diktovat"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Vypnout"].exists)
        app.terminate()
        app.launchArguments = ["-HlasSimulatedCapture"]
        app.launch()
        XCTAssertTrue(app.buttons["Diktovat"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Začít"].exists)
    }
}
#endif
