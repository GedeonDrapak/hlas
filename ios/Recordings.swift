import AVFoundation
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
    private var recorder: AVAudioRecorder?
    private var task: Task<Void, Never>?
    private var request = UUID()
    private let folder: URL
    var idle: Bool { activeSince == nil && !preparing && progress == nil }

    init(folder: URL = URL.applicationSupportDirectory.appendingPathComponent("Nahravky")) {
        self.folder = folder
        super.init()
        refresh()
    }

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
            activeSince = Date()
        } catch {
            releaseMic()
            note = error.localizedDescription
        }
    }

    func stop() {
        guard let device = recorder else { return }
        device.delegate = nil
        device.stop()
        complete(device.url)
    }

    private func releaseMic() {
        recorder = nil
        activeSince = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func complete(_ url: URL) {
        releaseMic()
        refresh()
        if let file = try? AVAudioFile(forReading: url), file.length > 0 {
            note = "Uloženo v telefonu."
        } else {
            note = "Nahrávku se nepodařilo dokončit. Zkontroluj volné místo."
        }
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor in
            guard self.recorder === recorder else { return }
            self.complete(recorder.url)
            if !flag { self.note = "Nahrávání skončilo předčasně. Zkontroluj soubor." }
        }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        Task { @MainActor in
            guard self.recorder === recorder else { return }
            self.stop()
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

    func transcribe(_ file: URL) {
        guard idle else { return }
        let config = PhonePreferences()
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
                let result = try await AudioFileImporter.transcribe(file, with: engine,
                    language: config.mode == .local ? config.language : config.preferred.singleHint,
                    prompt: config.words.joined(separator: ", "), keepAlive: 0,
                    blockSeconds: config.mode == .local ? 50 : 120) { [weak owner] value in
                        guard let owner else { return }
                        Task { @MainActor in
                            if owner.request == id, owner.progress != nil { owner.progress = value }
                        }
                    }
                try Task.checkCancellation()
                guard request == id else { return }
                transcript = Hallucinations.filter(result.0)
                if transcript.isEmpty { note = "Nerozpoznal jsem řeč. Původní soubor zůstává u tebe." }
            } catch {
                if request == id { note = error.localizedDescription }
            }
        }
    }
}

struct RecordingsView: View {
    @StateObject private var model = AudioNotes()
    @State private var remove: URL?
    @State private var importing = false
    @State private var chosen: URL?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        List {
            Section {
                if let time = model.activeSince {
                    HStack {
                        Image(systemName: "record.circle.fill").foregroundStyle(Palette.green)
                        Text("Nahrávám")
                        Spacer()
                        Text(time, style: .timer).monospacedDigit()
                    }.font(.headline)
                    Button("Zastavit a uložit") { model.stop() }.buttonStyle(PrimaryButton())
                } else if let progress = model.progress {
                    ProgressView(value: progress) { Text("Přepisuju · " + model.engineName) }
                    Button("Zrušit přepis") { model.cancel() }
                } else {
                    Button { Task { await model.start() } } label: {
                        Label("Nahrát do telefonu", systemImage: "record.circle")
                    }.buttonStyle(PrimaryButton()).disabled(model.preparing)
                    Button { importing = true } label: {
                        Label("Přepsat ze Souborů", systemImage: "folder").frame(minHeight: 44)
                    }.disabled(model.preparing)
                }
                if !model.note.isEmpty { Text(model.note).font(.footnote) }
            } footer: {
                Text("Dlouhé nahrávky se ukládají do Hlasu jako M4A i se zamčeným displejem. Zvuk můžeš sdílet s počítačem nebo přepsat tady. Běžné diktáty se sem neukládají.")
            }
            if !model.transcript.isEmpty {
                Section("Přepis") {
                    Text(model.transcript).textSelection(.enabled)
                    ShareLink(item: model.transcript) { Label("Sdílet text", systemImage: "square.and.arrow.up") }
                }
            }
            if !model.notes.isEmpty {
                Section("V telefonu") {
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
                            }.buttonStyle(.borderless)
                        }
                    }.disabled(!model.idle)
                }
            }
        }
        .navigationTitle("Diktafon")
        .navigationBarBackButtonHidden(!model.idle)
        .scrollContentBackground(.hidden).background(Palette.ink.ignoresSafeArea())
        .alert("Smazat nahrávku z telefonu?", isPresented: Binding(
            get: { remove != nil }, set: { if !$0 { remove = nil } }
        ), presenting: remove) { url in
            Button("Smazat", role: .destructive) { model.remove(url) }
            Button("Ponechat", role: .cancel) {}
        }
        .confirmationDialog("Přepis · " + PhonePreferences().display,
            isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }),
            titleVisibility: .visible, presenting: chosen) { url in
                Button("Přepsat") { model.transcribe(url) }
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
        .onDisappear { model.cancel() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { event in
            if (event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue {
                model.stop()
            }
        }
        .onChange(of: phase) {
            if phase == .background && model.progress != nil {
                model.cancel()
                model.note = "Přepis přerušen. Zkus ho znovu s otevřeným Hlasem."
            }
        }
    }
}
