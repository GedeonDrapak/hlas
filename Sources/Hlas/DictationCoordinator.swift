import AppKit
import HlasCore

@MainActor final class DictationCoordinator {
    enum State { case idle, starting, recording, transcribing, formatting }
    private(set) var state: State = .idle
    private let recorder: AudioRecorder
    private let overlay: OverlayPanel
    private let onRecording: (Bool) -> Void
    private var task: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private var sessionID = UUID()
    private var pressedAt: Date?
    private var stopWhenReady = false
    private var localPrefetched = false
    private var snapshot: Snapshot?
    private var phraseTask: Task<Void, Never>?
    private var committed = 0
    private var prefix = ""
    private var recoveredPrefix = ""
    private var recovery: (samples: [Float], snapshot: Snapshot)?
    private var expiry: Task<Void, Never>?
    private(set) var recoveryReason = ""
    var canRetry: Bool { recovery != nil && state == .idle }
    /// Audio of the dictation being transcribed, kept for History if the user cancels.
    private var inFlight: [Float]?
    /// The History copy of a failed dictation, removed once a retry succeeds.
    private var recoveryUnsent: UUID?
    private var retryUnsent: (session: UUID, item: UUID)?

    // One request at a time. If we fall behind, leave the rest for the final pass.
    private func phrase(id: UUID, end: Int, samples: [Float]) {
        guard let snap = snapshot, snap.id == id, state == .recording,
              !Settings.shared.offlineOnly, phraseTask == nil, end - samples.count == committed else { return }
        phraseTask = Task {
            defer { if id == sessionID { phraseTask = nil } }
            guard let audio = AudioPreparation.padded(samples),
                  let result = try? await snap.transcriber.transcribe(samples: audio, language: snap.language,
                      prompt: snap.prompt, keepAlive: snap.keepAlive),
                  id == sessionID, !Task.isCancelled else { return }
            let text = Hallucinations.filter(result).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            committed = end
            prefix += (prefix.isEmpty ? "" : " ") + text
            overlay.model.preview = String(prefix.suffix(70))
        }
    }

    private func clearPhrases() {
        phraseTask?.cancel()
        phraseTask = nil
        committed = 0
        prefix = ""
        overlay.model.preview = ""
    }

    func discardRecovery() {
        expiry?.cancel()
        expiry = nil
        recovery = nil
        recoveryUnsent = nil
        recoveryReason = ""
        recoveredPrefix = ""
    }

    /// The user wants the failed recording gone, its copy in History too.
    func deleteRecovery() {
        if let recoveryUnsent { UnsentDictations.shared.remove(recoveryUnsent) }
        discardRecovery()
    }

    func retry(local: Bool) {
        guard state == .idle, let saved = recovery else { return }
        let prior = saved.snapshot
        guard local || !Settings.shared.offlineOnly || prior.engine == "local" else { return }
        prefix = recoveredPrefix
        let unsent = recoveryUnsent
        discardRecovery()
        hideTask?.cancel()
        sessionID = UUID()
        let snap = Snapshot(id: sessionID, transcriber: local ? PreferredWhisper(codes: prior.preferred) : prior.transcriber, preferred: prior.preferred,
            engine: local ? "local" : prior.engine, language: prior.language, prompt: prior.prompt,
            keepAlive: prior.keepAlive, mode: local ? .transcript : prior.mode,
            processor: local ? nil : prior.processor, replacements: prior.replacements, cleanup: prior.cleanup,
            target: nil, saveHistory: prior.saveHistory && Settings.shared.historyEnabled, isImport: true, style: prior.style,
            translate: local ? nil : prior.translate)
        snapshot = snap
        retryUnsent = unsent.map { (snap.id, $0) }
        state = .transcribing
        overlay.show(.transcribing)
        task = Task { await process(samples: saved.samples, snap: snap) }
    }

    private(set) var lastResult: (text: String, raw: String)?

    private struct Snapshot {
        let id: UUID
        let transcriber: Transcriber
        let preferred: [String]
        let engine: String
        let language: String?
        let prompt: String?
        let keepAlive: Double
        let mode: OutputMode
        let processor: SmartTextProcessor?
        let replacements: [TextReplacement]
        let cleanup: TextCleanupOptions
        let target: TextInjector.Target?
        let saveHistory: Bool
        let isImport: Bool
        var style: WritingContext = .standard
        /// Language code when Shift was held.
        var translate: String?
    }

