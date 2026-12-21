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

    @MainActor func testGlobeOpensOnceAndKeepsResponding() throws {
        let orb = VoiceOrbView(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
        orb.configure(recording: true)
        let ring = try XCTUnwrap(orb.layer?.sublayers?.first?.sublayers)
        orb.prepareGlobe()
        let globe = try XCTUnwrap(orb.layer?.sublayers?.first?.sublayers?.last)
        XCTAssertTrue(ring.allSatisfy(\.isHidden))
        XCTAssertFalse(globe.sublayers?.isEmpty ?? true)
        orb.openRing()
        XCTAssertTrue(ring.allSatisfy { !$0.isHidden })
        let initial = ring.map(\.position)
        var signal = VoiceSignal()
        signal.push(0.9)
        orb.display(signal)
        XCTAssertNotEqual(initial, ring.map(\.position))
        orb.openRing()
        XCTAssertTrue(ring.allSatisfy { !$0.isHidden })
        orb.setReduced(true)
        XCTAssertTrue(ring.allSatisfy { $0.animationKeys() == nil || $0.animationKeys()?.isEmpty == true })
    }

    @MainActor func testOrbMotionIsIndependentOfAudioAndStopsWithReducedMotion() throws {
        let orb = VoiceOrbView()
        orb.configure(recording: true)
        orb.setReduced(false)
        let rotor = try XCTUnwrap(orb.layer?.sublayers?.first)
        let dots = try XCTUnwrap(rotor.sublayers)
        XCTAssertEqual(rotor.animation(forKey: "orbit")?.duration, 15)
        let drift = try XCTUnwrap(dots.first?.animation(forKey: "drift") as? CAKeyframeAnimation)
        XCTAssertTrue(drift.isAdditive)
        XCTAssertNotEqual(drift.duration, dots[1].animation(forKey: "drift")?.duration)
        var signal = VoiceSignal()
        signal.push(1)
        orb.display(signal)
        XCTAssertTrue(dots.allSatisfy { $0.animation(forKey: "light") != nil })
        orb.setReduced(true)
        XCTAssertNil(rotor.animation(forKey: "orbit"))
        XCTAssertTrue(dots.allSatisfy { ($0.animationKeys() ?? []).isEmpty })
        orb.setReduced(false)
        XCTAssertNotNil(rotor.animation(forKey: "orbit"))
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
        let dots = try XCTUnwrap(orb.layer?.sublayers?.first?.sublayers)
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
