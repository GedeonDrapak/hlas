import AVFoundation
import HlasCore
import SwiftUI

@main struct HlasPhone: App {
    #if DEBUG && targetEnvironment(simulator)
    init() {
        if ProcessInfo.processInfo.arguments.contains("-HlasResetIntro") {
            UserDefaults.standard.removeObject(forKey: "introComplete")
        }
    }
    #endif

    var body: some Scene { WindowGroup { PhoneView() } }
}

enum Palette {
    static let green = Color(hue: 153 / 360, saturation: 1, brightness: 0.90)
    static let ink = Color(red: 0.065, green: 0.074, blue: 0.081)
    static let panel = Color(red: 0.115, green: 0.128, blue: 0.139)
    static let secondary = Color(white: 0.71)
    static let text = Color(white: 0.96)
}

struct PhoneView: View {
    @StateObject private var model = Dictation()
    @ObservedObject private var shortcut = ShortcutRequest.shared
    @Environment(\.scenePhase) private var phase
    @AppStorage("mode") private var savedMode = "local"
    @AppStorage("lang") private var language = "cs-CZ"
    @AppStorage("preferredSpeech") private var preferredSpeech = ""
    @AppStorage("introComplete") private var introComplete = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var draft = PhoneEngine.local
    #if DEBUG && targetEnvironment(simulator)
    @State private var hub = UserDefaults.standard.integer(forKey: "HlasBackdrop") > 0
    #else
    @State private var hub = false
    #endif
    @State private var keyboardHelp = false
    @State private var editor = false
    @State private var recordings = false
    @State private var room = MeetingPage.recordings
    @StateObject private var notes = AudioNotes()
    @StateObject private var book = MeetingBook()
    private var engine: PhoneEngine { PhoneEngine(rawValue: savedMode) ?? .local }
    private var display: String {
        if engine == .local { return language.prefix(2).uppercased() }
        let choices = preferredSpeech.split(separator: ",").map(String.init)
        return PreferredLanguages(choices.isEmpty ? [language, language == "en-US" ? "cs-CZ" : "en-US"] : choices).summary
    }

