import Foundation
import HlasCore

/// multipart/form-data body builder shared by the cloud engines.
struct MultipartForm {
    let boundary = "hlas-\(UUID().uuidString)"
    private(set) var body = Data()

    mutating func field(_ name: String, _ value: String) {
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
    }

    mutating func wav(_ name: String, _ data: Data) {
        file(name, data, filename: "audio.wav", type: "audio/wav")
    }

    mutating func file(_ name: String, _ data: Data, filename: String, type: String) {
        fileHeader(name, filename: filename, type: type)
        body.append(data)
        body.append(Data("\r\n".utf8))
    }

    private mutating func fileHeader(_ name: String, filename: String, type: String) {
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\nContent-Type: \(type)\r\n\r\n".utf8))
    }

    /// The whole form on disk with `audio` as its last part, for recordings
    /// that must not be held in memory. The caller deletes the result.
    mutating func write(_ name: String, audio: URL, type: String) throws -> URL {
        fileHeader(name, filename: "audio", type: type)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hlas-" + UUID().uuidString)
        guard FileManager.default.createFile(atPath: url.path, contents: body, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            let input = try FileHandle(forReadingFrom: audio)
            defer { try? input.close() }
            let output = try FileHandle(forWritingTo: url)
            defer { try? output.close() }
            try output.seekToEnd()
            while let block = try input.read(upToCount: 1 << 20), !block.isEmpty {
                try Task.checkCancellation()
                try output.write(contentsOf: block)
            }
            try output.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
            return url
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func request(_ url: URL, apiKey: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body + Data("--\(boundary)--\r\n".utf8)
        HlasCloud.tag(&request)
        return request
    }
}

/// One HTTP round trip with the cancellation and error mapping every engine needs.
enum CloudHTTP {
    static func requireKey(_ apiKey: String) throws {
        guard !apiKey.isEmpty else {
            throw NSError(domain: "Hlas", code: 401, userInfo: [
                NSLocalizedDescriptionKey: "API key missing - open Settings"
            ])
        }
    }

    /// `status` remaps an error status once the body is known: Google answers
    /// a bad key with 400, not 401.
    static func send(_ request: URLRequest, body: URL? = nil, provider: String,
                     status remap: (Int, Data) -> Int = { status, _ in status }) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = if let body {
                try await URLSession.shared.upload(for: request, fromFile: body)
            } else { try await URLSession.shared.data(for: request) }
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw TranscriptionNetworkError.from(error, provider: provider)
        }
        try Task.checkCancellation()
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(status) else {
            throw TranscriptionNetworkError.http(statusCode: remap(status, data), provider: provider)
        }
        return data
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data, provider: String) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw TranscriptionNetworkError.invalidResponse(provider: provider) }
    }

    /// Upload timeout scaled to recording length.
    static func timeout(for samples: [Float]) -> TimeInterval {
        max(30, min(120, Double(samples.count) / 16000 * 0.3))
    }
}

/// Shared multipart upload for OpenAI-compatible transcription endpoints
/// (Groq and OpenAI both speak the same protocol).
struct OpenAICompatibleTranscriber: Transcriber {
    let endpoint: URL
    let apiKey: String
    let model: String
    let providerName: String
    var preferred: [String] = []

    /// With several preferred languages the provider detects freely. A result
    /// outside the set is requested once more, pinned to the first one.
    func transcribe(samples: [Float], language: String?, prompt: String?, keepAlive: Double) async throws -> String {
        let languages = PreferredLanguages(preferred)
        let detect = language == nil && languages.codes.count > 1
        let (text, detected) = try await request(samples: samples, language: language, prompt: prompt,
                                                 verbose: detect && providerName == "Groq")
        guard detect, languages.rejects(text: text, detected: detected) else { return text }
        try Task.checkCancellation()
        return try await request(samples: samples, language: languages.codes[0], prompt: prompt, verbose: false).0
    }

