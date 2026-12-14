import Foundation
import XCTest
@testable import Hlas

final class WhatsNewTests: XCTestCase {
    private let suite = UUID().uuidString
    private lazy var defaults = UserDefaults(suiteName: suite)!
    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func notes(_ version: String = "0.8.0", _ build: String = "15") -> ReleaseHighlights {
        ReleaseHighlights(version: version, build: build, highlights: [])
    }

    func testCleanInstallGetsOnlyWelcome() {
        XCTAssertFalse(notes().shouldAnnounce(in: defaults))
        defaults.set(true, forKey: "hasOnboarded")
        XCTAssertFalse(notes().shouldAnnounce(in: defaults))
        XCTAssertTrue(notes("0.8.1", "16").shouldAnnounce(in: defaults))
    }

    func testFirstUpgradeAndDeferredPresentation() {
        defaults.set(true, forKey: "hasOnboarded")
        XCTAssertTrue(notes().shouldAnnounce(in: defaults))
        XCTAssertTrue(notes().shouldAnnounce(in: defaults))
        notes().markSeen(in: defaults)
        XCTAssertFalse(notes().shouldAnnounce(in: defaults))
        XCTAssertTrue(notes("0.8.0", "16").shouldAnnounce(in: defaults))
        XCTAssertTrue(notes("0.10.0", "20").shouldAnnounce(in: defaults))
    }

    func testDowngradeDoesNotRearmNotice() {
        defaults.set(true, forKey: "hasOnboarded")
        notes().markSeen(in: defaults)
        let old = notes("0.7.0", "14")
        XCTAssertFalse(old.shouldAnnounce(in: defaults))
        old.markSeen(in: defaults)
        XCTAssertFalse(notes().shouldAnnounce(in: defaults))
    }

    func testReleaseIncludesCurrentHighlights() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/WhatsNew.json"))
        let release = try JSONDecoder().decode(ReleaseHighlights.self, from: data)
        let project = try String(contentsOf: root.appendingPathComponent("project.yml"), encoding: .utf8)
        let app = try XCTUnwrap(project.components(separatedBy: "  HlasWidgets:").first)
        XCTAssertTrue(app.contains("CFBundleShortVersionString: " + release.version + "\n"))
        XCTAssertTrue(app.contains("CFBundleVersion: \"" + release.build + "\"\n"))
        XCTAssertTrue((1...3).contains(release.highlights.count))
        for row in release.highlights {
            XCTAssertTrue((1...46).contains(row.title.count))
            XCTAssertTrue((1...145).contains(row.detail.count))
            XCTAssertFalse(row.symbol.isEmpty)
        }
    }
}
