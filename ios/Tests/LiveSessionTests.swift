#if targetEnvironment(simulator)
import ActivityKit
import XCTest
@testable import HlasPhone

final class LiveSessionTests: XCTestCase {
    @MainActor func testPrivateSessionActivity() async throws {
        guard ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "Hlas Keyboard QA",
              ActivityAuthorizationInfo().areActivitiesEnabled else {
            throw XCTSkip("Live Activity requires an enabled test device")
        }
        let id = UUID()
        let content = ActivityContent(state: SessionActivity.ContentState(since: Date()), staleDate: nil)
        let activity = try Activity.request(attributes: SessionActivity(id: id), content: content, pushType: nil)
        XCTAssertEqual(activity.activityState, .active)
        XCTAssertEqual(activity.attributes.id, id)
        let stopped = expectation(description: "Only the displayed take should receive stop")
        let observer = NotificationCenter.default.addObserver(forName: .stopHlasSession,
            object: nil, queue: .main) { value in
                if value.object as? String == id.uuidString { stopped.fulfill() }
            }
        defer { NotificationCenter.default.removeObserver(observer) }
        _ = try await StopSession(id).perform()
        await fulfillment(of: [stopped], timeout: 2)
        await activity.end(nil, dismissalPolicy: .immediate)
        XCTAssertTrue(activity.activityState == .ended || activity.activityState == .dismissed)
    }
}
#endif
