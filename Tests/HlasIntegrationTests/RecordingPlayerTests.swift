import XCTest
@testable import Hlas

final class RecordingPlayerTests: XCTestCase {
    @MainActor func testSeekingAndReplayState() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let player = try RecordingPlayer(root.appendingPathComponent("windows/tests/fixtures/czech-48k.wav"))
        defer { player.close() }
        XCTAssertFalse(player.playing)
        XCTAssertGreaterThan(player.duration, 2)
        player.seek(2)
        XCTAssertEqual(player.position, 2, accuracy: 0.1)
        player.seek(-8)
        XCTAssertEqual(player.position, 0, accuracy: 0.1)
        player.seek(player.duration + 10)
        XCTAssertTrue(player.finished)
        XCTAssertEqual(player.position, player.duration)
        player.seek(1)
        XCTAssertFalse(player.finished)
        XCTAssertEqual(RecordingPlayer.time(125), "2:05")
        XCTAssertEqual(RecordingPlayer.time(7325), "2:02:05")
    }
}
