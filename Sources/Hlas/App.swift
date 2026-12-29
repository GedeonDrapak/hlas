import AppKit
import AVFoundation
import Combine
import HlasCore
import SwiftUI
import UniformTypeIdentifiers

@main
enum Main {
    static func main() {
        if CommandLine.arguments.dropFirst().first == "--mcp" {
            MCPStdio.run()
            return
        }
        if CommandLine.arguments.dropFirst().first == "--verify-upgrade" {
            exit(Settings.shared.verifyUpgrade() ? 0 : 1)
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(DockPresence.wanted ? .regular : .accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let recordingsMenu = NSMenu()
    private lazy var highlights = ReleaseHighlights.bundled()
    private let hotkey = Hotkey()
    private let recorder = AudioRecorder()
    private var watchTask: Task<Void, Never>?
    private let overlay = OverlayPanel()
    private lazy var coordinator = DictationCoordinator(recorder: recorder, overlay: overlay) { [weak self] recording in
        self?.setIcon(recording: recording)
    }
    var lastDictation: String? { coordinator.lastResult?.text }
    private weak var statusSummaryItem: NSMenuItem?
    private var hotkeyCancellable: AnyCancellable?
    private var inputDeviceCancellable: AnyCancellable?
    /// The meeting an agent started. It may end that one without asking.
    private var agentMeeting: String?
    private var audioEnvironmentCancellable: AnyCancellable?

    func applicationDidBecomeActive(_ notification: Notification) {
        Settings.shared.retryKeychain()
        CloudAccount.shared.recheckIfEnded()
        // Cmd-Tab to the Dock app with every window closed opens Settings, as a Dock click does.
        // Deferred: Hlas also activates itself for a question or its own window, which opens right after.
        DispatchQueue.main.async {
            if NSApp.activationPolicy() == .regular, NSApp.modalWindow == nil,
               !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) {
                SettingsWindow.shared.show(appDelegate: self)
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        FontRegistrar.register()
        UsageLog.shared.open(URL.applicationSupportDirectory.appendingPathComponent("Hlas/usage.json"))
        // Visual QA: HLAS_PILL_DEMO=1 only loops the pill (recording, then
        // transcribing). No microphone, hotkey or permission prompts.
        if ProcessInfo.processInfo.environment["HLAS_PILL_DEMO"] != nil {
            pillDemo()
            return
        }
        setupMainMenu()
        setupStatusItem()
        _ = History.shared
        _ = UnsentDictations.shared
        if ProcessInfo.processInfo.environment["HLAS_OPEN"] == nil { _ = Updater.shared }
        let env = ProcessInfo.processInfo.environment
        if env["HLAS_OPEN"] == "onboarding" || (env["HLAS_OPEN"] == nil && (OnboardingWindow.shouldShow || env["HLAS_STEP"] != nil)) {
            OnboardingWindow.shared.show()
        } else if env["HLAS_OPEN"] == nil {
            Task { await requestPermissions() }
        }

        _ = coordinator
        LocalControl.shared.handler = { [weak self] command in
            guard let self else { throw LocalControl.Failure("Hlas is closing.") }
            return try await self.localCommand(command)
        }
        if env["HLAS_OPEN"] == nil { LocalControl.shared.startByDefault() }
        if env["HLAS_OPEN"] == nil, env["HLAS_STEP"] == nil, let highlights {
            WhatsNewWindow.shared.schedule(highlights) { [weak self] in
                self?.coordinator.state == .idle && !MacMeetings.shared.busy && !OnboardingWindow.shared.visible
            }
        }
        offlineObserver = Settings.shared.$offlineOnly.dropFirst().filter { $0 }.sink { [weak self] _ in
            self?.coordinator.cancel()
            self?.coordinator.discardRecovery()
            self?.recorder.shutdown()
            MacMeetings.shared.book.cancelSummaries()
        }
        // Visual QA: HLAS_OPEN=settings opens Settings at launch, HLAS_OPEN=onboarding
        // the welcome tour (with HLAS_STEP), both without the hotkey.
        if ProcessInfo.processInfo.environment["HLAS_OPEN"] == "settings" { openSettings() }
        if env["HLAS_OPEN"] == nil { MacMeetings.shared.scheduleCleanup() }
        MacMeetings.shared.mayRecord = { [weak self] in self?.coordinator.state == .idle }
        MacMeetings.shared.stateChanged = { [weak self] active in self?.setIcon(recording: active) }
        hotkey.onPress = { [weak self] in
            guard !MacMeetings.shared.ownsMic else { return }
            self?.coordinator.press()
        }
        hotkey.onRelease = { [weak self] in self?.coordinator.release() }
        hotkey.onEscape = { [weak self] in self?.coordinator.cancel() }
        hotkey.onChord = { [weak self] in self?.coordinator.cancel() }
        hotkey.onShift = { [weak self] in self?.coordinator.translate() }
        hotkey.onPasteLast = { [weak self] in self?.coordinator.pasteLast() }
        hotkey.trigger = Settings.shared.hotkey.trigger
        hotkeyCancellable = Settings.shared.$hotkey
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] choice in
                self?.hotkey.trigger = choice.trigger
                Log.write("hotkey set to \(choice.rawValue)")
            }

        inputDeviceCancellable = Settings.shared.$inputDeviceUID
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in self?.recorder.deviceSelectionDidChange() }
        audioEnvironmentCancellable = AudioDeviceMonitor.shared.$revision
            .dropFirst()
            .sink { [weak self] _ in self?.recorder.deviceSelectionDidChange() }

        // Visual QA builds (HLAS_OPEN) never touch the keyboard or ask for permissions.
        if env["HLAS_OPEN"] == nil { startHotkeyWithRetry() }
        rebuildTranscriber()

        // First-dictation latency: warm the capture pipeline now and after
        // every wake, so holding Fn never races a ~1.7 s cold mic start.
        if !Settings.shared.instantMicOff, env["HLAS_OPEN"] == nil, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized {
            recorder.prewarm()
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                Settings.shared.retryKeychain()
                if !Settings.shared.instantMicOff { self?.recorder.prewarm() }
            }
        }
    }

