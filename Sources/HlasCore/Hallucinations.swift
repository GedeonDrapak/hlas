import Foundation

public enum Hallucinations {
    private static let patterns: [String] = [
        "titulky vytvořil",
        "titulky vytvorila",
        "překlad a titulky",
        "www.zelenka.cz",
        "subtitles by",
        "subs by",
        "thanks for watching",
        "thank you for watching",
        "please subscribe",
        "amara.org",
        "www.youtube.com",
    ]

    /// Returns "" when a stock phrase dominates the whole text. Otherwise drops
    /// each sentence that is mostly a stock phrase: after a long silence
    /// Whisper appends "Titulky vytvořil JohnyX." to real dictation, too short
    /// a share of the text to trip the whole-text ratio.
    public static func filter(_ text: String) -> String {
        if dominance(text) > 0.3 { return "" }
        let sentences = splitSentences(text)
        guard sentences.count > 1 else { return text }
        let kept = sentences.filter { dominance($0) <= sentenceRatio }
        guard kept.count < sentences.count else { return text }
        return kept.joined(separator: " ")
    }

    /// A sentence counts as a stock phrase when the phrases make up more than
    /// half of it; "Petr říkal, že titulky vytvořil Honza a" stays.
    static let sentenceRatio = 0.5

    /// Share of the text taken by stock phrases.
    static func dominance(_ text: String) -> Double {
        let lower = text.lowercased()
        let total = Double(max(1, lower.trimmingCharacters(in: .whitespacesAndNewlines).count))
        return patterns.filter { lower.contains($0) }.map { Double($0.count) / total }.max() ?? 0
    }

    /// Splits at ., ! ? or … followed by whitespace, so "www.zelenka.cz" stays whole.
    static func splitSentences(_ text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: "(?<=[.!?…])\\s+") else { return [text] }
        let ns = text as NSString
        var parts: [String] = []
        var start = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            parts.append(ns.substring(with: NSRange(location: start, length: match.range.location - start)))
            start = match.range.location + match.range.length
        }
        parts.append(ns.substring(from: start))
        return parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
}
