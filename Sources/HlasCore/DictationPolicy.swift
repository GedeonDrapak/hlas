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
    public static func needsReview(_ edited: String, original: String) -> Bool {
        func facts(_ s: String) -> [String] {
            s.matches(of: #/https?:\/\/[^\s]+|[\w.+-]+@[\w.-]+|[-+]?\d+(?:[.,:/]\d+)*%?|\b(?:ne|nikdy|nechci|nesmí|not|never|no)\b/#)
                .map { String($0.output) }
        }
        return facts(original.lowercased()) != facts(edited.lowercased())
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
