import SwiftUI

/// The first take uses the same recorder, permissions and retry path as
/// subsequent dictations. Browsing options never opens a microphone or trial.
struct Welcome: View {
    @ObservedObject var model: Dictation
    let engine: PhoneEngine
    let display: String
    let configure: (PhoneEngine) -> Void
    let finish: () -> Void
    let keyboard: () -> Void

    @State private var page = 0
    @State private var showLanguages = false
    @AppStorage("mode") private var saved = "local"
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var type
    @AccessibilityFocusState private var titleFocused: Bool
    private var transition: AnyTransition {
        reduced ? .opacity : .modifier(active: IntroBlur(radius: 9), identity: IntroBlur(radius: 0)).combined(with: .opacity)
    }

    var body: some View {
        GeometryReader { area in
            let compact = area.size.height < 680
            VStack(spacing: 0) {
                HStack {
                    if page > 0 {
                        Button { changePage(page - 1) } label: {
                            Image(systemName: "chevron.left").frame(width: 44, height: 44)
                        }.modifier(Frost(radius: 22)).accessibilityLabel("Zpět")
                    } else {
                        HlasMark().fill(Palette.green).frame(width: 16, height: 22)
                        Text("HLAS").font(.custom("Konect-Regular", size: 20)).tracking(4)
                    }
                    Spacer()
                    Button("Přeskočit", action: finish)
                        .foregroundStyle(Palette.secondary).font(.subheadline).frame(minHeight: 44)
                }.padding(.top, 6)
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Spacer(minLength: 8)
                        switch page {
                        case 0:
                            VoiceRibbon().frame(height: compact ? 155 : 244).padding(.horizontal, -24)
                            heading("Mluv.", "Hlas píše.")
                            subtitle("Nadiktuj zprávu nebo poznámku přímo tam, kde píšeš.")
                        case 1:
                            heading("Jak chceš", "diktovat?")
                            VStack(spacing: 10) {
                                option(.local, "iphone", "Na iPhonu", "Zdarma a offline v podporovaných jazycích.")
                                option(engine.ownKey ? engine : .gemini, "key", "Vlastní API klíč",
                                       "Gemini, Groq, OpenAI a další. Hlas zdarma, API může být placené.")
                                option(.cloud, "cloud", "Hlas Cloud", "5 dní bez karty, až 30 minut denně.")
                            }
                        case 2:
                            SignalGlobe(recording: false, level: { 0 })
                                .frame(height: compact ? 120 : 180).frame(maxWidth: .infinity)
                                .accessibilityHidden(true)
                            heading(engine == .local ? "Jakým jazykem" : "Jakými jazyky", "mluvíš?")
                            subtitle(engine == .local ? "Pro offline přepis vyber jeden jazyk." : "Vyber jeden nebo víc jazyků. Při více jazycích Hlas rozpozná, kterým mluvíš.")
                            Button { showLanguages = true } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "globe").foregroundStyle(Palette.green).font(.title2)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(engine == .local ? "Jazyk diktátu" : "Preferované jazyky")
                                            .font(.footnote).foregroundStyle(Palette.secondary)
                                        Text(engine == .local ? localName : display).font(.headline)
                                    }
                                    Spacer()
                                    Image(systemName: engine == .local ? "chevron.right" : "plus.circle.fill").foregroundStyle(Palette.green)
                                }.padding(18).modifier(Frost(radius: 22))
                            }.buttonStyle(.plain).accessibilityLabel("Vybrat jazyky")
                        default:
                            sample
                            heading("Zkus první", "diktát.")
                            subtitle("Povol mikrofon" + (engine == .local ? " a rozpoznávání řeči" : "") + ". Řekni větu a klepni na stop. Přepis uvidíš jen tady.")
                            if engine != .local { subtitle(engine.details) }
                            if !model.note.isEmpty { Text(model.note).font(.subheadline) }
                            if model.needsPermissions {
                                Button("Otevřít nastavení iPhonu") { openSystemSettings() }.frame(minHeight: 44)
                            }
                        }
                        Spacer(minLength: 6)
                    }.frame(maxWidth: .infinity, minHeight: max(0, area.size.height - 230), alignment: .leading)
                    .padding(.horizontal, 24)
                }
                .padding(.horizontal, -24)
                .scrollBounceBehavior(.basedOnSize)
                .id(page).transition(transition)
                HStack(spacing: 6) {
                    ForEach(0..<4) { i in
                        Capsule().fill(i == page ? Palette.green : Palette.text.opacity(0.28))
                            .frame(width: i == page ? 32 : 6, height: 6)
                    }
                    Spacer()
                    Text("0\(page + 1)  /  04").font(.system(.caption, design: .monospaced)).foregroundStyle(Palette.secondary)
                }.padding(.vertical, 16).accessibilityElement(children: .ignore).accessibilityLabel("Krok \(page + 1) ze 4")
                Button {
                    if page < 3 { changePage(page + 1) }
                    else {
                        Task {
                            await model.start()
                            if model.recording || model.hasPending { finish() }
                        }
                    }
                } label: {
                    if model.busy { ProgressView().tint(Palette.ink) }
                    else {
                        Label(["Začít", "Pokračovat", engine == .local ? "Potvrdit jazyk" : "Potvrdit jazyky", "Zkusit první diktát"][page],
                              systemImage: page == 3 ? "mic.fill" : "arrow.right")
                    }
                }.buttonStyle(PrimaryButton())
                if page == 0 || page == 3 {
                    Button("Nastavit klávesnici", action: keyboard).font(.subheadline.weight(.medium)).frame(minHeight: 48)
                } else {
                    Text(engine.name + "  ·  " + display).font(.footnote).foregroundStyle(Palette.secondary).frame(minHeight: 48)
                }
            }.frame(maxWidth: 520).padding(.horizontal, 24).frame(maxWidth: .infinity)
        }
        .background(Aurora(active: page == 0 || page == 2).ignoresSafeArea())
        .disabled(model.busy)
        .navigationDestination(isPresented: $showLanguages) { SpeechLanguages(local: engine == .local) }
    }

    @AppStorage("lang") private var language = "cs-CZ"
    private var localName: String {
        Locale(identifier: "cs").localizedString(forLanguageCode: String(language.prefix(2)))?.capitalized ?? display
    }

    private func changePage(_ next: Int) {
        withAnimation(reduced ? nil : .smooth(duration: 0.38)) { page = next }
        titleFocused = true
    }

    private func heading(_ first: String, _ second: String) -> some View {
        VStack(alignment: .leading, spacing: -2) {
            Text(first)
            Text(second).foregroundStyle(Palette.green)
        }.font(.custom("Satoshi-Bold", size: page == 0 ? 52 : 40, relativeTo: .largeTitle))
            .minimumScaleFactor(0.8).accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader).accessibilityFocused($titleFocused)
    }

    private func subtitle(_ text: String) -> some View {
        Text(text).lineSpacing(3).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private var sample: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("UKÁZKA", systemImage: "waveform").tracking(2).foregroundStyle(Palette.green)
                Spacer()
                Text(engine.name + " · " + display)
            }.font(.caption.weight(.medium))
            Text("Zítra v deset se potkáme u kávy.").font(.title3.weight(.medium))
        }.padding(20).modifier(Frost(radius: 24))
            .background { RoundedRectangle(cornerRadius: 24).fill(Palette.green.opacity(0.13)).rotationEffect(.degrees(-6)).offset(y: -9) }
            .padding(.horizontal, 6).padding(.vertical, 32)
    }

    private func option(_ mode: PhoneEngine, _ icon: String, _ title: String, _ subtitle: String) -> some View {
        let active = mode == engine
        return Button { if mode == .local { saved = mode.rawValue } else { configure(mode) } } label: {
            HStack(spacing: 12) {
                if !type.isAccessibilitySize {
                    Image(systemName: icon).foregroundStyle(active ? Palette.green : Palette.secondary).frame(width: 22)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(subtitle).font(.subheadline).foregroundStyle(Palette.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: active ? "checkmark.circle.fill" : "chevron.right")
                    .font(active ? .body : .footnote).foregroundStyle(active ? Palette.green : Palette.secondary)
            }
            .multilineTextAlignment(.leading).padding(15)
            .background(active ? Palette.green.opacity(0.08) : Palette.panel, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Palette.green.opacity(active ? 0.65 : 0)))
        }.buttonStyle(.plain).accessibilityLabel(title).accessibilityHint(mode == .local ? subtitle : subtitle + " Otevře nastavení.")
            .accessibilityAddTraits(active ? .isSelected : [])
    }

}

