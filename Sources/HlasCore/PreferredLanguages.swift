import Foundation

/// Empty means unrestricted detection. A mixed dictation must not be forced
/// through an API's single-language field, including during retries.
public struct PreferredLanguages: Equatable, Sendable {
    public let codes: [String]
    public init(_ values: [String]) {
        var seen = Set<String>()
        codes = values.compactMap { value in
            let code = value.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
            guard code != "auto", (2...3).contains(code.utf8.count),
                  code.utf8.allSatisfy({ (97...122).contains($0) }), seen.insert(code).inserted else { return nil }
            return code
        }
    }

    public var singleHint: String? { codes.count == 1 ? codes[0] : nil }
    public var summary: String { codes.isEmpty ? "Auto" : codes.map { $0.uppercased() }.joined(separator: " + ") }

    /// Re-evaluate the language after a sustained pause. The input is already
    /// padded 16 kHz audio. Split inside silence, keep both sides of each word.
    public static func speechRanges(_ audio: [Float]) -> [Range<Int>] {
        guard audio.count >= 16_000 * 5 else { return [audio.indices] }
        let frame = 320
        var start = 0, lastVoice = 0
        var ranges: [Range<Int>] = []
        for offset in stride(from: 0, to: audio.count, by: frame) {
            let end = min(offset + frame, audio.count)
            guard audio[offset..<end].contains(where: { abs($0) > 0.01 }) else { continue }
            if lastVoice - start >= 40_000, offset - lastVoice >= 10_400,
               audio.count - offset >= 19_200 {
                let split = lastVoice + (offset - lastVoice) / 2
                ranges.append(start..<split)
                start = split
            }
            lastVoice = end
        }
        ranges.append(start..<audio.count)
        return ranges
    }
}
