import Foundation

/// Messages of Gemini Live transcription (gemini-transcribe-live-1).
public enum GeminiLive {
    public static let model = "gemini-transcribe-live-1"
    /// Google ends a session after ten minutes.
    public static let sessionSeconds = 600.0

    public enum Event: Equatable, Sendable {
        case ready
        /// What it hears so far. Replaces the previous one.
        case interim(String)
        /// Done text of a stretch of speech.
        case final(String)
        /// Seconds of audio in this session where a stretch of speech starts and ends.
        case speechStarted(Double), speechEnded(Double)
        case closing
    }

    public static func setup(languages: [String], vocabulary: [String]) -> Data {
        var transcription: [String: Any] = ["languageCodes": languages]
        if !vocabulary.isEmpty { transcription["customVocabulary"] = vocabulary }
        return data(["setup": ["model": "models/" + model, "generationConfig": ["responseModalities": ["TEXT"]],
                               "inputAudioTranscription": transcription]])
    }

    /// Mono 16 kHz samples as 16-bit PCM.
    public static func pcm16(_ samples: ArraySlice<Float>) -> Data {
        var pcm = Data(capacity: samples.count * 2)
        for sample in samples {
            withUnsafeBytes(of: Int16(max(-1, min(1, sample)) * 32767).littleEndian) { pcm.append(contentsOf: $0) }
        }
        return pcm
    }

    public static func audio(_ samples: ArraySlice<Float>) -> Data {
        let pcm = pcm16(samples)
        return data(["realtimeInput": ["audio": ["data": pcm.base64EncodedString(), "mimeType": "audio/pcm;rate=16000"]]])
    }

    /// Asks for the done text of everything sent so far. Without it, speech
    /// with no pauses never becomes final.
    public static let end = data(["realtimeInput": ["audioStreamEnd": true]])

    public static func events(_ message: Data) -> [Event] {
        struct Message: Decodable {
            struct Empty: Decodable {}
            struct Text: Decodable { let text: String? }
            struct Content: Decodable { let interimInputTranscription: Text?; let inputTranscription: Text? }
            struct Activity: Decodable { let type: String?; let audioOffset: String? }
            let setupComplete: Empty?, goAway: Empty?
            let serverContent: Content?
            let voiceActivity: Activity?
        }
        guard let message = try? JSONDecoder().decode(Message.self, from: message) else { return [] }
        var events = [Event]()
        if message.setupComplete != nil { events.append(.ready) }
        if let text = message.serverContent?.interimInputTranscription?.text { events.append(.interim(text)) }
        if let text = message.serverContent?.inputTranscription?.text { events.append(.final(text)) }
        if let activity = message.voiceActivity {
            let offset = activity.audioOffset.flatMap { Double($0.replacingOccurrences(of: "s", with: "")) } ?? 0
            if activity.type == "ACTIVITY_START" { events.append(.speechStarted(offset)) }
            if activity.type == "ACTIVITY_END" { events.append(.speechEnded(offset)) }
        }
        if message.goAway != nil { events.append(.closing) }
        return events
    }

    /// The done text, unless it lost most of what was already on screen.
    public static func settled(final: String, interim: String) -> String {
        let final = tidy(final), interim = tidy(interim)
        return interim.count > 40 && final.count * 10 < interim.count * 6 ? interim : final
    }

    /// A stretch cut in the middle of a sentence can start with its comma.
    private static func tidy(_ text: String) -> String {
        String(text.trimmingCharacters(in: .whitespacesAndNewlines).drop { ",;. ".contains($0) })
    }

    private static func data(_ object: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: object)) ?? Data() }
}