    var body: some View {
        NavigationStack {
            Group {
                if introComplete {
                    home
                } else {
                    Welcome(model: model, engine: engine, display: display, configure: settings,
                            finish: { introComplete = true }, keyboard: { keyboardHelp = true })
                }
            }
            .animation(reduced ? nil : .smooth(duration: 0.32), value: introComplete)
            .background(Palette.ink.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $hub) {
                SettingsHome(engine: engine, display: display, model: model) {
                    hub = false
                    introComplete = false
                }
            }
            .navigationDestination(isPresented: $model.openSettings) {
                PhoneSettings(draft: draft)
            }
            .onChange(of: model.keyboardActive) { if model.keyboardActive { introComplete = true } }
            .navigationDestination(isPresented: $keyboardHelp) {
                KeyboardSetup(model: model)
            }
            .navigationDestination(isPresented: $recordings) {
                RecordingsView(model: notes, book: book, page: room)
            }
            .navigationDestination(isPresented: $editor) {
                editorView
            }
        }
        .tint(Palette.green)
        .foregroundStyle(Palette.text)
        .preferredColorScheme(.dark)
        .onOpenURL { url in
            guard url.scheme == "hlasphone", !model.recording, !model.busy else { return }
            if url.host == "keyboard", !recordings { keyboardHelp = true; return }
            guard !model.keyboardActive, !recordings else { return }
            if let page = MeetingPage(rawValue: url.host ?? "") {
                editor = false
                keyboardHelp = false
                model.openSettings = false
                room = page
                recordings = true
            }
        }
        .onAppear { handleShortcut() }
        .onChange(of: shortcut.pending) { handleShortcut() }
        .onChange(of: phase) {
            if phase == .active { handleShortcut() }
            if phase == .background && !model.keyboardActive { model.stop(keepForReview: true) }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { event in
            if (event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue {
                model.interrupt()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification)) { _ in
            model.interrupt()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            model.interrupt()
        }
    }

    private var home: some View {
        GeometryReader { area in
            ScrollView {
                VStack(spacing: 0) {
                    header
                    Spacer(minLength: 20)
                    center
                        .transition(reduced ? .opacity : .focus)
                        .animation(reduced ? nil : .smooth(duration: 0.24), value: model.recording)
                        .animation(reduced ? nil : .smooth(duration: 0.24), value: model.text.isEmpty)
                    if !model.recording && !model.keyboardActive && !model.busy && !model.hasPending {
                        Button { settings(engine) } label: {
                            HStack(spacing: 8) {
                                Circle().fill(Palette.green).frame(width: 6, height: 6)
                                Text(engine.name.uppercased() + "  /  " + display)
                                Image(systemName: "chevron.down")
                            }.font(.system(size: 12, weight: .medium, design: .monospaced))
                                .foregroundStyle(Palette.secondary).frame(minHeight: 44)
                        }
                    }
                    Spacer(minLength: 12)
                    actions.transition(reduced ? .opacity : .focus)
                    footer.transition(reduced ? .opacity : .focus)
                }
                .frame(maxWidth: 560)
                .padding(.horizontal, 22)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, minHeight: area.size.height)
                .animation(reduced ? nil : .smooth(duration: 0.5), value: model.recording)
                .animation(reduced ? nil : .smooth(duration: 0.4), value: model.text.isEmpty)
                .animation(reduced ? nil : .smooth(duration: 0.35), value: model.busy)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Aurora(active: model.recording || model.busy).ignoresSafeArea())
    }

    private var editorView: some View {
        VStack(spacing: 10) {
            Text("Sem můžeš zkusit vložit diktát z klávesnice Hlas.")
                .font(.subheadline).foregroundStyle(.secondary)
            TestField()
        }.padding().background(Palette.ink.ignoresSafeArea()).navigationTitle("Vyzkoušet klávesnici").navigationBarTitleDisplayMode(.inline)
    }

    private func handleShortcut() {
        guard !recordings, phase == .active, let date = shortcut.pending else { return }
        shortcut.pending = nil
        guard !model.recording, !model.busy, -date.timeIntervalSinceNow < 12 else { return }
        model.openSettings = false
        editor = false
        keyboardHelp = true
    }

    private func settings(_ mode: PhoneEngine) {
        draft = mode
        model.openSettings = true
    }

    private var header: some View {
        HStack(spacing: 10) {
            HlasMark().fill(Palette.green).frame(width: 19, height: 25)
            Text("HLAS").font(.custom("Konect-Regular", size: 22, relativeTo: .title3)).tracking(4)
            Spacer()
            Button { room = .recordings; recordings = true } label: {
                Image(systemName: "waveform.badge.plus").frame(width: 44, height: 44)
            }.modifier(Frost(radius: 22)).accessibilityLabel("Diktafon").disabled(model.busy || model.recording || model.keyboardActive)
            Button { hub = true } label: {
                Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44)
            }.modifier(Frost(radius: 22)).accessibilityLabel("Nastavení").disabled(model.busy || model.recording || model.keyboardActive)
        }
        .font(.title3).dynamicTypeSize(...DynamicTypeSize.xxLarge).padding(.top, 8)
    }

    @ViewBuilder private var center: some View {
        if model.recording || model.busy || (!model.keyboardActive && !model.hasPending && model.text.isEmpty) {
            Button {
                if model.recording { model.stop() }
                else { draft = engine; Task { await model.start() } }
            } label: {
                VStack(spacing: 8) {
                    SignalGlobe(recording: model.recording, level: { model.level })
                    Group {
                        if model.busy || model.recording {
                            Text(model.recording ? "Poslouchám" : model.hasPending ? model.note : "Připravuju mikrofon…")
                        } else {
                            Label("Diktovat", systemImage: "mic.fill")
                        }
                    }.font(.custom("Satoshi-Bold", size: 26, relativeTo: .title2))
                        .id(model.recording ? "live" : model.busy ? "processing" : "ready")
                        .transition(reduced ? .opacity : .focus)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(model.recording ? "Ukončit nahrávání" : model.busy ? "Připravuju" : "Diktovat")
            .disabled(model.busy)
            if let time = model.startedAt {
                Text(time, style: .timer).font(.system(size: 32, weight: .light, design: .rounded)).monospacedDigit()
                    .foregroundStyle(Palette.green).frame(height: 44)
                if !model.preview.isEmpty {
                    Text(String(model.preview.suffix(140))).lineLimit(3).truncationMode(.head)
                        .multilineTextAlignment(.center).font(.body)
                }
                Text("Diktát do 1 minuty · Delší záznam najdeš ve Schůzkách").font(.footnote).foregroundStyle(Palette.secondary)
            }
        } else if model.hasPending {
            VStack(spacing: 14) {
                Image(systemName: "waveform.badge.exclamationmark").font(.largeTitle).foregroundStyle(Palette.green)
                Text("Diktát máš pořád tady").font(.title2.bold())
                Text("Od zastavení máš pět minut na další pokus.").foregroundStyle(Palette.secondary)
            }.multilineTextAlignment(.center)
        } else if !model.text.isEmpty {
            VStack(alignment: .leading, spacing: 16) {
                Text("Přepis").font(.subheadline.weight(.medium)).foregroundStyle(Palette.green)
                if !model.original.isEmpty {
                    Button("Prohodit s původním přepisem") {
                        let previous = model.text
                        model.text = model.original
                        model.original = previous
                    }.font(.footnote)
                }
                Text(model.text).font(.custom("Satoshi-Regular", size: 22, relativeTo: .title3))
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 14) {
                    Button {
                        UIPasteboard.general.setItems([["public.utf8-plain-text": model.text]],
                            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)])
                        model.note = "Zkopírováno."
                    } label: { Label("Kopírovat", systemImage: "doc.on.doc").frame(minHeight: 44) }
                    Spacer()
                    ShareLink(item: model.text) {
                        Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)
                    }.accessibilityLabel("Sdílet")
                    Button { model.deleteText() } label: {
                        Image(systemName: "trash").frame(width: 44, height: 44)
                    }.accessibilityLabel("Smazat")
                }
            }.padding(20).modifier(Frost(radius: 24))
        } else {
            VStack(spacing: 14) {
                Image(systemName: "keyboard.fill").font(.largeTitle).foregroundStyle(Palette.green)
                Text("Klávesnice je připravená").font(.title2.bold())
                Text("V jiné aplikaci přepni přes glóbus na Hlas a klepni na mikrofon.")
            }.multilineTextAlignment(.center)
        }
    }

    @ViewBuilder private var actions: some View {
        if !model.note.isEmpty && !model.busy {
            Text(model.note).font(.subheadline).multilineTextAlignment(.center)
                .foregroundStyle(Palette.secondary).padding(.bottom, 10)
        }
        if model.needsPermissions {
            Button("Otevřít nastavení iPhonu") { openSystemSettings() }.frame(minHeight: 44)
        }
        if model.hasPending {
            if !model.busy {
                Button("Přepsat znovu") { model.transcribe(retryWithCurrentSettings: true) }
                    .buttonStyle(PrimaryButton())
            }
            Button("Zahodit diktát", role: .destructive) { model.discard() }.frame(minHeight: 44)
        } else if model.recording {
            Button { model.stop() } label: {
                Image(systemName: "stop.fill").font(.title2).foregroundStyle(Palette.ink)
                    .frame(width: 68, height: 68).background(Palette.green, in: Circle())
                    .shadow(color: Palette.green.opacity(0.26), radius: 16)
                    .padding(9).overlay(Circle().stroke(Palette.green.opacity(0.28)))
            }.accessibilityLabel("Zastavit")
            Button("Zahodit diktát") { model.discard() }.frame(minHeight: 48).foregroundStyle(Palette.secondary)
        } else if !model.keyboardActive && !model.busy && !model.text.isEmpty {
            Button { draft = engine; Task { await model.start() } } label: {
                Label("Diktovat", systemImage: "mic.fill").frame(minHeight: 46)
            }
        }
    }

    @ViewBuilder private var footer: some View {
        if let until = model.keyboardUntil {
            VStack(spacing: 6) {
                HStack {
                    Label("Mikrofon je aktivní", systemImage: "mic.fill")
                    Spacer()
                    Text(timerInterval: Date.distantPast...until, countsDown: true).monospacedDigit()
                        .multilineTextAlignment(.trailing).frame(width: 74)
                }.font(.subheadline)
                HStack {
                    Button("Vyzkoušet tady") { editor = true }.disabled(model.recording || model.busy)
                    Spacer()
                    Button("Vypnout") { model.endKeyboard() }
                }.frame(minHeight: 44)
            }.padding(.horizontal, 16).padding(.vertical, 10).background(Palette.panel, in: RoundedRectangle(cornerRadius: 20))
        } else if !model.recording && !model.hasPending && !model.busy {
            VStack(spacing: 16) {
                VStack(spacing: 0) {
                    if model.text.isEmpty {
                        WeeklyPulse { room = .stats; recordings = true }
                    }
                    HStack(spacing: 0) {
                        shortcut("Schůzky", icon: "waveform") { room = .recordings; recordings = true }
                        shortcut("Klávesnice", icon: "keyboard") { keyboardHelp = true }.accessibilityLabel("Klávesnice Hlas")
                        shortcut("Přehled", icon: "chart.bar") { room = .stats; recordings = true }
                    }.padding(.vertical, 17)
                }
                .modifier(Frost(radius: 29))
                if engine == .local {
                    HStack {
                        Button("Vlastní API klíč") { settings(.gemini) }
                        Spacer()
                        Button("Hlas Cloud") { settings(.cloud) }
                    }.font(.subheadline.weight(.medium)).frame(minHeight: 44).padding(.horizontal, 12)
                }
            }
        }
    }

    private func shortcut(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 9) {
                Image(systemName: icon).font(.system(size: 21, weight: .regular)).foregroundStyle(Palette.green)
                Text(title).font(.subheadline)
            }.frame(maxWidth: .infinity).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

}

