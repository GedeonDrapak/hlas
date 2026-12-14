import Foundation
import HlasCore
import XCTest
@testable import Hlas

final class HistoryDeletionTests: XCTestCase {
    @MainActor func testSingleDeletionPersistsEvenWithMatchingTexts() async throws {
        let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("history.json")
        let first = TranscriptEntry(text: "Same", rawText: "original one")
        let second = TranscriptEntry(text: "Same", rawText: "original two")
        try JSONEncoder().encode([first, second]).write(to: url)
        let history = History(url: url)
        for _ in 0..<100 where history.entries.count != 2 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(history.entries.count, 2)
        try history.delete(first.id)
        try history.delete(first.id)
        history.update(first.id, text: "late response")
        XCTAssertEqual(history.entries.map(\.id), [second.id])
        let disk = try JSONDecoder().decode([TranscriptEntry].self, from: Data(contentsOf: url))
        XCTAssertEqual(disk.map(\.id), [second.id])
        XCTAssertEqual(disk.first?.original, "original two")
        try history.delete(second.id)
        XCTAssertTrue(history.entries.isEmpty)
        XCTAssertEqual(try Data(contentsOf: url), Data("[]".utf8))
    }
}
