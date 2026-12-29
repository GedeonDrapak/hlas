import SwiftUI

/// A feature that not every setup can do. When the current one cannot, a
/// sheet says why and offers each way to get it: Hlas Cloud, a key of the
/// services that can, or Whisper on this Mac.
enum Feature: String, Identifiable, CaseIterable {
    case live, speakers, summary, smartText, translation
    var id: String { rawValue }

    /// Services that can do it with the user's own key.
    var providers: [EngineKind] {
        switch self {
        case .live: EngineKind.ownKeyProviders
        case .speakers: [.elevenlabs, .gemini]
        case .summary, .smartText, .translation: [.openai, .groq]
        }
    }
    var worksOffline: Bool { self == .live || self == .speakers }
    /// Audio features use the engine chosen for dictation. Text ones only need a key.
    var followsEngine: Bool { worksOffline }

    var name: String {
        switch self {
        case .live: "live transcript"
        case .speakers: "speakers"
        case .summary: "summaries"
        case .smartText: "smart text"
        case .translation: "translation"
        }
    }
    var title: String {
        switch self {
        case .live: "Who should write the live transcript?"
        case .speakers: "This service does not tell speakers apart"
        case .summary: "A summary needs a language model"
        case .smartText: "Smart text needs a language model"
        case .translation: "Translation needs a language model"
        }
    }
    var reason: String {
        switch self {
        case .live: "The chosen way of transcribing is not ready yet. Dictation and meetings will switch to what you pick."
        case .speakers: "Pick one that does. Dictation and meetings will switch to it."
        case .summary: "Transcription alone cannot write one. Your dictation stays as it is."
        case .smartText: "Transcription alone cannot edit text. Your dictation stays as it is."
        case .translation: "Transcription alone cannot translate. Your dictation stays as it is."
        }
    }

    @MainActor func isReady(_ settings: Settings) -> Bool {
        switch self {
        case .live:
            if settings.offlineOnly || settings.engine == .local { return LocalWhisper.modelExists }
            return settings.canTranscribe(settings.engine)
        case .speakers:
            if settings.offlineOnly || settings.engine == .local { return true }
            return settings.canTranscribe(settings.engine) && (settings.engine == .hlasCloud || providers.contains(settings.engine))
        case .summary: return SmartTextProcessor.summaries() != nil
        case .smartText, .translation: return SmartTextProcessor.configured() != nil
        }
    }
}

extension Settings {
    func hasKey(_ kind: EngineKind) -> Bool {
        kind.apiKeyPath.map { !self[keyPath: $0].trimmingCharacters(in: .whitespaces).isEmpty } ?? false
    }
    /// A licence that is not known to have ended. Before the first check it gets the benefit of the doubt.
    var cloudReady: Bool {
        let account = CloudAccount.shared
        return hasKey(.hlasCloud) && !account.isInactive && account.status != .invalidKey
    }
    func canTranscribe(_ kind: EngineKind) -> Bool { kind == .hlasCloud ? cloudReady : hasKey(kind) }
    /// Hlas Cloud may edit dictated text although another engine transcribes it.
    var cloudEditsText: Bool {
        get { UserDefaults.standard.bool(forKey: "cloudEditsText") }
        set { UserDefaults.standard.set(newValue, forKey: "cloudEditsText") }
    }
}

