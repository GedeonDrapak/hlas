import AppKit
import AVFoundation
#if canImport(HlasSpeakers)
import HlasSpeakers
#endif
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
    /// The provider the user allowed to receive audio during a meeting.
    /// Local Whisper needs no permission: nothing leaves the Mac.
    @Published var liveRemote = UserDefaults.standard.string(forKey: "liveMeetingProvider") ?? "" {
        didSet { UserDefaults.standard.set(liveRemote, forKey: "liveMeetingProvider") }
    }
    @Published var liveOn = UserDefaults.standard.object(forKey: "meetingLiveTranscript") as? Bool ?? true {
        didSet { UserDefaults.standard.set(liveOn, forKey: "meetingLiveTranscript") }
    }
    /// Streaming, instead of a request after every phrase.
    var liveAsYouSpeak: Bool { TranscriberFactory.liveSource() != nil }
    /// Who gets the audio of the live transcript.
    var liveReceiver: String {
        guard liveAsYouSpeak else { return provider }
        if Settings.shared.engine == .elevenlabs { return "ElevenLabs (Scribe v3 Live)" }
        return Settings.shared.engine == .hlasCloud ? L("Google or Groq through Hlas Cloud") : "Google (Gemini)"
    }
    var liveSupported: Bool { Feature.live.isReady(.shared) }
    var liveAllowed: Bool { liveOn && liveSupported && (offline || liveRemote == providerID) }
    /// Kept after the stop until the notes are saved, so the user can still read it.
    @Published private(set) var liveText: LiveMeetingTranscript?
    @Published private(set) var finishingLive = false
    private var liveFile: String?
    private var liveLength = 0.0
    private var livePrivacy: AnyCancellable?

    /// Waits for an answer in the floating panel. Nothing is sent until then,
    /// and the meeting can be paused and stopped as usual.
    @Published private(set) var liveQuestion: LiveMeetingTranscript?

    func answerLive(_ yes: Bool) {
        guard let transcript = liveQuestion else { return }
        withAnimation(.easeOut(duration: 0.2)) {
            liveQuestion = nil
            if yes, liveSupported, !offline, transcript.provider == provider {
                liveRemote = providerID
                liveOn = true
                liveHidden = false
                liveText = transcript
                transcript.begin()
            } else {
                transcript.cancel()
                if !yes { liveOn = false }
            }
        }
        dock(corner)
    }

    func enableLive() {
        guard liveSupported else { return }
        if offline || liveRemote == providerID { liveOn = true; return }
        let id = providerID
        let alert = NSAlert()
        alert.messageText = L("Show a live transcript with %@?", provider)
        alert.informativeText = L("While you record, Hlas sends the meeting audio to %@. For the final notes it can send the full recording once more. Usage limits and charges may apply. The recording and notes stay on this Mac.", liveReceiver)
        alert.addButton(withTitle: L("Cancel"))
        alert.addButton(withTitle: L("Show Live Transcript"))
        if alert.runModal() == .alertSecondButtonReturn, id == providerID { liveRemote = id; liveOn = true }
    }

    private func summarizeIfWanted(_ id: UUID) {
        // Automatic only with the provider the user turned it on for.
        guard let summarizer = SmartTextProcessor.summaries(),
              UserDefaults.standard.string(forKey: "meetingAutoSummaryProvider") == summarizer.provider else { return }
        let saved = UserDefaults.standard.string(forKey: "meetingSummaryPrompt") ?? ""
        let czech = InterfaceLanguage.code == "cs"
        book.summarize(id, instructions: saved.isEmpty ? MeetingSummaryRules.defaultInstructions(czech: czech) : saved,
                       with: summarizer, czech: czech)
    }

    /// Notes from the live transcript when the full recording is not
    /// transcribed, so what the user watched being written is never lost.
    private func saveLive(_ transcript: LiveMeetingTranscript, file: URL?, drain: Bool, announce: Bool) async {
        if drain {
            finishingLive = true
            await transcript.finish()
            finishingLive = false
        } else { transcript.cancel() }
        defer { if liveText === transcript { liveText = nil } }
        let text = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { transcript.discardBackup(); return }
        var item = await book.create(text, duration: liveLength, folder: folder)
        item.fromLive = true
        if let file {
            item.recordingName = file.lastPathComponent
            if let title = names.read(file) { item.title = title }
        }
        guard book.save(item) else { message = book.warning; return }
        transcript.discardBackup()
        if let file { names.remove(file) }
        summarizeIfWanted(item.id)
        guard announce else { return }
        message = "Notes saved from the live transcript. For speaker labels, choose Transcribe again on the recording."
        page = .notes
        selected = item
    }

    func requestAutomaticRemote() {
        let id = providerID
        guard !offline else { return }
        let alert = NSAlert()
        alert.messageText = L("Automatically transcribe future meetings with %@?", provider)
        alert.informativeText = L("When you stop a meeting, Hlas will send the full audio to this provider and save the notes on this Mac. Usage limits and charges may apply. You can turn this off in Meetings.")
        alert.addButton(withTitle: L("Cancel"))
        alert.addButton(withTitle: L("Enable Automatic Transcription"))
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
    /// AAC frames on disk while recording: readable after a crash or a full disk.
    private var live: URL?
    var recordingID: String? { started == nil ? nil : current?.lastPathComponent }
    private(set) var processingID: String?
    private(set) var lastRecordingID: String?
    private(set) var failedID: String?
    private var cleanupTask: Task<Void, Never>?

    func scheduleCleanup() {
        guard cleanupTask == nil else { return }
        cleanupTask = Task { [weak self] in
            await self?.recoverInterrupted()
            while !Task.isCancelled {
                await self?.cleanup()
                do { try await Task.sleep(for: .seconds(86_400)) } catch { return }
            }
        }
    }

    /// Recordings cut off by a crash or power loss.
    func recoverInterrupted() async {
        guard !ownsMic else { return }
        let root = root
        let count = await RecordingList.recover(in: root)
        if count > 0 {
            refresh()
            message = L("Recovered a recording that was interrupted.")
        }
        await recoverLiveBackups()
    }

    /// Live transcripts whose notes were never saved, after a crash or power loss.
    private func recoverLiveBackups() async {
        let backups = ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                                     options: .skipsHiddenFiles)) ?? [])
            .filter { $0.lastPathComponent.hasSuffix(".live.txt") }
        guard !backups.isEmpty else { return }
        await book.load()
        guard book.warning.isEmpty, !busy else { return }
        var recovered = 0
        for backup in backups {
            let text = ((try? String(contentsOf: backup, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let recording = backup.deletingPathExtension().deletingPathExtension().appendingPathExtension("m4a")
            if text.isEmpty || book.meetings.contains(where: { $0.recordingName == recording.lastPathComponent }) {
                try? FileManager.default.removeItem(at: backup)
                continue
            }
            let audio = try? AVAudioFile(forReading: recording)
            let seconds = audio.map { Double($0.length) / max(1, $0.processingFormat.sampleRate) } ?? 0
            var item = await book.create(text, duration: seconds, folder: "")
            item.fromLive = true
            if FileManager.default.fileExists(atPath: recording.path) { item.recordingName = recording.lastPathComponent }
            guard book.save(item) else { message = book.warning; return }
            try? FileManager.default.removeItem(at: backup)
            recovered += 1
        }
        if recovered > 0 { message = L("Recovered the live transcript of an interrupted meeting. It is in Notes.") }
    }

    private func cleanup() async {
        let since = UserDefaults.standard.double(forKey: "meetingCleanupSince")
        guard since > 0, !busy else { return }
        let root = root
        let candidates = await Task.detached(priority: .utility) {
            RecordingList.expired(in: root, since: Date(timeIntervalSince1970: since), now: Date())
        }.value
        guard !candidates.isEmpty else { return }
        await book.load()
        guard !busy, book.warning.isEmpty, playback == nil,
              UserDefaults.standard.double(forKey: "meetingCleanupSince") == since else { return }
        let safe = RecordingList.transcribedNames(book.meetings)
        for file in candidates where safe.contains(file.lastPathComponent) {
            do { try FileManager.default.trashItem(at: file, resultingItemURL: nil) }
            catch { message = "Could not move an old recording to Trash." }
        }
        refresh()
    }
    private var window: NSWindow? { SettingsWindow.shared.meetingWindow }
    private var compact: NSPanel?
    private var restoreAfterStop = false
    @Published private(set) var pausedAt: Date?

    func togglePause() {
        guard let start = started, !configuring else { return }
        if let began = pausedAt {
            if let device, !device.record() { message = "Could not resume recording."; return }
            capture?.setPaused(false)
            started = start.addingTimeInterval(Date().timeIntervalSince(began))
            pausedAt = nil
        } else {
            device?.pause()
            capture?.setPaused(true)
            liveText?.feed.flush()
            pausedAt = Date()
        }
    }

    @Published private(set) var collapsed = false
    /// The live transcript keeps running while hidden; only the panel shrinks.
    @Published private(set) var liveHidden = UserDefaults.standard.bool(forKey: "meetingLiveHidden")
    var showsLive: Bool { liveQuestion != nil || (liveText != nil && !liveHidden) }

    func toggleLiveVisible() {
        let motion: Animation? = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil :
            .timingCurve(0.22, 1, 0.36, 1, duration: 0.32)
        withAnimation(motion) { liveHidden.toggle() }
        UserDefaults.standard.set(liveHidden, forKey: "meetingLiveHidden")
        dock(corner)
    }
    @Published private(set) var corner = MeetingCorner(rawValue: UserDefaults.standard.string(forKey: "meetingCorner") ?? "") ?? .topRight
    private var displayObserver: AnyCancellable?

    func dock(_ target: MeetingCorner, on screen: NSScreen? = nil, animate: Bool = true) {
        guard let panel = compact, let display = screen ?? panel.screen ?? NSScreen.main else { return }
        corner = target
        UserDefaults.standard.set(target.rawValue, forKey: "meetingCorner")
        let frame = target.frame(in: display.visibleFrame, collapsed: collapsed, live: showsLive, liveButton: liveText != nil)
        if animate && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.32
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
                panel.animator().setFrame(frame, display: true)
            }
        } else { panel.setFrame(frame, display: true) }
    }

    func toggleCompact() {
        let motion: Animation? = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil :
            .timingCurve(0.22, 1, 0.36, 1, duration: 0.32)
        withAnimation(motion) { collapsed.toggle() }
        dock(corner)
    }

    func floatControls() {
        guard started != nil, let screen = window?.screen ?? NSScreen.main else { return }
        window?.orderOut(nil)
        if compact == nil {
            collapsed = false
            let panel = NSPanel(contentRect: corner.frame(in: screen.visibleFrame, collapsed: false, live: showsLive,
                                                          liveButton: liveText != nil),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.level = .floating
            panel.isMovableByWindowBackground = false
            panel.isOpaque = false
            panel.hasShadow = false
            panel.backgroundColor = .clear
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.appearance = NSAppearance(named: .darkAqua)
            let host = MeetingHost(rootView: FloatingMeetingRoot(model: self))
            host.sizingOptions = []
            panel.contentView = host
            compact = panel
            displayObserver = NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
                .sink { [weak self] _ in
                    guard let self else { return }
                    self.dock(self.corner, animate: false)
                }
        }
        compact?.orderFrontRegardless()
    }
    private var idleAssertion: NSObjectProtocol?
    private var job: Task<Void, Never>?
    private var request = UUID()
    private var privacy: AnyCancellable?
    var stateChanged: ((Bool) -> Void)?
    var mayRecord: (() -> Bool)?
    var ownsMic: Bool { started != nil || configuring }
    var busy: Bool { ownsMic || progress != nil || finishingLive }
    var offline: Bool { Settings.shared.offlineOnly || Settings.shared.engine == .local }
    var provider: String { offline ? "Local Whisper" : Settings.shared.engine.displayName }

    func show(_ destination: Page = .record) {
        guard let delegate = NSApp.delegate as? AppDelegate else { return }
        if !busy { page = destination; selected = nil }
        let alreadyVisible = window?.isVisible == true
        SettingsWindow.shared.show(appDelegate: delegate, pane: .meetings)
        if alreadyVisible { reloadLibrary() }
    }

    private var loadingLibrary = false
    func reloadLibrary() {
        if !ownsMic { refresh() }
        guard !loadingLibrary else { return }
        loadingLibrary = true
        Task {
            await book.load()
            loadingLibrary = false
        }
    }

    @Published private(set) var playback: RecordingPlayer?

    func closePlayer() {
        playback?.close()
        playback = nil
    }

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
        closePlayer()
        if window?.isVisible != true { show() }
        else { window?.makeKeyAndOrderFront(nil) }
        do {
            let player = try RecordingPlayer(url)
            playback = player
            player.toggle()
        } catch { message = "Could not play this recording." }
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
        // Live transcript is on by default. With a cloud engine the audio leaves
        // the Mac only after the user agrees once. The recording never waits for
        // that answer: the question comes once it runs.
        CloudAccount.shared.recheckIfEnded()
        closePlayer()
        let useSystem = system ?? includeSystem
        automaticProvider = offline ? (UserDefaults.standard.bool(forKey: "skipLocalMeetingNotes") ? nil : "local")
            : (automaticRemote == providerID ? providerID : nil)
        configuring = true
        defer { configuring = false }
        let id = UUID()
        request = id
        message = ""
        liveText?.cancel()
        liveText = nil
        var transcript: LiveMeetingTranscript?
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
            let live = file.deletingPathExtension().appendingPathExtension("aac")
            current = file
            self.live = live
            let microphone = AudioRecorder.chosenMicrophone()
            let asksForLive = liveOn && liveSupported && !offline && liveRemote != providerID
            if liveAllowed || asksForLive {
                let settings = Settings.shared
                transcript = LiveMeetingTranscript(source: TranscriberFactory.liveSource(), transcriber: TranscriberFactory.live(), provider: provider,
                    language: settings.languagePreferences.singleHint, prompt: settings.vocabularyPrompt,
                    keepAlive: max(120, settings.modelKeepAliveSeconds), backup: RecordingList.liveBackup(for: file), begin: !asksForLive)
                // Before the wait below: the permission prompt can stay open for a while.
                if let transcript, !offline { watchLivePrivacy(transcript) }
            }
            // AVAudioRecorder gives no samples to transcribe live.
            let source = microphone ?? (transcript == nil ? nil : AVCaptureDevice.default(for: .audio))
            if useSystem || source != nil {
                let feed = transcript?.feed
                let audio: (@Sendable (ArraySlice<Float>) -> Void)? = feed.map { feed in { @Sendable samples in feed.add(samples) } }
                let capture = MeetingCapture(audio: audio) { [weak self] error in
                    Task { @MainActor in
                        guard let self, self.request == id else { return }
                        await self.stop(reason: error.localizedDescription)
                    }
                }
                self.capture = capture
                if useSystem { try await capture.start(live, microphone: microphone?.uniqueID) }
                else if let source { try await capture.start(live, only: source) }
            } else {
                let device = try AVAudioRecorder(url: live, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000])
                device.delegate = self
                guard device.record() else { throw MeetingMixer.Failure.audio }
                self.device = device
            }
            recordingSource = useSystem
            // The settings may have changed while macOS asked for permission.
            if transcript?.provider == provider, transcript?.issue == nil {
                if asksForLive { liveQuestion = transcript } else { liveText = transcript }
            } else { transcript?.cancel() }
            started = Date()
            idleAssertion = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                                  reason: "Recording a meeting in Hlas")
            stateChanged?(true)
            restoreAfterStop = window?.isVisible == true
            floatControls()
        } catch {
            transcript?.cancel()
            livePrivacy = nil
            capture = nil
            current = nil
            if let live { try? FileManager.default.removeItem(at: live) }
            live = nil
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

    /// Audio for the live transcript stops at once when the user goes offline
    /// or picks another engine, also while the last phrases are still queued.
    private func watchLivePrivacy(_ transcript: LiveMeetingTranscript) {
        let engine = Settings.shared.engine
        livePrivacy = Settings.shared.$offlineOnly.dropFirst().filter { $0 }.map { _ in () }
            .merge(with: Settings.shared.$engine.dropFirst().filter { $0 != engine }.map { _ in () })
            .sink { [weak self, weak transcript] in
                transcript?.stop(because: "Live transcript stopped because you changed the transcription settings.")
                if let self, self.liveQuestion != nil {
                    self.liveQuestion = nil
                    self.dock(self.corner)
                }
            }
    }

    func stop(reason: String? = nil, onQuit: Bool = false) async {
        guard let began = started, let file = current, !configuring else { return }
        configuring = true
        defer { livePrivacy = nil }
        liveQuestion?.cancel()
        liveQuestion = nil
        liveLength = (pausedAt ?? Date()).timeIntervalSince(began)
        var issue = reason
        if let capture {
            do {
                if try await !capture.stop() { issue = "Only one audio source was available. Review the saved file." }
            } catch { issue = error.localizedDescription }
        }
        if let device { device.delegate = nil; device.stop() }
        device = nil
        capture = nil
        if let live, await !RecordingList.finish(live, as: file), issue == nil {
            issue = L("The recording could not be finished. Hlas will try again the next time it starts.")
        }
        live = nil
        current = nil
        // Everything recorded is on disk and handed over; queued phrases still finish.
        let transcript = liveText
        transcript?.feed.finish()
        liveFile = file.lastPathComponent
        started = nil
        recordingSource = nil
        pausedAt = nil
        compact?.orderOut(nil)
        compact?.contentView = nil
        compact = nil
        displayObserver = nil
        if let idleAssertion { ProcessInfo.processInfo.endActivity(idleAssertion) }
        idleAssertion = nil
        stateChanged?(false)
        configuring = false
        if restoreAfterStop && !onQuit { window?.orderFrontRegardless() }
        restoreAfterStop = false
        refresh()
        guard issue == nil else {
            message = issue ?? ""
            if let transcript {
                await saveLive(transcript, file: RecordingList.completed(file, in: audio), drain: !onQuit, announce: false)
            }
            // A meeting started from the menu bar or widget has no window to
            // read this in, and the user may still be talking.
            if !onQuit {
                NSSound.beep()
                page = .record
                selected = nil
                show()
            }
            return
        }
        message = "Saved on this Mac."
        guard !onQuit else {
            if let transcript {
                await saveLive(transcript, file: RecordingList.completed(file, in: audio), drain: false, announce: false)
            }
            return
        }
        // Directory enumeration can canonicalize /var and /tmp. Resolve
        // the completed file through the same list used for manual picks.
        guard let savedFile = RecordingList.completed(file, in: audio) else {
            message = "Could not locate the saved recording. Check the Recordings folder."
            if let transcript { await saveLive(transcript, file: nil, drain: true, announce: false) }
            return
        }
        lastRecordingID = savedFile.lastPathComponent
        if let automaticProvider, automaticProvider == providerID,
           offline ? LocalWhisper.modelExists : automaticRemote == providerID {
            // The full pass replaces the preview; stop it so the engine is free.
            transcript?.cancel()
            transcribe(savedFile, localOnly: offline)
            return
        } else if !offline && automaticRemote.isEmpty {
            // The first stop also covers recordings started in the menu bar.
            let id = providerID
            let alert = NSAlert()
            alert.messageText = L("Transcribe with %@?", provider)
            alert.informativeText = L("Your recording is saved. Transcription sends the entire audio to this provider. Usage limits and charges may apply.")
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = L("Automatically send future meetings to this provider when I stop")
            alert.addButton(withTitle: L("Keep Audio Only"))
            alert.addButton(withTitle: L("Transcribe and Save"))
            NSApp.activate(ignoringOtherApps: true)
            let choice = alert.runModal()
            if providerID == id {
                if choice == .alertSecondButtonReturn {
                    if alert.suppressionButton?.state == .on { automaticRemote = id }
                    transcript?.cancel()
                    transcribe(savedFile, localOnly: false)
                    return
                }
                automaticRemote = "manual"
            }
        }
        if let transcript { await saveLive(transcript, file: savedFile, drain: true, announce: true) }
    }

    func deleteMeeting(_ note: Meeting, includingRecording: Bool) {
        guard !busy, selected?.id == note.id else { return }
        if includingRecording {
            guard let file = savedAudio().first(where: { $0.lastPathComponent == note.recordingName }) else {
                book.warning = "Audio unavailable. Choose Delete notes only to remove this note."
                return
            }
            if playback?.url == file { closePlayer() }
            do {
                try FileManager.default.trashItem(at: file, resultingItemURL: nil)
                refresh()
            } catch {
                book.warning = "Could not move the audio to Trash. Notes were kept."
                return
            }
        }
        if book.remove(note) {
            selected = nil
            page = .notes
        }
    }

    func trash(_ url: URL) {
        guard !busy, audio.contains(url) else { return }
        if playback?.url == url { closePlayer() }
        do { try FileManager.default.trashItem(at: url, resultingItemURL: nil); names.remove(url); refresh() }
        catch { message = error.localizedDescription }
    }

    /// When the full pass gives no notes, the words the user already saw become them.
    private func keepLive(for file: URL) async -> Bool {
        guard liveFile == file.lastPathComponent, let live = liveText, !live.text.isEmpty else { return false }
        await saveLive(live, file: file, drain: false, announce: false)
        return liveText == nil && !FileManager.default.fileExists(atPath: RecordingList.liveBackup(for: file).path)
    }

    func cancelTranscription() {
        guard job != nil else { return }
        let stopped = processingID.flatMap { id in audio.first { $0.lastPathComponent == id } }
        request = UUID()
        failedID = processingID
        processingID = nil
        job?.cancel()
        job = nil
        progress = nil
        message = "Transcription cancelled. Your audio is still on this Mac."
        guard let stopped else { return }
        Task { if await keepLive(for: stopped) { message = "Transcription cancelled. Notes were saved from the live transcript." } }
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
        processingID = file.lastPathComponent
        lastRecordingID = processingID
        failedID = nil
        progress = 0
        message = ""
        job = Task {
            var saved = false
            defer {
                if request == id {
                    if !saved { failedID = processingID }
                    processingID = nil
                    progress = nil
                    job = nil
                    if saved, liveFile == file.lastPathComponent { liveText = nil }
                }
            }
            do {
                let owner = self
                let result = try await AudioFileImporter.meeting(file, with: engine,
                    language: languages.singleHint, prompt: prompt, keepAlive: isLocal ? max(30, keep) : keep,
                    blockSeconds: isLocal ? 90 : 120, speakers: !UserDefaults.standard.bool(forKey: "skipSpeakerLabels")) { [weak owner] value in
                        guard let owner else { return }
                        Task { @MainActor in if owner.request == id, owner.progress != nil { owner.progress = value } }
                    }
                try Task.checkCancellation()
                let clean = Hallucinations.filter(result.0)
                guard !clean.isEmpty else {
                    if request == id, await keepLive(for: file) { message = "Notes saved from the live transcript. For speaker labels, choose Transcribe again on the recording." }
                    else { message = "No speech found. Your recording is saved." }
                    return
                }
                let earlier = book.meetings.first { $0.recordingName == file.lastPathComponent }
                // Full notes take over from the preview, with what the user added to it.
                var item = await book.create(clean, duration: result.1, folder: folder,
                                             date: earlier?.fromLive == true ? earlier?.date ?? Date() : Date())
                // Read again: the note may have changed while the text was analysed.
                let preview = book.meetings.first { $0.id == earlier?.id && $0.fromLive == true }
                item.recordingName = file.lastPathComponent
                if let title = earlier?.title ?? names.read(file) { item.title = title }
                if let preview {
                    item.folder = preview.folder
                    item.personalNotes = preview.personalNotes
                    item.summary = preview.summary
                    item.summaryPrompt = preview.summaryPrompt
                    item.summaryEdited = preview.summaryEdited
                    item.summaryFromLive = preview.summary == nil ? nil : true
                }
                try Task.checkCancellation()
                guard request == id else { return }
                item.turns = result.2?.turns
                item.uncertainSpeakers = result.2?.uncertain
                if book.save(item) {
                    names.remove(file)
                    try? FileManager.default.removeItem(at: RecordingList.liveBackup(for: file))
                    if let preview, preview.hasOnlyExtractedPoints { book.remove(preview) }
                    saved = true
                    message = "Transcript saved in Notes."
                    page = .notes
                    selected = item
                    if item.summaryEdited != true { summarizeIfWanted(item.id) }
                } else {
                    ResultWindow.shared.show(text: clean, original: clean, message: book.warning)
                }
            } catch {
                guard request == id else { return }
                message = error.localizedDescription
                // The preview of this recording becomes the notes rather than being lost.
                if !(error is CancellationError), await keepLive(for: file) {
                    message = error.localizedDescription + " " + L("Notes were saved from the live transcript.")
                }
            }
        }
    }
}

