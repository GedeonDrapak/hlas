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
    static let green = Color(red: 0.06, green: 0.92, blue: 0.53)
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
                        .transition(.opacity)
                        .animation(reduced ? nil : .smooth(duration: 0.24), value: model.recording)
                        .animation(reduced ? nil : .smooth(duration: 0.24), value: model.text.isEmpty)
                    Spacer(minLength: 22)
                    footer
                    actions
                }
                .frame(maxWidth: 560)
                .padding(.horizontal, 22)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, minHeight: area.size.height)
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
            Text("HLAS").font(.custom("Satoshi-Bold", size: 22, relativeTo: .title3)).tracking(4)
            Spacer()
            Button { room = .recordings; recordings = true } label: {
                Image(systemName: "waveform.badge.plus").frame(width: 44, height: 44)
            }.accessibilityLabel("Diktafon").disabled(model.busy || model.recording || model.keyboardActive)
            Button { keyboardHelp = true } label: {
                Image(systemName: "keyboard").frame(width: 44, height: 44)
            }.accessibilityLabel("Klávesnice").disabled(model.busy || model.recording)
            Button { settings(engine) } label: {
                Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44)
            }.accessibilityLabel("Nastavení").disabled(model.busy || model.recording || model.keyboardActive)
        }
        .font(.title3).dynamicTypeSize(...DynamicTypeSize.xxLarge).padding(.top, 8)
    }

    @ViewBuilder private var center: some View {
        if model.recording || model.busy {
            VStack(spacing: 18) {
                Meter(model: model)
                Text(model.recording ? "Poslouchám" : model.hasPending ? model.note : "Připravuju mikrofon…")
                    .font(.custom("Satoshi-Bold", size: 28, relativeTo: .title))
                if let time = model.startedAt {
                    Text(time, style: .timer).monospacedDigit().foregroundStyle(Palette.green)
                    Text("Diktát se ukončí po minutě.").font(.footnote).foregroundStyle(Palette.secondary)
                } else { ProgressView() }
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
            }.padding(18).background(Palette.panel, in: RoundedRectangle(cornerRadius: 22))
        } else {
            VStack(spacing: 14) {
                if model.keyboardActive {
                    Image(systemName: "keyboard.fill").font(.largeTitle).foregroundStyle(Palette.green)
                } else {
                    HlasMark()
                        .fill(LinearGradient(colors: [Palette.green, .cyan, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 40, height: 54).padding(.bottom, 6).accessibilityHidden(true)
                }
                Text(model.keyboardActive ? "Klávesnice je připravená" : "Řekni to po svém.")
                    .font(.custom("Satoshi-Regular", size: 33, relativeTo: .title))
                Text(model.keyboardActive ? "V jiné aplikaci přepni přes glóbus na Hlas a klepni na mikrofon." :
                        "Klepni na mikrofon, řekni svou myšlenku a dalším klepnutím ji přepiš.")
                    .font(.body).foregroundStyle(Palette.secondary).frame(maxWidth: 310)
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
        } else if !model.keyboardActive || model.recording {
            HStack(spacing: 4) {
                if model.recording {
                    Button { model.discard() } label: {
                        Image(systemName: "xmark").frame(width: 48, height: 52)
                    }.accessibilityLabel("Zahodit diktát")
                } else {
                    Button { settings(engine) } label: {
                        Label(engine.name + " · " + display, systemImage: engine == .local ? "lock.fill" : "cloud")
                            .font(.subheadline).lineLimit(1).minimumScaleFactor(0.75)
                            .frame(minHeight: 50)
                    }.disabled(model.busy)
                }
                Spacer(minLength: 0)
                Button {
                    if model.recording { model.stop() }
                    else { draft = engine; Task { await model.start() } }
                } label: {
                    Label(model.recording ? "Zastavit" : "Diktovat",
                          systemImage: model.recording ? "stop.fill" : "mic.fill")
                        .font(.body.weight(.medium)).padding(.horizontal, 18)
                        .frame(minHeight: 51)
                        .background(Color(red: 0.07, green: 0.13, blue: 0.32).opacity(0.91), in: Capsule())
                }
                .accessibilityLabel(model.recording ? "Zastavit" : "Diktovat")
                .disabled(model.busy)
            }
            .foregroundStyle(Palette.text)
            .padding(.leading, 17).padding(.trailing, 10).padding(.vertical, 10)
            .background(VoiceGlass(active: model.recording, level: { model.level }))
            .padding(.top, 14)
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
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    shortcutButton("Schůzky", icon: "waveform", page: .recordings)
                    shortcutButton("Přehled", icon: "chart.bar.fill", page: .stats)
                }.padding(.bottom, 10)
                row("Klávesnice Hlas", "Diktuj přímo při psaní", "keyboard") { keyboardHelp = true }
                if engine == .local {
                    Divider()
                    row("Vlastní API klíč", "Gemini, Groq, OpenAI a další zdarma v Hlasu", "key") { settings(.gemini) }
                    Divider()
                    row("Hlas Cloud", "Vyzkoušet 5 dní bez karty", "cloud") { settings(.cloud) }
                }
            }.padding(.top, 14)
        }
    }

    private func shortcutButton(_ title: String, icon: String, page: MeetingPage) -> some View {
        Button {
            room = page
            recordings = true
        } label: {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(.ultraThinMaterial, in: Capsule())
        }.buttonStyle(.plain)
    }

    private func row(_ title: String, _ detail: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 13) {
                Image(systemName: icon).foregroundStyle(Palette.green).frame(width: 22)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.subheadline.weight(.semibold))
                    Text(detail).font(.caption).foregroundStyle(Palette.secondary).multilineTextAlignment(.leading)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }.padding(.vertical, 12).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(title)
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