struct PrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).frame(maxWidth: .infinity, minHeight: 52)
            .foregroundStyle(Palette.ink).background(Palette.green, in: Capsule())
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.77 : 1)
    }
}

private struct TestField: View {
    @State private var draft = ""
    @FocusState private var focused: Bool
    var body: some View {
        TextEditor(text: $draft).scrollContentBackground(.hidden).padding(10)
            .background(Palette.panel, in: RoundedRectangle(cornerRadius: 18))
            .accessibilityIdentifier("KeyboardTestField").focused($focused)
            .onAppear { focused = true }
    }
}

func openSystemSettings() {
    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
    UIApplication.shared.open(url)
}

private struct KeyboardSetup: View {
    @ObservedObject var model: Dictation
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var page = UserDefaults.standard.bool(forKey: "keyboardUsed") ? 2 : 0
    @State private var showTest = false
    @State private var priorInsertion = 0

    var body: some View {
        VStack(spacing: 0) {
            if showTest && model.keyboardActive {
                test
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        HStack(spacing: 6) {
                            ForEach(0..<3) { i in
                                Capsule().fill(page >= i ? Palette.green : Palette.text.opacity(0.18)).frame(height: 4)
                            }
                        }.accessibilityElement(children: .ignore).accessibilityLabel("Krok \(page + 1) ze 3")
                        Image(systemName: ["keyboard", "lock.open", "mic.fill"][page])
                            .font(.system(size: 32, weight: .medium)).foregroundStyle(Palette.green)
                            .frame(width: 72, height: 72).modifier(Frost(radius: 24))
                        VStack(alignment: .leading, spacing: 8) {
                            Text(["Přidej Hlas", "Povol plný přístup", "Zkus diktovat"][page])
                                .font(.custom("Satoshi-Bold", size: 33, relativeTo: .largeTitle))
                                .accessibilityAddTraits(.isHeader)
                            Text([
                                "V nastavení iPhonu otevři Obecné → Klávesnice → Klávesnice.",
                                "V seznamu klávesnic klepni na Hlas a zapni Povolit plný přístup.",
                                "Mikrofon zůstane aktivní i v jiných aplikacích. Za 5 minut se sám vypne."
                            ][page]).foregroundStyle(Palette.secondary).lineSpacing(3)
                        }
                        VStack(spacing: 0) {
                            switch page {
                            case 0:
                                instruction("plus.circle", "Přidat novou klávesnici")
                                instruction("keyboard", "Hlas", "Klávesnice třetích stran")
                            case 1:
                                instruction("keyboard", "Hlas")
                                instruction("switch.2", "Povolit plný přístup")
                            default:
                                instruction("globe", "Podrž glóbus", "V nabídce vyber Hlas.")
                                instruction("mic.fill", "Klepni na Diktovat", "Řekni větu a klepni na Zastavit.")
                            }
                        }.padding(.vertical, 8).modifier(Frost(radius: 24)).accessibilityHint("Ukázka postupu")
                        Text([
                            "Hlas najdeš mezi klávesnicemi třetích stran. Pokud už je v seznamu, pokračuj dál.",
                            "Plný přístup propojí klávesnici s aplikací. Hlas nikam neposílá znaky, které píšeš. Bez plného přístupu můžeš dál psát ručně.",
                            "Můžeš diktovat opakovaně, vždy až minutu. Mezi diktáty Hlas zvuk zahazuje."
                        ][page]).font(.subheadline).foregroundStyle(Palette.secondary)
                        if page == 2 {
                            Label(PhonePreferences().display, systemImage: "waveform").font(.subheadline)
                            if PhonePreferences().mode != .local {
                                Text(PhonePreferences().mode.details).font(.footnote).foregroundStyle(Palette.secondary)
                            }
                            if !model.note.isEmpty { Text(model.note).font(.subheadline) }
                            if model.needsPermissions { Button("Otevřít nastavení iPhonu") { openSystemSettings() } }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 18)
                }.scrollBounceBehavior(.basedOnSize).id(page).transition(reduced ? .opacity : .focus)
                VStack(spacing: 0) {
                    if page < 2 {
                        Button { openSystemSettings() } label: {
                            Label("Otevřít nastavení iPhonu", systemImage: "arrow.up.right.square")
                        }.buttonStyle(PrimaryButton())
                        Button(page == 0 ? "Hlas už mám v seznamu" : "Pokračovat ke zkoušce") { move(page + 1) }
                            .frame(minHeight: 48)
                    } else {
                        Button(model.keyboardActive ? "Vypnout mikrofon" : "Zapnout mikrofon na 5 minut") {
                            if model.keyboardActive { model.endKeyboard(); dismiss(); return }
                            let quick = UserDefaults.standard.bool(forKey: "keyboardUsed")
                            priorInsertion = model.keyboardInsertions
                            showTest = !quick
                            Task {
                                await model.start(keyboardMode: true)
                                if quick && model.keyboardActive { dismiss() }
                            }
                        }.buttonStyle(PrimaryButton()).disabled(model.busy || model.recording || model.hasPending)
                        Button("Jak nastavit klávesnici") { move(0) }.frame(minHeight: 48)
                    }
                }.font(.subheadline.weight(.medium)).padding(.top, 12)
            }
        }
        .frame(maxWidth: 540).padding(.horizontal, 22)
        .background(Aurora(active: false).ignoresSafeArea())
        .navigationTitle("Klávesnice").navigationBarTitleDisplayMode(.inline)
        .disabled(model.busy && !model.keyboardActive)
        .navigationBarBackButtonHidden(page > 0 && !model.keyboardActive)
        .toolbar {
            if page > 0 && !model.keyboardActive {
                ToolbarItem(placement: .topBarLeading) {
                    Button { move(page - 1) } label: { Image(systemName: "chevron.left") }.accessibilityLabel("Zpět")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel("Zavřít")
                }
            }
        }
    }

    private func move(_ step: Int) {
        withAnimation(reduced ? nil : .smooth(duration: 0.32)) { page = step }
    }

    private func instruction(_ icon: String, _ title: String, _ detail: String? = nil) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).foregroundStyle(Palette.green).frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                if let detail { Text(detail).font(.footnote).foregroundStyle(Palette.secondary) }
            }
            Spacer()
        }.padding(.horizontal, 18).padding(.vertical, 13)
    }

    private var test: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let until = model.keyboardUntil {
                HStack {
                    Label("Mikrofon je aktivní", systemImage: "mic.fill")
                    Spacer()
                    Text(timerInterval: Date.distantPast...until, countsDown: true)
                        .monospacedDigit().frame(width: 64)
                }.font(.subheadline).foregroundStyle(Palette.green)
            }
            if model.keyboardInsertions > priorInsertion {
                Label("Diktát vložen", systemImage: "checkmark.circle.fill").font(.headline)
            } else {
                Text("Podrž glóbus, vyber Hlas a klepni na Diktovat. Pak řekni větu a klepni na Zastavit.").font(.subheadline)
            }
            TestField().frame(minHeight: 62)
            HStack {
                Button("Vypnout") { model.endKeyboard(); dismiss() }
                Spacer()
                Button("Nevidím Hlas") { model.endKeyboard(); showTest = false; move(0) }
                    .disabled(model.recording || model.busy || model.hasPending)
            }.font(.subheadline).frame(minHeight: 44)
        }.padding(.top, 14)
    }
}

