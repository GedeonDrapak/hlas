import Foundation
import HlasCore

enum EngineKind: String, CaseIterable, Codable {
    case local      // whisper.cpp
    case hlasCloud = "hlascloud" // Hlas Cloud subscription, our API (see cloud/)
    case groq       // Groq API whisper-large-v3-turbo
    case openai     // OpenAI transcription API
    case soniox     // Soniox async API stt-async-v5
    case fish       // Fish Audio ASR transcribe-1-pro
    case gemini     // Google Gemini Transcribe gemini-transcribe-1
    case elevenlabs // ElevenLabs Scribe scribe_v3

    var displayName: String {
        switch self {
        case .local: return "Local (whisper.cpp)"
        case .hlasCloud: return "Hlas Cloud"
        case .groq: return "Groq API"
        case .openai: return "OpenAI API"
        case .soniox: return "Soniox API"
        case .fish: return "Fish Audio API"
        case .gemini: return "Gemini API"
        case .elevenlabs: return "ElevenLabs API"
        }
    }

    /// Segmented-control label; five full names do not fit the Settings width.
    var shortName: String {
        switch self {
        case .local: return "Local"
        case .hlasCloud: return "Hlas Cloud"
        case .groq: return "Groq"
        case .openai: return "OpenAI"
        case .soniox: return "Soniox"
        case .fish: return "Fish Audio"
        case .gemini: return "Gemini"
        case .elevenlabs: return "ElevenLabs"
        }
    }

    /// Where this engine's key lives on Settings; nil for Local.
    @MainActor var apiKeyPath: ReferenceWritableKeyPath<Settings, String>? {
        switch self {
        case .local: return nil
        case .hlasCloud: return \.hlasCloudKey
        case .groq: return \.groqAPIKey
        case .openai: return \.openaiAPIKey
        case .soniox: return \.sonioxAPIKey
        case .fish: return \.fishAPIKey
        case .gemini: return \.geminiAPIKey
        case .elevenlabs: return \.elevenlabsAPIKey
        }
    }
}

/// Flat UserDefaults-backed settings. No accounts, no sync, no telemetry.
@MainActor
final class Settings: ObservableObject {
    static let shared = Settings()
    private let d = UserDefaults.standard

    @Published var instantMicOff = !UserDefaults.standard.bool(forKey: "keepMicWarm") {
        didSet { d.set(!instantMicOff, forKey: "keepMicWarm") }
    }
    @Published var liveSegments = UserDefaults.standard.bool(forKey: "liveSegments") {
        didSet { d.set(liveSegments, forKey: "liveSegments") }
    }
    /// Language for dictation with Shift held. Empty turns it off.
    @Published var translationTarget = UserDefaults.standard.string(forKey: "translationTarget") ?? TranslationRules.standard {
        didSet { d.set(translationTarget, forKey: "translationTarget") }
    }
    @Published var offlineOnly = UserDefaults.standard.bool(forKey: "offlineOnly") {
        didSet {
            d.set(offlineOnly, forKey: "offlineOnly")
            if offlineOnly { engine = .local; outputMode = .transcript; instantMicOff = true }
        }
    }
    @Published var engine: EngineKind {
        didSet { d.set(engine.rawValue, forKey: "engine") }
    }
    var languagePreferences: PreferredLanguages { PreferredLanguages(preferredLanguages) }

    private var restoring = false
    @Published private(set) var unavailableKeys = Set<EngineKind>()
    @Published private(set) var unsavedKeys = Set<EngineKind>()
    @Published var hlasCloudKey = "" { didSet { persist(hlasCloudKey, for: .hlasCloud) } }
    @Published var groqAPIKey = "" { didSet { persist(groqAPIKey, for: .groq) } }
    @Published var openaiAPIKey = "" { didSet { persist(openaiAPIKey, for: .openai) } }
    @Published var sonioxAPIKey = "" { didSet { persist(sonioxAPIKey, for: .soniox) } }
    @Published var fishAPIKey = "" { didSet { persist(fishAPIKey, for: .fish) } }
    @Published var geminiAPIKey = "" { didSet { persist(geminiAPIKey, for: .gemini) } }
    @Published var elevenlabsAPIKey = "" { didSet { persist(elevenlabsAPIKey, for: .elevenlabs) } }

    /// Seconds to keep the local model in RAM after last use. 0 = unload instantly.
    @Published var modelKeepAliveSeconds: Double {
        didSet { d.set(modelKeepAliveSeconds, forKey: "modelKeepAlive") }
    }
    /// Custom vocabulary hints (names, jargon) fed to the engine as a prompt.
    @Published var vocabulary: [String] {
        didSet { d.set(vocabulary, forKey: "vocabulary") }
    }
    @Published var preferredLanguages: [String] {
        didSet { d.set(preferredLanguages, forKey: "preferredLanguages") }
    }
    /// Input device UID. "" = follow system default, "builtin" = always the
    /// built-in mic (ignores AirPods auto-switch), else a specific device UID.
    @Published var inputDeviceUID: String {
        didSet { d.set(inputDeviceUID, forKey: "inputDeviceUID") }
    }

