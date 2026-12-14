import AppKit
import AVFoundation
import AVKit
import Combine
import HlasCore
import SwiftUI

@MainActor final class MacMeetings: NSObject, ObservableObject, AVAudioRecorderDelegate {
    enum Page: String, CaseIterable { case record = "Record", notes = "Notes", stats = "Overview" }
    static let shared = MacMeetings()
    let book = MeetingBook()
    let root = URL.applicationSupportDirectory.appendingPathComponent("Hlas/Recordings")
    @Published var page = Page.record
    @Published var includeSystem = MacMeetings.preferredSource(in: .standard) {
        didSet { UserDefaults.standard.set(includeSystem, forKey: "meetingIncludeSystem") }
    }
    nonisolated static func preferredSource(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: "meetingIncludeSystem") as? Bool ?? true
    }
    private var recordingSource: Bool?
    private var automaticProvider: String?
    @Published var automaticRemote = UserDefaults.standard.string(forKey: "autoMeetingProvider") ?? "" {
        didSet { UserDefaults.standard.set(automaticRemote, forKey: "autoMeetingProvider") }
    }
    var providerID: String { offline ? "local" : Settings.shared.engine.rawValue }

    func requestAutomaticRemote() {
        let id = providerID
        guard !offline else { return }
        let alert = NSAlert()
        alert.messageText = "Automatically transcribe future meetings with " + provider + "?"
        alert.informativeText = "When you stop a meeting, Hlas will send the full audio to this provider and save the notes on this Mac. Usage limits and charges may apply. You can turn this off in Meetings."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Enable Automatic Transcription")
        if alert.runModal() == .alertSecondButtonReturn, id == providerID { automaticRemote = id }
    }
    var sourceLabel: String { (recordingSource ?? includeSystem) ? "Mac + Mic" : "Mic only" }
    @Published var folder = ""
    @Published var selected: Meeting?
    @Published var message = ""
    @Published private(set) var started: Date?
    @Published private(set) var configuring = false
    @Published private(set) var progress: Double?
    @Published private(set) var audio: [URL] = []
    private var device: AVAudioRecorder?
    private var capture: MeetingCapture?
    private var current: URL?
    private var window: NSWindow?
    private var idleAssertion: NSObjectProtocol?
    private var job: Task<Void, Never>?
    private var request = UUID()
    private var privacy: AnyCancellable?
    var stateChanged: ((Bool) -> Void)?
    var mayRecord: (() -> Bool)?
    var ownsMic: Bool { started != nil || configuring }
    var busy: Bool { ownsMic || progress != nil }
    var offline: Bool { Settings.shared.offlineOnly || Settings.shared.engine == .local }
    var provider: String { offline ? "Local Whisper" : Settings.shared.engine.displayName }

    func show(_ destination: Page = .record) {
        if !busy { page = destination; selected = nil }
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 590, height: 690),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable],
                             backing: .buffered, defer: false)
            w.title = "Hlas · Meetings"
            w.isReleasedWhenClosed = false
            w.minSize = NSSize(width: 475, height: 470)
            w.appearance = NSAppearance(named: .darkAqua)
            w.contentView = NSHostingView(rootView: MeetingsView(model: self, book: book))
            w.center()
            window = w

        }
        if !ownsMic { refresh() }
        Task { await book.load() }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private var playback: RecordingPlayer?

    func savedAudio() -> [URL] {
        RecordingList.files(in: root, excluding: current)
    }

    private func refresh() {
        audio = savedAudio()
    }

    func recentRecordings() -> [URL] {
        Array(RecordingList.files(in: root, excluding: current).prefix(5))
    }

    func play(_ url: URL) {
        guard !ownsMic else { return }
        guard RecordingList.files(in: root, excluding: current).contains(url),
              (try? AVAudioFile(forReading: url).length) ?? 0 > 0 else {
            message = "Recording unavailable. Check the original file."
            show()
            return
        }
        playback?.close()
        playback = RecordingPlayer(url)
        playback?.show()
    }

    func showRecordingsFolder() {
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            NSWorkspace.shared.open(root)
        } catch { message = error.localizedDescription; show() }
    }

    func quickStart(system: Bool) async {
        guard !busy else { return }
        page = .record
        selected = nil
        await start(system: system)
        if started == nil { show() }
    }

    func start(system: Bool? = nil) async {
        guard !busy else { return }
        guard mayRecord?() == true else { message = "Finish your current dictation first."; return }
        playback?.close()
        let useSystem = system ?? includeSystem
        automaticProvider = offline ? (UserDefaults.standard.bool(forKey: "skipLocalMeetingNotes") ? nil : "local")
            : (automaticRemote == providerID ? providerID : nil)
        configuring = true
        defer { configuring = false }
        let id = UUID()
        request = id
        message = ""
        guard await AudioRecorder.requestPermission() else {
            message = "Allow Hlas to use your microphone in System Settings."
            return
        }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            var directory = root
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
            let stamp = DateFormatter()
            stamp.locale = Locale(identifier: "en_US_POSIX")
            stamp.dateFormat = "yyyy-MM-dd HH.mm.ss"
            let name = stamp.string(from: Date()) + " " + id.uuidString.prefix(6) + ".m4a"
            let file = root.appendingPathComponent(String(name))
            current = file
            if useSystem {
                let capture = MeetingCapture { [weak self] error in
                    Task { @MainActor in
                        guard let self, self.request == id else { return }
                        await self.stop(reason: error.localizedDescription)
                    }
                }
                self.capture = capture
                try await capture.start(file)
            } else {
                let device = try AVAudioRecorder(url: file, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000])
                device.delegate = self
                guard device.record() else { throw MeetingMixer.Failure.audio }
                self.device = device
            }
            recordingSource = useSystem
            started = Date()
            idleAssertion = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                                  reason: "Recording a meeting in Hlas")
            stateChanged?(true)
        } catch {
            capture = nil
            current = nil
            message = error.localizedDescription + (useSystem ? " Check Screen & System Audio Recording or choose microphone only." : "")
            refresh()
        }
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor in
            guard device === recorder else { return }
            await stop(reason: "The recording ended unexpectedly. Check the saved file.")
        }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        Task { @MainActor in
            guard device === recorder else { return }
            await stop(reason: error?.localizedDescription ?? "Audio encoding failed.")
        }
    }

    func stop(reason: String? = nil, onQuit: Bool = false) async {
        guard started != nil, let file = current, !configuring else { return }
        configuring = true
        var issue = reason
        if let capture {
            do {
                if try await !capture.stop() { issue = "Only one audio source was available. Review the saved file." }
            } catch { issue = error.localizedDescription }
        }
        if let device { device.delegate = nil; device.stop() }
        device = nil
        capture = nil
        current = nil
        started = nil
        recordingSource = nil
        if let idleAssertion { ProcessInfo.processInfo.endActivity(idleAssertion) }
        idleAssertion = nil
        stateChanged?(false)
        configuring = false
        refresh()
        guard issue == nil else { message = issue ?? ""; return }
        message = "Saved on this Mac."
        guard !onQuit else { return }
        // Directory enumeration can canonicalize /var and /tmp. Resolve
        // the completed file through the same list used for manual picks.
        guard let savedFile = RecordingList.completed(file, in: audio) else {
            message = "Could not locate the saved recording. Check the Recordings folder."
            return
        }
        if let automaticProvider, automaticProvider == providerID,
           offline ? LocalWhisper.modelExists : automaticRemote == providerID {
            transcribe(savedFile, localOnly: offline)
        } else if !offline && automaticRemote.isEmpty {
            // The first stop also covers recordings started in the menu bar.
            let id = providerID
            let alert = NSAlert()
            alert.messageText = "Transcribe with " + provider + "?"
            alert.informativeText = "Your recording is saved. Transcription sends the entire audio to this provider. Usage limits and charges may apply."
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Automatically send future meetings to this provider when I stop"
            alert.addButton(withTitle: "Keep Audio Only")
            alert.addButton(withTitle: "Transcribe and Save")
            NSApp.activate(ignoringOtherApps: true)
            let choice = alert.runModal()
            guard providerID == id else { return }
            guard choice == .alertSecondButtonReturn else { automaticRemote = "manual"; return }
            if alert.suppressionButton?.state == .on { automaticRemote = id }
            transcribe(savedFile, localOnly: false)
        }
    }

    func trash(_ url: URL) {
        guard !busy, audio.contains(url) else { return }
        do { try FileManager.default.trashItem(at: url, resultingItemURL: nil); refresh() }
        catch { message = error.localizedDescription }
    }

    func cancelTranscription() {
        guard job != nil else { return }
        request = UUID()
        job?.cancel()
        job = nil
        progress = nil
        message = "Transcription cancelled. Your audio is still on this Mac."
    }

    func transcribe(_ file: URL, localOnly: Bool) {
        guard !busy, savedAudio().contains(file), !localOnly || offline else { return }
        if privacy == nil {
            privacy = Settings.shared.$offlineOnly.dropFirst().filter { $0 }.sink { [weak self] _ in
                self?.cancelTranscription()
            }
        }
        let settings = Settings.shared
        let isLocal = offline
        let engine = TranscriberFactory.make()
        let languages = settings.languagePreferences
        let prompt = settings.vocabularyPrompt
        let folder = self.folder
        let keep = settings.modelKeepAliveSeconds
        let id = UUID()
        request = id
        progress = 0
        message = ""
        job = Task {
            defer { if request == id { progress = nil; job = nil } }
            do {
                let owner = self
                let result = try await AudioFileImporter.transcribe(file, with: engine,
                    language: languages.singleHint, prompt: prompt, keepAlive: isLocal ? max(30, keep) : keep,
                    blockSeconds: isLocal ? 90 : 120) { [weak owner] value in
                        guard let owner else { return }
                        Task { @MainActor in if owner.request == id, owner.progress != nil { owner.progress = value } }
                    }
                try Task.checkCancellation()
                let clean = Hallucinations.filter(result.0)
                guard !clean.isEmpty else { message = "No speech found. Your recording is saved."; return }
                var item = await book.create(clean, duration: result.1, folder: folder)
                item.recordingName = file.lastPathComponent
                try Task.checkCancellation()
                guard request == id else { return }
                if book.save(item) {
                    message = "Transcript saved in Notes."
                    page = .notes
                    selected = item
                } else {
                    ResultWindow.shared.show(text: clean, original: clean, message: book.warning)
                }
            } catch { if request == id { message = error.localizedDescription } }
        }
    }
}