struct MeetingsView: View {
    @ObservedObject var model: MacMeetings
    @ObservedObject var book: MeetingBook
    @ObservedObject private var settings = Settings.shared
    @AppStorage("skipLocalMeetingNotes") private var skip = false
    @AppStorage("skipSpeakerLabels") private var skipSpeakerLabels = false
    @AppStorage("localSpeakerLabels") private var localLabels = false
    @State private var installingSpeakers = false
    @AppStorage("meetingCleanupSince") private var cleanupSince = 0.0
    @State private var deleting: Meeting?
    @State private var trashFile: URL?
    @State private var selectedFile: URL?
    @State private var selectedProvider = ""
    @State private var needed: Feature?
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                HStack {
                    if let note = model.selected {
                        Button { model.selected = nil } label: {
                            Label("Notes", systemImage: "chevron.left").frame(minHeight: 32)
                        }.buttonStyle(.plain).help("Back to notes").accessibilityLabel("Back to notes")
                        Spacer()
                        if let file = model.audio.first(where: { $0.lastPathComponent == note.recordingName }), model.playback?.url != file {
                            PlayRecording(model: model, file: file)
                        }
                        Button { deleting = note } label: {
                            Image(systemName: "trash").frame(width: 36, height: 36).contentShape(Rectangle())
                        }.buttonStyle(.plain).help("Delete meeting…").accessibilityLabel("Delete meeting")
                            .disabled(model.busy)
                    } else {
                        Picker("Section", selection: $model.page) {
                            ForEach(MacMeetings.Page.allCases, id: \.self) { Text(L($0.rawValue)).tag($0) }
                        }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 350).disabled(model.busy)
                    }
                }
                .id(model.selected?.id)
                .transition(reduced ? .opacity : .blurReplaceLite)
            }.animation(reduced ? nil : .smooth(duration: 0.24), value: model.selected?.id)
            .padding(.horizontal, 20).padding(.vertical, 12)
            if let selected = model.selected {
                // The book has the newest version; `selected` is a copy from when it was opened.
                MeetingDetail(book: book, item: book.meetings.first { $0.id == selected.id } ?? selected).id(selected.id)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        switch model.page {
                        case .record: recorder
                        case .notes: MeetingShelf(book: book, selected: $model.selected)
                        case .stats: StatsPanel(book: book)
                        }
                    }.frame(maxWidth: 650, alignment: .leading).padding(.horizontal, 20).padding(.bottom, 20)
                }
            }
            VStack(spacing: 0) {
                if let player = model.playback {
                    PlaybackBar(player: player,
                        title: model.displayName(player.url),
                        close: model.closePlayer)
                        .id(player.url)
                        .padding(.horizontal, 20).padding(.bottom, 14)
                        .transition(reduced ? .opacity : .blurReplaceLite.combined(with: .move(edge: .bottom)))
                }
            }.animation(reduced ? nil : .timingCurve(0.22, 1, 0.36, 1, duration: 0.32), value: model.playback?.url)
        }
        .background(Color(hex: 0x141517))
        .tint(DS.brand)
        .sheet(item: $needed) { feature in FeatureGate(feature: feature) {
            if feature == .live { model.enableLive() }
            if feature == .speakers { skipSpeakerLabels = false }
        } }
        .alert("Move this recording to Trash?", isPresented: Binding(
            get: { trashFile != nil }, set: { if !$0 { trashFile = nil } }), presenting: trashFile) { file in
            Button("Move to Trash", role: .destructive) { model.trash(file) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Saved notes and transcripts will be kept.") }
        .alert("Delete this meeting?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { note in
            Button("Delete notes only", role: .destructive) { model.deleteMeeting(note, includingRecording: false) }
            if model.audio.contains(where: { $0.lastPathComponent == note.recordingName }) {
                Button("Delete notes and move audio to Trash", role: .destructive) {
                    model.deleteMeeting(note, includingRecording: true)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { note in
            Text(L("The transcript, tasks and notes for “%@” will be deleted permanently. Other notes are kept.", note.title))
        }
        .alert(L("Send this recording to %@?", selectedProvider), isPresented: Binding(
            get: { selectedFile != nil }, set: { if !$0 { selectedFile = nil } }), presenting: selectedFile) { file in
            Button("Transcribe") {
                guard selectedProvider == model.provider else { model.message = "Provider changed. Choose the file again."; return }
                model.transcribe(file, localOnly: false)
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The full audio will be sent. Provider charges or usage limits may apply. Notes are saved on this Mac.")
        }
    }

    @ViewBuilder private var liveOption: some View {
        Toggle("Live transcript", isOn: Binding(get: { model.liveAllowed }, set: { on in
            if !on { model.liveOn = false }
            else if model.liveSupported { model.enableLive() }
            else { needed = .live }
        })).disabled(model.configuring)
        if model.liveSupported {
            Text(model.offline ? L("Words appear a few seconds after they are spoken. Audio stays on this Mac.") :
                    model.liveAsYouSpeak ? L("Words appear as people speak. While you record, the audio goes to %@.", model.liveReceiver) :
                    L("Words appear a few seconds after they are spoken. While you record, the audio goes to %@.", model.liveReceiver))
                .font(.caption).foregroundStyle(DS.fg2)
        }
    }

    private func choose(_ file: URL) {
        if model.offline { model.transcribe(file, localOnly: true) }
        else { selectedProvider = model.provider; selectedFile = file }
    }

    @ViewBuilder private var recorder: some View {
        VStack(alignment: .leading, spacing: 15) {
            if model.started != nil {
                MeetingControls(model: model, mini: false)
                if model.liveQuestion != nil { LiveQuestion(model: model).frame(height: 230) }
                else if let live = model.liveText { LiveTranscriptView(transcript: live).frame(height: 320) }
            } else if let progress = model.progress {
                Text("Preparing meeting notes").font(.headline)
                ProgressView(value: progress)
                Button("Cancel transcription") { model.cancelTranscription() }
                if let live = model.liveText { LiveTranscriptView(transcript: live, recording: false).frame(height: 240) }
            } else if model.finishingLive {
                Text("Finishing the live transcript").font(.headline)
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Button("Save now") { model.liveText?.cancel() }
                }
                if let live = model.liveText { LiveTranscriptView(transcript: live, recording: false).frame(height: 240) }
            } else {
                Text("New recording").font(DS.text(23, weight: .bold))
                Picker("Audio", selection: $model.includeSystem) {
                    Text("Microphone").tag(false)
                    Text("Mac + Mic").tag(true)
                }.pickerStyle(.segmented).disabled(model.configuring)
                Text(L(model.includeSystem ?
                    "Includes other people on the call and all Mac sounds. Use headphones and mute notifications. Hlas saves audio only. Get everyone’s permission first." :
                    "For a meeting in the room. Get everyone’s permission before you record. Audio stays on this Mac until you choose to send it."))
                    .foregroundStyle(DS.fg2).fixedSize(horizontal: false, vertical: true)
                liveOption
                TextField("Folder for notes", text: $model.folder).textFieldStyle(.roundedBorder)
                if !model.offline && settings.engine == .hlasCloud && settings.hasKey(.hlasCloud) {
                    Toggle("Separate speakers", isOn: Binding(
                        get: { !skipSpeakerLabels }, set: { skipSpeakerLabels = !$0 }))
                    Text("Hlas Cloud sends the whole recording to ElevenLabs, which tells up to 32 voices apart. Review the labels before sharing.")
                        .font(.caption).foregroundStyle(DS.fg2)
                }
                if !model.offline && settings.engine == .elevenlabs && settings.hasKey(.elevenlabs) {
                    Toggle("Separate speakers", isOn: Binding(
                        get: { !skipSpeakerLabels }, set: { skipSpeakerLabels = !$0 }))
                    Text("ElevenLabs gets the whole recording and tells up to 32 voices apart. Review the labels before sharing.")
                        .font(.caption).foregroundStyle(DS.fg2)
                }
                if !model.offline && settings.engine == .gemini && settings.hasKey(.gemini) {
                    Toggle("Separate speakers with Gemini", isOn: Binding(
                        get: { !skipSpeakerLabels }, set: { skipSpeakerLabels = !$0 }))
                    Text("Up to 8 voices per segment. Overlapping audio may cost slightly more. Review the labels before sharing.")
                        .font(.caption).foregroundStyle(DS.fg2)
                }
                if !Feature.speakers.isReady(settings) {
                    Toggle("Separate speakers", isOn: Binding(get: { false }, set: { if $0 { needed = .speakers } }))
                }
                if model.offline && LocalWhisper.modelExists {
                    #if canImport(HlasSpeakers)
                    if localLabels {
                        Toggle("Separate speakers on this Mac", isOn: $localLabels)
                    } else {
                        Button(installingSpeakers ? "Preparing speaker models…" : "Enable offline speaker labels (about 21 MB)") {
                            installingSpeakers = true
                            Task {
                                defer { installingSpeakers = false }
                                do {
                                    try await LocalSpeakers.shared.install()
                                    localLabels = true
                                    model.message = "Speaker models ready. Meeting audio stays on this Mac."
                                } catch { model.message = "Could not install speaker models. Local Whisper is still available." }
                            }
                        }.disabled(installingSpeakers)
                    }
                    #endif
                    Toggle("Create notes with local Whisper when I stop", isOn: Binding(get: { !skip }, set: { skip = !$0 }))
                } else if model.offline {
                    Text("Record now and transcribe later. Download Whisper in Settings for free offline transcription and optional speaker labels.").foregroundStyle(DS.fg2)
                } else {
                    Toggle("Transcribe and save notes when I stop", isOn: Binding(
                        get: { model.automaticRemote == model.providerID },
                        set: { if $0 { model.requestAutomaticRemote() } else { model.automaticRemote = "manual" } }
                    )).disabled(model.configuring)
                    Text(model.automaticRemote == model.providerID ? L("Full audio will go to %@.", model.provider) :
                        model.liveAllowed ? L("Without it, the notes are made from the live transcript. The full recording stays on this Mac.") :
                        L("Audio stays on this Mac unless you approve transcription with %@.", model.provider))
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
        .background(Color(white: 0.145), in: RoundedRectangle(cornerRadius: 19))
        if !model.message.isEmpty { Text(L(model.message)).textSelection(.enabled) }
        if !model.busy { SummarySettings() }
        if !model.busy {
            VStack(alignment: .leading, spacing: 5) {
                Toggle("Move transcribed audio to Trash after 60 days", isOn: Binding(
                    get: { cleanupSince > 0 },
                    set: { cleanupSince = $0 ? Date().timeIntervalSince1970 : 0 }
                ))
                Text("Only new recordings with saved notes. Existing audio and all notes stay on this Mac.")
                    .font(.caption).foregroundStyle(DS.fg2)
            }
        }
        if !model.audio.isEmpty && !model.busy {
            Text("On this Mac").font(.headline)
            LazyVStack(spacing: 9) {
                ForEach(model.audio, id: \.self) { file in
                    RecordingRow(model: model, file: file,
                                 note: book.meetings.first { $0.recordingName == file.lastPathComponent },
                                 transcribe: { choose(file) }, trash: { trashFile = file })
                }
            }
        }
    }
}

/// The default instructions for every new summary. Each note can be
/// rewritten with different instructions.
private struct SummarySettings: View {
    /// Name of the provider the user agreed to, empty when off.
    @AppStorage("meetingAutoSummaryProvider") private var automatic = ""
    @AppStorage("meetingSummaryPrompt") private var saved = ""
    @ObservedObject private var settings = Settings.shared
    @State private var needed: Feature?

    var body: some View {
        let fallback = MeetingSummaryRules.defaultInstructions(czech: InterfaceLanguage.code == "cs")
        let summarizer = SmartTextProcessor.summaries()
        VStack(alignment: .leading, spacing: 10) {
            Text("Summary").font(DS.text(17, weight: .bold))
            Toggle("Write a summary when the notes are ready", isOn: Binding(
                get: { !automatic.isEmpty && automatic == summarizer?.provider },
                set: { if $0 && summarizer == nil { needed = .summary } else { automatic = $0 ? summarizer?.provider ?? "" : "" } }))
            Text(summarizer.map { L("%@ writes it. The transcript is sent there.", $0.provider) } ??
                 L("Works with Hlas Cloud or your own OpenAI or Groq key."))
                .font(.caption).foregroundStyle(DS.fg2)
            Text("Instructions").font(DS.text(13, weight: .medium)).padding(.top, 4)
            TextField("How should the summary look?", text: Binding(
                get: { saved.isEmpty ? fallback : saved },
                set: { saved = $0 == fallback ? "" : $0 }), axis: .vertical)
                .lineLimit(3...10).textFieldStyle(.roundedBorder)
            Text("You can rewrite any note with other instructions and edit the summary.")
                .font(.caption).foregroundStyle(DS.fg2)
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(white: 0.145), in: RoundedRectangle(cornerRadius: 19))
        .sheet(item: $needed) { FeatureGate(feature: $0) { automatic = SmartTextProcessor.summaries()?.provider ?? "" } }
    }
}

private struct RecordingRow: View {
    @ObservedObject var model: MacMeetings
    let file: URL
    let note: Meeting?
    let transcribe: () -> Void
    let trash: () -> Void

    var body: some View {
        let title = model.displayName(file)
        HStack(spacing: 10) {
            Text(title).lineLimit(1).truncationMode(.middle).help(title)
            Spacer(minLength: 0)
            PlayRecording(model: model, file: file)
            Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
            if let note {
                Button("Open notes") { model.page = .notes; model.selected = note }
            }
            if note == nil || note?.fromLive == true { Button("Transcribe", action: transcribe) }
            Button(action: trash) { Image(systemName: "trash") }.help("Move recording to Trash")
        }
        .padding(12).background(DS.surface, in: RoundedRectangle(cornerRadius: 13))
        .contentShape(Rectangle())
        .contextMenu {
            if let note {
                MeetingActions(item: note, selected: $model.selected) { pendingDelete = true }
            } else {
                Button("Rename…") { model.editLabel(note: nil, file: file) }
                Button("Play recording") { model.play(file) }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
            }
            Button(note == nil ? "Transcribe" : "Transcribe again…", action: transcribe)
            Divider()
            Button("Move recording to Trash…", role: .destructive, action: trash)
        }
        .alert("Delete notes only?", isPresented: $pendingDelete) {
            Button("Delete notes only", role: .destructive) {
                if let note { model.book.remove(note) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The audio recording is kept. The transcript, notes and tasks will be deleted.") }
    }

    @State private var pendingDelete = false
}

enum RecordingList {
    static func transcribedNames(_ notes: [Meeting]) -> Set<String> {
        Set(notes.compactMap { $0.fromLive == true || $0.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0.recordingName })
    }

    static func expired(in root: URL, since: Date, now: Date) -> [URL] {
        let cutoff = now.addingTimeInterval(-60 * 86400)
        guard since > .init(timeIntervalSince1970: 0), since < cutoff,
              (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false else { return [] }
        return files(in: root, excluding: nil).filter { file in
            guard file.lastPathComponent.wholeMatch(of: #/[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}\.[0-9]{2}\.[0-9]{2} [0-9A-Fa-f]{6}\.m4a/#) != nil,
                  let attrs = try? file.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey]),
                  let created = attrs.creationDate, let modified = attrs.contentModificationDate else { return false }
            return created >= since && max(created, modified) <= cutoff
        }
    }

    /// Puts the raw AAC frames into an .m4a without encoding again. The raw
    /// file goes only after the result opens.
    static func finish(_ raw: URL, as file: URL) async -> Bool {
        let fm = FileManager.default
        let created = try? raw.resourceValues(forKeys: [.creationDateKey]).creationDate
        guard let length = try? AVAudioFile(forReading: raw).length, length > 0,
              let export = AVAssetExportSession(asset: AVURLAsset(url: raw), presetName: AVAssetExportPresetPassthrough) else { return false }
        let partial = file.deletingLastPathComponent().appendingPathComponent("." + file.lastPathComponent)
        try? fm.removeItem(at: partial)
        do {
            try await export.export(to: partial, as: .m4a)
            guard try AVAudioFile(forReading: partial).length > length * 9 / 10 else { throw CocoaError(.fileReadCorruptFile) }
            var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
            if let created { attributes[.creationDate] = created }
            try? fm.setAttributes(attributes, ofItemAtPath: partial.path)
            try fm.moveItem(at: partial, to: file)
            try? fm.removeItem(at: raw)
            return true
        } catch {
            try? fm.removeItem(at: partial)
            return false
        }
    }

    static func liveBackup(for recording: URL) -> URL {
        recording.deletingPathExtension().appendingPathExtension("live.txt")
    }

    static func recover(in root: URL) async -> Int {
        let raws = ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [])
            .filter { $0.pathExtension == "aac" && $0.lastPathComponent.wholeMatch(of: #/[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}\.[0-9]{2}\.[0-9]{2} [0-9A-Fa-f]{6}\.aac/#) != nil }
        var count = 0
        for raw in raws where await finish(raw, as: raw.deletingPathExtension().appendingPathExtension("m4a")) { count += 1 }
        return count
    }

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

@MainActor final class RecordingPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    let url: URL
    let title: String
    private let audio: AVAudioPlayer
    @Published private(set) var playing = false
    @Published private(set) var finished = false
    @Published private(set) var failed = false
    @Published var rate: Float = 1 { didSet { audio.rate = rate } }
    @Published var volume: Float = 1 { didSet { audio.volume = volume } }
    var duration: Double { audio.duration }
    var position: Double { finished ? duration : audio.currentTime }

    init(_ url: URL) throws {
        self.url = url
        let stamp = url.deletingPathExtension().lastPathComponent
        title = stamp.count == 26 ? String(stamp.dropLast(7)) : stamp
        audio = try AVAudioPlayer(contentsOf: url)
        super.init()
        audio.enableRate = true
        audio.delegate = self
    }

    func toggle() {
        if playing {
            audio.pause()
            playing = false
        } else {
            if finished { seek(0) }
            playing = audio.play()
            failed = !playing
        }
    }

    func seek(_ seconds: Double) {
        guard seconds.isFinite else { return }
        let target = min(duration, max(0, seconds))
        if target >= duration { audio.pause(); playing = false }
        audio.currentTime = target
        finished = target >= duration
    }

    func close() {
        audio.delegate = nil
        audio.stop()
        playing = false
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, !self.audio.isPlaying else { return }
            self.playing = false
            self.finished = flag
            self.failed = !flag
        }
    }

    static func time(_ seconds: Double) -> String {
        let n = max(0, Int(seconds))
        return n >= 3600 ? String(format: "%d:%02d:%02d", n/3600, n/60%60, n%60)
                         : String(format: "%d:%02d", n/60, n%60)
    }
}

private struct PlaybackBar: View {
    @ObservedObject var player: RecordingPlayer
    let title: String?
    let close: () -> Void
    @State private var showVolume = false
    @State private var scrub: Double?

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                Button { player.toggle() } label: {
                    Image(systemName: player.playing ? "pause.fill" : player.finished ? "arrow.counterclockwise" : "play.fill")
                        .foregroundStyle(DS.bg).frame(width: 34, height: 34).background(DS.brand, in: Circle())
                }.help(player.playing ? "Pause" : "Play").accessibilityLabel(player.playing ? "Pause" : "Play")
                action("gobackward.10", "Back 10 seconds") { player.seek(player.position - 10) }
                action("goforward.10", "Forward 10 seconds") { player.seek(player.position + 10) }
                Text(player.failed ? "Playback failed" : title ?? player.title)
                    .font(DS.text(12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Menu {
                    ForEach([Float(0.75), 1, 1.25, 1.5, 1.75, 2], id: \.self) { rate in
                        Button { player.rate = rate } label: {
                            if player.rate == rate { Label(String(format: "%g×", rate), systemImage: "checkmark") }
                            else { Text(String(format: "%g×", rate)) }
                        }
                    }
                } label: {
                    Text(String(format: "%g×", player.rate)).font(.system(size: 12, weight: .semibold))
                        .frame(width: 46, height: 25).background(DS.fg.opacity(0.08), in: Capsule())
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Playback speed")
                action(player.volume == 0 ? "speaker.slash" : "speaker.wave.2", "Volume") { showVolume.toggle() }
                    .popover(isPresented: $showVolume) {
                        Slider(value: $player.volume, in: 0...1).accessibilityLabel("Volume").frame(width: 130).padding(14)
                    }
                action("xmark", "Close player", close)
            }
            TimelineView(.animation(minimumInterval: 0.2, paused: !player.playing)) { _ in
                let position = scrub ?? player.position
                HStack(spacing: 10) {
                    Text(RecordingPlayer.time(position)).foregroundStyle(DS.brand)
                    GeometryReader { geo in
                        let width = max(1, geo.size.width - 10)
                        let x = width * min(1, max(0, position / max(player.duration, 0.001)))
                        ZStack(alignment: .leading) {
                            Capsule().fill(DS.fg.opacity(0.16)).frame(height: 4)
                            Capsule().fill(DS.brand).frame(width: x + 5, height: 4)
                            Circle().fill(DS.brand).frame(width: 10, height: 10).offset(x: x)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { value in scrub = min(1, max(0, (value.location.x - 5) / width)) * player.duration }
                            .onEnded { _ in if let scrub { player.seek(scrub) }; scrub = nil })
                    }.frame(height: 22)
                        .accessibilityElement().accessibilityLabel("Playback position")
                        .accessibilityValue(RecordingPlayer.time(position))
                        .accessibilityAdjustableAction { player.seek(position + ($0 == .increment ? 5 : -5)) }
                    Text(RecordingPlayer.time(player.duration)).foregroundStyle(DS.fg2)
                }.font(.system(size: 11, weight: .medium, design: .monospaced))
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 15).padding(.top, 12).padding(.bottom, 8)
        .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 19))
    }

    private func action(_ image: String, _ label: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: image).font(.system(size: 15, weight: .medium))
                .frame(width: 30, height: 32).contentShape(Rectangle())
        }.help(L(label)).accessibilityLabel(L(label))
    }
}

private struct PlayRecording: View {
    @ObservedObject var model: MacMeetings
    let file: URL
    var body: some View {
        if let current = model.playback, current.url == file {
            ActivePlayButton(player: current)
        } else {
            Button { model.play(file) } label: {
                Image(systemName: "play.fill").font(.system(size: 12, weight: .semibold))
                    .offset(x: 1).frame(width: 32, height: 32)
                    .foregroundStyle(DS.brand).background(DS.brand.opacity(0.12), in: Circle())
                    .contentShape(Circle())
            }.buttonStyle(.plain).help("Play recording").accessibilityLabel("Play recording")
        }
    }
}

private struct ActivePlayButton: View {
    @ObservedObject var player: RecordingPlayer
    var body: some View {
        Button { player.toggle() } label: {
            Image(systemName: player.playing ? "pause.fill" : "play.fill")
                .frame(width: 32, height: 32).foregroundStyle(DS.bg).background(DS.brand, in: Circle())
                .contentShape(Circle())
        }.buttonStyle(.plain).help(player.playing ? "Pause" : "Play")
    }
}

enum MeetingCorner: String, CaseIterable {
    case topLeft = "Top left", topRight = "Top right", bottomLeft = "Bottom left", bottomRight = "Bottom right"

    static func nearest(_ point: CGPoint, in screen: CGRect) -> Self {
        if point.x < screen.midX { return point.y < screen.midY ? .bottomLeft : .topLeft }
        return point.y < screen.midY ? .bottomRight : .topRight
    }

    var left: Bool { self == .topLeft || self == .bottomLeft }

    func frame(in screen: CGRect, collapsed: Bool, live: Bool = false, liveButton: Bool = false) -> CGRect {
        let w: CGFloat = collapsed ? 114 : live ? 360 : liveButton ? 254 : 198
        let h: CGFloat = collapsed ? 32 : live ? 40 + 8 + 260 : 40
        return CGRect(x: left ? screen.minX + 16 : screen.maxX - w - 16,
                      y: self == .topLeft || self == .topRight ? screen.maxY - h - 16 : screen.minY + 16,
                      width: w, height: h)
    }
}

/// Only the timer is a drag handle. Neither the panel nor its buttons
/// participate in window dragging, including while the app is inactive.
private struct MeetingDragHandle: NSViewRepresentable {
    let model: MacMeetings
    func makeNSView(context: Context) -> Handle {
        let view = Handle()
        view.model = model
        view.toolTip = L("Drag to a corner")
        return view
    }
    func updateNSView(_ view: Handle, context: Context) {}

    final class Handle: NSView {
        weak var model: MacMeetings?
        private var start: NSPoint?
        private var origin = NSPoint.zero
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            start = NSEvent.mouseLocation
            origin = window?.frame.origin ?? .zero
        }
        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            let point = NSEvent.mouseLocation
            window?.setFrameOrigin(NSPoint(x: origin.x + point.x - start.x, y: origin.y + point.y - start.y))
        }
        override func mouseUp(with event: NSEvent) {
            start = nil
            let point = NSEvent.mouseLocation
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? window?.screen ?? NSScreen.main else { return }
            model?.dock(.nearest(point, in: screen.visibleFrame), on: screen)
        }
    }
}

/// The floating window while recording: the controls, and the live
/// transcript under them when it is on.
private struct FloatingMeeting: View {
    @ObservedObject var model: MacMeetings
    var body: some View {
        VStack(spacing: 8) {
            MeetingControls(model: model, mini: true).frame(height: model.collapsed ? 32 : 40)
            if model.liveQuestion != nil, !model.collapsed {
                LiveQuestion(model: model).transition(.opacity)
            } else if let live = model.liveText, !model.collapsed, !model.liveHidden {
                LiveTranscriptView(transcript: live)
                    .transition(.opacity.combined(with: .move(edge: model.corner == .bottomLeft || model.corner == .bottomRight ? .bottom : .top)))
            }
        }
    }
}

/// Asked once per provider, next to the running recording.
private struct LiveQuestion: View {
    @ObservedObject var model: MacMeetings
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Show a live transcript with %@?", model.provider)).font(DS.text(15, weight: .bold)).foregroundStyle(DS.fg)
            Text(L("The recording is already running. For the live transcript Hlas sends the meeting audio to %@, including what was said since the recording started. Usage limits and charges may apply.", model.liveReceiver))
                .font(DS.text(12)).foregroundStyle(DS.fg2)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Button("Show Live Transcript") { model.answerLive(true) }
                    .buttonStyle(.borderedProminent).tint(DS.brand.opacity(0.9))
                Button("No, thanks") { model.answerLive(false) }
            }
        }
        .fixedSize(horizontal: false, vertical: false)
        .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(white: 0.145), in: RoundedRectangle(cornerRadius: DS.radius))
        .accessibilityElement(children: .contain)
    }
}