    private var offlineObserver: AnyCancellable?
    private var wakeObserver: NSObjectProtocol?
    private var demoPanel: OverlayPanel?

    private func pillDemo() {
        let panel = OverlayPanel()
        demoPanel = panel
        Task { @MainActor in
            var phase: Float = 0
            while true {
                panel.show(.recording)
                for _ in 0..<70 {
                    phase += 0.35
                    panel.model.push(level: 0.15 + 0.6 * abs(sin(phase) * sin(phase * 0.43)))
                    try? await Task.sleep(for: .milliseconds(50))
                }
                panel.show(.transcribing)
                try? await Task.sleep(for: .seconds(2.5))
                panel.hide()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// The event tap can only be created once Accessibility is granted.
    /// If the user grants it after launch, keep retrying until it works.
    private func startHotkeyWithRetry(attempt: Int = 0) {
        if hotkey.start() {
            Log.write("event tap STARTED (attempt \(attempt), AXTrusted=\(Hotkey.hasAccessibilityPermission(prompt: false)))")
            return
        }
        Log.write("event tap FAILED (attempt \(attempt), AXTrusted=\(Hotkey.hasAccessibilityPermission(prompt: false)))")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            self?.startHotkeyWithRetry(attempt: attempt + 1)
        }
    }

    private func requestPermissions() async {
        _ = await AudioRecorder.requestPermission()
        _ = Hotkey.hasAccessibilityPermission(prompt: true)
    }

    func rebuildTranscriber() {
        if Settings.shared.engine != .local { LocalTranscriberHolder.shared.unload() }
    }

    /// hlas://activate?key=... from the Hlas Cloud welcome page.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "hlas" {
            switch url.host {
            case "meetings": MacMeetings.shared.show(); return
            case "notes": MacMeetings.shared.show(.notes); return
            case "stats": MacMeetings.shared.show(.stats); return
            case "history": openHistory(); return
            case "settings": openSettings(); return
            default: break
            }
        }
        for url in urls where HlasCloud.handle(url) {
            rebuildTranscriber()
            SettingsWindow.shared.show(appDelegate: self, pane: .engine)
            return
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { SettingsWindow.shared.show(appDelegate: self) }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let meetings = MacMeetings.shared
        guard !meetings.configuring else { return .terminateCancel }
        meetings.cancelTranscription()
        guard meetings.started != nil else { return .terminateNow }
        Task {
            await meetings.stop(onQuit: true)
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) { watchTask?.cancel(); coordinator.shutdown() }

    /// LSUIElement apps have no menu bar, but Cmd-C/V/X/A key equivalents
    /// route through the main menu - without one, paste doesn't work in our
    /// own windows (the "transcribes but never lands in the Try It field" bug).
    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: L("About Hlas"), action: #selector(showAbout), keyEquivalent: "")
        let cancelItem = appMenu.addItem(withTitle: L("Cancel dictation"), action: #selector(cancelActiveDictation), keyEquivalent: "\u{1b}")
        cancelItem.keyEquivalentModifierMask = []
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("Quit Hlas"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenu.items.forEach { $0.target = self }
        appMenu.items.last?.target = NSApp
        appItem.submenu = appMenu

        let fileItem = NSMenuItem()
        mainMenu.addItem(fileItem)
        let file = NSMenu(title: "File")
        let openAudio = file.addItem(withTitle: L("Transcribe audio file…"), action: #selector(importAudio), keyEquivalent: "o")
        openAudio.target = self
        fileItem.submenu = file

        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: L("Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: L("Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: L("Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: L("Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: L("Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: L("Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit

        let windowItem = NSMenuItem()
        mainMenu.addItem(windowItem)
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: L("Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu

        NSApp.mainMenu = mainMenu
    }

    // MARK: status item

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        setIcon(recording: false)
        reloadMenuLanguage()
    }

    func reloadMenuLanguage() {
        guard statusItem != nil else { return }
        statusItem.menu = nil
        recordingsMenu.removeAllItems()
        let menu = NSMenu()
        let summary = menu.addItem(withTitle: L("Hlas"), action: nil, keyEquivalent: "")
        statusSummaryItem = summary
        menu.addItem(.separator())
        // Daily actions on top; everything you need once lives under Help.
        for mode in OutputMode.allCases {
            let item = menu.addItem(withTitle: L(mode.title), action: #selector(selectOutputMode(_:)), keyEquivalent: "")
            item.representedObject = mode.rawValue
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: L("Retry Failed Dictation"), action: #selector(retryFailed), keyEquivalent: "").isHidden = true
        menu.addItem(withTitle: L("Recover with Local Whisper"), action: #selector(retryLocal), keyEquivalent: "").isHidden = true
        menu.addItem(withTitle: L("Discard Failed Recording"), action: #selector(discardFailed), keyEquivalent: "").isHidden = true
        let pasteLast = menu.addItem(withTitle: L("Paste Last Dictation"), action: #selector(pasteLastText), keyEquivalent: "v")
        pasteLast.keyEquivalentModifierMask = [.control, .option]
        menu.addItem(withTitle: L("Show Last Dictation…"), action: #selector(showLastText), keyEquivalent: "")
        menu.addItem(.separator())
        for alternate in [false, true] {
            let item = menu.addItem(withTitle: L("Start Meeting"), action: #selector(startMeeting(_:)), keyEquivalent: "")
            if alternate {
                item.keyEquivalentModifierMask = .option
                item.isAlternate = true
            }
            item.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: nil)
            item.toolTip = L("Get permission before recording. Hold Option for the other audio source.")
        }
        let stop = menu.addItem(withTitle: L("Stop and Save Meeting"), action: #selector(stopMeeting), keyEquivalent: "")
        stop.image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: nil)
        stop.isHidden = true
        menu.addItem(withTitle: L("Meetings…"), action: #selector(openMeetings), keyEquivalent: "")
        recordingsMenu.delegate = self
        recordingsMenu.addItem(withTitle: L("Show All in Finder…"), action: #selector(showRecordings), keyEquivalent: "").target = self
        recordingsMenu.addItem(.separator())
        recordingsMenu.addItem(withTitle: L("Transcribe Audio File…"), action: #selector(importAudio), keyEquivalent: "o").target = self
        recordingsMenu.addItem(withTitle: L("Watch Folder Offline…"), action: #selector(watchFolder), keyEquivalent: "").target = self
        menu.addItem(withTitle: L("Recordings"), action: nil, keyEquivalent: "").submenu = recordingsMenu
        menu.addItem(.separator())
        menu.addItem(withTitle: L("History…"), action: #selector(openHistory), keyEquivalent: "")
        menu.addItem(withTitle: L("Settings…"), action: #selector(openSettings), keyEquivalent: ",")
        let help = NSMenu()
        help.addItem(withTitle: L("About Hlas"), action: #selector(showAbout), keyEquivalent: "")
        if highlights != nil {
            help.addItem(withTitle: L("What’s New…"), action: #selector(openWhatsNew), keyEquivalent: "")
        }
        help.addItem(withTitle: L("Connect AI Agents…"), action: #selector(openAgents), keyEquivalent: "")
        help.addItem(withTitle: L("Welcome Tour…"), action: #selector(openOnboarding), keyEquivalent: "")
        if ProcessInfo.processInfo.environment["HLAS_OPEN"] == nil, Updater.shared.isAvailable {
            help.addItem(withTitle: L("Check for Updates…"), action: #selector(checkForUpdates), keyEquivalent: "")
        }
        help.addItem(withTitle: L("Export Diagnostics…"), action: #selector(exportDiagnostics), keyEquivalent: "")
        help.addItem(.separator())
        help.addItem(withTitle: L("Privacy"), action: #selector(openPrivacy), keyEquivalent: "")
        help.addItem(withTitle: L("Third-party Notices"), action: #selector(openThirdPartyNotices), keyEquivalent: "")
        help.addItem(.separator())
        help.addItem(withTitle: L("Made by Gedeon Drapák"), action: nil, keyEquivalent: "").isEnabled = false
        help.addItem(withTitle: L("gedeondrapak.com"), action: #selector(openCreatorSite), keyEquivalent: "")
        help.addItem(withTitle: L("Edenmakers - AI Film & Advertising"), action: #selector(openStudioSite), keyEquivalent: "")
        help.items.forEach { $0.target = self }
        menu.addItem(withTitle: L("Help"), action: nil, keyEquivalent: "").submenu = help
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: L("Quit Hlas"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.items.forEach { $0.target = self }
        // terminate(_:) lives on NSApplication, not the delegate - with
        // target = self the item fails validation and shows up disabled.
        quit.target = NSApp
        menu.delegate = self
        statusItem.menu = menu
    }

    private func setIcon(recording: Bool) {
        let meeting = MacMeetings.shared.started != nil
        let recording = recording || meeting
        statusItem.button?.image = meeting ? HlasMarkImage.meeting : recording ? HlasMarkImage.recording : HlasMarkImage.menuBar
        statusItem.button?.contentTintColor = nil
        statusItem.button?.toolTip = L(recording ? "Hlas is recording" : "Hlas is ready")
        statusItem.button?.setAccessibilityLabel("Hlas")
        statusItem.button?.setAccessibilityValue(recording ? "Recording" : "Ready")
    }

    @objc private func selectOutputMode(_ sender: NSMenuItem) {
        guard !Settings.shared.offlineOnly else { return }
        if let raw = sender.representedObject as? String, let mode = OutputMode(rawValue: raw) {
            if mode == .smart, !Feature.smartText.isReady(.shared) {
                SettingsWindow.shared.askForSmartText()
                SettingsWindow.shared.show(appDelegate: self)
            } else { Settings.shared.outputMode = mode }
        }
    }
    @objc private func startMeeting(_ sender: NSMenuItem) {
        guard let system = sender.representedObject as? Bool, coordinator.state == .idle else { return }
        Task { await MacMeetings.shared.quickStart(system: system) }
    }
    @objc private func showRecordings() { MacMeetings.shared.showRecordingsFolder() }
    @objc private func playRecording(_ item: NSMenuItem) {
        if let file = item.representedObject as? URL { MacMeetings.shared.play(file) }
    }
    @objc private func openMeetings() { MacMeetings.shared.show() }
    @objc private func stopMeeting() { Task { await MacMeetings.shared.stop() } }
    @objc private func retryFailed() { coordinator.retry(local: false) }
    @objc private func retryLocal() { coordinator.retry(local: true) }
    @objc private func discardFailed() { coordinator.deleteRecovery() }
    @objc private func watchFolder() {
        if let watchTask {
            watchTask.cancel()
            self.watchTask = nil
            return
        }
        guard LocalWhisper.modelExists else {
            openSettings()
            let alert = NSAlert()
            alert.messageText = "Download Whisper in Transcription before watching a folder."
            alert.runModal()
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Watch until quit"
        panel.message = "Whisper will transcribe existing and new recordings locally. Text files are saved beside the audio. A sync app may share both."
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let languages = Settings.shared.languagePreferences
        let prompt = Settings.shared.vocabularyPrompt
        let replacements = Settings.shared.allReplacements
        watchTask = Task.detached(priority: .utility) { [weak self] in
            var inbox = RecordingInbox()
            let whisper = PreferredWhisper(codes: languages.codes)
            while !Task.isCancelled {
                do {
                    try await inbox.scan(url) { file in
                        try Task.checkCancellation()
                        let (raw, _) = try await AudioFileImporter.transcribe(file, with: whisper,
                            language: languages.singleHint, prompt: prompt, keepAlive: 30, complete: true)
                        return TextReplacement.apply(replacements, to: Hallucinations.filter(raw))
                    }
                    try await Task.sleep(for: .seconds(8))
                } catch {
                    guard !Task.isCancelled else { return }
                    await self?.watchFailed(error.localizedDescription)
                    return
                }
            }
        }
    }

    private func watchFailed(_ message: String) {
        guard !Task.isCancelled else { return }
        watchTask = nil
        let alert = NSAlert()
        alert.messageText = "Stopped watching recordings"
        alert.informativeText = message
        alert.runModal()
    }

    @objc private func importAudio() {
        guard coordinator.state == .idle else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        panel.message = "Uses your current engine. Long files are processed in parts. Smart text is skipped over 10 minutes."
        panel.prompt = "Transcribe"
        // A menu bar app is never active on its own: without this the panel
        // opens behind the frontmost app and the click seems to do nothing.
        NSApp.activate(ignoringOtherApps: true)
        panel.level = .modalPanel
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.coordinator.importAudio(url)
        }
        panel.makeKeyAndOrderFront(nil)
    }
    @objc private func cancelActiveDictation() { coordinator.cancel() }
    @objc private func showLastText() { coordinator.showLast() }
    @objc private func pasteLastText() { coordinator.pasteLast() }
    @objc private func checkForUpdates() { Updater.shared.checkForUpdates() }

    private func localCommand(_ command: LocalControl.Command) async throws -> Any {
        typealias Failure = LocalControl.Failure
        let meetings = MacMeetings.shared
        let settings = Settings.shared
        let offset = max(0, min(1_000_000, command.offset ?? 0))
        let limit = min(50, max(1, command.limit ?? 15))
        func page(_ items: [[String: Any]]) -> [String: Any] {
            ["items": Array(items.dropFirst(offset).prefix(limit)), "total": items.count,
             "has_more": items.count > offset + limit, "next_offset": offset + limit]
        }
        func allow(_ title: String, _ detail: String) throws {
            guard NSApp.modalWindow == nil else { throw Failure("Close the current dialog in Hlas first.") }
            let alert = NSAlert()
            alert.messageText = L(title)
            alert.informativeText = L(detail)
            alert.addButton(withTitle: L("Cancel"))
            alert.addButton(withTitle: L("Allow once"))
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertSecondButtonReturn, LocalControl.shared.enabled else {
                throw Failure("Not approved in Hlas.")
            }
        }
        func checkTextAccess() throws {
            let defaults = UserDefaults.standard
            if defaults.object(forKey: "mcpAllowText") == nil {
                // Local control is on by default, so the first agent that wants
                // your words has to ask. The answer is kept in General.
                guard NSApp.modalWindow == nil else { throw Failure("Close the current dialog in Hlas first.") }
                let alert = NSAlert()
                alert.messageText = L("Let AI agents read your transcripts?")
                alert.informativeText = L("An app on this Mac wants to read your dictations or meeting notes. Agents you connect may send that text to their AI provider. You can change this in Settings > General.")
                alert.addButton(withTitle: L("Don't Allow"))
                alert.addButton(withTitle: L("Allow"))
                NSApp.activate(ignoringOtherApps: true)
                defaults.set(alert.runModal() == .alertSecondButtonReturn, forKey: "mcpAllowText")
            }
            guard defaults.bool(forKey: "mcpAllowText") else {
                throw Failure("Text access is off. Enable it in Hlas > Settings > General.")
            }
        }
        func textPage(_ text: String) -> [String: Any] {
            let slice = text.dropFirst(offset).prefix(12000)
            return ["text": String(slice), "next_offset": offset + slice.count, "has_more": slice.endIndex < text.endIndex]
        }
        func receipt(_ id: String, wait: Bool = false) async throws -> [String: Any] {
            // Keep short jobs in the tool response. Longer jobs are addressed by
            // the same recording ID even if another meeting starts in the meantime.
            if wait {
                for _ in 0..<40 where meetings.processingID == id {
                    try await Task.sleep(for: .milliseconds(250))
                }
            }
            let canRead = UserDefaults.standard.bool(forKey: "mcpAllowText")
            if canRead && meetings.recordingID != id && meetings.processingID != id {
                await meetings.book.load()
            }
            let allowed = canRead && UserDefaults.standard.bool(forKey: "mcpAllowText")
            let file = meetings.savedAudio().first { $0.lastPathComponent == id }
            let note = allowed ? meetings.book.meetings.first { $0.recordingName == id } : nil
            let active = meetings.recordingID == id
            let processing = meetings.processingID == id
            guard active || processing || file != nil || note != nil else { throw Failure("Recording unavailable.") }
            var reply: [String: Any] = ["ok": true, "recording_id": id, "text_access": allowed]
            if let file, allowed { reply["audio_path"] = file.path }
            if active || processing {
                reply["state"] = active ? "recording" : "transcribing"
                reply["next"] = active ? "hlas_stop_meeting" : "hlas_meeting_result"
            } else if meetings.failedID == id {
                reply["state"] = "transcription_failed"
                reply["next"] = "hlas_transcribe"
            } else if let note {
                reply["state"] = "ready"
                reply["meeting_id"] = note.id.uuidString
                reply["transcript_path"] = meetings.book.path(for: note)
                reply["next"] = "hlas_read"
                reply["arguments"] = ["kind": "notes", "id": note.id.uuidString]
            } else {
                reply["state"] = "saved"
                if allowed { reply["next"] = "hlas_transcribe" }
            }
            return reply
        }
        switch command.action {
        case "meeting_result":
            guard let id = command.id else { throw Failure("Missing recording ID.") }
            return try await receipt(id, wait: true)
        case "status":
            return ["provider": meetings.provider, "languages": settings.preferredLanguages,
                    "offline_only": settings.offlineOnly, "dictation": String(describing: coordinator.state),
                    "recording_id": meetings.recordingID ?? meetings.processingID ?? meetings.lastRecordingID ?? "",
                    "recording": meetings.started != nil, "meeting_busy": meetings.busy,
                    "progress": meetings.progress ?? -1, "can_retry": coordinator.canRetry,
                    "text_access": UserDefaults.standard.bool(forKey: "mcpAllowText")] as [String: Any]
        case "open":
            switch command.value {
            case "history": openHistory()
            case "settings": openSettings()
            case "meetings": meetings.show()
            case "notes": meetings.show(.notes)
            case "stats": meetings.show(.stats)
            case "news": openWhatsNew()
            default: throw Failure("Unknown Hlas view.")
            }
        case "recordings":
            return page(meetings.savedAudio().map { ["id": $0.lastPathComponent, "label": RecordingList.title($0)] })
        case "transcribe", "play":
            guard !meetings.busy, coordinator.state == .idle,
                  let file = meetings.savedAudio().first(where: { $0.lastPathComponent == command.id })
            else { throw Failure("Recording unavailable or Hlas is busy.") }
            if command.action == "play" {
                try allow("Play a recording?", RecordingList.title(file))
                meetings.play(file)
            } else {
                let provider = meetings.providerID
                if !meetings.offline {
                    try allow(L("Send audio to %@?", meetings.provider), RecordingList.title(file) + ". " + L("The entire recording will be sent for transcription. Charges may apply."))
                }
                guard provider == meetings.providerID, !meetings.busy else { throw Failure("Provider changed or Hlas is busy.") }
                meetings.transcribe(file, localOnly: meetings.offline)
                guard meetings.progress != nil else { throw Failure("Transcription did not start.") }
                return try await receipt(file.lastPathComponent, wait: true)
            }
        case "start_meeting":
            guard !meetings.busy, coordinator.state == .idle, ["mic","mac_and_mic"].contains(command.value ?? "") else {
                throw Failure("Choose mic or mac_and_mic while Hlas is idle.")
            }
            let system = command.value == "mac_and_mic"
            try allow("Start recording a meeting?", L(system ? "Microphone and all Mac audio." : "Microphone only.") + " " +
                      L("Get permission from everyone first. Your automatic transcription settings apply."))
            guard !meetings.busy, coordinator.state == .idle else { throw Failure("Hlas is busy.") }
            await meetings.quickStart(system: system)
            guard let id = meetings.recordingID else { throw Failure("Meeting did not start. Check Hlas.") }
            agentMeeting = id
            return try await receipt(id)
        case "stop_meeting":
            guard let id = meetings.recordingID, !meetings.configuring else { throw Failure("No active meeting.") }
            if id != agentMeeting {
                try allow("Stop recording the meeting?", "An app wants to end the recording you started. What you recorded so far is saved.")
                guard meetings.recordingID == id else { throw Failure("No active meeting.") }
            }
            await meetings.stop()
            return try await receipt(id, wait: true)
        case "cancel_transcription":
            guard meetings.progress != nil else { throw Failure("No transcription in progress.") }
            meetings.cancelTranscription()
        case "start_dictation":
            guard !meetings.busy, coordinator.state == .idle else { throw Failure("Hlas is busy.") }
            try allow("Start a dictation?", L("Uses %@ and your current text settings. The result will open for review.", meetings.provider))
            guard !meetings.busy, coordinator.state == .idle else { throw Failure("Hlas is busy.") }
            coordinator.startForReview()
        case "stop_dictation":
            guard coordinator.state == .recording || coordinator.state == .starting else { throw Failure("No active dictation.") }
            coordinator.finishForReview()
        case "retry_local":
            guard coordinator.canRetry, LocalWhisper.modelExists else { throw Failure("No pending audio or local model.") }
            coordinator.retry(local: true)
        case "history", "dictation":
            try checkTextAccess()
            let items = History.shared.entries
            if command.action == "history" {
                return page(items.map { ["id": $0.id.uuidString, "date": $0.date.ISO8601Format(), "preview": String($0.text.prefix(120))] })
            }
            guard let item = items.first(where: { $0.id.uuidString == command.id }) else { throw Failure("Unknown dictation.") }
            return textPage(item.text)
        case "notes":
            try checkTextAccess()
            guard let id = UUID(uuidString: command.id ?? ""),
                  let text = await meetings.book.markdown(for: id) else { throw Failure("Unknown meeting.") }
            try checkTextAccess()
            return textPage(text)
        case "meetings":
            try checkTextAccess()
            await meetings.book.load()
            try checkTextAccess()
            return page(meetings.book.meetings.map { ["id": $0.id.uuidString, "date": $0.date.ISO8601Format(), "title": $0.title,
                                                       "folder": $0.folder, "recording": $0.recordingName ?? ""] })
        case "add_word":
            let word = (command.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty, word.count <= 100, !word.contains(where: { $0.isNewline }) else { throw Failure("Invalid word.") }
            try allow("Add to Hlas vocabulary?", word)
            if !settings.vocabulary.contains(word) { settings.vocabulary.append(word) }
        case "stats":
            return SpeechStats.shared.week.map { ["date": $0.date.ISO8601Format(), "words": $0.words, "count": $0.count, "seconds": $0.seconds] as [String: Any] }
        default: throw Failure("Unsupported Hlas action.")
        }
        return ["ok": true]
    }

    @objc private func openSettings() {
        SettingsWindow.shared.show(appDelegate: self)
    }

    @objc private func openAgents() { SettingsWindow.shared.show(appDelegate: self, pane: .general) }
    @objc private func openWhatsNew() {
        if let highlights { WhatsNewWindow.shared.show(highlights) }
    }

    @objc private func openOnboarding() {
        OnboardingWindow.shared.show()
    }

    @objc private func openHistory() {
        SettingsWindow.shared.show(appDelegate: self, pane: .history)
    }

    @objc private func showAbout() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Hlas",
            .applicationVersion: version,
            .credits: Credits.aboutText
        ])
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func openCreatorSite() { NSWorkspace.shared.open(Credits.creatorURL) }
    @objc private func openStudioSite() { NSWorkspace.shared.open(Credits.studioURL) }

    @objc private func openPrivacy() {
        LegalDocuments.open("Privacy")
    }

    @objc private func openThirdPartyNotices() {
        LegalDocuments.open("ThirdPartyNotices")
    }

    @objc private func exportDiagnostics() {
        DiagnosticsExporter.present()
    }
}

extension AppDelegate: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === recordingsMenu else { return }
        while let first = menu.items.first, first.action != #selector(showRecordings) {
            menu.removeItem(at: 0)
        }
        let files = MacMeetings.shared.recentRecordings()
        menu.insertItem(withTitle: L(files.isEmpty ? "No saved meetings yet" : "Recent meetings"),
                        action: nil, keyEquivalent: "", at: 0)
        for (index, file) in files.enumerated() {
            let item = menu.insertItem(withTitle: MacMeetings.shared.displayName(file), action: #selector(playRecording(_:)),
                                       keyEquivalent: "", at: index + 1)
            item.representedObject = file
            item.target = self
            item.image = NSImage(systemSymbolName: "play.circle", accessibilityDescription: "Play")
            item.toolTip = file.lastPathComponent
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard menu !== recordingsMenu else { return }
        for item in menu.items {
            let meeting = MacMeetings.shared
            if item.action == #selector(startMeeting(_:)) {
                let system = meeting.includeSystem != item.isAlternate
                item.representedObject = system
                item.title = meeting.configuring ? L("Preparing Meeting…") : L("Start Meeting") + " · " + L(system ? "Mac + Mic" : "Mic only")
                item.isHidden = meeting.started != nil
            }
            if item.action == #selector(stopMeeting) { item.isHidden = meeting.started == nil }
            if let watch = item.submenu?.items.first(where: { $0.action == #selector(watchFolder) }) {
                watch.title = L(watchTask == nil ? "Watch Folder Offline…" : "Stop Watching Folder")
            }
            if item.action == #selector(retryFailed) || item.action == #selector(discardFailed) {
                item.isHidden = !coordinator.canRetry
                item.toolTip = coordinator.recoveryReason
            }
            if item.action == #selector(retryLocal) { item.isHidden = !coordinator.canRetry || !LocalWhisper.modelExists }
            if let mode = item.representedObject as? String {
                item.state = mode == Settings.shared.outputMode.rawValue ? .on : .off
            }
        }
        if MacMeetings.shared.started != nil {
            statusSummaryItem?.title = L("Recording") + " · " + L(MacMeetings.shared.sourceLabel)
            return
        }
        let mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        let accessibility = Hotkey.hasAccessibilityPermission(prompt: false)
        if !mic || !accessibility {
            statusSummaryItem?.title = L("Hlas · Permission needed")
            return
        }
        let engine = Settings.shared.engine.displayName
        let language = Settings.shared.languagePreferences.summary
        statusSummaryItem?.title = "Hlas · \(engine) · \(language)"
    }
}


extension AppDelegate: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(selectOutputMode(_:)) && Settings.shared.offlineOnly {
            return menuItem.representedObject as? String == OutputMode.transcript.rawValue
        }
        if menuItem.action == #selector(playRecording(_:)) { return !MacMeetings.shared.ownsMic && coordinator.state == .idle }
        if menuItem.action == #selector(startMeeting(_:)) { return !MacMeetings.shared.busy && coordinator.state == .idle }
        if menuItem.action == #selector(stopMeeting) { return MacMeetings.shared.started != nil && !MacMeetings.shared.configuring }
        if menuItem.action == #selector(cancelActiveDictation) { return coordinator.state != .idle }
        if menuItem.action == #selector(showLastText) { return coordinator.lastResult != nil }
        if menuItem.action == #selector(pasteLastText) { return coordinator.hasLast && coordinator.state == .idle }
        if menuItem.action == #selector(importAudio) { return coordinator.state == .idle }
        return true
    }
}

/// Hlas lives in the menu bar. The Dock icon is opt-in, so Cmd-Tab can reach its windows.
@MainActor enum DockPresence {
    static let key = "showInDock"
    static var wanted: Bool { UserDefaults.standard.bool(forKey: key) }

    static func apply() {
        let policy: NSApplication.ActivationPolicy = wanted ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        let open = NSApp.windows.filter { $0.isVisible && $0.canBecomeMain }
        NSApp.setActivationPolicy(policy)
        guard !open.isEmpty else { return }
        // Leaving the Dock hides the app, which would close Settings under the user's pointer.
        DispatchQueue.main.async {
            NSApp.unhide(nil)
            NSApp.activate(ignoringOtherApps: true)
            open.forEach { $0.makeKeyAndOrderFront(nil) }
        }
    }
}
