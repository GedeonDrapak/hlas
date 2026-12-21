import AppKit
import XCTest
@testable import Hlas

final class VoiceSignalTests: XCTestCase {
    func testMeterRisesTogetherAndReturnsToSilence() {
        var signal = VoiceSignal()
        let indices = 0..<VoiceSignal.count
        XCTAssertTrue(indices.allSatisfy { signal.height(at: $0) == 3 })
        signal.push(0.7)
        XCTAssertTrue(indices.allSatisfy { signal.height(at: $0) > 3 })
        for _ in 0..<32 { signal.push(2) }
        XCTAssertTrue(indices.allSatisfy { (3...22).contains(signal.height(at: $0)) })
        for _ in 0..<32 { signal.push(0) }
        signal.push(.nan)
        XCTAssertTrue(indices.allSatisfy { signal.height(at: $0) == 3 })
    }

    @MainActor func testFixedBarsAndReactiveDots() throws {
        let model = OverlayModel()
        let meter = MeterView()
        meter.configure()
        model.meter = meter
        let orb = VoiceOrbView()
        orb.configure(recording: true)
        model.orb = orb
        let bars = try XCTUnwrap(meter.layer?.sublayers)
        let dots = try XCTUnwrap(orb.layer?.sublayers)
        XCTAssertEqual(bars.count, VoiceSignal.count)
        XCTAssertFalse(dots.isEmpty)
        model.resetMeter()
        let positions = bars.map(\.position)
        let idle = dots.map(\.position)
        for level: Float in [0.1, 0.7, 0.2, 1, 0.6] {
            model.push(level: level)
            XCTAssertEqual(bars.map(\.position), positions)
            XCTAssertTrue(bars.allSatisfy { $0.position.y == 12 && $0.bounds.height > 3 })
        }
        XCTAssertNotEqual(dots.map(\.position), idle)
        XCTAssertTrue(dots.allSatisfy { $0.transform.m12 == 0 && $0.transform.m21 == 0 })
        model.resetMeter()
        XCTAssertEqual(dots.map(\.position), idle)
        XCTAssertTrue(bars.allSatisfy { $0.bounds.height == 3 })
    }
}
