import Foundation
import HlasCore
import Testing

@Suite("Gemini Transcribe")
struct GeminiTranscriptionTests {
    private func json(_ data: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("Splits the vocabulary prompt into terms")
    func vocabulary() {
        #expect(GeminiTranscription.vocabulary(from: nil) == [])
        #expect(GeminiTranscription.vocabulary(from: "") == [])
        #expect(GeminiTranscription.vocabulary(from: "Petrovi, Edenmakers") == ["Petrovi", "Edenmakers"])
        #expect(GeminiTranscription.vocabulary(from: " Seedance ,  , Hlas Cloud") == ["Seedance", "Hlas Cloud"])
        let many = (0..<1500).map { "term\($0)" }.joined(separator: ", ")
        #expect(GeminiTranscription.vocabulary(from: many).count == 1000)
    }

    @Test("Sends up to 14 MB inline, larger audio through the Files API")
    func inlineLimit() {
        #expect(GeminiTranscription.sendsInline(wavBytes: 32_000 * 60))
        #expect(GeminiTranscription.sendsInline(wavBytes: 14_000_000))
        #expect(!GeminiTranscription.sendsInline(wavBytes: 14_000_001))
        // Ten minutes, the longest Hlas recording.
        #expect(!GeminiTranscription.sendsInline(wavBytes: 32_000 * 600 + 44))
        #expect(!GeminiTranscription.sendsInline(wavBytes: 10, limit: 0))
    }

    @Test("Inline audio stays under the 20 MB request cap")
    func inlineBodySize() throws {
        let body = try GeminiTranscription.requestBody(
            audio: .inline(Data(repeating: 0xFF, count: GeminiTranscription.inlineLimit)), language: "cs", vocabulary: [])
        #expect(body.count < 20_000_000)
    }

    @Test("Builds the request with language and vocabulary")
    func requestBody() throws {
        let body = try json(GeminiTranscription.requestBody(
            audio: .inline(Data([1, 2, 3])), language: "cs", vocabulary: ["Petrovi", "Edenmakers"]))
        #expect(body["model"] as? String == "gemini-transcribe-1")
        #expect(body["store"] as? Bool == false)
        let input = try #require((body["input"] as? [[String: Any]])?.first)
        #expect(input["type"] as? String == "audio")
        #expect(input["mime_type"] as? String == "audio/wav")
        #expect(input["data"] as? String == Data([1, 2, 3]).base64EncodedString())
        #expect(input["uri"] == nil)
        let config = try #require((body["generation_config"] as? [String: Any])?["transcription_config"] as? [String: Any])
        #expect(config["language_codes"] as? [String] == ["cs"])
        #expect(config["custom_vocabulary"] as? [String] == ["Petrovi", "Edenmakers"])
        #expect(config["mode"] == nil)
    }

    @Test("Auto-detect with no vocabulary sends no transcription config")
    func requestBodyMinimal() throws {
        let uri = "https://generativelanguage.googleapis.com/v1beta/files/abc"
        let raw = try GeminiTranscription.requestBody(audio: .uri(uri), language: nil, vocabulary: [])
        #expect(!String(decoding: raw, as: UTF8.self).contains("\\/"))
        let body = try json(raw)
        let input = try #require((body["input"] as? [[String: Any]])?.first)
        #expect(input["uri"] as? String == uri)
        #expect(input["data"] == nil)
        #expect(body["generation_config"] == nil)
        #expect(body["store"] as? Bool == false)
    }

    @Test("Joins the text parts of a completed reply")
    func transcript() throws {
        let reply = Data("""
        {"status":"completed","steps":[{"type":"model_output","content":[
          {"type":"text","text":"Ahoj "},{"type":"thought","text":"ignored"},{"type":"text","text":"Petrovi."}]}],
         "usage":{"total_tokens":12}}
        """.utf8)
        #expect(try GeminiTranscription.transcript(from: reply) == "Ahoj Petrovi.")
        let echoed = Data("""
        {"status":"completed","steps":[{"type":"user_input","content":[{"type":"text","text":"echo"}]},
          {"type":"model_output","content":[{"type":"text","text":"Ahoj."}]}]}
        """.utf8)
        #expect(try GeminiTranscription.transcript(from: echoed) == "Ahoj.")
    }

    @Test("Silence is an empty transcript, not an error")
    func silence() throws {
        #expect(try GeminiTranscription.transcript(from: Data(#"{"status":"completed","steps":[{"type":"model_output","content":[{"type":"text","text":""}]}]}"#.utf8)) == "")
        #expect(try GeminiTranscription.transcript(from: Data(#"{"status":"completed","steps":[]}"#.utf8)) == "")
        #expect(try GeminiTranscription.transcript(from: Data(#"{"status":"completed"}"#.utf8)) == "")
    }

    @Test("A failed interaction or garbage is an error")
    func failures() {
        #expect(throws: TranscriptionNetworkError.self) {
            try GeminiTranscription.transcript(from: Data(#"{"status":"failed","steps":[]}"#.utf8))
        }
        #expect(throws: TranscriptionNetworkError.self) {
            try GeminiTranscription.transcript(from: Data("<html>".utf8))
        }
    }

    @Test("Reads both the upload reply and a bare file status")
    func file() throws {
        let uploaded = try GeminiTranscription.file(from: Data("""
        {"file":{"name":"files/abc","uri":"https://generativelanguage.googleapis.com/v1beta/files/abc","mimeType":"audio/wav","state":"ACTIVE"}}
        """.utf8))
        #expect(uploaded == .init(name: "files/abc", uri: "https://generativelanguage.googleapis.com/v1beta/files/abc", state: "ACTIVE"))
        let polled = try GeminiTranscription.file(from: Data("""
        {"name":"files/abc","uri":"https://generativelanguage.googleapis.com/v1beta/files/abc","state":"PROCESSING"}
        """.utf8))
        #expect(polled.state == "PROCESSING")
        #expect(throws: TranscriptionNetworkError.self) { try GeminiTranscription.file(from: Data("{}".utf8)) }
    }

    @Test("A key Google calls invalid reads as a rejected key")
    func invalidKey() {
        let body = Data(#"{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT"}}"#.utf8)
        let status = GeminiTranscription.httpStatus(400, body: body)
        #expect(status == 401)
        #expect(TranscriptionNetworkError.http(statusCode: status, provider: "Gemini").errorDescription
                == "Your Gemini API key was rejected. Check it in Settings.")
        #expect(GeminiTranscription.httpStatus(400, body: Data(#"{"error":{"message":"Invalid language code"}}"#.utf8)) == 400)
        #expect(GeminiTranscription.httpStatus(429, body: body) == 429)
    }
}
