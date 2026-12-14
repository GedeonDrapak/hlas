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
            Button { settings(engine) } label: {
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
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 19) {
                Image(systemName: "keyboard").font(.largeTitle).foregroundStyle(Palette.green)
                Text("Diktuj tam, kde píšeš.")
                    .font(.custom("Satoshi-Bold", size: 30, relativeTo: .title))
                step(1, "Přidej Hlas", "Nastavení → Obecné → Klávesnice → Klávesnice → Přidat novou klávesnici. Hlas hledej mezi klávesnicemi třetích stran, ne mezi jazyky. Pokud ho už vidíš v seznamu, stačí podržet 🌐.")
                step(2, "Povol plný přístup", "Klávesnice ho potřebuje pro spojení s aplikací Hlas. Psaní funguje i bez něj. Znaky, které píšeš, nikam neodesílá.")
                step(3, "Zapni mikrofon a přepni klávesnici", "V jiné aplikaci podrž glóbus a vyber Hlas. Podrž mikrofon a mluv, nebo diktuj na dvě klepnutí.")
                Button("Otevřít nastavení iPhonu") { openSystemSettings() }
                    .frame(minHeight: 44).font(.subheadline.weight(.semibold))
                Divider()
                Label(PhonePreferences().display, systemImage: "mic").font(.headline)
                Text("Na 5 minut zapneš mikrofon i pro jiné aplikace. Během té doby můžeš diktovat opakovaně, vždy až minutu. Mezi diktáty se zvuk zahazuje.")
                    .font(.footnote).foregroundStyle(Palette.secondary)
                if PhonePreferences().mode != .local {
                    Text(PhonePreferences().mode.details).font(.footnote).foregroundStyle(Palette.secondary)
                }
                if !model.note.isEmpty { Text(model.note).font(.subheadline) }
                Button(model.keyboardActive ? "Vypnout mikrofon" : "Zapnout mikrofon na 5 minut") {
                    if model.keyboardActive { model.endKeyboard(); dismiss() }
                    else {
                        Task {
                            await model.start(keyboardMode: true)
                            if model.keyboardActive { dismiss() }
                        }
                    }
                }.buttonStyle(PrimaryButton()).disabled(model.busy || model.recording || model.hasPending)
            }.frame(maxWidth: 540).padding(22)
        }.background(Palette.ink.ignoresSafeArea()).navigationTitle("Klávesnice").navigationBarTitleDisplayMode(.inline)
    }
    private func step(_ index: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 13) {
            Text(String(index)).font(.subheadline.bold()).frame(width: 28, height: 28)
                .background(Palette.green.opacity(0.15), in: Circle()).foregroundStyle(Palette.green)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(Palette.secondary)
            }
        }
    }
}

private struct PhoneSettings: View {
    @State var draft: PhoneEngine
    @AppStorage("mode") private var saved = "local"
    @AppStorage("lang") private var language = "cs-CZ"
    @AppStorage("preferredSpeech") private var codes = ""
    @AppStorage("words") private var words = ""
    @AppStorage("phoneCleanup") private var cleanup = true
    @AppStorage("phoneStyle") private var style = "raw"
    @State private var key = ""
    @State private var message = ""
    @State private var trial = false
    @State private var keyExists = false
    @State private var own = PhoneEngine.gemini
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss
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
                    Picker("Jazyk na zařízení", selection: $language) {
                        ForEach(languages, id: \.self) { code in Text(name(code)).tag(code) }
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
                        languageList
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
                NavigationLink {
                    Form {
                        Section {
                            Toggle("Odstranit výplňová slova", isOn: $cleanup)
                            if draft.supportsSmart {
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
                        Section {
                            TextEditor(text: $words).frame(minHeight: 84).autocorrectionDisabled()
                                .accessibilityLabel("Slovník")
                        } header: { Text("Slovník") } footer: {
                            Text("Jeden výraz na řádek, nejvýš 100 výrazů. U online přepisu dostane poskytovatel i slovník, pokud ho podporuje.")
                        }
                    }.navigationTitle("Úpravy diktátu")
                } label: { Label("Úpravy a slovník", systemImage: "textformat") }
            }
            if saved == draft.rawValue {
                Button { dismiss() } label: {
                    Label("Hotovo", systemImage: "checkmark").frame(maxWidth: .infinity)
                }.buttonStyle(PrimaryButton()).listRowBackground(Color.clear)
            }
        }
        .scrollContentBackground(.hidden).background(Palette.ink.ignoresSafeArea())
        .navigationBarBackButtonHidden(trial)
        .navigationTitle("Nastavení")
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

    private var languageList: some View {
        List {
            Section {
                ForEach(languages.filter { query.isEmpty || name($0).localizedCaseInsensitiveContains(query) || $0.localizedCaseInsensitiveContains(query) }, id: \.self) { code in
                    languageButton(code)
                }
            } header: { Text("Preferované jazyky") } footer: {
                Text("Vyber jeden nebo víc jazyků. Při více jazycích se přepis přepne na automatické rozpoznání.")
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Hledat jazyk")
        .navigationTitle("Jazyky")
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

    private func languageButton(_ code: String) -> some View {
        let selected = preferred.contains(code)
        return Button {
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
                Image(systemName: selected ? "checkmark.circle.fill" : "plus.circle")
            }
            .foregroundStyle(selected ? Palette.green : Palette.text)
            .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name(code))
        .accessibilityAddTraits(selected ? .isSelected : [])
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