    private func request(samples: [Float], language: String?, prompt: String?, verbose: Bool) async throws -> (String, String?) {
        try CloudHTTP.requireKey(apiKey)
        try Task.checkCancellation()
        var form = MultipartForm()
        form.field("model", model)
        form.field("response_format", verbose ? "verbose_json" : "json")
        form.field("temperature", "0")
        if let language { form.field("language", language) }
        if let prompt { form.field("prompt", prompt) }
        form.wav("file", WAVEncoder.encode(samples: samples))

        var request = form.request(endpoint, apiKey: apiKey)
        request.timeoutInterval = CloudHTTP.timeout(for: samples)
        let data = try await CloudHTTP.send(request, provider: providerName)
        struct Reply: Decodable { let text: String; let language: String? }
        let reply = try CloudHTTP.decode(Reply.self, from: data, provider: providerName)
        UsageLog.shared.record(provider: providerName, model: model, seconds: Double(samples.count) / 16_000)
        return (reply.text, reply.language)
    }
}

/// Soniox async STT (stt-async-v5, $0.10/h). No single-request endpoint exists:
/// upload, create, poll, fetch, then delete both so no audio stays on their side.
struct SonioxTranscriber: Transcriber {
    let apiKey: String
    var preferred: [String] = []
    private let base = URL(string: "https://api.soniox.com/v1")!
    private let provider = "Soniox"

    func transcribe(samples: [Float], language: String?, prompt: String?, keepAlive: Double) async throws -> String {
        try CloudHTTP.requireKey(apiKey)
        try Task.checkCancellation()

        var form = MultipartForm()
        form.wav("file", WAVEncoder.encode(samples: samples))
        var upload = form.request(base.appendingPathComponent("files"), apiKey: apiKey)
        upload.timeoutInterval = CloudHTTP.timeout(for: samples)
        struct Created: Decodable { let id: String }
        let fileID = try CloudHTTP.decode(Created.self, from: try await CloudHTTP.send(upload, provider: provider), provider: provider).id

        var transcriptionID: String?
        defer { cleanUp(fileID: fileID, transcriptionID: transcriptionID) }

        var body: [String: Any] = ["model": "stt-async-v5", "file_id": fileID]
        let hints = preferred.isEmpty ? language.map { [$0] } ?? [] : preferred
        if !hints.isEmpty { body["language_hints"] = hints }
        if let prompt {
            body["context"] = ["terms": prompt.components(separatedBy: ", ")]
        }
        var create = request("transcriptions", method: "POST")
        create.httpBody = try JSONSerialization.data(withJSONObject: body)
        create.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let id = try CloudHTTP.decode(Created.self, from: try await CloudHTTP.send(create, provider: provider), provider: provider).id
        transcriptionID = id

        struct Job: Decodable { let status: String; let error_type: String? }
        let deadline = Date().addingTimeInterval(30 + Double(samples.count) / 16000)
        while true {
            try await Task.sleep(for: .milliseconds(250))
            let job = try CloudHTTP.decode(Job.self, from: try await CloudHTTP.send(request("transcriptions/\(id)"), provider: provider), provider: provider)
            if job.status == "completed" { break }
            if job.status == "error" || job.status == "failed" {
                // Job failures arrive as HTTP 200; reuse the HTTP messages.
                let balance = job.error_type?.contains("balance") == true
                throw TranscriptionNetworkError.http(statusCode: balance ? 402 : 400, provider: provider)
            }
            if Date() > deadline { throw TranscriptionNetworkError.timedOut(provider: provider) }
        }

        struct Transcript: Decodable { let text: String }
        let data = try await CloudHTTP.send(request("transcriptions/\(id)/transcript"), provider: provider)
        let text = try CloudHTTP.decode(Transcript.self, from: data, provider: provider).text
        UsageLog.shared.record(provider: provider, model: "stt-async-v5", seconds: Double(samples.count) / 16_000)
        return text
    }

    private func request(_ path: String, method: String = "GET") -> URLRequest {
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.httpMethod = method
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 30
        return request
    }

    /// Detached so a cancelled dictation still cleans up. Soniox refuses to delete
    /// a job that is still processing; such leftovers expire after 30 days.
    private func cleanUp(fileID: String, transcriptionID: String?) {
        let transcription = transcriptionID.map { request("transcriptions/\($0)", method: "DELETE") }
        let file = request("files/\(fileID)", method: "DELETE")
        Task.detached {
            if let transcription { _ = try? await URLSession.shared.data(for: transcription) }
            _ = try? await URLSession.shared.data(for: file)
        }
    }
}

