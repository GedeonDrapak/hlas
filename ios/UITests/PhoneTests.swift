import XCTest

final class PhoneTests: XCTestCase {
  @MainActor func testLaunchAndSwitchWithoutStartingTrial() {
    let app = XCUIApplication()
    app.launchArguments = ["-AppleLanguages", "(cs)"]
    app.launch()
    XCTAssertTrue(app.buttons["Diktovat"].waitForExistence(timeout: 8))
    app.buttons["Vyzkoušet Hlas Cloud na 5 dní"].tap()
    XCTAssertTrue(app.secureTextFields["CloudKey"].waitForExistence(timeout: 4))
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "Consent before trial"
    shot.lifetime = .keepAlways
    add(shot)
    app.buttons["Gemini"].tap()
    XCTAssertTrue(app.secureTextFields["GeminiKey"].waitForExistence(timeout: 3))
    app.buttons["iPhone"].tap()
    XCTAssertEqual(app.secureTextFields.count, 0)
  }
}