private struct PhoneSettings: View {
    @State var draft: PhoneEngine
    @AppStorage("mode") private var saved = "local"
    @AppStorage("lang") private var language = "cs-CZ"
    @AppStorage("preferredSpeech") private var codes = ""
    @State private var key = ""
    @State private var message = ""
    @State private var trial = false
    @State private var keyExists = false
    @State private var own = PhoneEngine.gemini
    @Environment(\.dismiss) private var dismiss
    private var preferred: [String] {
        let values = codes.split(separator: ",").map(String.init)
        return values.isEmpty ? [language, language == "en-US" ? "cs-CZ" : "en-US"] : values
    }

    var body: some View {
        Form {
            Section {
                Picker("Přepis", selection: Binding(
                    get: { draft.ownKey ? 1 : draft == .cloud ? 2 : 0 },
                    set: { draft = $0 == 0 ? .local : $0 == 1 ? own : .cloud }
                )) {
                    Text("iPhone").tag(0)
                    Text("Vlastní klíč").tag(1)
                    Text("Cloud").tag(2)
                }.pickerStyle(.segmented).disabled(trial)
                if draft.ownKey {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 94), spacing: 8)], spacing: 8) {
                        ForEach(PhoneEngine.allCases.filter(\.ownKey)) { item in
                            Button { draft = item } label: {
                                VStack(spacing: 7) {
                                    Image(systemName: item == draft ? "checkmark.circle.fill" : icon(item))
                                    Text(item.name).font(.subheadline.weight(.medium))
                                }
                                .frame(maxWidth: .infinity, minHeight: 68)
                                .foregroundStyle(item == draft ? Palette.green : Palette.text)
                                .background(item == draft ? Palette.green.opacity(0.13) : Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 16))
                            }.buttonStyle(.plain).accessibilityAddTraits(item == draft ? .isSelected : [])
                        }
                    }
                    Text("Hlas je s vlastním klíčem zdarma. Poskytovatel může účtovat použití API.")
                        .font(.footnote).foregroundStyle(Palette.secondary)
                }
                Text(draft.details).font(.subheadline)
                if draft == .local {
                    NavigationLink {
                        SpeechLanguages(local: true)
                    } label: {
                        LabeledContent("Jazyk na zařízení", value: language.prefix(2).uppercased())
                    }
                    if saved != "local" { Button("Použít přepis na iPhonu") { saved = "local" } }
                } else {
                    credentials
                }
            } header: {
                Text("Přepis")
            } footer: {
                if let engine = PhoneEngine(rawValue: saved) {
                    Text("Aktivní režim · " + engine.name).accessibilityIdentifier("ActiveEngine")
                }
            }
            Section {
                if draft != .local {
                    NavigationLink {
                        SpeechLanguages(local: false)
                    } label: {
                        HStack {
                            Label("Preferované jazyky", systemImage: "globe")
                            Spacer()
                            Text(preferred.map { $0.prefix(2).uppercased() }.joined(separator: " + "))
                                .foregroundStyle(Palette.secondary).lineLimit(1)
                            Image(systemName: "plus.circle.fill").foregroundStyle(Palette.green)
                        }
                    }
                }
            }
            if saved == draft.rawValue {
                Button { dismiss() } label: {
                    Label("Hotovo", systemImage: "checkmark").frame(maxWidth: .infinity)
                }.buttonStyle(PrimaryButton()).listRowBackground(Color.clear)
            }
        }
        .scrollContentBackground(.hidden).background(Palette.ink.ignoresSafeArea())
        .navigationBarBackButtonHidden(trial)
        .navigationTitle("Způsob přepisu")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: draft) { if key.isEmpty && !keyExists { load() } }
        .onChange(of: draft) { _, value in
            if value == .local { saved = value.rawValue }
            load()
        }
    }

    private func icon(_ engine: PhoneEngine) -> String {
        switch engine {
        case .gemini: "sparkles"
        case .openai: "circle.hexagongrid"
        case .groq: "bolt"
        case .fish: "fish"
        default: "waveform"
        }
    }

    @ViewBuilder private var credentials: some View {
        if draft == .cloud && !keyExists {
            Button("Zkusit 5 dní zdarma bez karty") {
                trial = true
                Task {
                    let result = await HlasCloud.startTrial()
                    trial = false
                    switch result {
                    case .started(let issued): save(issued)
                    case .ended: message = "Zkouška skončila. Lokální režim je dál zdarma."
                    case .refused(let text): message = text
                    }
                }
            }.disabled(trial)
            Text("30 minut denně. Po zkoušce se nic nestrhne.").font(.footnote)
            Link(destination: URL(string: "https://hlas.dev/#pricing")!) {
                Label("Cena a nákup licence na hlas.dev", systemImage: "arrow.up.right.square")
            }
            Text("Už máš licenci? Vlož ji níže.").font(.subheadline)
        }
        SecureField(draft == .cloud ? "Licenční klíč" : draft.name + " API klíč", text: $key)
            .accessibilityIdentifier(draft == .cloud ? "CloudKey" : draft.name + "Key")
            .textInputAutocapitalization(.never).autocorrectionDisabled().disabled(trial)
        Button("Uložit a používat " + draft.name) { save(key) }
            .disabled(trial || key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        if keyExists {
            Button("Smazat uložený klíč", role: .destructive) {
                if KeychainStore.set("", for: draft.rawValue) {
                    if saved == draft.rawValue { saved = "local" }
                    load()
                    message = "Klíč smazán."
                } else { message = "Klíč nelze smazat." }
            }
        }
        if !message.isEmpty { Text(message).font(.footnote) }
    }

    private func load() {
        if draft.ownKey { own = draft }
        key = draft == .local ? "" : KeychainStore.string(for: draft.rawValue) ?? ""
        keyExists = !key.isEmpty
        message = ""
    }

    private func save(_ input: String) {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard draft != .local && !value.isEmpty else { return }
        guard let normalized = draft == .cloud ? HlasCloud.normalize(value) : value else {
            message = "Zkontroluj formát licence."
            return
        }
        guard KeychainStore.set(normalized, for: draft.rawValue) else {
            message = "Klíč se nepodařilo uložit do Klíčenky."
            return
        }
        key = normalized
        keyExists = true
        saved = draft.rawValue
        message = "Uloženo v Klíčence."
    }
}

