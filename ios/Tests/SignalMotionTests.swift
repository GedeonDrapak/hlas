import XCTest
@testable import HlasPhone

final class SignalMotionTests: XCTestCase {
    func testReversalPreservesDotOrderAndPhase() {
        var motion = SignalMotion()
        let t = Date.timeIntervalSinceReferenceDate + 1
        let phase = motion.pose(t)
        motion.change(true, at: t)
        XCTAssertEqual(motion.progress(t), 0)
        XCTAssertEqual(motion.pose(t + 0.1).angle, phase.angle, accuracy: 0.001)
        XCTAssertEqual(motion.slots.sorted(), Array(PillSignal.dots.indices))
        let mapping = motion.slots
        let mid = motion.progress(t + 0.28)
        XCTAssertEqual(mid, 0.5, accuracy: 0.001)
        motion.change(false, at: t + 0.28)
        XCTAssertEqual(motion.progress(t + 0.28), mid)
        motion.change(true, at: t + 0.32)
        XCTAssertEqual(motion.slots, mapping)
        XCTAssertEqual(motion.progress(t + 1), 1)
        motion.change(false, at: t + 1)
        XCTAssertEqual(motion.progress(t + 1.33), 0)
        XCTAssertEqual(motion.pose(t + 1.32).angle, phase.angle, accuracy: 0.001)
        print("Pill sample count", mapping.count)
    }
}
