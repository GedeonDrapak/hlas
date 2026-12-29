import Foundation

/// Cuts a running meeting into phrases for the live transcript. Only audio
/// that has not been cut yet stays in memory, so a two-hour meeting costs no
/// more than one phrase. Cuts at pauses like dictation does; a speaker who
/// never pauses is cut at the quietest moment of the last two seconds.
public struct LiveSegmenter: Sendable {
    public struct Chunk: Sendable, Equatable {
        /// Seconds from the start of the recording, pauses excluded.
        public let start: Double
        public let samples: [Float]

        /// Where the last sound is, without the pause after it.
        public var voiceEnd: Double {
            start + Double((samples.lastIndex { abs($0) > 0.01 } ?? -1) + 1) / 16_000
        }

        /// The part without text when everything up to `heard` has one. Nil
        /// when that is all: the end of speech is known to about a second.
        public func after(_ heard: Double) -> Chunk? {
            if voiceEnd <= heard + 1 { return nil }
            let skip = min(samples.count, max(0, Int((heard - start) * 16_000)))
            return skip == 0 ? self : Chunk(start: start + Double(skip) / 16_000, samples: Array(samples[skip...]))
        }

        /// The part between two times. Nil when nothing in it makes a sound.
        public func part(from: Double, to: Double) -> Chunk? {
            let first = min(samples.count, max(0, Int((from - start) * 16_000)))
            let last = min(samples.count, max(first, Int((to - start) * 16_000)))
            guard samples[first..<last].contains(where: { abs($0) > 0.01 }) else { return nil }
            return Chunk(start: start + Double(first) / 16_000, samples: Array(samples[first..<last]))
        }
    }

    static let rate = 16_000
    static let longest = 16_000 * 25
    private static let frame = 320
    private var pending: [Float] = []
    private var detector = PauseDetector()
    private var emitted = 0

    public init() {}

    /// Audio that no chunk has yet, and where it starts in the recording.
    public var rest: (start: Double, samples: [Float]) { (Double(emitted) / Double(Self.rate), pending) }

    public mutating func add<C: Collection>(_ block: C) -> [Chunk] where C.Element == Float {
        pending.append(contentsOf: block)
        var chunks = [Chunk]()
        while true {
            if let end = detector.boundary(in: pending) {
                if let chunk = cut(at: end) { chunks.append(chunk) }
            } else if pending.count >= Self.longest {
                if let chunk = cut(at: quietest()) { chunks.append(chunk) }
            } else { break }
        }
        return chunks
    }

    /// The rest of the audio, on pause or stop.
    public mutating func flush() -> Chunk? {
        pending.isEmpty ? nil : cut(at: pending.count)
    }

    private mutating func cut(at end: Int) -> Chunk? {
        let start = Double(emitted) / Double(Self.rate)
        let samples = Array(pending[..<end])
        pending.removeFirst(end)
        emitted += end
        detector = PauseDetector()
        guard samples.contains(where: { abs($0) > 0.01 }) else { return nil }
        return Chunk(start: start, samples: samples)
    }

    private func quietest() -> Int {
        let from = max(0, pending.count - 2 * Self.rate)
        var best = pending.count, lowest = Float.infinity
        for offset in stride(from: from, to: pending.count - Self.frame + 1, by: Self.frame) {
            var energy: Float = 0
            for sample in pending[offset..<(offset + Self.frame)] { energy += sample * sample }
            if energy < lowest { lowest = energy; best = offset + Self.frame / 2 }
        }
        return best
    }
}
