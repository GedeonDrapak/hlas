import Foundation

/// Inspect the capture buffer in place. Never cut on a timer in the middle of a word.
public struct PauseDetector: Sendable {
    private var scanned = 0
    private var lastSpeech = 0
    private var lastCut = 0
    public init() {}
    public mutating func boundary(in samples: [Float]) -> Int? {
        let frame = 320 // 20 ms, mono 16 kHz
        while scanned + frame <= samples.count {
            let end = scanned + frame
            if samples[scanned..<end].contains(where: { abs($0) > 0.01 }) { lastSpeech = end }
            scanned = end
            let length = scanned - lastCut
            let pause = length >= 192_000 ? 4_800 : 8_000
            if length >= 64_000, lastSpeech > lastCut, scanned - lastSpeech >= pause {
                lastCut = scanned
                return scanned
            }
        }
        return nil
    }
}

public enum WritingContext: String, Sendable {
    case standard, chat, email, notes
    public static func style(for bundle: String?) -> Self {
        switch bundle {
        case "com.apple.mail", "com.microsoft.Outlook": return .email
        case "com.tinyspeck.slackmacgap", "net.whatsapp.WhatsApp", "com.apple.MobileSMS": return .chat
        case "com.apple.Notes", "notion.id", "md.obsidian": return .notes
        default: return .standard
        }
    }

    public var instruction: String {
        switch self {
        case .standard: return ""
        case .chat: return "Keep conversational messages compact, without adding formalities."
        case .email: return "Separate the greeting, body and sign-off into paragraphs only when spoken."
        case .notes: return "Use plain Markdown bullets for explicit lists. Keep prose as prose."
        }
    }

    public static func mode(for bundle: String?, preferred: OutputMode) -> OutputMode {
        switch bundle {
        case "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty",
             "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "dev.warp.Warp-Stable":
            return .transcript
        default: return preferred
        }
    }

    /// Keep a numeric change or an altered web address out of the automatic paste path.
    /// Every number, address and e-mail of the original must survive, and the count
    /// of negations must not change. Smart text may add digits (spoken numbers,
    /// numbered lists) but never a web address or e-mail that was not dictated.
    /// Mirrors `needs_review` in windows/src/core/text.rs.
    public static func needsReview(_ edited: String, original: String) -> Bool {
        func facts(_ input: String, stripMarkers: Bool = false) -> [String] {
            var text = input.lowercased()
            // "10 000" and "10000" are the same amount, "10 %" and "10%", and
            // the Czech date "1. 12. 2026" and "1.12.2026".
            while text.contains(#/(\d)[ \u{a0}\u{202f}](\d{3})\b/#) {
                text = text.replacing(#/(\d)[ \u{a0}\u{202f}](\d{3})\b/#) { "\($0.output.1)\($0.output.2)" }
            }
            // Two separate numbers ("2 30") are never joined.
            while text.contains(#/(\d\.)[ \u{a0}\u{202f}]+(\d)/#) {
                text = text.replacing(#/(\d\.)[ \u{a0}\u{202f}]+(\d)/#) { "\($0.output.1)\($0.output.2)" }
            }
            text = text.replacing(#/(\d)[ \u{a0}\u{202f}]+%/#) { "\($0.output.1)%" }
            // Normalize a leading date before treating "1. " as a list marker.
            if stripMarkers { text = text.replacing(#/(?m)^[ \t]*\d+[.)][ \t]+/#, with: "") }
            return text.matches(of: #/https?:\/\/[^\s]+|[\w.+-]+@[\w.-]+\w|[-+]?\d+(?:[.,:\/]\d+)*%?/#).map { match in
                var fact = String(match.output)
                while let last = fact.last, ".,;:!?)".contains(last) { fact.removeLast() }
                if fact.contains("://") || fact.contains("@") { return fact }
                // 10:30, 10.30 and a decimal comma are written either way.
                return fact.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: ":", with: ".")
            }
        }
        var after = facts(edited, stripMarkers: true)
        for fact in facts(original) {
            guard let index = after.firstIndex(of: fact) else { return true }
            after.remove(at: index)
        }
        return after.contains { $0.contains("://") || $0.contains("@") }
            || negations(original) != negations(edited)
    }

    /// Czech negates with a "ne" prefix on the verb ("nepůjdu"). Count words that
    /// look negated in both texts. A harmless "nebo" appears equally often in both.
    static func negations(_ text: String) -> Int {
        let words: Set<String> = ["nikdy", "nic", "nikdo", "nikde", "nijak", "žádný", "žádná", "žádné", "žádní",
                                  "not", "never", "nothing", "nobody", "none", "neither", "nor", "cannot"]
        let notNegated: Set<String> = ["nebo", "neboť", "než", "neb", "need", "new", "next", "news", "near"]
        // Smart text may turn "don't" into a typographic "don’t".
        return text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .split { !$0.isLetter && !$0.isNumber && $0 != "'" }
            .map(String.init)
            .filter { w in
                words.contains(w) || w.hasSuffix("n't") || w == "ne"
                    || (w.hasPrefix("ne") && !w.hasPrefix("nej") && !notNegated.contains(w))
            }
            .count
    }
}

/// A plain UTF-8 word list shared explicitly by the team. No keys or transcripts.
public enum WordList {
    public static func merged(_ existing: [String], with input: String) -> [String] {
        var seen = Set(existing.map { $0.lowercased() })
        var result = existing
        for line in input.split(whereSeparator: \.isNewline) {
            let term = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty, term.count <= 80, !term.contains(","),
                  !term.lowercased().hasPrefix("hlas_"), seen.insert(term.lowercased()).inserted else { continue }
            result.append(term)
        }
        return result
    }
}