/// Keep motion confined to the welcome canvas.
private struct VoiceRibbon: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var start = Date()
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack {
            EllipticalGradient(colors: [Palette.green.opacity(0.16), Palette.green.opacity(0)],
                               center: .center, startRadiusFraction: 0.02, endRadiusFraction: 0.50)
            TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduced || phase != .active || ProcessInfo.processInfo.isLowPowerModeEnabled)) { time in
                let elapsed = max(0, time.date.timeIntervalSince(start))
                let t = reduced || ProcessInfo.processInfo.isLowPowerModeEnabled ? 2.4 : elapsed
                Canvas { context, size in
                    context.translateBy(x: size.width/2, y: size.height/2)
                    let scale = min(1.4, size.width / 318)
                    context.scaleBy(x: scale, y: scale)
                    let ease = 1 - pow(1 - min(t/2.4, 1), 3)
                    Ribbon(time: ease * 2.8 + max(0, t - 2.4) * 0.42, level: 0.72, spread: ease).draw(&context)
                }
            }
            HlasMark().fill(Palette.green).frame(width: 52, height: 72)
        }
        .accessibilityHidden(true)
    }
}

private struct IntroBlur: ViewModifier {
    let radius: Double
    func body(content: Content) -> some View { content.blur(radius: radius).offset(y: radius * 1.2) }
}
