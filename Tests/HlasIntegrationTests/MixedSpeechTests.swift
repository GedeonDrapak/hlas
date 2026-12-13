import Foundation
import HlasCore
import Testing
@testable import Hlas

@Test(.enabled(if: ProcessInfo.processInfo.environment["HLAS_ENGLISH_FIXTURE"] != nil))
func offlineCzechAndEnglish() async throws {
    let englishPath = try #require(ProcessInfo.processInfo.environment["HLAS_ENGLISH_FIXTURE"])
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let cz = try AudioFileImporter.read(root.appendingPathComponent("windows/tests/fixtures/czech-48k.wav"), token: CancellationToken())
    let en = try AudioFileImporter.read(URL(fileURLWithPath: englishPath), token: CancellationToken())
    let engine = LocalWhisper()
    defer { engine.unloadAndWait() }
    let preferred = PreferredLanguages(["cs", "en"])
    for first in [true,false] {
        let mixed = (first ? cz : en) + [Float](repeating: 0, count: 17_600) + (first ? en : cz)
        let audio = try #require(AudioPreparation.padded(mixed))
        let text = try await PreferredWhisper(codes: preferred.codes, engine: engine).transcribe(samples: audio, language: preferred.singleHint, prompt: nil, keepAlive: 10)
        print("Mixed speech fixture: \(text)")
        let czech = try #require(text.localizedLowercase.range(of: "nabídku"))
        let english = try #require(text.localizedLowercase.range(of: "country"))
        #expect((czech.lowerBound < english.lowerBound) == first)
    }
}
