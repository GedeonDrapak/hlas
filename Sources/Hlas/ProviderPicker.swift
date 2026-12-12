import SwiftUI

extension EngineKind {
    var isOwnKey: Bool { self != .local && self != .hlasCloud }
    static let ownKeyProviders: [EngineKind] = [.gemini, .groq, .openai, .soniox, .fish]
    var modelName: String {
        switch self {
        case .gemini: return "Gemini Transcribe 1"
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

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Use your own API key", systemImage: "key")
                .font(DS.text(14, weight: .bold)).foregroundStyle(DS.fg)
            HStack(spacing: 5) {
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
