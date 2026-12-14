import Foundation
import Testing
@testable import HlasCore

@Test func preferredLanguageSelection() throws {
    let mixed = PreferredLanguages(["cs-CZ", " EN_us ", "en", "auto", "", "123", "cs"])
    #expect(mixed.codes == ["cs","en"])
    #expect(mixed.singleHint == nil)
    #expect(PreferredLanguages(["cs-CZ"]).singleHint == "cs")
    #expect(PreferredLanguages([]).singleHint == nil)
    let request = try GeminiTranscription.requestBody(audio: .inline(Data()), language: mixed.singleHint, vocabulary: ["Hlas"])
    let body = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let generation = try #require(body["generation_config"] as? [String:Any])
    let options = try #require(generation["transcription_config"] as? [String:Any])
    #expect(options["language_codes"] == nil)
    #expect(options["custom_vocabulary"] as? [String] == ["Hlas"])
}

@Test func automaticLanguageBoundaries() {
    let phrase = [Float](repeating: 0.1, count: 48_000)
    let gap = [Float](repeating: 0, count: 16_000)
    let input = phrase + gap + phrase
    let ranges = PreferredLanguages.speechRanges(input)
    #expect(ranges == [0..<56_000, 56_000..<112_000])
    #expect(ranges.flatMap { input[$0] } == input)
    #expect(PreferredLanguages.speechRanges(phrase + gap + [0.2]).count == 1)
    #expect(PreferredLanguages.speechRanges(phrase + [0,0] + phrase).count == 1)
    #expect(PreferredLanguages.speechRanges(phrase + gap + gap + gap).count == 1)
}

@Test func longMonologuesKeepEveryFrameAndPreferSilence() {
    var audio = [Float](repeating: 0.1, count: 72 * 16_000)
    for i in 16 * 16_000..<16 * 16_000 + 5_000 { audio[i] = 0 }
    for auto in [true, false] {
        let parts = PreferredLanguages.whisperRanges(audio, detectLanguage: auto)
        #expect(parts.allSatisfy { $0.count <= 28 * 16_000 })
        #expect(parts.first.map { audio[$0.upperBound] } == 0)
        #expect(parts.first?.lowerBound == 0 && parts.last?.upperBound == audio.count)
        #expect(zip(parts, parts.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound })
    }
}
