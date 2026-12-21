import XCTest

final class PhoneTests: XCTestCase {
    @MainActor private func start() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-introComplete", "YES", "-keyboardUsed", "NO", "-AppleLanguages", "(cs)", "-mode", "local", "-HlasSimulatedCapture"]
        app.launch()
        XCTAssertTrue(app.buttons["Diktovat"].waitForExistence(timeout: 8))
        return app
    }

    @MainActor func testSettingsPages() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-HlasResetIntro", "-HlasSimulatedCapture", "-mode", "local"]
        app.launch()
        XCTAssertTrue(app.buttons["Přeskočit"].waitForExistence(timeout: 7))
        app.buttons["Přeskočit"].tap()
        app.buttons["Nastavení"].tap()
        XCTAssertTrue(app.buttons["Jazyky"].waitForExistence(timeout: 3))
        capture(app, "30-settings")
        for (index, label) in ["Způsob přepisu", "Jazyky", "Úpravy diktátu", "Slovník", "Klávesnice"].enumerated() {
            app.buttons[label].tap()
            XCTAssertTrue(app.navigationBars[label].waitForExistence(timeout: 4))
            capture(app, "3" + String(index + 1) + "-detail")
            app.navigationBars.buttons.firstMatch.tap()
        }
        app.buttons["Projít úvod znovu"].tap()
        XCTAssertTrue(app.buttons["Začít"].waitForExistence(timeout: 4))
    }

    @MainActor func testLaunchAndSwitchWithoutStartingTrial() {
        let app = start()
        XCTAssertTrue(app.buttons["Vlastní API klíč"].exists)
        capture(app, "01-start")
        app.buttons["Hlas Cloud"].tap()
        XCTAssertTrue(app.secureTextFields["CloudKey"].waitForExistence(timeout: 4))
        capture(app, "02-cloud")
        app.buttons["Vlastní klíč"].tap()
        XCTAssertTrue(app.secureTextFields["GeminiKey"].waitForExistence(timeout: 3))
        capture(app, "03-gemini")
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Preferované jazyky'")).firstMatch.tap()
        let sk = app.buttons["Slovenčina"]
        XCTAssertTrue(sk.exists)
        let original = sk.isSelected
        sk.tap()
        XCTAssertTrue(sk.wait(for: \.isSelected, toEqual: !original, timeout: 2))
        capture(app, "03-languages")
        sk.tap()
        XCTAssertTrue(sk.wait(for: \.isSelected, toEqual: original, timeout: 2))
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["iPhone"].tap()
        XCTAssertEqual(app.secureTextFields.count, 0)
        capture(app, "04-local")
    }

    @MainActor func testTapStopAndDelete() {
        let app = start()
        app.buttons["Diktovat"].tap()
        XCTAssertTrue(app.buttons["Zastavit"].waitForExistence(timeout: 4))
        capture(app, "05-recording")
        app.buttons["Zastavit"].tap()
        XCTAssertTrue(app.buttons["Kopírovat"].waitForExistence(timeout: 4))
        capture(app, "06-transcript")
        app.buttons["Smazat"].tap()
        XCTAssertFalse(app.buttons["Kopírovat"].exists)
        app.buttons["Diktovat"].tap()
        app.buttons["Zahodit diktát"].tap()
        XCTAssertTrue(app.buttons["Diktovat"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Kopírovat"].exists)
    }

    @MainActor func testRecorderOpensIdle() {
        let app = start()
        app.buttons["Diktafon"].tap()
        XCTAssertTrue(app.buttons["Začít nahrávat schůzku"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["Přepsat ze Souborů"].exists)
        XCTAssertFalse(app.buttons["Zastavit a uložit"].exists)
        capture(app, "18-recorder")
    }

    @MainActor func testKeyboardSetupAndStop() {
        let app = start()
        app.buttons["Klávesnice Hlas"].tap()
        XCTAssertTrue(app.buttons["Hlas už mám v seznamu"].waitForExistence(timeout: 4))
        capture(app, "40-add")
        app.buttons["Hlas už mám v seznamu"].tap()
        XCTAssertTrue(app.buttons["Pokračovat ke zkoušce"].waitForExistence(timeout: 4))
        capture(app, "41-access")
        app.buttons["Pokračovat ke zkoušce"].tap()
        let button = app.buttons["Zapnout mikrofon na 5 minut"]
        XCTAssertTrue(button.waitForExistence(timeout: 4))
        capture(app, "07-setup")
        button.tap()
        XCTAssertTrue(app.buttons["Vypnout"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.textViews["KeyboardTestField"].waitForExistence(timeout: 4))
        capture(app, "08-armed")
        app.buttons["Vypnout"].tap()
        XCTAssertTrue(app.buttons["Diktovat"].waitForExistence(timeout: 4))
    }

    @MainActor private func capture(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