struct SpeechLanguages: View {
    let local: Bool
    @State private var query = ""
    @AppStorage("lang") private var language = "cs-CZ"
    @AppStorage("preferredSpeech") private var codes = ""
    private let languages = ["cs-CZ", "en-US", "sk-SK", "de-DE", "pl-PL", "fr-FR", "es-ES", "it-IT", "uk-UA"]

    private func name(_ code: String) -> String {
        switch code {
        case "cs-CZ": "Čeština"
        case "sk-SK": "Slovenčina"
        case "en-US": "English"
        default: Locale(identifier: code).localizedString(forLanguageCode: String(code.prefix(2)))?.capitalized ?? code
        }
    }

    private var preferred: [String] {
        let values = codes.split(separator: ",").map(String.init)
        return values.isEmpty ? [language, language == "en-US" ? "cs-CZ" : "en-US"] : values
    }

    var body: some View {
        choices
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Hledat jazyk")
            .navigationTitle("Jazyky")
            .navigationBarTitleDisplayMode(.inline)
    }

    var choices: some View {
        List {
            Section {
                ForEach(languages.filter { query.isEmpty || name($0).localizedCaseInsensitiveContains(query) || $0.localizedCaseInsensitiveContains(query) }, id: \.self) { code in
                    languageButton(code)
                }
            } header: { Text("Preferované jazyky") } footer: {
                Text(local ? "Přepis na iPhonu používá vždy jeden jazyk." : "Vyber jeden nebo víc jazyků. Při více jazycích se přepis přepne na automatické rozpoznání.")
            }
        }
    }
    private func languageButton(_ code: String) -> some View {
        let selected = local ? language == code : preferred.contains(code)
        return Button {
            if local { language = code; return }
            var items = preferred
            if selected { items.removeAll { $0 == code } } else { items.append(code) }
            if !items.isEmpty { codes = items.joined(separator: ",") }
        } label: {
            HStack(spacing: 12) {
                Text(String(code.prefix(2)).uppercased())
                    .font(.system(.caption, design: .monospaced).weight(.medium))
                    .frame(width: 34, height: 30)
                    .background(Palette.green.opacity(selected ? 0.12 : 0.03), in: RoundedRectangle(cornerRadius: 9))
                Text(name(code))
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : (local ? "circle" : "plus.circle"))
            }
            .foregroundStyle(selected ? Palette.green : Palette.text)
            .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name(code))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

}

