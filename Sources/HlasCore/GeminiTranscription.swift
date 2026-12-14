import Foundation

/// The network-free half of the Gemini Transcribe engine: request body,
/// vocabulary, reply parsing and error statuses.
public enum GeminiTranscription {
    public static let model = "gemini-transcribe-1"
    public static let provider = "Gemini"
    /// Requests are capped at 20 MB and base64 grows audio by a third, so
    /// anything over 14 MB of WAV (about 7 minutes) goes through the Files API.
    public static let inlineLimit = 14_000_000
    /// Google's cap on custom_vocabulary terms.
    public static let maxVocabulary = 1000

    public enum Audio: Equatable {
        case inline(Data)
        case uri(String)
    }

    /// An uploaded file as the Files API describes it.
    public struct File: Decodable, Equatable {
        public let name: String
        public let uri: String
        public let state: String?
        public init(name: String, uri: String, state: String?) {
            self.name = name; self.uri = uri; self.state = state
        }
    }

    public static func sendsInline(wavBytes: Int, limit: Int = inlineLimit) -> Bool {
        wavBytes <= limit
    }

    /// Settings joins vocabulary terms with ", ".
    public static func vocabulary(from prompt: String?) -> [String] {
        guard let prompt else { return [] }
        let terms = prompt.components(separatedBy: ", ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return Array(terms.prefix(maxVocabulary))
    }

    /// Verbatim mode is the default, so no mode is sent. No language means auto-detect.
    /// `store: false` keeps Google from saving the interaction (audio and transcript);
    /// the Interactions API stores every request by default.
    public static func requestBody(audio: Audio, language: String?, vocabulary: [String], speakers: Bool = false) throws -> Data {
        var input: [String: Any] = ["type": "audio", "mime_type": "audio/wav"]
        switch audio {
        case .inline(let wav): input["data"] = wav.base64EncodedString()
        case .uri(let uri): input["uri"] = uri
        }
        var transcription: [String: Any] = [:]
        if let language, !language.isEmpty { transcription["language_codes"] = [language] }
        if !vocabulary.isEmpty { transcription["custom_vocabulary"] = vocabulary }
        if speakers {
            transcription["mode"] = ["type": "verbatim", "diarization_mode": "speaker",
                                     "timestamp_granularities": ["word"]] as [String: Any]
        }
        var body: [String: Any] = ["model": model, "input": [input], "store": false]
        if !transcription.isEmpty {
            body["generation_config"] = ["transcription_config": transcription]
        }
        // Escaped slashes would grow the base64 audio past the size budget.
        return try JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes])
    }

    /// Joins every text part of the model output. Silence comes back as an empty string.
    public static func transcript(from data: Data) throws -> String {
        struct Reply: Decodable {
            struct Step: Decodable {
                struct Part: Decodable { let type: String?; let text: String? }
                let type: String?
                let content: [Part]?
            }
            let status: String?
            let steps: [Step]?
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else {
            throw TranscriptionNetworkError.invalidResponse(provider: provider)
        }
        if let status = reply.status, status != "completed" {
            // A failed interaction arrives as HTTP 200; reuse the HTTP message.
            throw TranscriptionNetworkError.http(statusCode: 422, provider: provider)
        }
        // Only the model's output; a stored interaction also echoes the user's input.
        return (reply.steps ?? [])
            .filter { $0.type == nil || $0.type == "model_output" }
            .flatMap { $0.content ?? [] }
            .filter { $0.type == "text" }
            .compactMap(\.text)
            .joined()
    }

    /// The upload answers `{"file": {...}}`, a status check the bare file.
    public static func file(from data: Data) throws -> File {
        struct Wrapped: Decodable { let file: File }
        if let wrapped = try? JSONDecoder().decode(Wrapped.self, from: data) { return wrapped.file }
        if let file = try? JSONDecoder().decode(File.self, from: data) { return file }
        throw TranscriptionNetworkError.invalidResponse(provider: provider)
    }

    /// Google answers a bad or expired key with 400 INVALID_ARGUMENT, not 401.
    public static func httpStatus(_ status: Int, body: Data) -> Int {
        guard status == 400 else { return status }
        let text = String(decoding: body, as: UTF8.self)
        return text.contains("API key not valid") || text.contains("API_KEY_INVALID") ? 401 : status
    }
}
