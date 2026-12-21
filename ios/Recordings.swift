import AVFoundation
import ActivityKit
import HlasCore
import SwiftUI
import UniformTypeIdentifiers

/// Long recordings are a separate, explicit action. Normal dictations and
/// keyboard audio never enter this directory.
@MainActor final class AudioNotes: NSObject, ObservableObject, AVAudioRecorderDelegate {
    @Published private(set) var notes: [URL] = []
    @Published private(set) var activeSince: Date?
    @Published private(set) var preparing = false
    @Published private(set) var progress: Double?
    @Published private(set) var transcript = ""
    @Published private(set) var engineName = ""
    @Published var note = ""
    @Published var completedURL: URL?
    @Published private(set) var lastMeeting: UUID?
    private var activity: Activity<SessionActivity>?
    private var recorder: AVAudioRecorder?
    private var task: Task<Void, Never>?
    private var request = UUID()
    private let folder: URL
    var idle: Bool { activeSince == nil && !preparing && progress == nil }

    init(folder: URL = URL.applicationSupportDirectory.appendingPathComponent("Nahravky")) {
        self.folder = folder
        super.init()
        refresh()
        if folder.lastPathComponent == "Nahravky" {
            for stale in Activity<SessionActivity>.activities {
                Task { await stale.end(nil, dismissalPolicy: .immediate) }
            }
        }
    }

    func reload() { refresh() }

    private func refresh() {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder,
            includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles])) ?? []
        notes = urls.filter { $0.pathExtension == "m4a" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    func start() async {
        guard idle else { return }
        preparing = true
        defer { preparing = false }
        let id = UUID()
        request = id
        note = ""
        guard await AVAudioApplication.requestRecordPermission() else {
            note = "Povol mikrofon v nastavení iPhonu."
            return
        }
        guard request == id, UIApplication.shared.applicationState == .active else { return }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var directory = folder
            var attributes = URLResourceValues()
            attributes.isExcludedFromBackup = true
            try directory.setResourceValues(attributes)
            let stamp = DateFormatter()
            stamp.dateFormat = "yyyy-MM-dd HH.mm.ss"
            stamp.locale = Locale(identifier: "en_US_POSIX")
            let name = "Hlas " + stamp.string(from: Date()) + " " + id.uuidString.prefix(6) + ".m4a"
            let url = folder.appendingPathComponent(String(name))
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .default, options: [.allowBluetoothHFP])
            try session.setActive(true)
            let device = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000
            ])
            device.delegate = self
            guard device.prepareToRecord() else { throw PhoneError("Chybí místo pro nahrávku.") }
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUnlessOpen],
                                                 ofItemAtPath: url.path)
            guard device.record() else { throw PhoneError("Nahrávání se nepodařilo spustit.") }
            recorder = device
            let began = Date()
            activeSince = began
            lastMeeting = nil
            transcript = ""
            if ActivityAuthorizationInfo().areActivitiesEnabled {
                let content = ActivityContent(state: SessionActivity.ContentState(since: began), staleDate: nil)
                activity = try? Activity.request(attributes: SessionActivity(id: id), content: content, pushType: nil)
            }
        } catch {
            releaseMic()
            note = error.localizedDescription
        }
    }

    func stop(session: String? = nil, interrupted: Bool = false) {
        guard session == nil || session == request.uuidString, let device = recorder else { return }
        device.delegate = nil
        device.stop()
        complete(device.url, interrupted: interrupted)
    }

    private func releaseMic() {
        if let activity {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
            self.activity = nil
        }
        recorder = nil
        activeSince = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func complete(_ url: URL, interrupted: Bool = false) {
        releaseMic()
        refresh()
        if interrupted {
            note = "Nahrávání se přerušilo. Zkontroluj uložený soubor."
        } else if !UIApplication.shared.isProtectedDataAvailable || ((try? AVAudioFile(forReading: url).length) ?? 0) > 0 {
            completedURL = url
            note = "Uloženo v telefonu."
        } else {
            note = "Nahrávku se nepodařilo dokončit. Zkontroluj volné místo."
        }
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor in
            guard self.recorder === recorder else { return }
            self.complete(recorder.url, interrupted: !flag)
            if !flag { self.note = "Nahrávání skončilo předčasně. Zkontroluj soubor." }
        }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        Task { @MainActor in
            guard self.recorder === recorder else { return }
            self.stop(interrupted: true)
            self.note = "Chyba ukládání zvuku. Zkontroluj soubor."
        }
    }

    func remove(_ url: URL) {
        guard idle && notes.contains(url) else { return }
        do {
            try FileManager.default.removeItem(at: url)
            refresh()
            note = "Nahrávka smazána."
        } catch { note = "Soubor se nepodařilo smazat." }
    }

    func cancel() {
        request = UUID()
        task?.cancel()
        task = nil
        progress = nil
        if activeSince != nil { stop() }
    }

    func transcribe(_ file: URL, book: MeetingBook, folder: String, localOnly: Bool = false) {
        guard idle else { return }
        let config = PhonePreferences()
        guard !localOnly || config.mode == .local else { return }
        lastMeeting = nil
        let id = UUID()
        request = id
        engineName = config.display
        progress = 0
        transcript = ""
        note = ""
        task = Task {
            let security = file.startAccessingSecurityScopedResource()
            defer {
                if security { file.stopAccessingSecurityScopedResource() }
                if request == id { progress = nil; task = nil }
            }
            do {
                let engine = try await config.engineForTranscription()
                try Task.checkCancellation()
                let owner = self
                let result = try await AudioFileImporter.meeting(file, with: engine,
                    language: config.mode == .local ? config.language : config.preferred.singleHint,
                    prompt: config.words.joined(separator: ", "), keepAlive: 0,
                    blockSeconds: config.mode == .local ? 50 : 120, speakers: !UserDefaults.standard.bool(forKey: "skipSpeakerLabels")) { [weak owner] value in
                        guard let owner else { return }
                        Task { @MainActor in
                            if owner.request == id, owner.progress != nil { owner.progress = value }
                        }
                    }
                try Task.checkCancellation()
                guard request == id else { return }
                transcript = Hallucinations.filter(result.0)
                guard !transcript.isEmpty else { note = "Nerozpoznal jsem řeč. Původní soubor zůstává u tebe."; return }
                var item = await book.create(transcript, duration: result.1, folder: folder)
                try Task.checkCancellation()
                guard request == id else { return }
                item.turns = result.2?.turns
                item.uncertainSpeakers = result.2?.uncertain
                if book.save(item) {
                    lastMeeting = item.id
                    note = "Zápis je uložený v telefonu."
                    transcript = ""
                }
            } catch {
                if request == id { note = error.localizedDescription }
            }
        }
    }
}