private struct MeetingsView: View {
    @ObservedObject var model: MacMeetings
    @ObservedObject var book: MeetingBook
    @ObservedObject private var settings = Settings.shared
    @AppStorage("skipLocalMeetingNotes") private var skip = false
    @State private var selectedFile: URL?
    @State private var selectedProvider = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                HlasMark().fill(DS.brand).frame(width: 18, height: 24)
                Text("Meetings").font(DS.text(21, weight: .bold))
                Spacer()
                if model.selected != nil {
                    Button("Back to notes") { model.selected = nil }
                } else {
                    Picker("Section", selection: $model.page) {
                        ForEach(MacMeetings.Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 245).disabled(model.busy)
                }
            }.padding(20)
            Divider()
            if let selected = model.selected {
                MeetingDetail(book: book, item: selected).id(selected.id)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        switch model.page {
                        case .record: recorder
                        case .notes: MeetingShelf(book: book, selected: $model.selected)
                        case .stats: StatsPanel(book: book)
                        }
                    }.frame(maxWidth: 650, alignment: .leading).padding(22)
                }
            }
        }
        .background {
            ZStack {
                DS.bg
                LinearGradient(colors: [DS.brand.opacity(model.started == nil ? 0.17 : 0.45), .clear],
                               startPoint: .topTrailing, endPoint: .center)
            }
        }
        .tint(DS.brand)
        .alert("Send this recording to " + selectedProvider + "?", isPresented: Binding(
            get: { selectedFile != nil }, set: { if !$0 { selectedFile = nil } }), presenting: selectedFile) { file in
            Button("Transcribe") {
                guard selectedProvider == model.provider else { model.message = "Provider changed. Choose the file again."; return }
                model.transcribe(file, localOnly: false)
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The full audio will be sent in parts. Provider charges or usage limits may apply. Notes are saved on this Mac.")
        }
    }

    private func choose(_ file: URL) {
        if model.offline { model.transcribe(file, localOnly: true) }
        else { selectedProvider = model.provider; selectedFile = file }
    }

    @ViewBuilder private var recorder: some View {
        VStack(alignment: .leading, spacing: 15) {
            if let start = model.started {
                Label("Recording · " + model.sourceLabel, systemImage: "waveform")
                    .foregroundStyle(DS.brand).font(DS.text(16, weight: .bold))
                Text(start, style: .timer).font(.system(size: 36, weight: .medium, design: .rounded)).monospacedDigit()
                Text("You can close this window. Stop recording from the Hlas menu.").foregroundStyle(DS.fg2)
                Button("Stop and save") { Task { await model.stop() } }.disabled(model.configuring)
            } else if let progress = model.progress {
                Text("Preparing meeting notes").font(.headline)
                ProgressView(value: progress)
                Button("Cancel transcription") { model.cancelTranscription() }
            } else {
                Text("New recording").font(DS.text(23, weight: .bold))
                Picker("Audio", selection: $model.includeSystem) {
                    Text("Microphone").tag(false)
                    Text("Mac + Mic").tag(true)
                }.pickerStyle(.segmented).disabled(model.configuring)
                Text(model.includeSystem ?
                    "Includes other people on the call and all Mac sounds. Use headphones and mute notifications. Hlas saves audio only. Get everyone’s permission first." :
                    "For a meeting in the room. Get everyone’s permission before you record. Audio stays on this Mac until you choose to send it.")
                    .foregroundStyle(DS.fg2).fixedSize(horizontal: false, vertical: true)
                TextField("Folder for notes", text: $model.folder).textFieldStyle(.roundedBorder)
                if model.offline && LocalWhisper.modelExists {
                    Toggle("Create notes with local Whisper when I stop", isOn: Binding(get: { !skip }, set: { skip = !$0 }))
                } else if model.offline {
                    Text("Download Whisper in Settings to transcribe locally.").foregroundStyle(DS.fg2)
                } else {
                    Toggle("Transcribe and save notes when I stop", isOn: Binding(
                        get: { model.automaticRemote == model.providerID },
                        set: { if $0 { model.requestAutomaticRemote() } else { model.automaticRemote = "manual" } }
                    )).disabled(model.configuring)
                    Text(model.automaticRemote == model.providerID ? "Full audio will go to " + model.provider + "." :
                        "Audio stays on this Mac unless you approve transcription with " + model.provider + ".")
                        .font(.callout).foregroundStyle(DS.fg2)
                }
                Button { Task { await model.start() } } label: {
                    Label(model.configuring ? "Preparing…" : "Record meeting", systemImage: "record.circle")
                        .font(DS.text(14, weight: .bold)).foregroundStyle(DS.bg)
                        .frame(maxWidth: .infinity, minHeight: 42)
                        .background(DS.brand, in: RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(.plain).disabled(model.configuring)
            }
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 19))
        if !model.message.isEmpty { Text(model.message).textSelection(.enabled) }
        if !model.audio.isEmpty && !model.busy {
            Text("On this Mac").font(.headline)
            LazyVStack(spacing: 9) {
                ForEach(model.audio, id: \.self) { file in
                    HStack {
                        Text(file.deletingPathExtension().lastPathComponent.dropLast(7)).lineLimit(1)
                        Spacer()
                        Button("Play") { model.play(file) }
                        Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                        if let saved = book.meetings.first(where: { $0.recordingName == file.lastPathComponent }) {
                            Button("Open notes") { model.page = .notes; model.selected = saved }
                                .contextMenu { Button("Transcribe again…") { choose(file) } }
                        } else {
                            Button("Transcribe") { choose(file) }
                        }
                        Button { model.trash(file) } label: { Image(systemName: "trash") }.help("Move recording to Trash")
                    }.padding(12).background(DS.surface, in: RoundedRectangle(cornerRadius: 13))
                }
            }
        }
    }
}

