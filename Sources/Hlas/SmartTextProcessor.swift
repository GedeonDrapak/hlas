import Foundation
import HlasCore

struct SmartTextProcessor: Sendable {
    let endpoint: URL
    let apiKey: String
    let model: String
    let provider: String

    #if os(macOS)
    @MainActor static func configured() -> Self? {
        let settings = Settings.shared
        guard !settings.offlineOnly else { return nil }
        if settings.engine == .hlasCloud, !settings.hlasCloudKey.isEmpty {
            return Self(endpoint: HlasCloud.chatEndpoint, apiKey: settings.hlasCloudKey,
                        model: "hlas-cloud", provider: "Hlas Cloud")
        }
        if settings.engine == .groq, !settings.groqAPIKey.isEmpty {
            return groq(settings.groqAPIKey)
        }
        if !settings.openaiAPIKey.isEmpty {
            return Self(endpoint: URL(string: "https://api.openai.com/v1/chat/completions")!,
                        apiKey: settings.openaiAPIKey, model: "gpt-4.1-mini", provider: "OpenAI")
        }
        if !settings.groqAPIKey.isEmpty { return groq(settings.groqAPIKey) }
        // Speech stays with the chosen engine; Hlas Cloud only edits the text,
        // and only after the user picked it for that.
        return !settings.cloudReady || !settings.cloudEditsText ? nil : Self(endpoint: HlasCloud.chatEndpoint, apiKey: settings.hlasCloudKey,
                                                          model: "hlas-cloud", provider: "Hlas Cloud")
    }
    /// A provider that follows the user's instructions: the chosen engine when
    /// it writes text, then any other key that does.
    @MainActor static func summaries() -> Self? {
        let settings = Settings.shared
        guard !settings.offlineOnly else { return nil }
        let cloud = !settings.cloudReady ? nil : Self(endpoint: HlasCloud.summaryEndpoint, apiKey: settings.hlasCloudKey,
                                                               model: "hlas-cloud", provider: "Hlas Cloud")
        if settings.engine == .hlasCloud, let cloud { return cloud }
        if settings.engine == .groq, !settings.groqAPIKey.isEmpty { return groq(settings.groqAPIKey) }
        if !settings.openaiAPIKey.isEmpty {
            return Self(endpoint: URL(string: "https://api.openai.com/v1/chat/completions")!,
                        apiKey: settings.openaiAPIKey, model: "gpt-4.1-mini", provider: "OpenAI")
        }
        return settings.groqAPIKey.isEmpty ? cloud : groq(settings.groqAPIKey)
    }
    #else
    static func phone(_ config: PhonePreferences) -> Self? {
        guard config.style != nil, let key = KeychainStore.string(for: config.mode.rawValue), !key.isEmpty else { return nil }
        switch config.mode {
        case .cloud: return Self(endpoint: HlasCloud.chatEndpoint, apiKey: key, model: "hlas-cloud", provider: "Hlas Cloud")
        case .openai: return Self(endpoint: URL(string: "https://api.openai.com/v1/chat/completions")!,
                                  apiKey: key, model: "gpt-4.1-mini", provider: "OpenAI")
        case .groq: return groq(key)
        default: return nil
        }
    }
    #endif

    private static func groq(_ key: String) -> Self {
        Self(endpoint: URL(string: "https://api.groq.com/openai/v1/chat/completions")!,
             apiKey: key, model: "openai/gpt-oss-120b", provider: "Groq")
    }

    /// `translate` is a language code: the text comes back in that language.
    func process(_ text: String, style: WritingContext = .standard, translate: String? = nil,
                 session: URLSession = .shared) async throws -> String {
        let system = translate.map(TranslationRules.system) ?? SmartTextRules.prompt
        var body: [String: Any] = ["model": model, "temperature": 0,
            "max_completion_tokens": min(16_000, max(1024, text.utf8.count)),
            "messages": [["role": "system", "content": system], ["role": "user", "content": text]]]
        if let translate, provider == "Hlas Cloud" { body["translate"] = translate }
        if style != .standard {
            if provider == "Hlas Cloud" {
                body["style"] = style.rawValue
            } else {
                body["messages"] = [["role": "system", "content": system + "\n" + style.instruction],
                                    ["role": "user", "content": text]]
            }
        }
        let output = try await complete(body, timeout: 25, session: session)
        return try SmartTextRules.validate(output, original: text)
    }

    /// Meeting notes from the user's own instructions. Hlas Cloud adds the
    /// fixed frame itself and picks the model.
    func summarize(_ transcript: String, instructions: String, session: URLSession = .shared) async throws -> String {
        guard transcript.count <= MeetingSummaryRules.longest else { throw MeetingSummaryRules.TooLong() }
        let body: [String: Any] = provider == "Hlas Cloud"
            ? ["transcript": transcript, "instructions": MeetingSummaryRules.own(instructions)]
            : ["model": model, "temperature": 0, "max_completion_tokens": 6000,
            "messages": [["role": "system", "content": MeetingSummaryRules.system(instructions)],
                         ["role": "user", "content": transcript]]]
        do {
            let output = try await complete(body, timeout: 120, session: session).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !output.isEmpty else { throw SmartTextError.incomplete }
            return output
        } catch SmartTextError.incomplete { throw MeetingSummaryRules.Unfinished() }
    }

    private func complete(_ body: [String: Any], timeout: TimeInterval, session: URLSession) async throws -> String {
        try Task.checkCancellation()
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        HlasCloud.tag(&request)
        var body = body
        if provider == "Groq" { body["reasoning_effort"] = "low" }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data: Data; let response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw TranscriptionNetworkError.from(error, provider: provider)
        }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw TranscriptionNetworkError.http(statusCode: (response as? HTTPURLResponse)?.statusCode ?? -1, provider: provider)
        }
        struct Reply: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { let content: String? }
                let message: Message
                let finish_reason: String?
            }
            struct Usage: Decodable { let prompt_tokens: Int?; let completion_tokens: Int? }
            let choices: [Choice]
            let usage: Usage?
        }
        let reply = try? JSONDecoder().decode(Reply.self, from: data)
        if let usage = reply?.usage {
            UsageLog.shared.record(provider: provider, model: model, inputTokens: usage.prompt_tokens ?? 0,
                                   outputTokens: usage.completion_tokens ?? 0)
        }
        guard let reply, let choice = reply.choices.first, choice.finish_reason == "stop",
              let output = choice.message.content else { throw SmartTextError.incomplete }
        return output
    }
}
