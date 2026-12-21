import AVFoundation
import XCTest
import HlasCore
@testable import Hlas

final class RecordingListTests: XCTestCase {
    func testRetentionOnlyTargetsNewTranscribedRecordings() throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let start = Date().addingTimeInterval(-5)
        let name = "2026-12-15 19.00.00 AB12EF.m4a"
        let file = root.appendingPathComponent(name)
        try Data().write(to: file)
        try Data().write(to: root.appendingPathComponent("import.m4a"))
        let later = start.addingTimeInterval(61 * 86400)
        XCTAssertTrue(RecordingList.expired(in: root, since: start, now: start.addingTimeInterval(59 * 86400)).isEmpty)
        XCTAssertTrue(RecordingList.expired(in: root, since: start.addingTimeInterval(60), now: later).isEmpty)
        XCTAssertEqual(RecordingList.expired(in: root, since: start, now: later).map(\.lastPathComponent), [name])
        var note = Meeting(transcript: "Test", title: "Test", duration: 12)
        note.recordingName = name
        XCTAssertTrue(RecordingList.transcribedNames([]).isEmpty)
        XCTAssertEqual(RecordingList.transcribedNames([note]), [name])
    }

    func testMeetingCornersAndSizes() {
        for screen in [CGRect(x: -1600, y: 120, width: 1600, height: 900),
                       CGRect(x: 0, y: 58, width: 1440, height: 820)] {
            for corner in MeetingCorner.allCases {
                for tiny in [false, true] {
                    let rect = corner.frame(in: screen, collapsed: tiny)
                    XCTAssertTrue(screen.contains(rect))
                    XCTAssertEqual(rect.height, tiny ? 32 : 40)
                    XCTAssertEqual(MeetingCorner.nearest(CGPoint(x: rect.midX, y: rect.midY), in: screen), corner)
                    XCTAssertEqual(corner.left ? rect.minX - screen.minX : screen.maxX - rect.maxX, 16)
                }
            }
        }
    }

    func testRememberAudioSource() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertTrue(MacMeetings.preferredSource(in: defaults))
        defaults.set(false, forKey: "meetingIncludeSystem")
        XCTAssertFalse(MacMeetings.preferredSource(in: defaults))
    }

    func testSkipsActiveHiddenAndLinkedFiles() throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        XCTAssertTrue(RecordingList.files(in: folder, excluding: nil).isEmpty)
        let active = folder.appendingPathComponent("active.m4a")
        let saved = folder.appendingPathComponent("saved.m4a")
        for url in [active, saved, folder.appendingPathComponent(".partial.m4a"), folder.appendingPathComponent("notes.txt")] {
            try Data().write(to: url)
        }
        try fm.createSymbolicLink(at: folder.appendingPathComponent("alias.m4a"), withDestinationURL: saved)
        let visible = RecordingList.files(in: folder, excluding: active)
        XCTAssertEqual(visible.map(\.lastPathComponent), [saved.lastPathComponent])
        XCTAssertEqual(RecordingList.completed(saved, in: visible), visible.first)
        XCTAssertNil(RecordingList.completed(active, in: visible))
    }
}