/// Fish Audio ASR (transcribe-1-pro, $0.36/h). One synchronous request.
/// No vocabulary parameter exists, so the prompt is not sent.
struct FishAudioTranscriber: Transcriber {
    let apiKey: String
    private let provider = "Fish Audio"

    func transcribe(samples: [Float], language: String?, prompt: String?, keepAlive: Double) async throws -> String {
        try CloudHTTP.requireKey(apiKey)
        try Task.checkCancellation()
        var form = MultipartForm()
        form.wav("audio", WAVEncoder.encode(samples: samples))
        if let language { form.field("language", language) }
        form.field("ignore_timestamps", "true")
        // Off, or the text carries <|speaker:N|> markers and [laughter] cues.
        form.field("diarize", "false")
        form.field("tag_audio_events", "false")

        var request = form.request(URL(string: "https://api.fish.audio/v1/asr")!, apiKey: apiKey)
        // A header, not a form field; anything but an exact match silently falls back to transcribe-1.
        request.setValue("transcribe-1-pro", forHTTPHeaderField: "model")
        request.timeoutInterval = CloudHTTP.timeout(for: samples)
        let data = try await CloudHTTP.send(request, provider: provider)
        struct Reply: Decodable { let text: String }
        let text = try CloudHTTP.decode(Reply.self, from: data, provider: provider).text
        UsageLog.shared.record(provider: provider, model: "transcribe-1-pro", seconds: Double(samples.count) / 16_000)
        return text
    }
}

/// Google Gemini Transcribe (gemini-transcribe-1, ~$0.19/h) through the Interactions API.
/// Requests are capped at 20 MB, so longer recordings go through the Files API and
/// are deleted right after; Google drops any upload a cancel leaves behind after 48 hours.
struct GeminiTranscriber: Transcriber {
    let apiKey: String
    var inlineLimit = GeminiTranscription.inlineLimit
    private let base = URL(string: "https://generativelanguage.googleapis.com")!
    private let provider = GeminiTranscription.provider

    func transcribe(samples: [Float], language: String?, prompt: String?, keepAlive: Double) async throws -> String {
        try GeminiTranscription.transcript(from: await response(samples, language, prompt, speakers: false))
    }

    func speakerWords(_ samples: [Float], language: String?, prompt: String?) async throws -> [SpeakerTranscript.Word] {
        let data = try await response(samples, language, prompt, speakers: true)
        return try SpeakerTranscript.parse(data, duration: Double(samples.count) / 16000)
    }

    private func response(_ samples: [Float], _ language: String?, _ prompt: String?, speakers: Bool) async throws -> Data {
        try CloudHTTP.requireKey(apiKey)
        try Task.checkCancellation()
        let wav = WAVEncoder.encode(samples: samples)
        let timeout = CloudHTTP.timeout(for: samples)

        let audio: GeminiTranscription.Audio
        var uploaded: String?
        defer { if let uploaded { delete(uploaded) } }
        if GeminiTranscription.sendsInline(wavBytes: wav.count, limit: inlineLimit) {
            audio = .inline(wav)
        } else {
            let file = try await upload(wav, timeout: timeout)
            uploaded = file.name
            audio = .uri(try await waitUntilActive(file).uri)
        }

        var interaction = request("v1beta/interactions", method: "POST")
        interaction.setValue("application/json", forHTTPHeaderField: "Content-Type")
        interaction.httpBody = try GeminiTranscription.requestBody(
            audio: audio, language: language, vocabulary: GeminiTranscription.vocabulary(from: prompt), speakers: speakers)
        interaction.timeoutInterval = timeout
        let data = try await send(interaction)
        UsageLog.shared.record(provider: provider, model: "gemini-transcribe-1", seconds: Double(samples.count) / 16_000)
        return data
    }

