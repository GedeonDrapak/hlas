import Testing
@testable import HlasCore

@Suite("Live meeting segments")
struct LiveSegmenterTests {
    private func feed(_ segmenter: inout LiveSegmenter, _ audio: [Float]) -> [LiveSegmenter.Chunk] {
        // The meeting mixer hands over one second at a time.
        stride(from: 0, to: audio.count, by: 16_000).flatMap {
            segmenter.add(audio[$0..<min(audio.count, $0 + 16_000)])
        }
    }

    @Test func cutsAtPausesWithRecordingTime() {
        var segmenter = LiveSegmenter()
        let speech = [Float](repeating: 0.1, count: 80_000), pause = [Float](repeating: 0, count: 16_000)
        let chunks = feed(&segmenter, speech + pause + speech + pause)
        #expect(chunks.count == 2)
        #expect(chunks.first?.start == 0)
        #expect(chunks.first.map { $0.samples.count >= 80_000 && $0.samples.count < 96_000 } == true)
        let second = chunks.last.map { Int($0.start * 16_000) } ?? 0
        #expect(second == chunks.first?.samples.count)
        #expect(chunks.reduce(0) { $0 + $1.samples.count } <= 192_000)
    }

    @Test func speakerWithoutPausesIsCutBeforeWhisperLimit() {
        var segmenter = LiveSegmenter()
        var audio = [Float](repeating: 0.2, count: 16_000 * 60)
        // A quieter moment inside the last two seconds before the limit.
        for i in 388_000..<388_640 { audio[i] = 0.001 }
        let chunks = feed(&segmenter, audio)
        #expect(!chunks.isEmpty)
        #expect(chunks.allSatisfy { $0.samples.count <= LiveSegmenter.longest })
        #expect(abs((chunks.first?.samples.count ?? 0) - 388_320) <= 320)
    }

    @Test func silenceNeverBecomesAChunkAndMemoryStaysBounded() {
        var segmenter = LiveSegmenter()
        let chunks = feed(&segmenter, [Float](repeating: 0, count: 16_000 * 120))
        #expect(chunks.isEmpty)
        #expect(segmenter.flush() == nil)
    }

    @Test func flushReturnsTheLastWordsWithTheirTime() {
        var segmenter = LiveSegmenter()
        let silence = [Float](repeating: 0, count: 16_000 * 30)
        _ = feed(&segmenter, silence + [Float](repeating: 0.1, count: 24_000))
        let last = segmenter.flush()
        #expect(last != nil)
        // Silence before it was dropped in a 23 s piece, not timed as zero.
        #expect((last?.start ?? 0) > 20)
        #expect(last?.samples.suffix(24_000).allSatisfy { $0 == 0.1 } == true)
        #expect(segmenter.flush() == nil)
    }
}
