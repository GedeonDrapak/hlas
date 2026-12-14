import Foundation
import HlasCore

enum PhoneEngine: String, CaseIterable, Identifiable {
    case local, cloud, gemini, groq, openai, soniox, fish
    var id: String { rawValue }

    var name: String {
        switch self {
        case .local: "iPhone"
        case .cloud: "Hlas Cloud"
        case .gemini: "Gemini"
        case .groq: "Groq"
        case .openai: "OpenAI"
        case .soniox: "Soniox"
        case .fish: "Fish Audio"
        }
    }

    var details: String {
        switch self {
        case .local:
            "Apple přepisuje přímo v telefonu v jednom jazyce. Funguje jen pro jazyky s dostupným offline rozpoznáváním."
        case .cloud:
            "Zvuk přes Hlas Cloud přepíše Google, záložně Groq. Můžeš použít stejnou licenci jako na počítači."
        case .gemini:
            "Zvuk jde přímo Googlu. U bezplatného API může Google využít zvuk ke zlepšování produktů."
        case .groq:
            "Zvuk jde přímo do Groq. Přepisuje ho Whisper Large v3 Turbo."
        case .openai:
            "Zvuk jde přímo do OpenAI k přepisu přes GPT Transcribe."
        case .soniox:
            "Soniox zpracuje nahrávku na serveru. Po přepisu Hlas požádá o její odstranění."
        case .fish:
            "Přepis zpracuje Fish Audio. Tento režim nepoužívá slovník."
        }
    }

    var ownKey: Bool { self != .local && self != .cloud }

    func transcriber(key: String, preferred: [String]) throws -> Transcriber {
        switch self {
        case .local: throw PhoneError("Vyber místní přepis.")
        case .cloud: return OpenAICompatibleTranscriber(
            endpoint: HlasCloud.transcriptionEndpoint, apiKey: key, model: "hlas-cloud",
            providerName: "Hlas Cloud")
        case .gemini: return GeminiTranscriber(apiKey: key)
        case .groq: return OpenAICompatibleTranscriber(
            endpoint: URL(string: "https://api.groq.com/openai/v1/audio/transcriptions")!,
            apiKey: key, model: "whisper-large-v3-turbo", providerName: "Groq")
        case .openai: return OpenAICompatibleTranscriber(
            endpoint: URL(string: "https://api.openai.com/v1/audio/transcriptions")!,
            apiKey: key, model: "gpt-transcribe", providerName: "OpenAI")
        case .soniox: return SonioxTranscriber(apiKey: key, preferred: preferred)
        case .fish: return FishAudioTranscriber(apiKey: key)
        }
    }
}

struct PhonePreferences {
    let mode: PhoneEngine
    let language: String
    let preferred: PreferredLanguages
    let words: [String]

    init(defaults: UserDefaults = .standard) {
        mode = PhoneEngine(rawValue: defaults.string(forKey: "mode") ?? "") ?? .local
        language = defaults.string(forKey: "lang") ?? "cs-CZ"
        let chosen = (defaults.string(forKey: "preferredSpeech") ?? "").split(separator: ",").map(String.init)
        preferred = PreferredLanguages(chosen.isEmpty ? [language, language == "en-US" ? "cs-CZ" : "en-US"] : chosen)
        words = Array(WordList.merged([], with: defaults.string(forKey: "words") ?? "").prefix(100))
    }

    var display: String {
        let codes = mode == .local ? String(language.prefix(2)).uppercased() : preferred.summary
        return mode.name + " · " + codes
    }
}