enum RecordingList {
    static func completed(_ file: URL, in recordings: [URL]) -> URL? {
        recordings.first { $0.lastPathComponent == file.lastPathComponent }
    }

    static func files(in root: URL, excluding current: URL?) -> [URL] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .creationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: root,
            includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)) ?? []
        return urls.compactMap { file -> (URL, Date)? in
            guard file.pathExtension.lowercased() == "m4a", file.lastPathComponent != current?.lastPathComponent,
                  let values = try? file.resourceValues(forKeys: keys),
                  values.isRegularFile == true, values.isSymbolicLink == false else { return nil }
            return (file, values.creationDate ?? .distantPast)
        }.sorted { $0.1 == $1.1 ? $0.0.lastPathComponent > $1.0.lastPathComponent : $0.1 > $1.1 }.map(\.0)
    }

    static func title(_ file: URL) -> String {
        let date = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate
        let label = date?.formatted(date: .abbreviated, time: .shortened) ?? file.deletingPathExtension().lastPathComponent
        guard let audio = try? AVAudioFile(forReading: file), audio.length > 0,
              audio.processingFormat.sampleRate > 0 else { return label }
        let seconds = Int((Double(audio.length) / audio.processingFormat.sampleRate).rounded())
        let length = seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds/3600, seconds/60%60, seconds%60)
            : String(format: "%d:%02d", seconds/60, seconds%60)
        return label + "  ·  " + length
    }
}

@MainActor private final class RecordingPlayer: NSObject, NSWindowDelegate {
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 80),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private let view = AVPlayerView()
    init(_ url: URL) {
        super.init()
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.title = RecordingList.title(url)
        window.contentView = view
        view.controlsStyle = .inline
        view.player = AVPlayer(url: url)
        window.center()
    }
    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        view.player?.play()
    }
    func close() { window.close() }
    func windowWillClose(_ notification: Notification) {
        view.player?.pause()
        view.player = nil
    }
}
