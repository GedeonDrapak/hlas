import AppKit
import ServiceManagement
import SwiftUI
import HlasCore

enum SettingsPane: String, CaseIterable, Identifiable {
    case dictation = "Dictation"
    case history = "History"
    case engine = "Transcription"
    case meetings = "Meetings"
    case output = "Text & formatting"
    case vocabulary = "Vocabulary"
    case privacy = "Privacy & history"
    case general = "General"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .dictation: "waveform"
        case .history: "clock.arrow.circlepath"
        case .engine: "cpu"
        case .meetings: "person.2"
        case .output: "text.alignleft"
        case .vocabulary: "character.book.closed"
        case .privacy: "lock"
        case .general: "gearshape"
        }
    }

    var keywords: String {
        switch self {
        case .dictation: "hotkey shortcut microphone mic language keyboard hands-free input quick tap fn"
        case .history: "history dictations transcripts recent cancelled unsent paste copy historie diktáty přepisy"
        case .engine: "engine provider whisper local cloud gemini elevenlabs scribe api key soniox openai groq fish audio model license trial memory live cost price usage spend estimate náklady cena útrata"
        case .meetings: "recordings meeting notes overview speakers tasks schůzky zápisy"
        case .output: "output smart text translate translation language shift transcript clean-up cleanup filler breaks labs symbols formatting punctuation paste switch apps window copy"
        case .vocabulary: "dictionary text replacements spelling import export words names team"
        case .privacy: "offline only recording retention clear history delete privacy"
        case .general: "updates support diagnostics login start notices help welcome tour language jazyk rozhraní dock app switcher cmd tab mcp local automation agents claude codex antigravity"
        }
    }

    static func find(_ name: String) -> Self? {
        let term = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return nil }
        return allCases.first { $0.rawValue.lowercased() == term }
            ?? allCases.first { $0.matches(term) }
    }

    func matches(_ text: String) -> Bool {
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // From the start of a word: "labs" is not ElevenLabs.
        let words = " " + (L(rawValue) + " " + rawValue + " " + keywords).replacingOccurrences(of: "-", with: " ")
        return term.isEmpty || words.localizedCaseInsensitiveContains(" " + term.replacingOccurrences(of: "-", with: " "))
    }
}

@MainActor final class SettingsWindow: NSWindowController, NSWindowDelegate {
    static let shared = SettingsWindow()
    private let navigation = SettingsNavigation()
    private weak var appDelegate: AppDelegate?
    var meetingWindow: NSWindow? { navigation.current == .meetings ? window : nil }

    func windowWillClose(_ notification: Notification) {
        MacMeetings.shared.closePlayer()
    }

    private init() { super.init(window: nil) }
    func go(_ pane: SettingsPane) { navigation.go(pane) }
    /// Settings > Transcription with this service's key field open.
    /// With `use` dictation and meetings switch to it once the key is there.
    func addKey(_ kind: EngineKind, use: Bool) { navigation.useAddedKey = use; navigation.keyToAdd = kind; navigation.go(.engine) }
    /// Asks for a language model from outside Settings.
    func askForSmartText() { navigation.asksForSmartText = true; navigation.go(.output) }
    /// The model download, without switching to Whisper before it is there.
    func showWhisper() { navigation.showsWhisper = true; navigation.go(.engine) }
    required init?(coder: NSCoder) { nil }