private struct TextOptions: View {
    let engine: PhoneEngine
    let dictionary: Bool
    @AppStorage("words") private var words = ""
    @AppStorage("phoneCleanup") private var cleanup = true
    @AppStorage("phoneStyle") private var style = "raw"
    var body: some View {
        Form {
            if dictionary {
                Section {
                    ZStack(alignment: .topLeading) {
                        TextEditor(text: $words).frame(minHeight: 170).autocorrectionDisabled()
                            .accessibilityLabel("Slovník")
                        if words.isEmpty {
                            Text("Přidej jména, značky nebo zkratky…")
                                .foregroundStyle(Palette.secondary).padding(.vertical, 8).padding(.horizontal, 5)
                                .allowsHitTesting(false)
                        }
                    }
                } header: { Text("Slovník") } footer: {
                    Text("Jeden výraz na řádek, nejvýš 100 výrazů. U online přepisu dostane poskytovatel i slovník, pokud ho podporuje.")
                }
            } else {
                Section {
                    Toggle("Odstranit výplňová slova", isOn: $cleanup)
                    if engine.supportsSmart {
                        Picker("AI formátování", selection: $style) {
                            Text("Vypnuto").tag("raw")
                            Text("Automaticky").tag("standard")
                            Text("Zpráva").tag("chat")
                            Text("E-mail").tag("email")
                            Text("Poznámky").tag("notes")
                        }
                        Text("Přepis diktátu se navíc odešle k úpravě stejnému poskytovateli. Může se započítat do ceny API. Při chybě zůstane původní text.")
                            .font(.footnote).foregroundStyle(Palette.secondary)
                    } else {
                        Text("Místní úpravy fungují bez sítě. AI formátování podporují Groq, OpenAI a Hlas Cloud.").font(.footnote)
                    }
                } header: { Text("Úpravy diktátu") }
            }
        }
        .scrollContentBackground(.hidden).background(Palette.ink.ignoresSafeArea())
        .navigationTitle(dictionary ? "Slovník" : "Úpravy diktátu").navigationBarTitleDisplayMode(.inline)
    }
}