enum MeetingPage: String, CaseIterable {
    case recordings, library, stats
    var name: String {
        switch self {
        case .recordings: "Nahrávky"
        case .library: "Zápisy"
        case .stats: "Přehled"
        }
    }
}

struct RecordingsView: View {
    @ObservedObject var model: AudioNotes
    @ObservedObject var book: MeetingBook
    @State var page: MeetingPage
    @State private var remove: URL?
    @State private var importing = false
    @AppStorage("skipSpeakerLabels") private var skipSpeakerLabels = false
    @State private var chosen: URL?
    @State private var selected: Meeting?
    @State private var folder = ""
    @AppStorage("meetingAutoLocal") private var auto = true
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(spacing: 0) {
            if model.idle {
                Picker("Sekce", selection: $page) {
                    ForEach(MeetingPage.allCases, id: \.self) { Text($0.name).tag($0) }
                }.pickerStyle(.segmented).padding(.horizontal, 18)
            }
            ScrollView {
                VStack(spacing: 16) {
                    switch page {
                    case .recordings: recorder
                    case .library: MeetingShelf(book: book, selected: $selected)
                    case .stats: StatsPanel(book: book)
                    }
                }
                .id(page)
                .transition(reduced ? .opacity : .focus)
                .frame(maxWidth: 620).padding(18)
            }.animation(reduced ? nil : .smooth(duration: 0.26), value: page)
        }
        .background { Palette.ink.ignoresSafeArea(); Aurora(active: model.activeSince != nil || model.progress != nil).ignoresSafeArea() }
        .navigationTitle(page == .stats ? "Přehled" : "Schůzky")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(!model.idle)
        .navigationDestination(isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } })) {
            if let selected {
                MeetingDetail(book: book, item: selected).background(Palette.ink.ignoresSafeArea())
            }
        }
        .alert("Smazat nahrávku z telefonu?", isPresented: Binding(
            get: { remove != nil }, set: { if !$0 { remove = nil } }
        ), presenting: remove) { url in
            Button("Smazat", role: .destructive) { model.remove(url) }
            Button("Ponechat", role: .cancel) {}
        } message: { _ in Text("Uložené zápisy zůstanou v knihovně.") }
        .confirmationDialog("Přepis · " + PhonePreferences().display,
            isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }),
            titleVisibility: .visible, presenting: chosen) { url in
                Button("Přepsat a uložit zápis") { model.transcribe(url, book: book, folder: folder) }
                Button("Zrušit", role: .cancel) {}
            } message: { _ in
                Text(PhonePreferences().mode.details + " " + (PhonePreferences().mode == .local ?
                    "Přepis zůstane v telefonu." : "Celý soubor se odešle po částech. Může se započítat do limitu nebo ceny API."))
            }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio]) { result in
            switch result {
            case .success(let url): chosen = url
            case .failure(let error): model.note = error.localizedDescription
            }
        }
        .task { await book.load() }
        .onReceive(NotificationCenter.default.publisher(for: .stopHlasSession)) { event in
            if let id = event.object as? String { model.stop(session: id) }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { event in
            if (event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue {
                model.stop(interrupted: true)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification)) { _ in
            model.stop(interrupted: true)
        }
        .onChange(of: model.completedURL) { runLocalIfNeeded() }
        .onChange(of: phase) {
            if phase == .active { model.reload(); runLocalIfNeeded() }
            if phase == .background && model.progress != nil {
                model.cancel()
                model.note = "Přepis přerušen. Zkus ho znovu s otevřeným Hlasem."
            }
        }
    }

    private func runLocalIfNeeded() {
        guard phase == .active, let url = model.completedURL, model.idle else { return }
        model.completedURL = nil
        guard auto, PhonePreferences().mode == .local else { return }
        model.transcribe(url, book: book, folder: folder, localOnly: true)
    }

    @ViewBuilder private var recorder: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let time = model.activeSince {
                VStack(spacing: 18) {
                    Image(systemName: "waveform").font(.largeTitle).symbolEffect(.variableColor, isActive: !reduced)
                    Text("Nahrávám schůzku").font(.headline)
                    Text(time, style: .timer).monospacedDigit().font(.system(size: 48, weight: .medium))
                    Text("Nahrávání pokračuje i po zamknutí.").font(.subheadline)
                    Button("Zastavit a uložit") { model.stop() }.buttonStyle(PrimaryButton())
                }.multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 30)
            } else if let progress = model.progress {
                Text("Připravuju zápis").font(.title2.bold())
                ProgressView(value: progress) { Text(model.engineName) }
                Text("Nech Hlas otevřený, dokud přepis neskončí.").font(.subheadline)
                Button("Zrušit přepis") { model.cancel() }.frame(minHeight: 44)
            } else {
                Text("Nová schůzka").font(.custom("Satoshi-Bold", size: 29, relativeTo: .title))
                Text("I na 2 nebo 3 hodiny. Mikrofon nahrává místnost i při zamčeném displeji. Počítej s přibližně 45 MB za hodinu. Nejdřív se domluv s ostatními, že můžeš nahrávat.")
                    .font(.subheadline).foregroundStyle(Palette.text.opacity(0.82))
                HStack {
                    Image(systemName: "folder")
                    TextField("Složka zápisu", text: $folder)
                    if !book.folders.isEmpty {
                        Menu {
                            ForEach(book.folders, id: \.self) { name in Button(name) { folder = name } }
                        } label: { Image(systemName: "chevron.down") }
                    }
                }.padding(13).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
                if PhonePreferences().mode == .gemini {
                    Toggle("Rozlišit mluvčí přes Gemini", isOn: Binding(
                        get: { !skipSpeakerLabels }, set: { skipSpeakerLabels = !$0 }))
                    Text("Až 8 hlasů v každé části. Překryvy mohou mírně zvýšit cenu přepisu.")
                        .font(.footnote)
                }
                if PhonePreferences().mode == .local {
                    Toggle("Po uložení přepsat na iPhonu", isOn: $auto).font(.subheadline)
                } else {
                    Text("Před odesláním zvuku k přepisu si vyžádám potvrzení.").font(.footnote)
                }
                Button { Task { await model.start() } } label: {
                    Label("Začít nahrávat schůzku", systemImage: "record.circle")
                }.buttonStyle(PrimaryButton()).disabled(model.preparing)
                Button { importing = true } label: {
                    Label("Přepsat ze Souborů", systemImage: "folder").frame(maxWidth: .infinity, minHeight: 44)
                }.disabled(model.preparing)
            }
            if !model.note.isEmpty { Text(model.note).font(.subheadline) }
            if !book.warning.isEmpty { Text(book.warning).foregroundStyle(.primary) }
            if let last = model.lastMeeting, let item = book.meetings.first(where: { $0.id == last }) {
                Button { selected = item } label: {
                    Label("Otevřít zápis a úkoly", systemImage: "checklist").frame(minHeight: 44)
                }.disabled(!model.idle)
            } else if !model.transcript.isEmpty, !book.warning.isEmpty {
                ShareLink(item: model.transcript) { Label("Zachránit text", systemImage: "square.and.arrow.up") }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18).modifier(Frost(radius: 26))
        if !model.notes.isEmpty && model.idle {
            Text("V telefonu").font(.headline).frame(maxWidth: .infinity, alignment: .leading)
            LazyVStack(spacing: 12) {
                ForEach(model.notes, id: \.self) { url in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(String(url.deletingPathExtension().lastPathComponent.dropLast(7)))
                            .font(.subheadline.weight(.medium))
                        HStack {
                            ShareLink(item: url) { Label("Sdílet", systemImage: "square.and.arrow.up") }
                            Spacer()
                            Button("Přepsat") { chosen = url }
                            Button { remove = url } label: {
                                Image(systemName: "trash").frame(width: 44, height: 44)
                            }.accessibilityLabel("Smazat nahrávku")
                        }
                    }.padding(15).background(Palette.panel, in: RoundedRectangle(cornerRadius: 18))
                }
            }
        }
    }
}
