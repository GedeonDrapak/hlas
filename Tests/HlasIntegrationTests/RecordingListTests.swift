import AVFoundation
import XCTest
@testable import Hlas

final class RecordingListTests: XCTestCase {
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
        XCTAssertEqual(RecordingList.files(in: folder, excluding: active).map(\.lastPathComponent), [saved.lastPathComponent])
    }
}
