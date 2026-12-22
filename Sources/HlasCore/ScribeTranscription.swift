import Foundation

/// The network-free half of the ElevenLabs Scribe engine: form fields, error
/// mapping and speaker turns. Mirrors windows/src/core/scribe.rs.
public enum ScribeTranscription {
    public static let model = "scribe_v3"
    public static let provider = "ElevenLabs"
    /// Over 100 key terms ElevenLabs bills every request as at least 20 seconds.
    public static let maxTerms = 100

    /// One request fields list. `language` pins one language. Otherwise the
    /// first preferred language leads and the others stay allowed next to it,
    /// so a mixed dictation is not forced into one. No preference detects freely.
    public static func fields(language: String?, preferred: [String], terms: [String], speakers: Bool? = nil) -> [(String, String)] {
        var fields = [("model_id", model), ("tag_audio_events", "false")]
        let languages = language.map { [$0] } ?? PreferredLanguages(preferred).codes
        if let first = languages.first { fields.append(("language_code", first)) }
        fields += languages.dropFirst().map { ("secondary_language_codes", $0) }
        if let speakers {
            fields.append(("diarize", speakers ? "true" : "false"))
        } else {
            fields.append(("timestamps_granularity", "none"))
        }
        return fields + keyterms(terms).map { ("keyterms", $0) }
    }

    /// One term outside these limits would make ElevenLabs refuse the whole recording.
    public static func keyterms(_ words: [String]) -> [String] {
        var seen = Set<String>()
        return Array(words.compactMap { word -> String? in
            let term = word.filter { !"<>{}[]\\".contains($0) }.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty, term.unicodeScalars.count <= 50, term.split(whereSeparator: \.isWhitespace).count <= 5,
                  seen.insert(term).inserted else { return nil }
            return term
        }.prefix(maxTerms))
    }

    private struct Failure: Decodable {
        struct Detail: Decodable { let type: String?; let code: String?; let status: String? }
        let detail: Detail
    }

    /// ElevenLabs answers a bad key with 400 or 401, and has used 401 for a used-up
    /// quota and a key without the Speech to Text permission.
    public static func httpStatus(_ status: Int, body: Data) -> Int {
        guard let detail = try? JSONDecoder().decode(Failure.self, from: body).detail else { return status }
        let names = [detail.status, detail.code].compactMap { $0 }
        if names.contains(where: ["missing_permissions", "insufficient_permissions"].contains) { return 403 }
        if names.contains(where: ["quota_exceeded", "insufficient_credits"].contains) { return 402 }
        return detail.type == "authentication_error" || names.contains("invalid_api_key") ? 401 : status
    }

    public struct Reply: Decodable, Sendable {
        struct Word: Decodable, Sendable {
            let text: String
            let type: String
            let start: Double?
            let speaker_id: String?
        }
        public let text: String
        public let transcription_id: String?
        public let audio_duration_secs: Double?
        let words: [Word]?

        /// Consecutive words of one speaker. Speakers count from 1 in order of
        /// appearance. Empty when only one voice was heard.
        public var turns: [SpeakerTranscript.Turn] {
            var ids = [String: Int](), turns = [SpeakerTranscript.Turn]()
            for word in words ?? [] where word.type != "audio_event" {
                if word.type == "word" {
                    let id = word.speaker_id ?? "speaker_0"
                    let speaker = ids[id] ?? ids.count + 1
                    ids[id] = speaker
                    let start = word.start ?? turns.last?.start ?? 0
                    // A long monologue gets a new paragraph after 45 s, between sentences.
                    let long = turns.last.map { last in
                        start - last.start > 45 && last.text.trimmingCharacters(in: .whitespaces).last.map { ".!?".contains($0) } == true
                    } ?? false
                    if turns.last?.speaker != speaker || long {
                        turns.append(.init(speaker: speaker, start: start, text: ""))
                    }
                }
                if !turns.isEmpty { turns[turns.count - 1].text += word.text }
            }
            guard ids.count > 1 else { return [] }
            for i in turns.indices { turns[i].text = turns[i].text.trimmingCharacters(in: .whitespacesAndNewlines) }
            return turns
        }
    }
}
