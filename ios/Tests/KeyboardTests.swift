import XCTest
@testable import HlasPhone

final class KeyboardTests: XCTestCase {
    func testLanguageSwitchRequiresIdleSession() {
        let now = Date()
        let session = UUID()
        let action = VoiceCommand(action: .language, session: session, request: nil, created: now)
        for phase in [VoiceStatus.Phase.ready, .listening, .transcribing, .failed, .result] {
            let state = VoiceStatus(session: session, request: nil, phase: phase, engine: "iPhone",
                                    until: now.addingTimeInterval(300), heartbeat: now)
            XCTAssertEqual(state.accepts(action, at: now), phase == .ready)
        }
    }

    func testCommandWindowAndPhase() {
        let now = Date()
        let token = UUID()
        let state = VoiceStatus(session: UUID(), request: token, phase: .listening, engine: "iPhone",
                                until: now.addingTimeInterval(300), heartbeat: now)
        func command(_ action: VoiceCommand.Action, _ delta: Double = 0) -> VoiceCommand {
            VoiceCommand(action: action, session: state.session, request: token, created: now.addingTimeInterval(delta))
        }
        XCTAssertTrue(state.accepts(command(.stop), at: now))
        XCTAssertTrue(state.accepts(command(.pause), at: now))
        XCTAssertFalse(state.accepts(command(.start), at: now))
        XCTAssertFalse(state.accepts(command(.retry), at: now))
        XCTAssertFalse(state.accepts(command(.stop, -8), at: now))
        XCTAssertFalse(state.accepts(command(.stop, 20), at: now))
        XCTAssertFalse(state.current(at: now.addingTimeInterval(7)))
        XCTAssertFalse(state.current(at: now.addingTimeInterval(301)))
        XCTAssertFalse(state.accepts(VoiceCommand(action: .stop, session: state.session,
                                                  request: UUID(), created: now), at: now))
        XCTAssertFalse(state.accepts(VoiceCommand(action: .close, session: UUID(),
                                                  request: token, created: now), at: now))
    }

    func testCommandsConsumedOnlyOnceAndResultsExpire() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bridge = KeyboardBridge(directory: folder)
        let now = Date()
        let state = VoiceStatus(session: UUID(), request: UUID(), phase: .result, engine: "iPhone",
                                until: now.addingTimeInterval(2), heartbeat: now, text: "Česká věta")
        try bridge.publish(state)
        XCTAssertEqual(bridge.read(at: now)?.text, "Česká věta")
        XCTAssertNil(bridge.read(at: now.addingTimeInterval(3)))
        let cmd = VoiceCommand(action: .consume, session: state.session, request: state.request, created: now)
        try bridge.send(cmd)
        XCTAssertEqual(bridge.takeCommand(), cmd)
        XCTAssertNil(bridge.takeCommand())
        let id = try XCTUnwrap(state.request)
        bridge.markPresent(id, at: now)
        XCTAssertTrue(bridge.present(id, at: now.addingTimeInterval(2)))
        XCTAssertFalse(bridge.present(UUID(), at: now))
        XCTAssertFalse(bridge.present(id, at: now.addingTimeInterval(5)))
        bridge.reset()
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }
}
