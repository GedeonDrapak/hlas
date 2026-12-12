import Testing
@testable import HlasCore

@Test func pauseBoundariesAreOrderedAndLossless() {
    var detector = PauseDetector()
    var samples = [Float](repeating: 0.1, count: 64_000)
    #expect(detector.boundary(in: samples) == nil)
    samples += Array(repeating: 0, count: 8_000)
    #expect(detector.boundary(in: samples) == 72_000)
    samples += Array(repeating: 0, count: 320_000)
    #expect(detector.boundary(in: samples) == nil)
    samples += Array(repeating: 0.1, count: 8_000)
    #expect(detector.boundary(in: samples) == nil)
    samples += Array(repeating: 0, count: 4_800)
    #expect(detector.boundary(in: samples) == samples.count)
}
@Test func policyKeepsSensitiveFactsAndTerms() {
    #expect(WritingContext.style(for: "com.apple.mail") == .email)
    #expect(WritingContext.style(for: "com.apple.Notes") == .notes)
    #expect(WritingContext.style(for: "com.tinyspeck.slackmacgap") == .chat)
    #expect(WritingContext.style(for: nil) == .standard)
    #expect(WritingContext.mode(for: "com.apple.Terminal", preferred: .smart) == .transcript)
    #expect(WritingContext.mode(for: "com.apple.mail", preferred: .transcript) == .transcript)
    #expect(WritingContext.needsReview("Pošli 300 Kč", original: "Pošli 30 Kč"))
    #expect(WritingContext.needsReview("Chci to", original: "Nechci to"))
    #expect(!WritingContext.needsReview("Zítra v 10:30.", original: "ehm zítra v 10:30"))
    #expect(WordList.merged(["Hlas"], with: "hlas\n  Říčany\nHlas_abc\n") == ["Hlas", "Říčany"])
}