    @Published var hotkey: HotkeyChoice {
        didSet { d.set(hotkey.rawValue, forKey: "hotkey") }
    }
    /// Quick-tap the hotkey to latch hands-free recording; tap again to stop.
    /// Off: every release stops, however short the press.
    @Published var quickTapEnabled: Bool {
        didSet { d.set(quickTapEnabled, forKey: "quickTapEnabled") }
    }

    @Published var outputMode: OutputMode {
        didSet { d.set(outputMode.rawValue, forKey: "outputMode") }
    }
    @Published var historyEnabled: Bool {
        didSet { d.set(historyEnabled, forKey: "historyEnabled") }
    }
    /// What happens when another app is in front once the text is ready.
    @Published var switchedAppDelivery: SwitchedAppDelivery {
        didSet { d.set(switchedAppDelivery.rawValue, forKey: "switchedAppDelivery") }
    }
    /// What Esc does with the words already spoken.
    @Published var cancelledDictations: CancelledDictations {
        didSet { d.set(cancelledDictations.rawValue, forKey: "cancelledDictations") }
    }
    @Published var historyRetentionDays: Int {
        didSet { d.set(historyRetentionDays, forKey: "historyRetentionDays") }
    }
    @Published var replacements: [TextReplacement] {
        didSet { d.set(try? JSONEncoder().encode(replacements), forKey: "replacements") }
    }
    /// Vocabulary term -> how the engine tends to mishear it ("Seedance": ["sídens"]).
    @Published var vocabularySoundsLike: [String: [String]] {
        didSet { d.set(vocabularySoundsLike, forKey: "vocabularySoundsLike") }
    }
    @Published var removeFillers: Bool {
        didSet { d.set(removeFillers, forKey: "removeFillers") }
    }
    @Published var spokenFormatting: Bool {
        didSet { d.set(spokenFormatting, forKey: "spokenFormatting") }
    }
    /// Labs: experiments, off by default.
    @Published var labsSpokenSymbols: Bool {
        didSet { d.set(labsSpokenSymbols, forKey: "labsSpokenSymbols") }
    }

    private init() {
        hotkey = HotkeyChoice(rawValue: d.string(forKey: "hotkey") ?? "") ?? .fn
        quickTapEnabled = d.object(forKey: "quickTapEnabled") as? Bool ?? true
        outputMode = OutputMode(rawValue: d.string(forKey: "outputMode") ?? "") ?? .transcript
        historyEnabled = d.object(forKey: "historyEnabled") as? Bool ?? true
        switchedAppDelivery = SwitchedAppDelivery(rawValue: d.string(forKey: "switchedAppDelivery") ?? "") ?? .standard
        cancelledDictations = CancelledDictations(rawValue: d.string(forKey: "cancelledDictations") ?? "") ?? .standard
        historyRetentionDays = d.object(forKey: "historyRetentionDays") as? Int ?? 0
        replacements = d.data(forKey: "replacements").flatMap { try? JSONDecoder().decode([TextReplacement].self, from: $0) } ?? []
        vocabularySoundsLike = d.dictionary(forKey: "vocabularySoundsLike") as? [String: [String]] ?? [:]
        removeFillers = d.object(forKey: "removeFillers") as? Bool ?? true
        spokenFormatting = d.object(forKey: "spokenFormatting") as? Bool ?? true
        labsSpokenSymbols = d.object(forKey: "labsSpokenSymbols") as? Bool ?? false

        engine = EngineKind(rawValue: d.string(forKey: "engine") ?? "") ?? .local
        let saved = d.stringArray(forKey: "preferredLanguages")
        let resolved = PreferredLanguages(saved ?? Self.initialLanguages(
            primary: d.string(forKey: "language"), favorites: d.stringArray(forKey: "favoriteLanguages"),
            onboarded: d.bool(forKey: "hasOnboarded"), system: Locale.preferredLanguages)).codes.filter { code in
            Languages.all.contains { $0.code == code }
        }
        preferredLanguages = resolved
        // Saved at once: from the next launch on, this install is no longer new.
        if saved == nil { d.set(resolved, forKey: "preferredLanguages") }
        modelKeepAliveSeconds = d.object(forKey: "modelKeepAlive") as? Double ?? 180
        vocabulary = d.stringArray(forKey: "vocabulary") ?? []
        inputDeviceUID = d.string(forKey: "inputDeviceUID") ?? "builtin"
        if offlineOnly { engine = .local; outputMode = .transcript; instantMicOff = true }
        restoreKeys(EngineKind.allCases)
    }

