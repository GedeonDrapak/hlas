import Foundation
import XCTest
@testable import Hlas

final class InterfaceLanguageTests: XCTestCase {
    func testSystemAndExplicitSelection() {
        let options = ["en", "cs"]
        XCTAssertEqual(InterfaceLanguage.resolve("system", preferred: ["cs-CZ"], available: options), "cs")
        XCTAssertEqual(InterfaceLanguage.resolve("en", preferred: ["cs-CZ"], available: options), "en")
        XCTAssertEqual(InterfaceLanguage.resolve("system", preferred: ["ja-JP"], available: options), "en")
        XCTAssertEqual(InterfaceLanguage.resolve("system", preferred: ["de-DE"], available: options + ["de"]), "en")
    }

    func testRenameKeepsRecordingIDAndContents() throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("stable.m4a")
        let bytes = Data([1, 2, 3])
        try bytes.write(to: url)
        let names = RecordingNames(directory: root.appendingPathComponent(".titles"))
        try names.write("Schůzka s týmem", for: url)
        XCTAssertEqual(names.read(url), "Schůzka s týmem")
        try names.write("Změněný název", for: url)
        XCTAssertEqual(names.read(url), "Změněný název")
        names.remove(url)
        XCTAssertNil(names.read(url))
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }
}
