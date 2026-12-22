import Foundation
import Testing
@testable import HlasCore

@Suite("ElevenLabs Scribe")
struct ScribeTranscriptionTests {
    private func pairs(_ fields: [(String, String)]) -> [String] { fields.map { "\($0.0)=\($0.1)" } }

    @Test func dictationFields() {
        #expect(pairs(ScribeTranscription.fields(language: nil, preferred: ["cs", "en", "sk"], terms: ["Hlas"])) == [
            "model_id=scribe_v3", "tag_audio_events=false", "language_code=cs",
            "secondary_language_codes=en", "secondary_language_codes=sk", "timestamps_granularity=none", "keyterms=Hlas"
        ])
        // One pinned language wins over the list; no list means free detection.
        let pinned = pairs(ScribeTranscription.fields(language: "sk", preferred: ["cs", "sk"], terms: []))
        #expect(pinned.contains("language_code=sk") && !pinned.contains { $0.hasPrefix("secondary") })
        #expect(!pairs(ScribeTranscription.fields(language: nil, preferred: [], terms: [])).contains { $0.contains("language") })
    }

    @Test func meetingsKeepTimestamps() {
        let fields = pairs(ScribeTranscription.fields(language: "cs", preferred: [], terms: [], speakers: true))
        #expect(fields.contains("diarize=true") && !fields.contains { $0.hasPrefix("timestamps") })
        #expect(pairs(ScribeTranscription.fields(language: "cs", preferred: [], terms: [], speakers: false)).contains("diarize=false"))
    }

    @Test func termsStayInsideTheLimits() {
        #expect(ScribeTranscription.keyterms([" Edenmakers ", "Edenmakers", "", "a<b>", "one two three four five six",
                                              String(repeating: "x", count: 51)]) == ["Edenmakers", "ab"])
        #expect(ScribeTranscription.keyterms((0..<300).map { "term\($0)" }).count == 100)
    }

    @Test func errorsSayWhatIsWrong() {
        func status(_ code: Int, _ type: String, _ status: String) -> Int {
            ScribeTranscription.httpStatus(code, body: Data(#"{"detail":{"type":"\#(type)","code":"\#(status)","status":"\#(status)","message":"x"}}"#.utf8))
        }
        // Real answers for a short and for an unknown key, both HTTP 400.
        #expect(status(400, "authentication_error", "invalid_api_key") == 401)
        #expect(status(401, "authentication_error", "missing_permissions") == 403)
        #expect(status(401, "invalid_request", "quota_exceeded") == 402)
        #expect(status(400, "invalid_request", "empty_file") == 400)
        #expect(ScribeTranscription.httpStatus(422, body: Data(#"{"detail":[{"msg":"x"}]}"#.utf8)) == 422)
        #expect(ScribeTranscription.httpStatus(503, body: Data("<html>".utf8)) == 503)
        #expect(TranscriptionNetworkError.http(statusCode: 403, provider: "ElevenLabs").errorDescription?.contains("Speech to Text") == true)
        #expect(TranscriptionNetworkError.http(statusCode: 403, provider: "Groq").errorDescription?.contains("rejected") == true)
    }

    private func reply(_ words: String) throws -> ScribeTranscription.Reply {
        try JSONDecoder().decode(ScribeTranscription.Reply.self, from: Data(#"{"text":"t","words":[\#(words)]}"#.utf8))
    }

    @Test func wordsBecomeTurns() throws {
        let two = try reply("""
        {"text":"Ahoj.","type":"word","start":0,"speaker_id":"speaker_4"},{"text":" ","type":"spacing","start":1,"speaker_id":"speaker_4"},
        {"text":"(smích)","type":"audio_event","start":1,"speaker_id":"speaker_4"},
        {"text":"Pošlu","type":"word","start":2,"speaker_id":"speaker_1"},{"text":" ","type":"spacing","start":2.4,"speaker_id":"speaker_1"},
        {"text":"to.","type":"word","start":2.5,"speaker_id":"speaker_1"},{"text":" ","type":"spacing","start":3,"speaker_id":"speaker_1"},
        {"text":"Zítra.","type":"word","start":50,"speaker_id":"speaker_1"}
        """)
        #expect(two.turns == [.init(speaker: 1, start: 0, text: "Ahoj."), .init(speaker: 2, start: 2, text: "Pošlu to."),
                              .init(speaker: 2, start: 50, text: "Zítra.")])
        #expect(try reply(#"{"text":"Ahoj.","type":"word","start":0,"speaker_id":"speaker_0"}"#).turns.isEmpty)
        #expect(try reply("").turns.isEmpty)
    }
}
