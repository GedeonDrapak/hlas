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
    #expect(!WritingContext.needsReview("Kupte 5 jablek.", original: "kupte pět jablek"))
    #expect(!WritingContext.needsReview("Potřebuju:\n1. mléko\n2. chleba", original: "potřebuju mléko a chleba"))
    #expect(!WritingContext.needsReview("Stojí to 10000 korun.", original: "stojí to 10 000 korun"))
    #expect(!WritingContext.needsReview("Sraz v 10:30.", original: "sraz v 10.30"))
    #expect(!WritingContext.needsReview("Tak to pošli zítra nebo pozítří.", original: "no tak to pošli zítra nebo pozítří"))
    #expect(!WritingContext.needsReview("Sleva 10%.", original: "sleva 10 %"))
    #expect(!WritingContext.needsReview("Od 1.12.2026.", original: "od 1. 12. 2026"))
    #expect(WritingContext.needsReview("Od 2.12.2026.", original: "od 1. 12. 2026"))
    #expect(WritingContext.needsReview("Zítra půjdu.", original: "zítra nepůjdu"))
    #expect(WritingContext.needsReview("I agree.", original: "I don't agree"))
    #expect(WritingContext.needsReview("Napiš na petr@example.com.", original: "napiš Petrovi"))
    #expect(WordList.merged(["Hlas"], with: "hlas\n  Říčany\nHlas_abc\n") == ["Hlas", "Říčany"])
}