/// Texts in the language chosen for Hlas, which can differ from the system.
private struct FloatingMeetingRoot: View {
    let model: MacMeetings
    var body: some View { FloatingMeeting(model: model).interfaceLocale() }
}

private final class MeetingHost: NSHostingView<FloatingMeetingRoot> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private extension AnyTransition {
    static var blurReplaceLite: AnyTransition {
        .modifier(active: ControlBlur(radius: 6), identity: ControlBlur(radius: 0)).combined(with: .opacity)
    }
}

private struct ControlBlur: ViewModifier {
    let radius: CGFloat
    func body(content: Content) -> some View { content.blur(radius: radius) }
}

private struct MeetingControls: View {
    @ObservedObject var model: MacMeetings
    let mini: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var tiny: Bool { mini && model.collapsed }

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 7) {
                Circle().fill(model.pausedAt == nil ? DS.brand : DS.fg2).frame(width: 7, height: 7)
                VStack(alignment: .leading, spacing: 0) {
                    if !tiny {
                        Text(L(model.pausedAt == nil ? model.sourceLabel : "Paused"))
                            .font(.system(size: 10, weight: .medium)).foregroundStyle(DS.fg2)
                            .transition(reduced ? .opacity : .blurReplaceLite)
                    }
                    if let start = model.started {
                        TimelineView(.periodic(from: .now, by: 1)) { tick in
                            let s = max(0, Int((model.pausedAt ?? tick.date).timeIntervalSince(start)))
                            Text(s >= 3600 ? String(format: "%d:%02d:%02d", s/3600,s/60%60,s%60) : String(format: "%d:%02d",s/60,s%60))
                                .font(.system(size: tiny ? 12 : 13, weight: .medium).monospacedDigit())
                                .lineLimit(1).minimumScaleFactor(0.7)
                        }
                    }
                }
            }
            .padding(.leading, 12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .overlay { if mini { MeetingDragHandle(model: model) } }
            if !tiny {
                HStack(spacing: 0) {
                    if mini, model.liveText != nil {
                        Button { model.toggleLiveVisible() } label: {
                            Image(systemName: model.liveHidden ? "captions.bubble" : "captions.bubble.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(model.liveHidden ? DS.fg2 : DS.brand)
                                .frame(width: 28, height: 28)
                                .background(DS.fg.opacity(0.12), in: Circle())
                                .frame(width: 36, height: 40).contentShape(Rectangle())
                        }
                        .help(model.liveHidden ? "Show live transcript" : "Hide live transcript")
                        .accessibilityLabel(model.liveHidden ? "Show live transcript" : "Hide live transcript")
                    }
                    Button { model.togglePause() } label: {
                        Image(systemName: model.pausedAt == nil ? "pause.fill" : "play.fill")
                            .font(.system(size: 11)).frame(width: 28, height: 28)
                            .background(DS.fg.opacity(0.12), in: Circle())
                            .frame(width: 36, height: 40).contentShape(Rectangle())
                    }.help(model.pausedAt == nil ? "Pause" : "Resume")
                    Button { Task { await model.stop() } } label: {
                        Image(systemName: "stop.fill").font(.system(size: 11)).foregroundStyle(DS.bg)
                            .frame(width: 30, height: 30).background(DS.brand, in: Circle())
                            .frame(width: 36, height: 40).contentShape(Rectangle())
                    }.help("Stop and save").accessibilityLabel("Stop and save")
                }.transition(reduced ? .opacity : .blurReplaceLite)
            }
            if mini {
                Button { model.toggleCompact() } label: {
                    Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold))
                        .rotationEffect(.degrees(tiny != model.corner.left ? 180 : 0))
                        .frame(width: 40, height: tiny ? 32 : 40).contentShape(Rectangle())
                }
                .help(tiny ? "Expand controls" : "Collapse controls. Recording continues.")
                .accessibilityLabel(tiny ? "Expand controls" : "Collapse controls")
            }
        }
        .buttonStyle(.plain).foregroundStyle(DS.fg).disabled(model.configuring)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.145), in: Capsule())
        .clipShape(Capsule())
        .frame(height: mini ? nil : 40)
        .contextMenu {
            if mini {
                ForEach(MeetingCorner.allCases, id: \.self) { corner in
                    Button(L(corner.rawValue)) { model.dock(corner) }
                }
            }
        }
    }
}