    private func upload(_ wav: Data, timeout: TimeInterval) async throws -> GeminiTranscription.File {
        var upload = request("upload/v1beta/files", method: "POST")
        upload.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
        upload.setValue("raw", forHTTPHeaderField: "X-Goog-Upload-Protocol")
        upload.httpBody = wav
        upload.timeoutInterval = timeout
        return try GeminiTranscription.file(from: try await send(upload))
    }

    /// Audio is usually ACTIVE straight away; a file still PROCESSING gets 30 s.
    private func waitUntilActive(_ uploaded: GeminiTranscription.File) async throws -> GeminiTranscription.File {
        var file = uploaded
        let deadline = Date().addingTimeInterval(30)
        while file.state == "PROCESSING" {
            if Date() > deadline { throw TranscriptionNetworkError.timedOut(provider: provider) }
            try await Task.sleep(for: .milliseconds(500))
            file = try GeminiTranscription.file(from: try await send(request("v1beta/\(uploaded.name)")))
        }
        if file.state == "FAILED" { throw TranscriptionNetworkError.http(statusCode: 422, provider: provider) }
        return file
    }

    private func send(_ request: URLRequest) async throws -> Data {
        try await CloudHTTP.send(request, provider: provider, status: GeminiTranscription.httpStatus)
    }

    private func request(_ path: String, method: String = "GET") -> URLRequest {
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.httpMethod = method
        // A header, never a query parameter, so the key stays out of URLs.
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.timeoutInterval = 30
        return request
    }

    /// Detached so a cancelled dictation still removes the upload.
    private func delete(_ name: String) {
        let deletion = request("v1beta/\(name)", method: "DELETE")
        Task.detached { _ = try? await URLSession.shared.data(for: deletion) }
    }
}

/// ElevenLabs Scribe v3 ($0.20/h, more with key terms) with the user's own key.
/// A dictation goes as raw PCM, which ElevenLabs handles faster than WAV. A
/// meeting goes as one file, so its speakers match from start to end.
struct ElevenLabsTranscriber: Transcriber {
    let apiKey: String
    var preferred: [String] = []
    private let endpoint = URL(string: "https://api.elevenlabs.io/v1/speech-to-text")!
    private let provider = ScribeTranscription.provider

    func transcribe(samples: [Float], language: String?, prompt: String?, keepAlive: Double) async throws -> String {
        try CloudHTTP.requireKey(apiKey)
        try Task.checkCancellation()
        var form = form(language, prompt)
        form.field("file_format", "pcm_s16le_16")
        form.file("file", WAVEncoder.encode(samples: samples).dropFirst(WAVEncoder.headerBytes), filename: "audio.pcm", type: "application/octet-stream")
        var request = authorized(form.request(endpoint, apiKey: apiKey))
        request.timeoutInterval = CloudHTTP.timeout(for: samples)
        let text = try await reply(request).text
        UsageLog.shared.record(provider: provider, model: billed(prompt), seconds: Double(samples.count) / 16_000)
        return text
    }

    static let fileTypes = ["m4a": "audio/mp4", "mp4": "audio/mp4", "aac": "audio/aac", "mp3": "audio/mpeg",
                            "wav": "audio/wav", "flac": "audio/flac", "aiff": "audio/aiff"]

    /// The whole recording in one upload. Nil when ElevenLabs does not take this
    /// kind of file, so the caller sends decoded blocks instead.
    func meeting(_ file: URL, language: String?, prompt: String?, speakers: Bool) async throws -> ScribeTranscription.Reply? {
        guard let type = Self.fileTypes[file.pathExtension.lowercased()] else { return nil }
        try CloudHTTP.requireKey(apiKey)
        var form = form(language, prompt, speakers: speakers)
        let body = try form.write("file", audio: file, type: type)
        defer { try? FileManager.default.removeItem(at: body) }
        var request = authorized(form.request(endpoint, apiKey: apiKey))
        request.httpBody = nil
        // Nothing arrives until the whole recording is transcribed.
        request.timeoutInterval = 1800
        let answer = try await reply(request, body: body)
        UsageLog.shared.record(provider: provider, model: billed(prompt), seconds: answer.audio_duration_secs ?? 0)
        return answer
    }

