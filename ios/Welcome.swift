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

    @State private var choosing = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var type
    @AccessibilityFocusState private var titleFocused: Bool
    private var transition: AnyTransition {
        reduced ? .opacity : .modifier(active: IntroBlur(radius: 9), identity: IntroBlur(radius: 0)).combined(with: .opacity)
    }

    var body: some View {
        GeometryReader { area in
            let compact = area.size.height < 680
            ScrollView {
                VStack(spacing: 0) {
                    HStack {
                        if choosing {
                            Button { changePage(false) } label: {
                                Image(systemName: "chevron.left").frame(width: 44, height: 44)
                            }.accessibilityLabel("Zpět")
                        } else {
                            HlasMark().fill(Palette.green).frame(width: 16, height: 22)
                            Text("HLAS").font(.custom("Satoshi-Bold", size: 19)).tracking(4)
                        }
                        Spacer()
                        Button("Přeskočit", action: finish)
                            .foregroundStyle(Palette.secondary).font(.subheadline).frame(minHeight: 44)
                    }
                    Spacer(minLength: compact ? 8 : 20)
                    if choosing {
                        options.transition(transition)
                    } else {
                        intro(compact).transition(transition)
                    }
                    Spacer(minLength: compact ? 16 : 32)
                    controls
                }
                .frame(maxWidth: 480)
                .padding(.horizontal, 24).padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: area.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background {
            Palette.ink.ignoresSafeArea()
            Aurora(active: false).ignoresSafeArea().opacity(choosing ? 0.33 : 0.96)
        }
        .disabled(model.busy)
    }

    private func changePage(_ next: Bool) {
        withAnimation(reduced ? nil : .smooth(duration: 0.36)) { choosing = next }
        titleFocused = true
    }

    private func intro(_ compact: Bool) -> some View {
        VStack(spacing: compact ? 12 : 22) {
            VoiceRibbon().frame(height: compact ? 154 : 232).padding(.horizontal, -24)
            VStack(spacing: 0) {
                Text("Mluv.")
                Text("Hlas píše.").foregroundStyle(Palette.green)
            }
            .font(.custom("Satoshi-Bold", size: compact ? 46 : 54, relativeTo: .largeTitle))
            .multilineTextAlignment(.center)
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
            .accessibilityFocused($titleFocused)
            Text("Nadiktuj zprávu nebo poznámku přímo tam, kde píšeš.")
                .multilineTextAlignment(.center).lineSpacing(3)
                .foregroundStyle(Palette.secondary).frame(maxWidth: 316)
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Jak chceš diktovat?")
                .font(.custom("Satoshi-Bold", size: 33, relativeTo: .largeTitle))
                .accessibilityAddTraits(.isHeader).accessibilityFocused($titleFocused)
            Text("Režim i jazyky můžeš kdykoli změnit.").foregroundStyle(Palette.secondary)
            VStack(spacing: 10) {
                option(.local, "iphone", "Na iPhonu", "Zdarma a offline, pokud máš v telefonu podporovaný jazyk.")
                option(engine.ownKey ? engine : .gemini, "key", "Vlastní API klíč",
                       "Gemini, Groq, OpenAI a další. Hlas je zdarma, API může být placené.")
                option(.cloud, "cloud", "Hlas Cloud", "5 dní bez karty, až 30 minut denně. Zkoušku spustíš až v nastavení.")
            }
            if model.note.isEmpty {
                Label(engine == .local ? "O přístup k mikrofonu a rozpoznávání řeči si Hlas řekne při prvním diktátu." : engine.details,
                      systemImage: engine == .local ? "lock" : "info.circle")
                    .font(.footnote).foregroundStyle(Palette.secondary)
            } else {
                Text(model.note).font(.subheadline)
                if model.needsPermissions {
                    Button("Otevřít nastavení iPhonu") { openSystemSettings() }.frame(minHeight: 44)
                }
            }
        }
    }

    private func option(_ mode: PhoneEngine, _ icon: String, _ title: String, _ subtitle: String) -> some View {
        let active = mode == engine
        return Button { configure(mode) } label: {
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
        }.buttonStyle(.plain).accessibilityLabel(title).accessibilityHint(subtitle + " Otevře nastavení.")
            .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var controls: some View {
        VStack(spacing: 7) {
            Button {
                if choosing {
                    Task {
                        await model.start()
                        if model.recording || model.hasPending { finish() }
                    }
                } else { changePage(true) }
            } label: {
                if model.busy {
                    ProgressView().tint(Palette.ink)
                } else {
                    Label(choosing ? "Zkusit první diktát" : "Začít", systemImage: choosing ? "mic.fill" : "arrow.right")
                        .padding(.vertical, 8)
                }
            }.buttonStyle(PrimaryButton())
            if choosing {
                Button(engine.name + " · " + display) { configure(engine) }
                    .font(.subheadline.weight(.medium)).frame(minHeight: 44)
            } else {
                Button("Nastavit klávesnici", action: keyboard).font(.subheadline.weight(.medium)).frame(minHeight: 44)
            }
        }
    }
}

/// One short entrance made from native shapes. Only this small canvas
/// animates, then the timeline stops. No video, assets or perpetual timer.
private struct VoiceRibbon: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var start = Date()
    @State private var finished = false

    var body: some View {
        ZStack {
            EllipticalGradient(colors: [Palette.green.opacity(0.16), Palette.green.opacity(0)],
                               center: .center, startRadiusFraction: 0.02, endRadiusFraction: 0.50)
            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduced || finished)) { time in
                let t = reduced || finished ? 2.4 : min(2.4, max(0, time.date.timeIntervalSince(start)))
                Canvas { context, size in
                    context.translateBy(x: size.width/2, y: size.height/2)
                    let scale = min(1.4, size.width / 318)
                    context.scaleBy(x: scale, y: scale)
                    let ease = 1 - pow(1 - t/2.4, 3)
                    Ribbon(time: ease * 2.8, level: 0.72, spread: ease).draw(&context)
                }
                .mask(LinearGradient(stops: [
                    .init(color: .primary, location: 0.30),
                    .init(color: .clear, location: 0.42),
                    .init(color: .clear, location: 0.58),
                    .init(color: .primary, location: 0.70)
                ], startPoint: .leading, endPoint: .trailing))
            }
            HlasMark().fill(Palette.green).frame(width: 52, height: 72)
        }
        .task {
            guard !reduced else { return }
            start = Date()
            do { try await Task.sleep(for: .milliseconds(2400)) } catch { return }
            finished = true
        }
        .accessibilityHidden(true)
    }
}

private struct IntroBlur: ViewModifier {
    let radius: Double
    func body(content: Content) -> some View { content.blur(radius: radius).offset(y: radius * 1.2) }
}