    init(recorder: AudioRecorder, overlay: OverlayPanel, onRecording: @escaping (Bool) -> Void) {
        self.recorder = recorder; self.overlay = overlay; self.onRecording = onRecording
        recorder.onPhrase = { [weak self] id, end, samples in self?.phrase(id: id, end: end, samples: samples) }
        recorder.onLevel = { [weak self] level, seconds in
            guard let self, self.state == .recording else { return }
            if level > 0.03, !self.localPrefetched, self.snapshot?.engine == "local" {
                self.localPrefetched = true
                LocalTranscriberHolder.shared.prepare(keepAlive: 600)
            }
            self.overlay.model.push(level: level)
            self.overlay.model.elapsed = seconds
        }
        recorder.onLimit = { [weak self] in self?.stop() }
    }

    /// With quick-tap off, recording starts only once the key has been held
    /// this long, so a tap on Globe (keyboard layout, emoji) never starts the
    /// microphone or shows the pill.
    static let holdToStart: Duration = .milliseconds(250)
    private var pendingStart: Task<Void, Never>?

    func press() {
        if state == .recording || state == .starting { pressedAt = nil; stop(); return }
        pressedAt = Date()
        wantsTranslation = NSEvent.modifierFlags.contains(.shift)
        guard !Settings.shared.quickTapEnabled else { start(); return }
        pendingStart?.cancel()
        pendingStart = Task { [weak self] in
            try? await Task.sleep(for: Self.holdToStart)
            guard !Task.isCancelled, let self, self.pressedAt != nil else { return }
            self.start()
        }
    }
    /// Shift together with the dictation key, before or after it.
    private var wantsTranslation = false
    func translate() {
        guard pressedAt != nil else { return }
        wantsTranslation = true
        let target = Settings.shared.translationTarget
        guard !target.isEmpty, !Settings.shared.offlineOnly, state == .starting || state == .recording, snapshot?.translate == nil else { return }
        snapshot?.translate = target
        overlay.model.translation = target
    }

    func release() {
        guard let pressedAt else { return }
        // A short tap latches hands-free recording, unless quick-tap is off.
        if Settings.shared.quickTapEnabled, Date().timeIntervalSince(pressedAt) < 0.35 { return }
        self.pressedAt = nil
        if let pending = pendingStart {
            pendingStart = nil
            pending.cancel()
            // Released before the hold threshold: a tap, not a dictation.
            if state == .idle { return }
        }
        stop()
    }

    func startForReview() { start(reviewOnly: true) }
    func finishForReview() { stop() }

    private func start(reviewOnly: Bool = false) {
        guard state == .idle else { pressedAt = nil; NSSound.beep(); return }
        clearPhrases()
        hideTask?.cancel()
        let settings = Settings.shared
        sessionID = UUID()
        // With Right Option as the hotkey, only Left Option (NX_DEVICELALTKEYMASK) means "Transcript once".
        let optionHeld = settings.hotkey == .rightOption
            ? CGEventSource.flagsState(.combinedSessionState).rawValue & 0x20 != 0
            : NSEvent.modifierFlags.contains(.option)
        let mode: OutputMode = optionHeld || settings.offlineOnly ? .transcript : WritingContext.mode(
            for: NSWorkspace.shared.frontmostApplication?.bundleIdentifier, preferred: settings.outputMode)
        let translate = wantsTranslation && !reviewOnly && !settings.offlineOnly && !settings.translationTarget.isEmpty ? settings.translationTarget : nil
        wantsTranslation = false
        let segmented = settings.liveSegments && !settings.offlineOnly && [.gemini, .hlasCloud].contains(settings.engine)
        let snap = Snapshot(id: sessionID, transcriber: TranscriberFactory.make(), preferred: settings.languagePreferences.codes, engine: settings.engine.rawValue,
            language: settings.languagePreferences.singleHint, prompt: settings.vocabularyPrompt,
            keepAlive: settings.modelKeepAliveSeconds, mode: mode, processor: SmartTextProcessor.configured(),
            replacements: settings.allReplacements, cleanup: settings.cleanupOptions, target: reviewOnly ? nil : TextInjector.Target.capture(),
            saveHistory: settings.historyEnabled, isImport: false,
            style: WritingContext.style(for: NSWorkspace.shared.frontmostApplication?.bundleIdentifier), translate: translate)
        snapshot = snap
        localPrefetched = false
        stopWhenReady = false
        state = .starting
        overlay.model.elapsed = 0
        overlay.model.mode = mode.title
        overlay.model.translation = translate
        overlay.model.sourceIcon = nil; overlay.model.sourceName = nil
        overlay.show(.starting)
        onRecording(true)
        Log.write("session=\(snap.id) engine=\(snap.engine) mode=\(mode.rawValue) phase=starting")
        task = Task {
            do {
                let device = try await recorder.start(id: snap.id, segmented: segmented)
                guard sessionID == snap.id, !Task.isCancelled else { return }
                if let device, !device.isBuiltIn {
                    overlay.model.sourceIcon = device.icon; overlay.model.sourceName = device.name
                }
                state = .recording
                overlay.show(.recording)
                if stopWhenReady { stop() }
            } catch {
                guard sessionID == snap.id, !Task.isCancelled else { return }
                finish(.error(error.localizedDescription), after: 3)
            }
        }
    }

