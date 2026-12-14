import AVFoundation
import Foundation
import HlasCore
import Speech
import UIKit

struct PhoneError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// A warm audio session is only started explicitly in the foreground. While
/// idle, return before conversion. No pre-roll, temporary audio or disk spool.
final class Capture: @unchecked Sendable {
    private let lock = NSLock()
    private let engine = AVAudioEngine()
    private var installed = false
    private var samples = [Float]()
    private var take: UUID?
    private var peak: Float = 0
    private let capacity = 60 * 16_000

    var level: Float { lock.withLock { peak } }
    var running: Bool { engine.isRunning }

    func prepare(onLimit: @escaping @Sendable (UUID) -> Void) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: [.allowBluetoothHFP])
        try session.setActive(true)
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
            let mono = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
            let converter = AVAudioConverter(from: format, to: mono)
        else { throw PhoneError("Mikrofon není dostupný.") }
        let pipeline = Converter(mono, converter)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] pcm, _ in
            guard let self, let id = self.lock.withLock({ self.take }),
                let converted = pipeline.convert(pcm, id: id),
                let data = converted.floatChannelData?[0] else { return }
            let full = self.lock.withLock {
                guard self.take == id else { return false }
                let count = min(self.capacity - self.samples.count, Int(converted.frameLength))
                guard count > 0 else { return false }
                let buffer = UnsafeBufferPointer(start: data, count: count)
                self.samples.append(contentsOf: buffer)
                let amplitude = buffer.reduce(Float(0)) { max($0, abs($1)) }
                self.peak = max(self.peak * 0.75, min(1, amplitude * 2.5))
                if self.samples.count == self.capacity {
                    self.take = nil
                    return true
                }
                return false
            }
            if full { onLimit(id) }
        }
        installed = true
        engine.prepare()
        try engine.start()
    }

    // Only the serial audio tap uses the converter and its reusable output.
    private final class Converter: @unchecked Sendable {
        let format: AVAudioFormat
        let converter: AVAudioConverter
        var buffer: AVAudioPCMBuffer?
        var last: UUID?
        init(_ format: AVAudioFormat, _ converter: AVAudioConverter) {
            self.format = format
            self.converter = converter
        }

        func convert(_ pcm: AVAudioPCMBuffer, id: UUID) -> AVAudioPCMBuffer? {
            if id != last { converter.reset(); last = id }
            let capacity = AVAudioFrameCount(ceil(Double(pcm.frameLength) * 16000 / pcm.format.sampleRate)) + 32
            if (buffer?.frameCapacity ?? 0) < capacity {
                buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity)
            }
            guard let buffer else { return nil }
            buffer.frameLength = 0
            var consumed = false
            var error: NSError?
            converter.convert(to: buffer, error: &error) { _, flag in
                if consumed { flag.pointee = .noDataNow; return nil }
                consumed = true
                flag.pointee = .haveData
                return pcm
            }
            return error == nil ? buffer : nil
        }
    }

    func begin(_ id: UUID) {
        lock.withLock {
            samples.removeAll(keepingCapacity: true)
            samples.reserveCapacity(16_000 * 4)
            take = id
            peak = 0
        }
    }

    func end() -> [Float] {
        lock.withLock {
            take = nil
            peak = 0
            defer { samples = [] }
            return samples
        }
    }

    func shutdown() {
        _ = end()
        engine.stop()
        if installed { engine.inputNode.removeTap(onBus: 0); installed = false }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

@MainActor final class Dictation: ObservableObject {
    @Published var text = ""
    @Published var original = ""
    @Published var note = ""
    @Published private(set) var recording = false
    @Published private(set) var busy = false
    @Published private(set) var hasPending = false
    @Published private(set) var startedAt: Date?
    @Published var keyboardUntil: Date?
    @Published var needsPermissions = false
    @Published var openSettings = false
    private var pending: [Float] = []
    private var task: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var takeID = UUID()
    private var operation = UUID()
    private var preferences = PhonePreferences()
    private var mic: Capture?
    private var keyboard: KeyboardSession?
    private var keyboardRequest: UUID?
    var keyboardActive: Bool { keyboardUntil != nil }
    var level: Float {
        #if DEBUG && targetEnvironment(simulator)
        if simulated && recording {
            let time = Date().timeIntervalSinceReferenceDate
            return Float(0.18 + 0.73 * abs(sin(time * 3.2) * sin(time * 7.5)))
        }
        #endif
        return mic?.level ?? 0
    }

    #if DEBUG && targetEnvironment(simulator)
    let simulated = ProcessInfo.processInfo.arguments.contains("-HlasSimulatedCapture")
    #else
    let simulated = false
    #endif

    init() { KeyboardBridge.shared?.reset() }

    private func authorize(_ settings: PhonePreferences) async throws {
        if simulated { return }
        if settings.mode != .local {
            guard KeychainStore.string(for: settings.mode.rawValue)?.isEmpty == false else {
                openSettings = true
                throw PhoneError("Doplň klíč pro " + settings.mode.name + ".")
            }
        }
        guard await AVAudioApplication.requestRecordPermission() else {
            needsPermissions = true
            throw PhoneError("Povol mikrofon v nastavení iPhonu.")
        }
        if settings.mode == .local {
            let auth = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
            guard auth == .authorized else {
                needsPermissions = true
                throw PhoneError("Povol rozpoznávání řeči v nastavení iPhonu.")
            }
            if SFSpeechRecognizer(locale: Locale(identifier: settings.language))?.supportsOnDeviceRecognition != true {
                guard #available(iOS 26, *), await InstalledSpeech.available(settings.language) != nil else {
                    throw PhoneError("Tento jazyk nemá v telefonu offline přepis. Zkus jiný jazyk nebo vlastní API klíč.")
                }
            }
        }
        needsPermissions = false
    }

    func start(keyboardMode: Bool = false) async {
        guard !busy, !recording, !hasPending, !keyboardActive else { return }
        busy = true
        note = ""
        let config = PhonePreferences()
        let id = UUID()
        operation = id
        defer { if operation == id { busy = false } }
        do {
            try await authorize(config)
            guard operation == id, UIApplication.shared.applicationState == .active else { return }
            preferences = config
            if !simulated {
                let capture = Capture()
                mic = capture
                try capture.prepare { [weak self] take in
                    Task { @MainActor in
                        guard let self, take == self.takeID else { return }
                        self.stop()
                    }
                }
            }
            if keyboardMode {
                guard let bridge = KeyboardBridge.shared else { throw PhoneError("Sdílení s klávesnicí není dostupné.") }
                let session = KeyboardSession(owner: self, bridge: bridge, engine: config.display)
                keyboard = session
                keyboardUntil = session.deadline
                try session.activate()
            } else {
                beginTake(nil)
            }
        } catch {
            endKeyboard()
            mic?.shutdown()
            mic = nil
            note = error.localizedDescription
        }
    }

    func beginTake(_ request: UUID?) {
        guard !recording, !hasPending, !busy || request == nil else { return }
        if request != nil && (!keyboardActive || (!simulated && mic?.running != true)) {
            endKeyboard()
            return
        }
        keyboardRequest = request
        takeID = UUID()
        startedAt = Date()
        note = ""
        recording = true
        mic?.begin(takeID)
        keyboard?.update(.listening, request: request, started: startedAt)
    }

    func stop(keepForReview: Bool = false) {
        guard recording else { return }
        recording = false
        startedAt = nil
        pending = mic?.end() ?? []
        if keyboard == nil { mic?.shutdown(); mic = nil }
        #if DEBUG && targetEnvironment(simulator)
        if simulated { pending = Array(repeating: 0.08, count: 16_000) }
        #endif
        guard !pending.isEmpty else {
            note = "Žádný zvuk. Zkus to znovu."
            keyboard?.update(.ready)
            keyboardRequest = nil
            return
        }
        hasPending = true
        expiry?.cancel()
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(300)) } catch { return }
            self?.discard()
        }
        if keepForReview { note = "Záznam zastaven. Přepiš ho nebo zahoď." }
        else { transcribe() }
    }

    func deleteText() {
        original = ""
        text = ""
        note = ""
        if !busy && !recording && !hasPending { keyboard?.update(.ready) }
    }

    func discard(resetKeyboard: Bool = true) {
        if recording {
            _ = mic?.end()
            recording = false
            startedAt = nil
            if keyboard == nil { mic?.shutdown(); mic = nil }
        }
        operation = UUID()
        task?.cancel()
        task = nil
        expiry?.cancel()
        expiry = nil
        timeout?.cancel()
        timeout = nil
        pending = []
        hasPending = false
        busy = false
        note = ""
        keyboardRequest = nil
        if resetKeyboard { keyboard?.update(.ready) }
    }

    func endKeyboard() {
        guard keyboard != nil else { return }
        keyboard?.close()
        keyboard = nil
        keyboardUntil = nil
        keyboardRequest = nil
        if recording { stop(keepForReview: true) }
        mic?.shutdown()
        mic = nil
    }

    func interrupt() {
        if keyboardActive { endKeyboard() }
        else if recording { stop(keepForReview: true) }
    }

    func transcribe(retryWithCurrentSettings: Bool = false) {
        guard !busy, hasPending, !pending.isEmpty else { return }
        if retryWithCurrentSettings && !keyboardActive { preferences = PhonePreferences() }
        let id = UUID()
        operation = id
        busy = true
        note = "Přepisuju…"
        keyboard?.update(.transcribing, request: keyboardRequest)
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(90)) } catch { return }
            if self?.operation == id { self?.fail("Přepis trvá dlouho. Zkus to znovu.") }
        }
        #if DEBUG && targetEnvironment(simulator)
        if simulated {
            task = Task {
                try? await Task.sleep(for: .milliseconds(350))
                guard operation == id else { return }
                finish("Zítra ráno pošlu nabídku Petrovi.")
            }
            return
        }
        #endif
        let config = preferences
        task = Task {
            do {
                guard let audio = AudioPreparation.padded(pending) else {
                    fail("Neslyším řeč.")
                    return
                }
                let engine = try await config.engineForTranscription()
                try Task.checkCancellation()
                let value = try await engine.transcribe(samples: audio, language: config.preferred.singleHint,
                    prompt: config.words.joined(separator: ", "), keepAlive: 0)
                guard operation == id else { return }
                let raw = Hallucinations.filter(value)
                guard !raw.isEmpty else { fail("Nepodařilo se rozpoznat řeč."); return }
                let cleaned = config.cleanup ? TextCleanup.apply(raw, options: .init()) : raw
                var output = cleaned.isEmpty ? raw : cleaned
                if let style = config.style, let formatter = SmartTextProcessor.phone(config) {
                    note = "Upravuju text…"
                    do { output = try await formatter.process(output, style: style) }
                    catch { output = raw }
                }
                guard operation == id, !Task.isCancelled else { return }
                original = raw == output ? "" : raw
                finish(output)
            } catch { if operation == id { fail(error.localizedDescription) } }
        }
    }

    private func fail(_ why: String) {
        operation = UUID()
        timeout?.cancel()
        task?.cancel()
        busy = false
        note = why
        keyboard?.update(.failed, request: keyboardRequest, message: "Přepis se nezdařil. Zkus to znovu.")
    }

    private func finish(_ value: String) {
        let output = Hallucinations.filter(value)
        guard !output.isEmpty else { fail("Nepodařilo se rozpoznat řeč."); return }
        let request = keyboardRequest
        SpeechStats.shared.add(words: Meeting.words(output), seconds: Double(pending.count) / 16_000)
        text = output
        discard(resetKeyboard: false)
        if let request { keyboard?.update(.result, request: request, text: output) }
    }
}
