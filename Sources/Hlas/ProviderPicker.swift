import SwiftUI

extension EngineKind {
    var isOwnKey: Bool { self != .local && self != .hlasCloud }
    static let ownKeyProviders: [EngineKind] = [.gemini, .elevenlabs, .groq, .openai, .soniox, .fish]
    var modelName: String {
        switch self {
        case .gemini: return "Gemini Transcribe 1"
        case .elevenlabs: return "Scribe v3 + Scribe v3 Live"
        case .groq: return "Whisper Large v3 Turbo"
        case .openai: return "gpt-transcribe"
        case .soniox: return "stt-async-v5"
        case .fish: return "transcribe-1-pro"
        case .local: return "Whisper Large v3 Turbo"
        case .hlasCloud: return "Gemini Transcribe 1"
        }
    }
}

/// Every included provider is reachable in one click, even from the Cloud tab.
struct ProviderPicker: View {
    @ObservedObject var settings: Settings
    var choose: (EngineKind) -> Void

    /// Said next to the key field, before any audio leaves the Mac.
    static func note(_ kind: EngineKind) -> LocalizedStringKey? {
        switch kind {
        case .gemini: "Google may use audio from free-tier API keys to improve its products."
        case .elevenlabs: "One key for dictation and meetings, with up to 32 speakers. ElevenLabs may use audio to improve its models unless you turn that off in your account."
        default: nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Use your own API key", systemImage: "key")
                .font(DS.text(14, weight: .bold)).foregroundStyle(DS.fg)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 3), spacing: 5) {
                ForEach(EngineKind.ownKeyProviders, id: \.self) { kind in
                    let selected = settings.engine == kind
                    Button { choose(kind) } label: {
                        Text(kind.shortName)
                            .font(DS.text(13, weight: .bold))
                            .lineLimit(1).minimumScaleFactor(0.9)
                            .foregroundStyle(selected ? Color(hex: 0x101411) : DS.fg)
                            .frame(maxWidth: .infinity, minHeight: 31)
                            .background(selected ? DS.brand : Color(hex: 0x303335), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(DS.border))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(kind.modelName)
                    .accessibilityLabel("Use my \(kind.shortName) API key")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            Text("No Hlas subscription. Your API provider may charge for usage.")
                .font(.system(size: 11)).foregroundStyle(DS.fg2)
        }
        .disabled(settings.offlineOnly)
        .opacity(settings.offlineOnly ? 0.6 : 1)
    }
}