    /// Key terms from the vocabulary cost extra.
    private func billed(_ prompt: String?) -> String {
        ScribeTranscription.keyterms(prompt?.components(separatedBy: ", ") ?? []).isEmpty ? "scribe_v3" : "scribe_v3+keyterms"
    }

    private func form(_ language: String?, _ prompt: String?, speakers: Bool? = nil) -> MultipartForm {
        var form = MultipartForm()
        for (name, value) in ScribeTranscription.fields(language: language, preferred: preferred,
                                                        terms: prompt?.components(separatedBy: ", ") ?? [], speakers: speakers) {
            form.field(name, value)
        }
        return form
    }

    private func reply(_ request: URLRequest, body: URL? = nil) async throws -> ScribeTranscription.Reply {
        let data = try await CloudHTTP.send(request, body: body, provider: provider, status: ScribeTranscription.httpStatus)
        let reply = try CloudHTTP.decode(ScribeTranscription.Reply.self, from: data, provider: provider)
        if let id = reply.transcription_id { delete(id) }
        return reply
    }

    private func authorized(_ request: URLRequest) -> URLRequest {
        var request = request
        request.setValue(nil, forHTTPHeaderField: "Authorization")
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        return request
    }

    /// ElevenLabs keeps finished transcripts in the account's history. Detached,
    /// so the text never waits for it. A key without that right leaves them there.
    private func delete(_ id: String) {
        var request = URLRequest(url: endpoint.appendingPathComponent("transcripts").appendingPathComponent(id))
        request.httpMethod = "DELETE"
        request.timeoutInterval = 30
        let deletion = authorized(request)
        Task.detached { _ = try? await URLSession.shared.data(for: deletion) }
    }
}

#if os(macOS)
@MainActor
enum TranscriberFactory {
    /// For the live meeting transcript. Only Hlas Cloud has a route of its own.
    static func live() -> Transcriber {
        let s = Settings.shared
        guard !s.offlineOnly, s.engine == .hlasCloud else { return make() }
        return OpenAICompatibleTranscriber(endpoint: HlasCloud.liveEndpoint, apiKey: s.hlasCloudKey,
                                           model: "hlas-cloud", providerName: "Hlas Cloud")
    }

    static func make() -> Transcriber {
        let s = Settings.shared
        if s.offlineOnly { return PreferredWhisper(codes: s.languagePreferences.codes) }
        switch s.engine {
        case .hlasCloud:
            // Our Worker speaks the OpenAI protocol and picks the model itself.
            return OpenAICompatibleTranscriber(
                endpoint: HlasCloud.transcriptionEndpoint,
                apiKey: s.hlasCloudKey,
                model: "hlas-cloud",
                providerName: "Hlas Cloud"
            )
        case .groq:
            return OpenAICompatibleTranscriber(
                endpoint: URL(string: "https://api.groq.com/openai/v1/audio/transcriptions")!,
                apiKey: s.groqAPIKey,
                model: "whisper-large-v3-turbo",
                providerName: "Groq",
                preferred: s.languagePreferences.codes
            )
        case .openai:
            // gpt-transcribe (July 2026): beats gpt-4o-transcribe, cheaper
            // ($0.0045/min), supports context/keyword prompts.
            return OpenAICompatibleTranscriber(
                endpoint: URL(string: "https://api.openai.com/v1/audio/transcriptions")!,
                apiKey: s.openaiAPIKey,
                model: "gpt-transcribe",
                providerName: "OpenAI",
                preferred: s.languagePreferences.codes
            )
        case .soniox:
            return SonioxTranscriber(apiKey: s.sonioxAPIKey, preferred: s.preferredLanguages)
        case .fish:
            return FishAudioTranscriber(apiKey: s.fishAPIKey)
        case .gemini:
            return GeminiTranscriber(apiKey: s.geminiAPIKey)
        case .elevenlabs:
            return ElevenLabsTranscriber(apiKey: s.elevenlabsAPIKey, preferred: s.languagePreferences.codes)
        case .local:
            return PreferredWhisper(codes: s.languagePreferences.codes)
        }
    }
}
#endif