    private func stop() {
        if state == .starting { stopWhenReady = true; return }
        guard state == .recording, let snap = snapshot else { return }
        state = .transcribing
        onRecording(false)
        overlay.show(.transcribing)
        task = Task {
            let samples = await recorder.stop(id: snap.id, immediately: Settings.shared.instantMicOff)
            guard sessionID == snap.id, !Task.isCancelled else { return }
            await process(samples: samples, snap: snap)
        }
    }

    private func process(samples: [Float], snap: Snapshot) async {
            let duration = Double(samples.count) / 16_000
            let stoppedAt = ContinuousClock.now
            inFlight = samples
            Log.write("session=\(snap.id) phase=stopped audio_s=\(duration)")
            do {
                await phraseTask?.value
                try Task.checkCancellation()
                let hasPrefix = !prefix.isEmpty
                let start = committed
                let prepared = await Task.detached(priority: .userInitiated) {
                    let remainder = start == 0 ? samples : Array(samples.dropFirst(start))
                    // Keep even a very short last word after a segment boundary.
                    if hasPrefix && remainder.count <= 4800 && remainder.contains(where: { abs($0) > 0.01 }) {
                        return AudioPreparation.padded(remainder + [Float](repeating: 0, count: 4801))
                    }
                    return AudioPreparation.padded(remainder)
                }.value
                try Task.checkCancellation()
                var raw = prefix
                var retried = false
                if let prepared {
                    let tail = try await snap.transcriber.transcribeRecovering(samples: prepared, language: snap.language,
                        prompt: snap.prompt, keepAlive: snap.keepAlive)
                    retried = tail.retried
                    if hasPrefix && tail.text.isEmpty {
                        throw NSError(domain: "Hlas", code: 422, userInfo: [NSLocalizedDescriptionKey: "No text for the last phrase. Retry from the Hlas menu."])
                    }
                    if !tail.text.isEmpty { raw += (raw.isEmpty ? "" : " ") + tail.text }
                }
                try Task.checkCancellation()
                guard sessionID == snap.id else { return }
                Log.write("session=\(snap.id) phase=stt_done elapsed=\(stoppedAt.duration(to: .now)) chars=\(raw.count) retried_unprimed=\(retried)")
                try await deliver(raw, duration: duration, snap: snap, stoppedAt: stoppedAt)
            } catch {
                guard sessionID == snap.id, !Task.isCancelled else { return }
                Log.write("session=\(snap.id) phase=failed")
                let unsent = committed > 0 ? Array(samples.dropFirst(committed)) : samples
                recovery = (unsent, snap)
                recoveryReason = error.localizedDescription
                recoveredPrefix = prefix
                if let pending = retryUnsent, pending.session == snap.id {
                    // A failed retry still belongs to the same copy in History.
                    recoveryUnsent = pending.item
                } else if snap.saveHistory && Settings.shared.historyEnabled && !snap.isImport {
                    recoveryUnsent = UnsentDictations.shared.keep(samples, reason: .failed)
                }
                expiry?.cancel()
                expiry = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(300)) } catch { return }
                    self?.discardRecovery()
                }
                finish(.error("Retry in Hlas menu · 5 min"), after: 6)
                Log.write("transcription recovery available")
            }
    }

    private func deliver(_ raw: String, duration: Double, snap: Snapshot, stoppedAt: ContinuousClock.Instant) async throws {
        guard !raw.isEmpty else { finish(.hidden); return }
        if let pending = retryUnsent, pending.session == snap.id {
            UnsentDictations.shared.remove(pending.item)
            retryUnsent = nil
        }
        lastResult = (raw, raw)
        let filtered = Hallucinations.filter(raw)
        let saved = snap.saveHistory && Settings.shared.historyEnabled
        let delivery = Settings.shared.switchedAppDelivery
        guard !filtered.isEmpty else {
            if saved { History.shared.add(raw, raw: raw, mode: .transcript, engine: snap.engine, duration: duration) }
            if DeliveryFallback.choose(hasTarget: snap.target != nil, setting: delivery, saved: saved, frontAcceptsPaste: false) == .history {
                finish(.saved, after: 1.6)
            } else {
                finish(.hidden)
                ResultWindow.shared.show(text: raw, original: raw, message: "This may be background audio. Review before copying.")
            }
            return
        }
        let cleaned = TextCleanup.apply(filtered, options: snap.cleanup)
        guard !cleaned.isEmpty else { finish(.hidden); return }
        var text = TextReplacement.apply(snap.replacements, to: cleaned)
        var recoveryMessage: String?
        let translating = snap.translate != nil
        if snap.mode == .smart && snap.isImport && duration > 600 {
            recoveryMessage = "Long recording ready. Smart text skipped to preserve the full transcript."
        } else if snap.mode == .smart || translating {
            overlay.model.translation = snap.translate
            state = .formatting
            overlay.show(.formatting)
            do {
                guard let processor = snap.processor else { throw translating ? SmartTextError.noTranslator : .missingKey }
                let began = ContinuousClock.now
                text = TextReplacement.apply(snap.replacements, to: try await processor.process(text, style: snap.style, translate: snap.translate))
                if translating ? TranslationRules.needsReview(text, original: cleaned) : WritingContext.needsReview(text, original: cleaned) {
                    recoveryMessage = "Check numbers, links and meaning before copying. Compare with Original."
                }
                Log.write("session=\(snap.id) phase=smart_done provider=\(processor.provider) elapsed=\(began.duration(to: .now))")
            } catch {
                if Task.isCancelled || error is CancellationError { return }
                recoveryMessage = error.localizedDescription
            }
        }
        if translating {
            // Cmd-V with Shift still held would be a different shortcut.
            for _ in 0..<40 where NSEvent.modifierFlags.contains(.shift) { try? await Task.sleep(for: .milliseconds(25)) }
        }
        try Task.checkCancellation()
        guard sessionID == snap.id else { return }
        lastResult = (text, raw)
        if !snap.isImport { SpeechStats.shared.add(words: Meeting.words(text), seconds: duration) }
        if saved {
            History.shared.add(text, raw: raw, mode: recoveryMessage != nil ? .transcript : translating ? .smart : snap.mode,
                               engine: snap.engine, duration: duration)
        }
        finish(.hidden)
        if let recoveryMessage {
            ResultWindow.shared.show(text: text, original: raw, message: recoveryMessage)
        } else if let target = snap.target, TextInjector.insert(text, target: target) {
            Log.write("session=\(snap.id) phase=paste_posted elapsed=\(stoppedAt.duration(to: .now))")
        } else {
            switch DeliveryFallback.choose(hasTarget: snap.target != nil, setting: delivery, saved: saved,
                                           frontAcceptsPaste: TextInjector.frontAcceptsPaste) {
            case .pasteFront:
                TextInjector.insert(text)
                Log.write("session=\(snap.id) phase=paste_posted_front elapsed=\(stoppedAt.duration(to: .now))")
            case .history:
                finish(.saved, after: 1.6)
                Log.write("session=\(snap.id) phase=delivery_history")
            case .window:
                ResultWindow.shared.show(text: text, original: raw,
                    message: snap.isImport ? "Transcription ready. Copy your text below."
                        : "You switched applications. Your text is ready to copy.")
                Log.write("session=\(snap.id) phase=delivery_review")
            }
        }
    }

    func importAudio(_ url: URL) {
        guard state == .idle else { return }
        hideTask?.cancel()
        let settings = Settings.shared
        sessionID = UUID()
        let snap = Snapshot(id: sessionID, transcriber: TranscriberFactory.make(), preferred: settings.languagePreferences.codes, engine: settings.engine.rawValue,
            language: settings.languagePreferences.singleHint, prompt: settings.vocabularyPrompt,
            keepAlive: settings.modelKeepAliveSeconds, mode: settings.outputMode, processor: SmartTextProcessor.configured(),
            replacements: settings.allReplacements, cleanup: settings.cleanupOptions, target: nil,
            saveHistory: settings.historyEnabled, isImport: true)
        snapshot = snap
        state = .transcribing
        overlay.show(.transcribing)
        task = Task {
            do {
                let began = ContinuousClock.now
                let transcriber = snap.transcriber, language = snap.language, prompt = snap.prompt
                let keepAlive = max(30, snap.keepAlive)
                let worker = Task.detached(priority: .userInitiated) {
                    try await AudioFileImporter.transcribe(url, with: transcriber, language: language, prompt: prompt, keepAlive: keepAlive)
                }
                let (raw, duration) = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                guard sessionID == snap.id else { return }
                try await deliver(raw, duration: duration, snap: snap, stoppedAt: began)
            } catch {
                guard sessionID == snap.id, !Task.isCancelled else { return }
                finish(.error(error.localizedDescription), after: 4)
            }
        }
    }

    func cancel() {
        // A shortcut (Fn+arrow) or Esc during the hold threshold is not a dictation.
        if pendingStart != nil { pendingStart?.cancel(); pendingStart = nil; pressedAt = nil }
        guard state != .idle else { return }
        // Esc throws the audio away unless the user chose to keep it in History.
        let keep = Settings.shared.cancelledDictations != .discard
            && snapshot.map { $0.saveHistory && Settings.shared.historyEnabled && !$0.isImport } ?? false
        let recording = state == .recording
        let captured = inFlight
        task?.cancel(); task = nil
        let cancelledID = sessionID
        sessionID = UUID()
        pressedAt = nil
        if keep && recording {
            let recorder = recorder
            Task {
                let samples = await recorder.stop(id: cancelledID, immediately: true)
                UnsentDictations.shared.keep(samples, reason: .cancelled)
            }
        } else {
            recorder.cancel(id: cancelledID)
            if keep, let captured { UnsentDictations.shared.keep(captured, reason: .cancelled) }
        }
        Log.write("dictation cancelled")
        finish(.cancelled, after: 0.8)
    }

    private func finish(_ state: OverlayState, after seconds: Double = 0) {
        clearPhrases()
        inFlight = nil
        overlay.model.translation = nil
        self.state = .idle
        if let snapshot, snapshot.engine == "local" { LocalTranscriberHolder.shared.releaseAfter(snapshot.keepAlive) }
        snapshot = nil
        onRecording(false)
        hideTask?.cancel()
        if state == .hidden { overlay.hide(); return }
        overlay.show(state)
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, self?.state == .idle else { return }
            self?.overlay.hide()
        }
    }
    /// Pastes the last result again at the cursor (Ctrl+Option+V). Falls back
    /// to History so it also works right after Hlas starts.
    func pasteLast() {
        guard state == .idle, let text = lastResult?.text ?? History.shared.entries.first?.text else { NSSound.beep(); return }
        Task {
            // Cmd-V with Ctrl and Option still held would be a different shortcut.
            for _ in 0..<40 where !NSEvent.modifierFlags.intersection([.control, .option, .shift]).isEmpty {
                try? await Task.sleep(for: .milliseconds(25))
            }
            TextInjector.insert(text, target: TextInjector.Target.capture())
            Log.write("paste_last chars=\(text.count)")
        }
    }
    var hasLast: Bool { lastResult != nil || !History.shared.entries.isEmpty }
    func showLast() {
        guard let lastResult else { return }
        ResultWindow.shared.show(text: lastResult.text, original: lastResult.raw, message: "Your last dictation",
                                 onMakeSmart: { [weak self] in self?.makeLastSmart() })
    }
    func makeLastSmart() {
        guard state == .idle, let lastResult else { return }
        guard let processor = SmartTextProcessor.configured() else {
            ResultWindow.shared.show(text: lastResult.raw, original: lastResult.raw, message: SmartTextError.missingKey.localizedDescription)
            return
        }
        hideTask?.cancel()
        let id = UUID(); sessionID = id
        state = .formatting
        overlay.show(.formatting)
        task = Task {
            do {
                let text = try await processor.process(lastResult.raw)
                guard sessionID == id, !Task.isCancelled else { return }
                self.lastResult = (text, lastResult.raw)
                History.shared.add(text, raw: lastResult.raw, mode: .smart)
                finish(.hidden)
                ResultWindow.shared.show(text: text, original: lastResult.raw, message: "Smart text is ready")
            } catch {
                guard sessionID == id, !Task.isCancelled else { return }
                finish(.hidden)
                ResultWindow.shared.show(text: lastResult.raw, original: lastResult.raw, message: error.localizedDescription)
            }
        }
    }
    func shutdown() { clearPhrases(); discardRecovery(); task?.cancel(); hideTask?.cancel(); recorder.shutdown(); LocalTranscriberHolder.shared.unloadAndWait() }
}
