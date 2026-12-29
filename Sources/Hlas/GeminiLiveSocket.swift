import Foundation
import HlasCore
import Synchronization

/// One connection that turns audio into text while people speak.
protocol LiveSocket: Sendable {
    func sendAudio(_ samples: ArraySlice<Float>) async throws
    func commit() async throws
    func receive() async throws -> [GeminiLive.Event]
    /// Also ends a waiting `receive`. Safe to call twice.
    func close()
}

/// Opens connections, one after another in a long meeting.
struct LiveSource: Sendable {
    struct Session: Sendable {
        let socket: LiveSocket
        /// How long it may stay open.
        let seconds: Double
        /// After it closed, with the seconds it was open.
        let closed: @Sendable (Double) -> Void
    }
    /// The service will not open another one, for example when its hours are used up.
    struct Refused: Error {}
    let open: @Sendable () async throws -> Session
}

final class GeminiLiveSocket: LiveSocket {
    private let task: URLSessionWebSocketTask
    private static let host = "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService."

    /// The secret travels in a header, so it is never part of an address that could be logged.
    private init(method: String, header: String, secret: String) {
        var request = URLRequest(url: URL(string: Self.host + method)!)
        request.setValue(secret, forHTTPHeaderField: header)
        request.timeoutInterval = 10
        task = URLSession.shared.webSocketTask(with: request)
        task.resume()
    }

    func sendAudio(_ samples: ArraySlice<Float>) async throws { try await send(GeminiLive.audio(samples)) }
    func commit() async throws { try await send(GeminiLive.end) }

    private func send(_ message: Data) async throws {
        try await task.send(.string(String(decoding: message, as: UTF8.self)))
    }

    func receive() async throws -> [GeminiLive.Event] {
        switch try await task.receive() {
        case .string(let text): return GeminiLive.events(Data(text.utf8))
        case .data(let data): return GeminiLive.events(data)
        @unknown default: return []
        }
    }

    func close() { task.cancel(with: .normalClosure, reason: nil) }

    private static func ready(_ socket: GeminiLiveSocket, setup: Data) async throws {
        let limit = Task { try await Task.sleep(for: .seconds(10)); socket.close() }
        defer { limit.cancel() }
        try await withTaskCancellationHandler {
            try await socket.send(setup)
            while true {
                if try await socket.receive().contains(.ready) { return }
            }
        } onCancel: { socket.close() }
    }

    /// With the user's own Gemini key.
    static func own(key: String, languages: [String], vocabulary: [String]) -> LiveSource {
        LiveSource {
            let socket = GeminiLiveSocket(method: "BidiGenerateContent", header: "x-goog-api-key", secret: key)
            do { try await ready(socket, setup: GeminiLive.setup(languages: languages, vocabulary: vocabulary)) }
            catch { socket.close(); throw error }
            return .init(socket: socket, seconds: GeminiLive.sessionSeconds) { seconds in
                UsageLog.shared.record(provider: GeminiTranscription.provider, model: GeminiLive.model, seconds: seconds)
            }
        }
    }

    /// Hlas Cloud hands out a token for one session. The audio goes to Google directly.
    static func cloud(key: String, languages: [String], vocabulary: [String], server: URL = HlasCloud.baseURL) -> LiveSource {
        @Sendable func post(_ path: String, _ body: [String: Any]) async throws -> (Data, Int) {
            var request = URLRequest(url: server.appendingPathComponent(path))
            request.httpMethod = "POST"
            request.timeoutInterval = 10
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            HlasCloud.tag(&request)
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? -1)
        }
        // A session whose end the server does not know yet, for example because the network was gone.
        let unreported = Unreported()
        return LiveSource {
            if let id = unreported.id.withLock({ $0 }), (try? await post("v1/meetings/live/done", ["session": id]))?.1 == 200 {
                unreported.id.withLock { if $0 == id { $0 = nil } }
            }
            struct Reply: Decodable { let token: String; let session: String; let seconds: Double }
            let (data, status) = try await post("v1/meetings/live/token", ["languages": languages, "vocabulary": vocabulary])
            // Hours used up, no licence, or a server that does not know the route.
            if [401, 402, 403, 404, 409].contains(status) { throw LiveSource.Refused() }
            guard status == 200, let reply = try? JSONDecoder().decode(Reply.self, from: data),
                  let whole = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let setup = whole["setup"] else {
                throw TranscriptionNetworkError.http(statusCode: status, provider: "Hlas Cloud")
            }
            let closed: @Sendable (Double) -> Void = { seconds in
                UsageLog.shared.record(provider: "Hlas Cloud", model: "hlas-cloud", seconds: seconds)
                unreported.id.withLock { $0 = reply.session }
                Task {
                    guard (try? await post("v1/meetings/live/done", ["session": reply.session]))?.1 == 200 else { return }
                    unreported.id.withLock { if $0 == reply.session { $0 = nil } }
                }
            }
            let socket = GeminiLiveSocket(method: "BidiGenerateContentConstrained", header: "Authorization", secret: "Token " + reply.token)
            do { try await ready(socket, setup: JSONSerialization.data(withJSONObject: ["setup": setup])) }
            catch { socket.close(); closed(0); throw error }
            return .init(socket: socket, seconds: reply.seconds, closed: closed)
        }
    }
}

private final class Unreported: Sendable { let id = Mutex<String?>(nil) }

extension TranscriberFactory {
    /// Words while people speak, when the chosen engine can do it.
    static func liveSource() -> LiveSource? {
        let s = Settings.shared
        guard !s.offlineOnly else { return nil }
        let languages = s.languagePreferences.codes, vocabulary = s.vocabulary.filter { !$0.isEmpty && $0.count <= 60 }
        switch s.engine {
        case .hlasCloud where s.hasKey(.hlasCloud):
            return GeminiLiveSocket.cloud(key: s.hlasCloudKey, languages: languages, vocabulary: Array(vocabulary.prefix(200)))
        case .elevenlabs where s.hasKey(.elevenlabs):
            return ScribeLiveSocket.own(key: s.elevenlabsAPIKey, languages: languages)
        case .gemini where s.hasKey(.gemini):
            return GeminiLiveSocket.own(key: s.geminiAPIKey, languages: languages, vocabulary: Array(vocabulary.prefix(1000)))
        default: return nil
        }
    }
}