    func show(appDelegate: AppDelegate, pane: SettingsPane? = nil) {
        self.appDelegate = appDelegate
        if let pane { navigation.go(pane) }
        if window == nil {
            let frame = NSRect(x: 0, y: 0, width: 796, height: 624)
            let panel = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                                 backing: .buffered, defer: false)
            panel.delegate = self
            panel.title = "Hlas Settings"
            panel.titleVisibility = .hidden
            // Otherwise the system greys the bar, most of all above Meetings.
            panel.titlebarAppearsTransparent = true
            panel.toolbarStyle = .unified
            panel.isReleasedWhenClosed = false
            panel.minSize = NSSize(width: 720, height: 500)
            panel.appearance = NSAppearance(named: .darkAqua)
            let host = NSHostingView(rootView: SettingsView(navigation: navigation) { [weak self] in
                self?.appDelegate?.rebuildTranscriber()
            })
            host.sizingOptions = []
            panel.contentView = host
            panel.center()
            panel.setFrameAutosaveName("HlasSettingsSplit")
            window = panel
        }
        if navigation.current == .meetings && window?.isVisible != true { MacMeetings.shared.reloadLibrary() }
        CloudAccount.shared.refresh()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

@MainActor final class SettingsNavigation: ObservableObject {
    @Published private(set) var current = SettingsPane.find(ProcessInfo.processInfo.environment["HLAS_SETTINGS_SECTION"] ?? "") ?? .dictation
    @Published var query = ""
    @Published var keyToAdd: EngineKind?
    @Published var showsWhisper = false
    @Published var asksForSmartText = false
    var useAddedKey = false
    private var back: [SettingsPane] = []
    private var next: [SettingsPane] = []
    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !next.isEmpty }

    func go(_ pane: SettingsPane) {
        query = ""
        guard current != pane else { return }
        back.append(current)
        if back.count > 30 { back.removeFirst() }
        next.removeAll()
        current = pane
    }

    func move(backward: Bool) {
        query = ""
        if backward, let previous = back.popLast() {
            next.append(current)
            current = previous
        } else if !backward, let following = next.popLast() {
            back.append(current)
            current = following
        }
    }
}

struct SettingsView: View {
    @ObservedObject var navigation: SettingsNavigation
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var history = History.shared
    @ObservedObject private var unsent = UnsentDictations.shared
    @ObservedObject private var updater = Updater.shared
    @AppStorage("offlineModel") private var offlineModel = OfflineModel.turbo.rawValue
    @StateObject private var downloader = ModelDownloader()
    @State private var newWord = ""
    @State private var replaceFrom = ""
    @State private var replaceTo = ""
    @AppStorage(InterfaceLanguage.key) private var interfaceLanguage = InterfaceLanguage.system
    @AppStorage(DockPresence.key) private var showInDock = false
    @State private var globeInterferes = GlobeKeyAction.interferes
    @State private var launchAtLogin = false
    @State private var launchAtLoginError: String?
    @State private var confirmClear = false
    @State private var copiedRecent: UUID?
    @State private var ruleLimit = 7
    @State private var needed: Feature?
    @AppStorage("cloudHintHidden") private var cloudHintHidden = false
    @FocusState private var searching: Bool
    var onEngineChange: () -> Void

    private var matches: [SettingsPane] { SettingsPane.allCases.filter { $0.matches(navigation.query) } }