struct FeatureGate: View {
    let feature: Feature
    /// Runs once the feature can work, so the user need not click again.
    var ready: () -> Void = {}
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var account = CloudAccount.shared
    @Environment(\.dismiss) private var dismiss
    @State private var finished = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L(feature.title)).font(DS.text(20, weight: .bold)).foregroundStyle(DS.fg)
                Text(L(feature.reason)).font(DS.text(13)).foregroundStyle(DS.fg2)
            }.fixedSize(horizontal: false, vertical: true)
            if settings.offlineOnly {
                option("lock", "Offline only is on", "It blocks everything that would leave this Mac.") {
                    Button("Open Privacy") { dismiss(); SettingsWindow.shared.go(.privacy) }
                }
            } else {
                cloud
                option("key", "Your own API key", "You pay the service directly. These can do it:") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 116), spacing: 6)], alignment: .leading, spacing: 6) {
                        ForEach(feature.providers, id: \.self) { kind in
                            let saved = settings.hasKey(kind)
                            Button { saved ? use(kind) : addKey(kind) } label: {
                                Label(kind.shortName, systemImage: saved ? "checkmark" : "plus").frame(maxWidth: .infinity)
                            }.help(saved ? "Use the saved key" : "Add a key")
                        }
                    }
                }
            }
            if feature.worksOffline {
                option("desktopcomputer", "Offline Whisper", "Free. Audio stays on this Mac.") {
                    Button(LocalWhisper.modelExists ? "Use Whisper" : "Download model…") {
                        if LocalWhisper.modelExists { use(.local) } else { dismiss(); SettingsWindow.shared.showWhisper() }
                    }
                }
            }
            HStack { Spacer(); Button("Not now") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
        .padding(24).frame(width: 520)
        .background(DS.bg).preferredColorScheme(.dark).tint(DS.brand).interfaceLocale()
        .onAppear { account.message = nil; account.refresh() }
        // Back from the checkout: a paid key makes the feature work at once.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in account.refresh() }
        .onChange(of: settings.hlasCloudKey) {
            allowText()
            if feature.isReady(settings) { finish() }
        }
    }

    @ViewBuilder private var cloud: some View {
        option("cloud", "Hlas Cloud", "Works right away and needs no keys. Does the live transcript, speakers and summaries.", highlighted: true) {
            HStack(spacing: 8) {
                if !settings.hasKey(.hlasCloud) {
                    Button(account.starting ? "Starting…" : "Try free for 5 days") {
                        Task { if await account.startTrial(use: feature.followsEngine) { allowText(); finish() } }
                    }.buttonStyle(.borderedProminent).tint(DS.brand.opacity(0.9)).disabled(account.starting)
                    Button("Buy for €35 a year") { account.buy() }
                } else if account.isInactive || account.status == .invalidKey {
                    Button("Buy for €35 a year") { account.buy() }
                        .buttonStyle(.borderedProminent).tint(DS.brand.opacity(0.9))
                } else {
                    Button("Use Hlas Cloud") { use(.hlasCloud) }
                        .buttonStyle(.borderedProminent).tint(DS.brand.opacity(0.9))
                }
            }
            if let message = account.message {
                Text(L(message)).font(DS.text(11)).foregroundStyle(DS.destructive).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func option<Buttons: View>(_ icon: String, _ title: String, _ text: String, highlighted: Bool = false,
                                       @ViewBuilder buttons: () -> Buttons) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.system(size: 15)).foregroundStyle(highlighted ? DS.brand : DS.fg2).frame(width: 22).padding(.top, 1)
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L(title)).font(DS.text(14, weight: .bold)).foregroundStyle(DS.fg)
                    Text(L(text)).font(DS.text(12)).foregroundStyle(DS.fg2).fixedSize(horizontal: false, vertical: true)
                }
                buttons()
            }
            Spacer(minLength: 0)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(highlighted ? DS.brand.opacity(0.1) : DS.surfaceHover, in: RoundedRectangle(cornerRadius: 14))
    }

    private func use(_ kind: EngineKind) {
        if feature.followsEngine { settings.engine = kind } else if kind == .hlasCloud { allowText() }
        finish()
    }
    private func allowText() { if feature == .smartText || feature == .translation { settings.cloudEditsText = true } }
    private func addKey(_ kind: EngineKind) {
        dismiss()
        SettingsWindow.shared.addKey(kind, use: feature.followsEngine)
    }
    private func finish() {
        guard !finished else { return }
        finished = true
        dismiss()
        if feature.isReady(settings) { ready() }
    }
}

/// Every service with its own key field. Several keys can be saved; the dot
/// picks the one used for dictation and meetings.
struct OwnKeys: View {
    @ObservedObject var settings: Settings
    @ObservedObject var navigation: SettingsNavigation
    @State private var open: EngineKind?
    /// Picked before its key was there. The switch waits for the key.
    @State private var wanted: EngineKind?

    var body: some View {
        ForEach(EngineKind.ownKeyProviders, id: \.self) { kind in
            let saved = settings.hasKey(kind), selected = settings.engine == kind
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Button { pick(kind) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 9) {
                            Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(selected ? DS.brand : DS.fg2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(kind.shortName).font(DS.text(14, weight: .bold)).foregroundStyle(DS.fg)
                                Text(Self.abilities(kind)).font(.system(size: 11)).foregroundStyle(DS.fg2)
                            }
                            Spacer(minLength: 0)
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityValue(selected ? "Selected" : "Not selected")
                    Button { open = open == kind ? nil : kind } label: {
                        if saved { Label("Key saved", systemImage: "checkmark").foregroundStyle(DS.brand) } else { Text("Add key") }
                    }.buttonStyle(.borderless).font(DS.text(12, weight: .medium))
                }
                if open == kind, let path = kind.apiKeyPath {
                    SecureField(L("%@ API key", kind.shortName), text: Binding(get: { settings[keyPath: path] }, set: { settings[keyPath: path] = $0 }),
                                prompt: Text(L("%@ API key", kind.shortName)))
                        .labelsHidden().textFieldStyle(.plain).padding(8)
                        .background(RoundedRectangle(cornerRadius: DS.radiusSm).fill(DS.surfaceHover))
                        .onChange(of: settings[keyPath: path]) { _, key in
                            if wanted == kind, key.count >= 20 { wanted = nil; settings.engine = kind }
                        }
                    Text(L("%@ · Audio goes to %@. Key saved in Keychain.", kind.modelName, kind.shortName)).font(.system(size: 11)).foregroundStyle(DS.fg2)
                    if let note = ProviderPicker.note(kind) { Text(note).font(.system(size: 11)).foregroundStyle(DS.fg2) }
                }
            }
            .disabled(settings.offlineOnly).opacity(settings.offlineOnly ? 0.6 : 1)
        }
        .onAppear { reveal(); if open == nil, settings.engine.isOwnKey, !settings.hasKey(settings.engine) { open = settings.engine } }
        .onChange(of: navigation.keyToAdd) { reveal() }
        // Any other choice made meanwhile is newer than the wait for a key.
        .onChange(of: settings.engine) { wanted = nil }
    }

    static func abilities(_ kind: EngineKind) -> String {
        let can = Feature.allCases.filter { $0.providers.contains(kind) }.map { L($0.name) }
        return ([L("Dictation")] + can).joined(separator: ", ")
    }

    private func reveal() {
        guard let kind = navigation.keyToAdd else { return }
        open = kind
        wanted = navigation.useAddedKey ? kind : nil
        navigation.keyToAdd = nil
    }
    private func pick(_ kind: EngineKind) {
        if settings.hasKey(kind) { wanted = nil; settings.engine = kind } else { wanted = kind; open = kind }
    }
}