    /// Up to 0.7 one language was used for every dictation, Czech unless
    /// changed, and the default was never written. An update keeps it.
    /// A new install starts with the languages of the Mac.
    nonisolated static func initialLanguages(primary: String?, favorites: [String]?, onboarded: Bool, system: [String]) -> [String] {
        if let primary { return primary == "auto" ? favorites ?? [] : [primary] }
        return onboarded ? ["cs"] : system + ["en"]
    }

    private func persist(_ value: String, for kind: EngineKind) {
        guard !restoring else { return }
        guard !unavailableKeys.contains(kind), KeychainStore.set(value, for: kind.rawValue) else {
            unsavedKeys.insert(kind)
            return
        }
        unsavedKeys.remove(kind)
    }

    func retryKeychain() {
        guard !unavailableKeys.isEmpty else { return }
        restoreKeys(Array(unavailableKeys))
    }

    private func restoreKeys(_ kinds: [EngineKind]) {
        restoring = true
        defer { restoring = false }
        for kind in kinds {
            guard let path = kind.apiKeyPath else { continue }
            let result = KeyRestore.load(kind, defaults: d, read: KeychainStore.read,
                                         write: { KeychainStore.set($0, for: $1) })
            switch result {
            case .unavailable: unavailableKeys.insert(kind)
            case .missing: unavailableKeys.remove(kind)
            case .found(let value):
                unavailableKeys.remove(kind)
                self[keyPath: path] = value
            }
        }
    }

    /// Check the live settings against Keychain before replacing an app.
    /// No credentials, account names or fingerprints leave the process.
    func verifyUpgrade() -> Bool {
        guard unavailableKeys.isEmpty else { return false }
        var count = 0
        for kind in EngineKind.allCases {
            guard let path = kind.apiKeyPath else { continue }
            switch KeychainStore.read(kind.rawValue) {
            case .found(let value):
                guard !value.isEmpty, self[keyPath: path] == value else { return false }
                count += 1
            case .missing:
                guard self[keyPath: path].isEmpty else { return false }
            case .unavailable: return false
            }
        }
        print("Hlas verified stored credentials: \(count)")
        return true
    }

    var vocabularyPrompt: String? {
        vocabulary.isEmpty ? nil : vocabulary.joined(separator: ", ")
    }

    var cleanupOptions: TextCleanupOptions {
        TextCleanupOptions(removeFillers: removeFillers, spokenFormatting: spokenFormatting, spokenSymbols: labsSpokenSymbols)
    }

    /// Sounds-like fixes first, so a user's own replacement can still refine the term.
    var allReplacements: [TextReplacement] {
        Vocabulary.rules(vocabularySoundsLike.filter { vocabulary.contains($0.key) }) + replacements
    }

    func removeVocabulary(_ word: String) {
        vocabulary.removeAll { $0 == word }
        vocabularySoundsLike[word] = nil
    }
}

enum KeyRestore {
    // Migrate only known legacy defaults. A locked Keychain is not empty.
    static func load(_ engine: EngineKind, defaults: UserDefaults, read: (String) -> KeychainStore.Read,
                     write: (String, String) -> Bool) -> KeychainStore.Read {
        let account = engine.rawValue
        let result = read(account)
        guard case .missing = result, engine == .groq || engine == .openai else { return result }
        let name = account + "APIKey"
        guard let old = defaults.string(forKey: name), !old.isEmpty else { return .missing }
        if write(old, account), case .found(let saved) = read(account), saved == old {
            defaults.removeObject(forKey: name)
        }
        return .found(old)
    }
}

enum CancelledDictations: String, CaseIterable {
    case discard, keep, transcribe

    /// Esc means "throw it away" until the user says otherwise.
    static let standard = Self.discard

    var title: String {
        switch self {
        case .discard: "Delete the audio"
        case .keep: "Keep the audio in History"
        case .transcribe: "Transcribe into History"
        }
    }
}

enum SwitchedAppDelivery: String, CaseIterable {
    case window, paste, history

    /// A window never puts words where the user did not start speaking.
    static let standard = Self.window

    var title: String {
        switch self {
        case .paste: "Paste into the app in front"
        case .window: "Show the text in a window"
        case .history: "Only save to History"
        }
    }
}

/// Where the text goes when the app where dictation started is no longer in front.
enum DeliveryFallback: Equatable {
    case pasteFront, history, window

    static func choose(hasTarget: Bool, setting: SwitchedAppDelivery, saved: Bool, frontAcceptsPaste: Bool) -> Self {
        // Imports and review sessions never paste, so they always open the window.
        guard hasTarget else { return .window }
        if setting == .paste && frontAcceptsPaste { return .pasteFront }
        // Without History the window is the only copy of the text.
        if setting != .window && saved { return .history }
        return .window
    }
}
