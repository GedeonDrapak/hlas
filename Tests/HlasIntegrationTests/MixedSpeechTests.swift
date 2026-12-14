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

/// The optimized decoder must reuse only its immediately preceding language
/// pass. Alternate languages and engines, including a failed/cancelled take,
/// then compare every byte with a separate full encode.
@Test(.enabled(if: ProcessInfo.processInfo.environment["HLAS_COMPARE_ENCODER"] == "1"))
func preferredEncoderMatchesFreshPass() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["HLAS_ENGLISH_FIXTURE"])
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let cs = try AudioFileImporter.read(root.appendingPathComponent("windows/tests/fixtures/czech-48k.wav"), token: CancellationToken())
    let en = try AudioFileImporter.read(URL(fileURLWithPath: path), token: CancellationToken())
    let engine = LocalWhisper()
    defer { engine.unloadAndWait() }
    let preferred = PreferredWhisper(codes: ["cs", "en"], engine: engine)
    for (samples, code) in [(cs, "cs"), (en, "en"), (cs, "cs"), (en, "en")] {
        let padded = try #require(AudioPreparation.padded(samples))
        for prompt in [nil, "Petrovi, country"] as [String?] {
            let fromAuto = try await preferred.transcribe(samples: padded, language: nil, prompt: prompt, keepAlive: 10)
            let fromFixed = try await engine.transcribe(samples: padded, language: code, prompt: prompt, keepAlive: 10)
            #expect(!fromAuto.isEmpty)
            #expect(fromAuto == fromFixed)
        }
        let cancel = Task { try await preferred.transcribe(samples: padded, language: nil, prompt: nil, keepAlive: 10) }
        try await Task.sleep(for: .milliseconds(50))
        cancel.cancel()
        do { _ = try await cancel.value; Issue.record("Cancelled take returned a transcript") }
        catch is CancellationError {}
    }
    let long = try #require(AudioPreparation.padded(Array(repeating: cs + [Float](repeating: 0, count: 14_400), count: 6).flatMap { $0 }))
    #expect(long.count > 30 * 16_000)
    let auto = try await preferred.transcribe(samples: long, language: nil, prompt: nil, keepAlive: 10)
    let fixed = try await engine.transcribe(samples: long, language: "cs", prompt: nil, keepAlive: 10)
    #expect(auto == fixed)
    if let file = ProcessInfo.processInfo.environment["HLAS_MONOLOGUE"] {
        let voice = try AudioFileImporter.read(URL(fileURLWithPath: file), token: CancellationToken())
        let input = try #require(AudioPreparation.padded(voice))
        #expect(input.count > 30 * 16_000)
        let text = try await preferred.transcribe(samples: input, language: nil, prompt: nil, keepAlive: 10)
        print("Monologue fixture:", text)
        for word in ["knihovn", "letadl", "jahod"] { #expect(text.localizedLowercase.contains(word)) }
    }
    #expect(auto.localizedLowercase.components(separatedBy: "nabídku").count == 7)
}
