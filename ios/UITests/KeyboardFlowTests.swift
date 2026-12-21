#if targetEnvironment(simulator)
import XCTest

/// Opt-in tests for an isolated simulator with the Hlas keyboard already
/// enabled. These never edit system settings or access a real microphone.
final class KeyboardFlowTests: XCTestCase {
    @MainActor private func start() throws -> XCUIApplication {
        guard ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "Hlas Keyboard QA" else { throw XCTSkip("Private QA simulator only") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-introComplete", "YES", "-keyboardUsed", "YES", "-HlasSimulatedCapture", "-mode", "local"]
        app.launch()
        XCTAssertTrue(app.buttons["Klávesnice Hlas"].waitForExistence(timeout: 6))
        app.buttons["Klávesnice Hlas"].tap()
        app.buttons["Zapnout mikrofon na 5 minut"].tap()
        app.buttons["Vyzkoušet tady"].tap()
        sleep(2)
        for _ in 0..<8 {
            if app.buttons["Continue"].exists { app.buttons["Continue"].tap(); sleep(1); continue }
            if app.buttons["KeyboardMic"].exists || app.buttons["Jak zapnout diktování"].exists || app.buttons["mezera"].exists && app.buttons["ABC"].exists { break }
            let globe = app.buttons["Next keyboard"]
            guard globe.exists else { break }
            globe.tap()
            sleep(1)
        }
        XCTAssertTrue(app.buttons["KeyboardMic"].exists)
        return app
    }

    @MainActor private func capture(_ app: XCUIApplication, _ name: String) {
        let item = XCTAttachment(screenshot: app.screenshot())
        item.name = name
        item.lifetime = .keepAlways
        add(item)
    }

    @MainActor func testCzech() throws {
        let app = try start()
        let field = app.textViews["KeyboardTestField"]
        let elements = app.descendants(matching: .any)
        func key(_ name: String) -> XCUIElement {
            elements.matching(NSPredicate(format: "label == %@", name)).firstMatch
        }
        key("r").press(forDuration: 0.6)
        key("i").press(forDuration: 0.6)
        key("c").press(forDuration: 0.6)
        key("n").tap()
        key("y").press(forDuration: 0.55)
        XCTAssertEqual(field.value as? String, "říčný")
        key("mezera").tap()
        key("Velká písmena").tap()
        key("H").tap()
        for letter in ["l","a","s"] { key(letter).tap() }
        XCTAssertEqual(field.value as? String, "říčný Hlas")
        capture(app, "15-czech")
        key("123").tap()
        capture(app, "16-numbers")
        key("1").tap()
        key("2").tap()
        key("Smazat znak").tap()
        key("ABC").tap()
        XCTAssertEqual(field.value as? String, "říčný Hlas1")
        key("Emoji").tap()
        capture(app, "17-emoji")
        key("😀").tap()
        key("ABC").tap()
        XCTAssertEqual(field.value as? String, "říčný Hlas1😀")
    }
    @MainActor func testTapHoldCancelAndPowerOff() throws {
        let app = try start()
        let mic = app.buttons["KeyboardMic"]
        capture(app, "11-ready")
        XCTAssertEqual(mic.label,"Diktovat")
        mic.tap()
        sleep(1)
        capture(app, "12-active")
        XCTAssertTrue(mic.label.contains("Zastavit"))
        mic.tap()
        sleep(2)
        capture(app, "13-inserted")
        let field = app.textViews["KeyboardTestField"]
        let value = "Zítra ráno pošlu nabídku Petrovi."
        XCTAssertEqual(field.value as? String, value)
        mic.press(forDuration: 0.8)
        sleep(2)
        XCTAssertEqual(field.value as? String, value + " " + value)
        mic.tap()
        sleep(1)
        app.buttons["Zahodit diktát"].tap()
        sleep(1)
        XCTAssertEqual(field.value as? String, value + " " + value)
        app.buttons["Vypnout mikrofon"].tap()
        sleep(1)
        XCTAssertTrue(app.staticTexts["Zapni mikrofon v Hlasu"].exists)
    }
    @MainActor func testUnclaimedResultExpiresAndNextTakeWorks() throws {
        let app = try start()
        let mic = app.buttons["KeyboardMic"]
        let field = app.textViews["KeyboardTestField"]
        mic.tap()
        sleep(1)
        app.descendants(matching: .any).matching(NSPredicate(format: "label == 'b'")).firstMatch.tap()
        mic.tap()
        sleep(2)
        XCTAssertEqual(mic.label, "Vložit text")
        XCTAssertTrue(mic.wait(for: \.label, toEqual: "Diktovat", timeout: 65))
        XCTAssertEqual(field.value as? String, "b")
        mic.press(forDuration: 0.8)
        sleep(2)
        XCTAssertEqual(field.value as? String, "b Zítra ráno pošlu nabídku Petrovi.")
    }

    @MainActor func testGuardManualInsertAfterTyping() throws {
        let app = try start()
        let mic = app.buttons["KeyboardMic"]
        let field = app.textViews["KeyboardTestField"]
        mic.tap()
        sleep(5)
        XCTAssertEqual(mic.label,"Zastavit")
        let letters = app.descendants(matching: .any)
        letters.matching(NSPredicate(format: "label == 'b'")).firstMatch.tap()
        mic.tap()
        sleep(2)
        XCTAssertEqual(field.value as? String, "b")
        XCTAssertEqual(mic.label,"Vložit text")
        mic.tap()
        sleep(1)
        XCTAssertEqual(field.value as? String, "b Zítra ráno pošlu nabídku Petrovi.")
    }
}
#endif
