import XCTest

final class PhoneTests: XCTestCase {
  @MainActor func testLaunchAndSwitchWithoutStartingTrial() {
    let app = XCUIApplication()
    app.launchArguments = ["-AppleLanguages", "(cs)"]
    app.launch()
    XCTAssertTrue(app.buttons["Diktovat"].waitForExistence(timeout: 8))
    XCTAssertTrue(app.buttons["Mám vlastní klíč Gemini"].exists)
    capture(app, "01-start")
    app.buttons["Vyzkoušet Hlas Cloud na 5 dní"].tap()
    XCTAssertTrue(app.secureTextFields["CloudKey"].waitForExistence(timeout: 4))
    capture(app, "02-cloud")
    app.buttons["Gemini"].tap()
    XCTAssertTrue(app.secureTextFields["GeminiKey"].waitForExistence(timeout: 3))
    let sk = app.buttons["Slovenčina"]
    XCTAssertTrue(sk.exists)
    let original = sk.isSelected
    sk.tap()
    XCTAssertNotEqual(sk.isSelected, original)
    capture(app, "03-gemini")
    sk.tap()
    XCTAssertEqual(sk.isSelected, original)
    app.buttons["iPhone"].tap()
    XCTAssertEqual(app.secureTextFields.count, 0)
    capture(app, "04-local")
  }

  @MainActor private func capture(_ app: XCUIApplication, _ name: String) {
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = name
    shot.lifetime = .keepAlways
    add(shot)
  }
}