private struct SettingsHome: View {
    let engine: PhoneEngine
    let display: String
    @ObservedObject var model: Dictation
    let replay: () -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("phoneCleanup") private var cleanup = true
    @AppStorage("words") private var words = ""
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                NavigationLink {
                    PhoneSettings(draft: engine)
                } label: {
                    HStack(spacing: 16) {
                        ZStack {
                            Circle().fill(Palette.green.opacity(0.13))
                            HlasMark().fill(Palette.green).frame(width: 23, height: 32)
                        }.frame(width: 60, height: 60)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(engine.name).font(.custom("Satoshi-Bold", size: 25, relativeTo: .title2))
                            Label(engine == .local ? "Offline přepis" : engine.ownKey ? "Vlastní API klíč" : "Hlas Cloud", systemImage: engine == .local ? "lock" : "cloud")
                                .font(.subheadline).foregroundStyle(Palette.green)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(Palette.secondary)
                    }.padding(20).modifier(Frost(radius: 28))
                }.accessibilityLabel("Způsob přepisu")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: type.isAccessibilitySize ? 1 : 2), spacing: 12) {
                    NavigationLink { SpeechLanguages(local: engine == .local) } label: {
                        tile("Jazyky", display, "globe")
                    }.accessibilityLabel("Jazyky")
                    NavigationLink { KeyboardSetup(model: model) } label: {
                        tile("Klávesnice", "Nastavit diktování", "keyboard")
                    }.accessibilityLabel("Klávesnice").disabled(model.hasPending)
                }
                VStack(spacing: 0) {
                    NavigationLink { TextOptions(engine: engine, dictionary: false) } label: {
                        row("Úpravy diktátu", "textformat", cleanup ? "Čištění zapnuto" : "")
                    }.accessibilityLabel("Úpravy diktátu")
                    NavigationLink { TextOptions(engine: engine, dictionary: true) } label: {
                        row("Slovník", "book.closed", String(min(100, words.split(whereSeparator: { $0.isNewline }).count)))
                    }.accessibilityLabel("Slovník")
                }.modifier(Frost(radius: 24))
                VStack(spacing: 0) {
                    NavigationLink { PhoneSettings(draft: .cloud) } label: {
                        row("Hlas Cloud", "cloud", "")
                    }
                    Button(action: replay) { row("Projít úvod znovu", "arrow.counterclockwise", "") }
                        .disabled(model.hasPending || model.busy || model.recording)
                }.modifier(Frost(radius: 24))
            }.frame(maxWidth: 560).padding(20)
        }
        .buttonStyle(.plain)
        .background(Aurora(active: false).ignoresSafeArea())
        .navigationTitle("Nastavení").navigationBarTitleDisplayMode(.inline)
        .onAppear { if model.keyboardActive { dismiss() } }
    }

    private func tile(_ title: String, _ detail: String, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Image(systemName: icon).font(.title2).foregroundStyle(Palette.green)
                Spacer()
                Image(systemName: "arrow.up.right").font(.footnote).foregroundStyle(Palette.secondary)
            }.padding(.bottom, 20)
            Text(title).font(.headline)
            Text(detail).font(.footnote).foregroundStyle(Palette.secondary).lineLimit(2)
        }.padding(17).frame(maxWidth: .infinity, alignment: .leading).modifier(Frost(radius: 24))
    }

    private func row(_ title: String, _ icon: String, _ detail: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).frame(width: 24).foregroundStyle(Palette.green)
            Text(title)
            Spacer()
            if !detail.isEmpty { Text(detail).font(.footnote).foregroundStyle(Palette.secondary) }
            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Palette.secondary)
        }.padding(.horizontal, 18).padding(.vertical, 10).frame(minHeight: 60).contentShape(Rectangle())
    }
}
