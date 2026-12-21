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
            "Bez odesílání zvuku. Hlas použije nainstalovaný přepis Apple pro vybraný jazyk. Dostupnost závisí na iPhonu."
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

    var supportsSmart: Bool { self == .groq || self == .openai || self == .cloud }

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
            apiKey: key, model: "whisper-large-v3-turbo", providerName: "Groq", preferred: preferred)
        case .openai: return OpenAICompatibleTranscriber(
            endpoint: URL(string: "https://api.openai.com/v1/audio/transcriptions")!,
            apiKey: key, model: "gpt-transcribe", providerName: "OpenAI", preferred: preferred)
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
    let cleanup: Bool
    let style: WritingContext?

    init(defaults: UserDefaults = .standard) {
        mode = PhoneEngine(rawValue: defaults.string(forKey: "mode") ?? "") ?? .local
        cleanup = defaults.object(forKey: "phoneCleanup") as? Bool ?? true
        style = mode.supportsSmart ? WritingContext(rawValue: defaults.string(forKey: "phoneStyle") ?? "") : nil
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

/// The Mac app looks shared messages up in its string catalog. The phone has none.
func L(_ key: String, _ arguments: CVarArg...) -> String {
    arguments.isEmpty ? key : String(format: key, arguments: arguments)
}