private struct Meter: View {
    let model: Dictation
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduced || !model.recording)) { clock in
            let level = Double(model.level)
            Canvas { context, size in
                for index in 0..<29 {
                    let t = reduced ? 0 : clock.date.timeIntervalSinceReferenceDate
                    let envelope = sin(.pi * Double(index + 1) / 30)
                    let amplitude = 0.25 + 0.75 * abs(sin(Double(index) * 0.73 + t * 5))
                    let height = 5 + 56 * envelope * amplitude * (0.17 + level * 0.83)
                    let rect = CGRect(x: Double(index) * 8, y: (size.height-height)/2, width: 4, height: height)
                    context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(Palette.green))
                }
            }.frame(width: 228, height: 72)
        }.accessibilityHidden(true)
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
                step(1, "Přidej Hlas", "V Nastavení otevři Obecné → Klávesnice → Klávesnice → Přidat novou klávesnici.")
                step(2, "Povol plný přístup", "Klávesnice ho potřebuje pro spojení s aplikací Hlas. Psaní funguje i bez něj. Znaky, které píšeš, nikam neodesílá.")
                step(3, "Zapni mikrofon a přepni klávesnici", "V jiné aplikaci podrž glóbus a vyber Hlas. Podrž mikrofon a mluv, nebo diktuj na dvě klepnutí.")
                Button("Otevřít nastavení iPhonu") { openSystemSettings() }
                    .frame(minHeight: 44).font(.subheadline.weight(.semibold))
                Divider()
                Label(PhonePreferences().display, systemImage: "mic").font(.headline)
                Text("Mikrofon v Hlasu zůstane aktivní nejvýš 5 minut i na pozadí. Mezi diktáty se zvuk zahazuje. Přepis čeká na vložení nejvýš minutu.")
                    .font(.footnote).foregroundStyle(Palette.secondary)
                if PhonePreferences().mode != .local {
                    Text(PhonePreferences().mode.details).font(.footnote).foregroundStyle(Palette.secondary)
                }
                if !model.note.isEmpty { Text(model.note).font(.subheadline) }
                Button(model.keyboardActive ? "Vypnout mikrofon" : "Zapnout na 5 minut") {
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
                    Picker("Poskytovatel", selection: $draft) {
                        ForEach(PhoneEngine.allCases.filter(\.ownKey)) { item in
                            Text(item.name).tag(item)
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
            if draft != .local {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            ForEach(languages, id: \.self) { code in languageButton(code) }
                        }
                    }
                } header: { Text("Preferované jazyky") } footer: {
                    Text(preferred.count > 1 ? "Můžeš střídat jazyky. Přepis volí jazyk automaticky." : "Přidej další jazyk pro automatické přepínání.")
                }
            }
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
        }
        .scrollContentBackground(.hidden).background(Palette.ink.ignoresSafeArea())
        .navigationBarBackButtonHidden(trial)
        .navigationTitle("Nastavení")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { load() }
        .onChange(of: draft) { _, value in
            if value == .local { saved = value.rawValue }
            load()
        }
        .onDisappear { key = "" }
    }

    @ViewBuilder private var credentials: some View {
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
        if draft == .cloud && key.isEmpty && !keyExists {
            Button("5 dní zdarma bez karty · 30 min denně") {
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
            HStack(spacing: 4) {
                if selected { Image(systemName: "checkmark") }
                Text(name(code)).fixedSize()
            }.font(.footnote.weight(.medium)).frame(minHeight: 44)
                .padding(.horizontal, 12).foregroundStyle(selected ? Palette.green : Palette.text)
                .background(selected ? Palette.green.opacity(0.13) : Color(white: 0.21), in: Capsule())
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
