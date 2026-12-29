import Foundation
import HlasCore

/// Hlas already cuts phrases at pauses. Manual commits let us match a response
/// to the exact audio retained for recovery, without running a second VAD.
actor ScribeLiveSocket: LiveSocket {
    static let model = "scribe_v3_live"
    private let task: URLSessionWebSocketTask
    private var stream = Stream()
    private var lastPacket = Data()

    static func request(key: String, languages: [String]) -> URLRequest {
        var url = URLComponents(string: "wss://api.elevenlabs.io/v1/speech-to-text/realtime")!
        var items = [
            URLQueryItem(name: "model_id", value: model),
            URLQueryItem(name: "audio_format", value: "pcm_16000"),
            URLQueryItem(name: "commit_strategy", value: "manual"),
            URLQueryItem(name: "multilang_mode", value: "true")
        ]
        let codes = PreferredLanguages(languages).codes
        if let first = codes.first {
            items.append(.init(name: "language_code", value: first))
            items += codes.dropFirst().map { .init(name: "secondary_languages", value: $0) }
        }
        url.queryItems = items
        var request = URLRequest(url: url.url!)
        request.setValue(key, forHTTPHeaderField: "xi-api-key")
        request.timeoutInterval = 10
        return request
    }

    private init(request: URLRequest) {
        task = URLSession.shared.webSocketTask(with: request)
        task.resume()
    }

    static func own(key: String, languages: [String]) -> LiveSource {
        LiveSource {
            let socket = ScribeLiveSocket(request: request(key: key, languages: languages))
            let limit = Task { try? await Task.sleep(for: .seconds(10)); if !Task.isCancelled { socket.close() } }
            defer { limit.cancel() }
            do {
                try await withTaskCancellationHandler {
                    guard try await socket.receive().contains(.ready) else { throw Failure.invalid }
                } onCancel: { socket.close() }
            } catch { socket.close(); throw error }
            return .init(socket: socket, seconds: 3600) { seconds in
                UsageLog.shared.record(provider: ScribeTranscription.provider, model: model, seconds: seconds)
            }
        }
    }

    enum Failure: Error { case invalid, stalled }

    struct Stream {
        var frames = 0
        private var boundaries = [Double]()
        private var start = 0.0

        mutating func mark() throws {
            // Never match a late reply to an unrelated future phrase.
            guard boundaries.count < 6 else { throw Failure.stalled }
            boundaries.append(Double(frames) / 16_000)
        }

        mutating func events(_ data: Data) throws -> [GeminiLive.Event] {
            struct Reply: Decodable { let message_type: String; let text: String? }
            let reply = try JSONDecoder().decode(Reply.self, from: data)
            switch reply.message_type {
            case "session_started": return [.ready]
            case "partial_transcript": return [.interim(reply.text ?? "")]
            case "committed_transcript":
                guard let end = boundaries.first, let text = reply.text else { throw Failure.invalid }
                boundaries.removeFirst()
                defer { start = end }
                // Without words the stretch stays open and goes the slower way.
                let silent = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                return [.speechStarted(start)] + (silent ? [] : [.final(text)]) + [.speechEnded(end)]
            case "committed_transcript_with_timestamps", "diarized_transcript": return []
            case "auth_error", "quota_exceeded", "insufficient_credits": throw LiveSource.Refused()
            default: throw Failure.invalid
            }
        }
    }

    // Keep only the latest packet so commit=true travels with real PCM.
    func sendAudio(_ samples: ArraySlice<Float>) async throws {
        if !lastPacket.isEmpty { try await flush(commit: false) }
        lastPacket = GeminiLive.pcm16(samples)
        stream.frames += samples.count
    }

    func commit() async throws {
        guard !lastPacket.isEmpty else { return }
        try stream.mark()
        try await flush(commit: true)
    }

    private func flush(commit: Bool) async throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "message_type": "input_audio_chunk", "audio_base_64": lastPacket.base64EncodedString(),
            "commit": commit, "sample_rate": 16000
        ] as [String: Any], options: .withoutEscapingSlashes)
        lastPacket = Data()
        try await task.send(.string(String(decoding: data, as: UTF8.self)))
    }

    func receive() async throws -> [GeminiLive.Event] {
        let data: Data
        switch try await task.receive() {
        case .string(let value): data = Data(value.utf8)
        case .data(let value): data = value
        @unknown default: throw Failure.invalid
        }
        return try stream.events(data)
    }

    nonisolated func close() { task.cancel(with: .normalClosure, reason: nil) }
}