    private var paneTitle: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Text(L(navigation.current.rawValue))
                .font(DS.text(17, weight: .bold))
                .accessibilityAddTraits(.isHeader)
        }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    HlasMark().fill(DS.brand).frame(width: 15, height: 21)
                    Text("HLAS").font(DS.display(20)).tracking(5)
                }.padding(.horizontal, 18).padding(.top, 12)
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(DS.fg2)
                    TextField("Find a setting", text: $navigation.query)
                        .textFieldStyle(.plain).focused($searching)
                        .onSubmit { if let first = matches.first { navigation.go(first); searching = false } }
                    if !navigation.query.isEmpty {
                        Button { navigation.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("Clear search")
                    }
                }
                .padding(9).background(DS.surfaceHover, in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal, 12)
                VStack(spacing: 4) {
                    ForEach(matches) { pane in
                        let selected = pane == navigation.current
                        Button {
                            navigation.go(pane)
                            searching = false
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: pane.symbol)
                                    .frame(width: 19)
                                    .foregroundStyle(selected ? DS.brand : DS.fg2)
                                Text(L(pane.rawValue))
                                    .font(DS.text(14, weight: selected ? .bold : .medium))
                                    .foregroundStyle(selected ? DS.fg : Color(white: 0.81))
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 37)
                            .background(RoundedRectangle(cornerRadius: 10).fill(selected ? DS.brand.opacity(0.13) : Color.clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                    if matches.isEmpty { Text("No matching settings").foregroundStyle(DS.fg2) }
                }.padding(.horizontal, 10)
                Spacer(minLength: 0)
                Group {
                    Button { navigation.go(.engine) } label: {
                        HStack(spacing: 9) {
                            Image(systemName: settings.engine == .local ? "desktopcomputer" : "cloud")
                                .foregroundStyle(DS.brand)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L(settings.engine == .local ? "Local Whisper" : settings.engine.displayName))
                                    .font(DS.text(13, weight: .bold)).lineLimit(1)
                                Text(settings.languagePreferences.summary).font(DS.text(11)).foregroundStyle(DS.fg2)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(DS.fg3)
                        }.padding(12).background(DS.surfaceHover, in: RoundedRectangle(cornerRadius: 12))
                    }.buttonStyle(.plain).padding(.horizontal, 10).help("Change transcription engine")
                    if settings.hlasCloudKey.isEmpty, !settings.offlineOnly, !cloudHintHidden {
                        HStack(spacing: 4) {
                            Button("Hlas Cloud free for 5 days") { navigation.go(.engine) }
                                .buttonStyle(.plain).foregroundStyle(DS.brand)
                            Spacer(minLength: 0)
                            Button { cloudHintHidden = true } label: { Image(systemName: "xmark").font(.system(size: 9)).frame(width: 20, height: 20).contentShape(Rectangle()) }
                                .buttonStyle(.plain).foregroundStyle(DS.fg3).help("Hide").accessibilityLabel("Hide")
                        }.font(DS.text(12, weight: .medium)).padding(.leading, 22).padding(.trailing, 14)
                    }
                    Color.clear.frame(height: 0)
                }
            }
            .frame(width: 216)
            .navigationSplitViewColumnWidth(216)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            detailPane
            // The title bar is transparent, so nothing may scroll under it.
            .clipped()
            .padding(.top, 1)
            .onChange(of: navigation.current) {
                if navigation.current == .meetings { MacMeetings.shared.reloadLibrary() }
            }
            .background(Color(hex: 0x141517))
            .navigationTitle("Hlas Settings")
            .toolbar {
                ToolbarItemGroup(placement: .navigation) {
                    Button { navigation.move(backward: true) } label: { Image(systemName: "chevron.left") }
                        .disabled(!navigation.canGoBack).keyboardShortcut("[", modifiers: .command).help("Back")
                    Button { navigation.move(backward: false) } label: { Image(systemName: "chevron.right") }
                        .disabled(!navigation.canGoForward).keyboardShortcut("]", modifiers: .command).help("Forward")
                }
                if #available(macOS 26, *) {
                    paneTitle.sharedBackgroundVisibility(.hidden)
                } else {
                    paneTitle
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .preferredColorScheme(.dark)
        .interfaceLocale()
        .onChange(of: interfaceLanguage) {
            (NSApp.delegate as? AppDelegate)?.reloadMenuLanguage()
        }
        .background(Button("Find a setting") { searching = true }.keyboardShortcut("f", modifiers: .command).hidden())
        .tint(DS.brand)
        .toggleStyle(.switch)
        .onAppear { launchAtLogin = SMAppService.mainApp.status == .enabled }
        .onChange(of: settings.engine) { onEngineChange() }
        .onExitCommand {
            if !navigation.query.isEmpty { navigation.query = "" }
            else if searching { searching = false }
            else { SettingsWindow.shared.close() }
        }
        .onChange(of: navigation.asksForSmartText, initial: true) {
            if navigation.asksForSmartText { navigation.asksForSmartText = false; needed = .smartText }
        }
        .sheet(item: $needed) { feature in FeatureGate(feature: feature) { settings.outputMode = .smart } }
        .confirmationDialog("Delete all saved dictations on this Mac?", isPresented: $confirmClear) {
            Button("Delete all", role: .destructive) { history.clear(); unsent.clear() }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder private var dictation: some View {
        Section("Keyboard") {
            LabeledContent("Hold to dictate") { HotkeyPicker().frame(width: 190) }
            if globeInterferes && [.fn, .fnControl].contains(settings.hotkey) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("macOS also reacts to Fn, for example with the emoji picker. In Keyboard settings, set “Press 🌐 key to” to “Do Nothing”.")
                        .foregroundStyle(DS.fg2)
                    Button("Open Keyboard Settings") { GlobeKeyAction.openKeyboardSettings() }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    globeInterferes = GlobeKeyAction.interferes
                }
            }
            toggle("Hands-free dictation", detail: L("Tap %@ once to start and again to stop.", settings.hotkey.shortName), isOn: $settings.quickTapEnabled)
            LabeledContent("Paste last dictation") {
                HStack(spacing: 5) {
                    ForEach(["⌃", "⌥", "V"], id: \.self) { key in
                        Text(key).frame(width: 25, height: 22)
                            .background(DS.surfaceHover, in: RoundedRectangle(cornerRadius: 5))
                            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(DS.border))
                    }
                }.accessibilityElement(children: .ignore).accessibilityLabel("Control Option V")
            }
        }
        Section("Preferred languages") { LanguagePicker() }
        Section("Microphone") {
            InputDevicePicker()
            toggle("Turn off immediately", detail: "Otherwise the microphone stays ready for 8 or 30 seconds after each dictation.", isOn: $settings.instantMicOff)
                .disabled(settings.offlineOnly)
        }
    }

    @ViewBuilder private var transcription: some View {
        if settings.offlineOnly {
            Button("Offline only is on. Open Privacy to change it.") { navigation.go(.privacy) }.buttonStyle(.link)
        }
        Section("Hlas Cloud") {
            if settings.hlasCloudKey.isEmpty {
                HlasCloudOffer(settings: settings)
            } else {
                sourceButton(.hlasCloud, "Hlas Cloud · No API key needed").disabled(settings.offlineOnly)
                HlasCloudControls(settings: settings)
                if settings.engine == .hlasCloud { phraseToggle }
            }
        }
        Section("Free on this Mac") {
            sourceButton(.local, "Offline Whisper")
            if settings.engine == .local || (navigation.showsWhisper && !LocalWhisper.modelExists) { localEngineControls }
        }
        Section {
            OwnKeys(settings: settings, navigation: navigation)
            if settings.engine == .gemini { phraseToggle }
        } header: { Text("Your own API keys") } footer: {
            Text("You can save several keys. The dot picks the service for dictation and meetings; summaries and smart text use any saved OpenAI or Groq key.")
                .font(.system(size: 11)).foregroundStyle(DS.fg2)
        }
        UsageCostSection()
    }

    private var phraseToggle: some View {
        toggle("Transcribe at pauses", detail: "Phrases are sent as you speak. Esc stops future uploads only.", isOn: $settings.liveSegments)
    }

    private func sourceButton(_ kind: EngineKind, _ label: String) -> some View {
        Button { settings.engine = kind } label: {
            HStack {
                Image(systemName: settings.engine == kind ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(settings.engine == kind ? DS.brand : DS.fg2)
                Text(L(label)).font(DS.text(14, weight: .bold))
                Spacer()
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityValue(settings.engine == kind ? "Selected" : "Not selected")
    }

    @ViewBuilder private var output: some View {
        Section("Output") {
            Picker("Output mode", selection: Binding(get: { settings.outputMode }, set: { mode in
                if mode == .smart, !Feature.smartText.isReady(settings) { needed = .smartText } else { settings.outputMode = mode }
            })) {
                ForEach(OutputMode.allCases, id: \.self) { Text(L($0.title)).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().disabled(settings.offlineOnly)
            if settings.outputMode == .smart {
                Text(SmartTextProcessor.configured().map { "Text goes to \($0.provider) for editing. Chat, email and notes use different formatting. Code editors keep the transcript." }
                     ?? "Choose Hlas Cloud or add an OpenAI or Groq key to enable Smart text.")
                if !Feature.smartText.isReady(settings) {
                    Button("Choose who edits the text…") { needed = .smartText }
                }
                Button("Manage keys and Hlas Cloud") { navigation.go(.engine) }.buttonStyle(.borderless).foregroundStyle(DS.brand)
                Text(settings.hotkey == .rightOption ? "Hold Left Option to skip editing once." : "Hold Option with \(settings.hotkey.shortName) to skip editing once.").font(.caption)
            } else {
                Text("Keep the words you say, with no AI editing pass.").foregroundStyle(DS.fg2)
            }
        }
        Section("Translation") {
            Picker("Shift translates into", selection: $settings.translationTarget) {
                Text("Off").tag("")
                ForEach(TranslationRules.targets, id: \.self) { Text(verbatim: TranslationRules.shown($0)).tag($0) }
            }.disabled(settings.offlineOnly)
            if !settings.translationTarget.isEmpty {
                Text(L("Hold Shift with %@ and speak any language. Hlas pastes the text in %@. History keeps the original.",
                       settings.hotkey.shortName, TranslationRules.shown(settings.translationTarget))).font(.caption).foregroundStyle(DS.fg2)
                if settings.offlineOnly {
                    Text("Translation is off while Offline only is on.").font(.caption).foregroundStyle(DS.fg2)
                } else if let translator = SmartTextProcessor.configured() {
                    Text(L("Text goes to %@ for translation.", translator.provider)).font(.caption).foregroundStyle(DS.fg2)
                } else {
                    Button("Choose who translates…") { needed = .translation }
                }
            }
        }
        Section("When you switch apps") {
            Picker("When the text is ready in another app", selection: $settings.switchedAppDelivery) {
                ForEach(SwitchedAppDelivery.allCases, id: \.self) { Text(L($0.title)).tag($0) }
            }.pickerStyle(.radioGroup).labelsHidden()
            Text(switchedAppNote).font(.caption).foregroundStyle(DS.fg2)
        }
        Section("Offline clean-up") {
            toggle("Remove filler sounds", detail: "Skip sounds like ehm, eee, hmm and um.", isOn: $settings.removeFillers)
            toggle("Spoken line breaks", detail: "Say “nový řádek” or “nový odstavec” on its own.", isOn: $settings.spokenFormatting)
            toggle("Spoken symbols · Labs", detail: "Say “zavináč” for @ or “podtržítko” for _.", isOn: $settings.labsSpokenSymbols)
        }
    }

    private var switchedAppNote: String {
        switch settings.switchedAppDelivery {
        case .paste: L("If you switch apps while Hlas transcribes, the text goes where you are when it is ready.")
        case .window: L("Hlas pastes only into the app where you started. Otherwise a window shows the text to copy.")
        case .history: settings.historyEnabled
            ? L("Hlas pastes only into the app where you started. Otherwise the text waits in History.")
            : L("History is off, so a window still shows the text. Turn on History to skip it.")
        }
    }

    @ViewBuilder private var vocabulary: some View {
        Section("Names and phrases") {
            HStack {
                TextField("Add a name or term", text: $newWord).onSubmit(addWord)
                Button("Add", action: addWord).disabled(newWord.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if !settings.vocabulary.isEmpty {
                VocabularyChips(settings: settings)
                Text("Click a term to add how it gets misheard.").font(.caption).foregroundStyle(DS.fg2)
            }
        }
        Section("Exact replacements") {
            HStack {
                TextField("Heard as", text: $replaceFrom)
                Image(systemName: "arrow.right").foregroundStyle(DS.fg3)
                TextField("Write instead", text: $replaceTo)
                Button("Add") {
                    settings.replacements.append(TextReplacement(from: replaceFrom.trimmingCharacters(in: .whitespaces), to: replaceTo))
                    replaceFrom = ""; replaceTo = ""
                }.disabled(replaceFrom.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            ForEach(settings.replacements.prefix(ruleLimit)) { rule in
                HStack {
                    Text(rule.from).foregroundStyle(DS.fg2)
                    Image(systemName: "arrow.right").foregroundStyle(DS.fg3)
                    Text(rule.to)
                    Spacer()
                    Button { settings.replacements.removeAll { $0.id == rule.id } } label: { Image(systemName: "xmark.circle") }
                        .buttonStyle(.borderless).accessibilityLabel("Remove replacement")
                }
                .contextMenu {
                    Button("Delete replacement", role: .destructive) { settings.replacements.removeAll { $0.id == rule.id } }
                }
            }
            if ruleLimit < settings.replacements.count { Button("Show more") { ruleLimit += 7 } }
        }
        Section("Team vocabulary") { TeamWords(settings: settings) }
    }

    @ViewBuilder private var detailPane: some View {
        Group {
            if navigation.current == .meetings {
                MeetingsView(model: .shared, book: MacMeetings.shared.book)
                    .onDisappear { MacMeetings.shared.closePlayer() }
            } else if navigation.current == .history {
                HistoryList()
            } else {
                Form {
                    if !settings.unavailableKeys.isEmpty {
                        Section {
                            Text("Keychain unavailable. Your saved keys have not been removed.")
                            Button("Try Keychain again") { settings.retryKeychain() }
                        }
                    } else if !settings.unsavedKeys.isEmpty {
                        Text("Keychain could not save your change. Check access and enter the key again.")
                    }
                    switch navigation.current {
                    case .meetings, .history: EmptyView()
                    case .dictation: dictation
                    case .engine: transcription
                    case .output: output
                    case .vocabulary: vocabulary
                    case .privacy: privacy
                    case .general: general
                    }
                }
                .id(navigation.current)
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
                .contentMargins(.top, 8, for: .scrollContent)
            }
        }
    }

    @ViewBuilder private var privacy: some View {
        Section("Privacy") {
            toggle("Offline only", detail: "Switch to Whisper and block cloud transcription and Smart text. Your microphone turns off immediately.", isOn: $settings.offlineOnly)
        }
        Section("History on this Mac") {
            toggle("Save dictations", detail: "When off, the last result stays available until Hlas quits.", isOn: $settings.historyEnabled)
            Picker("Keep history", selection: $settings.historyRetentionDays) {
                Text("1 day").tag(1)
                Text("7 days").tag(7)
                Text("30 days").tag(30)
                Text("Until cleared").tag(0)
            }
            HStack {
                Button("Open history") { navigation.go(.history) }
                Spacer()
                Button("Clear history…", role: .destructive) { confirmClear = true }.disabled(history.entries.isEmpty && unsent.items.isEmpty)
            }
        }
        Section("Recent dictations") {
            if history.entries.isEmpty { Text("No saved dictations").foregroundStyle(DS.fg2) }
            ForEach(history.entries.prefix(5)) { entry in
                HStack {
                    Text(entry.text).lineLimit(2)
                    Spacer()
                    if copiedRecent == entry.id {
                        Text("Copied").font(.caption.weight(.semibold)).foregroundStyle(DS.brand)
                    }
                    Button { copyRecent(entry) } label: {
                        Image(systemName: copiedRecent == entry.id ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(copiedRecent == entry.id ? DS.brand : DS.fg2)
                    .accessibilityLabel(copiedRecent == entry.id ? "Copied" : "Copy transcript")
                }
                .contentShape(Rectangle())
                .onTapGesture { copyRecent(entry) }
                .help("Click to copy")
            }
        }
    }

    private func copyRecent(_ entry: History.Entry) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(entry.text, forType: .string)
        copiedRecent = entry.id
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            if copiedRecent == entry.id { copiedRecent = nil }
        }
    }

    @ViewBuilder private var general: some View {
        Section("Appearance") {
            Picker("Interface language", selection: $interfaceLanguage) {
                Text("System").tag(InterfaceLanguage.system)
                ForEach(InterfaceLanguage.supported, id: \.self) { code in
                    Text(InterfaceLanguage.name(code)).tag(code)
                }
            }
            toggle("Show Hlas in the Dock", detail: "Switch to Hlas with Cmd-Tab. The menu bar icon stays.",
                   isOn: Binding(get: { showInDock }, set: { showInDock = $0; DockPresence.apply() }))
        }
        Section("Startup and updates") {
            toggle("Start Hlas at login", detail: "Keep it ready in the menu bar.",
                   isOn: Binding(get: { launchAtLogin }, set: updateLaunchAtLogin))
            if let launchAtLoginError { Text(launchAtLoginError).foregroundStyle(DS.destructive) }
            if updater.isAvailable {
                toggle("Automatically check for updates", detail: "Check hlas.dev once a day.",
                       isOn: Binding(get: { updater.automaticallyChecks }, set: { updater.automaticallyChecks = $0 }))
                Button("Check for updates now") { updater.checkForUpdates() }
            }
        }
        AgentSetup()
        Section("Support") {
            Button("Welcome tour") { OnboardingWindow.shared.show() }
            HStack {
                Button("Export diagnostics…") { DiagnosticsExporter.present() }
                Text("No transcripts or API keys.").font(.caption).foregroundStyle(DS.fg2)
            }
        }
        Section("About Hlas") {
            Text(.init(InterfaceLanguage.code == "cs" ? "V Praze vytvořili [Gedeon Drapák](\(Credits.creatorURL.absoluteString)) a [Edenmakers](\(Credits.studioURL.absoluteString))." : "Made by [Gedeon Drapák](\(Credits.creatorURL.absoluteString)) and [Edenmakers](\(Credits.studioURL.absoluteString)) in Prague."))
            VStack(alignment: .leading, spacing: 7) {
                Text("Major contributors").font(.caption).foregroundStyle(DS.fg2)
                ForEach(Credits.contributors, id: \.name) { person in
                    HStack(spacing: 6) {
                        Link(person.name, destination: person.url).foregroundStyle(DS.brand)
                        Text(L(person.work)).foregroundStyle(DS.fg2)
                    }.accessibilityElement(children: .combine)
                }
            }
            HStack(spacing: 14) {
                Button("Privacy") { LegalDocuments.open("Privacy") }
                Button("Third-party notices") { LegalDocuments.open("ThirdPartyNotices") }
            }.buttonStyle(.plain).foregroundStyle(DS.brand)
        }
    }

    @ViewBuilder
    private var localEngineControls: some View {
        Picker("Whisper model", selection: $offlineModel) {
            Text("Turbo · 574 MB").tag(OfflineModel.turbo.rawValue)
            Text("Large v3 · 1.08 GB").tag(OfflineModel.large.rawValue)
        }
        .disabled(downloader.downloading)
        .onChange(of: offlineModel) { _, _ in LocalTranscriberHolder.shared.unload() }
        Picker("Model memory", selection: $settings.modelKeepAliveSeconds) {
            Text("Save memory").tag(0.0)
            Text("Balanced · 3 min").tag(180.0)
            Text("Fast start · 10 min").tag(600.0)
        }

        if LocalWhisper.modelExists {
            HStack(spacing: 6) {
                Circle().fill(DS.brand).frame(width: 6, height: 6)
                Text("Whisper ready · \(OfflineModel.selected.size)")
                    .font(.system(size: 11)).foregroundStyle(DS.fg2)
            }
        } else if downloader.downloading {
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: downloader.progress).tint(DS.brand)
                    .accessibilityLabel("Downloading transcription model")
                    .accessibilityValue("\(Int(downloader.progress * 100)) percent")
                Text("Downloading model… \(Int(downloader.progress * 100))%")
                    .font(.system(size: 11)).foregroundStyle(DS.fg3)
                Button("Cancel", action: downloader.cancel)
                    .buttonStyle(.borderless).foregroundStyle(DS.fg3)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("One-time download · \(OfflineModel.selected.size)")
                    .font(.system(size: 11)).foregroundStyle(DS.fg3)
                if let error = downloader.error {
                    Text(L(error)).font(.system(size: 11)).foregroundStyle(DS.destructive)
                }
                Button("Download model") { downloader.start() }
                    .buttonStyle(.borderedProminent).tint(DS.brand.opacity(0.9))
            }
        }
    }

    private func toggle(_ title: String, detail: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L(title)).font(DS.text(14, weight: .medium)).foregroundStyle(DS.fg)
                Text(L(detail)).font(.system(size: 12)).foregroundStyle(DS.fg2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .tint(DS.brand)
    }

    private func addWord() {
        let word = newWord.trimmingCharacters(in: .whitespaces)
        guard !word.isEmpty, !settings.vocabulary.contains(word) else { return }
        settings.vocabulary.append(word)
        newWord = ""
    }

    private func updateLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            launchAtLogin = enabled
            launchAtLoginError = nil
        } catch {
            launchAtLoginError = "Could not update login setting."
            Log.write("launch-at-login toggle failed: \(error.localizedDescription)")
        }
    }

}

/// Vocabulary chips. Click one to edit what it sounds like; the variants are
/// replaced by the exact term after transcription.
struct VocabularyChips: View {
    @ObservedObject var settings: Settings
    @State private var editing: String?
    @State private var draft = ""
    @State private var wordLimit = 7

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 90), spacing: 6)], alignment: .leading, spacing: 6) {
            ForEach(settings.vocabulary.prefix(wordLimit), id: \.self) { word in
                let variants = settings.vocabularySoundsLike[word] ?? []
                HStack(spacing: 4) {
                    Button {
                        draft = variants.joined(separator: ", ")
                        editing = word
                    } label: {
                        HStack(spacing: 3) {
                            Text(word).font(.system(size: 11)).foregroundStyle(DS.fg2).lineLimit(1)
                            if !variants.isEmpty {
                                Image(systemName: "waveform").font(.system(size: 8)).foregroundStyle(DS.brand)
                            }
                        }
                    }
                    .buttonStyle(.borderless)
                    .help(variants.isEmpty ? "Add how \(word) gets misheard" : "Sounds like: \(variants.joined(separator: ", "))")
                    .accessibilityLabel(variants.isEmpty ? word : "\(word), sounds like \(variants.joined(separator: ", "))")
                    .popover(isPresented: Binding(get: { editing == word }, set: { if !$0 { save(word) } })) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("\(word) sounds like").font(.system(size: 11, weight: .medium))
                            TextField("e.g. sídens, sí dens", text: $draft)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 220)
                                .onSubmit { save(word) }
                            Text("Comma-separated. Each is replaced by \(word).")
                                .font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                        .padding(12)
                    }
                    Button { settings.removeVocabulary(word) } label: {
                        Image(systemName: "xmark").font(.system(size: 7, weight: .bold))
                    }
                    .buttonStyle(.borderless).foregroundStyle(DS.fg3)
                    .accessibilityLabel("Remove \(word) from vocabulary")
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Capsule().fill(DS.surfaceHover))
                .contextMenu {
                    Button("Edit pronunciation") { draft = variants.joined(separator: ", "); editing = word }
                    Button("Remove", role: .destructive) { settings.removeVocabulary(word) }
                }
            }
            if settings.vocabulary.count > wordLimit {
                Button("Show more") { wordLimit += 7 }.buttonStyle(.link)
            }
        }
    }

    private func save(_ word: String) {
        guard editing == word else { return }
        let variants = Vocabulary.parse(draft).filter { $0.lowercased() != word.lowercased() }
        settings.vocabularySoundsLike[word] = variants.isEmpty ? nil : variants
        editing = nil
    }
}

/// Hold-to-talk key menu, styled like the microphone picker.
struct HotkeyPicker: View {
    @ObservedObject private var settings = Settings.shared

    var body: some View {
        Menu {
            ForEach(HotkeyChoice.allCases, id: \.self) { choice in
                if choice == .f13 { Divider() }
                Button { settings.hotkey = choice } label: {
                    HStack {
                        if settings.hotkey == choice { Image(systemName: "checkmark") }
                        Text(choice.title)
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "keyboard").font(.system(size: 11)).foregroundStyle(DS.fg2)
                Text(settings.hotkey.title).font(.system(size: 12)).foregroundStyle(DS.fg)
                Spacer()
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9)).foregroundStyle(DS.fg3)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: DS.radiusSm).fill(Color.white.opacity(0.06)))
        }
        .menuStyle(.borderlessButton)
        .accessibilityLabel("Dictation hotkey")
        .accessibilityValue(settings.hotkey.title)
        .accessibilityHint("Choose the key you hold to dictate")
    }
}
