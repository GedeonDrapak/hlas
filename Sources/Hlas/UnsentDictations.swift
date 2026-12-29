import AVFoundation
import Combine
import HlasCore

/// Dictations that never became text: cancelled with Esc, or the
/// transcription failed. The audio stays on this Mac, next to History, so
/// the user can still get the words. Cancelled ones are kept only when the
/// user chose so, and nothing is sent until they ask or chose that too.
@MainActor final class UnsentDictations: ObservableObject {
    static let shared = UnsentDictations(
        directory: URL.applicationSupportDirectory.appendingPathComponent("Hlas/Unsent"), settings: .shared)
    static let limit = 20

    struct Item: Codable, Identifiable, Equatable {
        enum Reason: String, Codable { case cancelled, failed }
        let id: UUID
        let date: Date
        let duration: Double
        let reason: Reason
    }

    @Published private(set) var items: [Item] = []
    @Published private(set) var transcribing: Set<UUID> = []
    @Published private(set) var issues: [UUID: String] = [:]
    private let directory: URL
    // Replaced in tests.
    var makeTranscriber: () -> Transcriber = { TranscriberFactory.make() }
    var history: () -> History = { .shared }
    var show: (String, String) -> Void = { ResultWindow.shared.show(text: $0, original: $1, message: "Transcription ready. Copy your text below.") }
    private let settings: Settings?
    private var observers: Set<AnyCancellable> = []
    private var jobs: [UUID: Task<Void, Never>] = [:]
    private var expiryTimer: Timer?
    private var index: URL { directory.appendingPathComponent("index.json") }

    init(directory: URL, settings: Settings? = nil) {
        self.directory = directory
        self.settings = settings
        items = (try? Data(contentsOf: directory.appendingPathComponent("index.json")))
            .flatMap { try? JSONDecoder().decode([Item].self, from: $0) } ?? []
        items.removeAll { !FileManager.default.fileExists(atPath: file($0.id).path) }
        prune()
        guard let settings else { return }
        settings.$historyRetentionDays.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.prune() }
        }.store(in: &observers)
        // Offline only: nothing that already runs may go on sending.
        settings.$offlineOnly.dropFirst().filter { $0 }.sink { [weak self] _ in
            self?.jobs.values.forEach { $0.cancel() }
        }.store(in: &observers)
        expiryTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.prune() }
        }
    }

    func file(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".wav") }

    /// Keeps at least a second of sound. History off means nothing is kept.
    @discardableResult func keep(_ samples: [Float], reason: Item.Reason, at date: Date = Date()) -> UUID? {
        guard settings?.historyEnabled != false, samples.count >= 16_000,
              AudioPreparation.padded(samples) != nil else { return nil }
        let item = Item(id: UUID(), date: date, duration: Double(samples.count) / 16_000, reason: reason)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try WAVEncoder.encode(samples: samples).write(to: file(item.id), options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file(item.id).path)
        } catch {
            Log.write("unsent audio write failed")
            return nil
        }
        items.insert(item, at: 0)
        prune()
        Log.write("unsent audio kept reason=\(reason.rawValue) audio_s=\(item.duration)")
        if reason == .cancelled, settings?.cancelledDictations == .transcribe {
            // After the current event: Offline only cancels a dictation just before its value changes.
            Task { transcribe(item.id) }
        }
        return item.id
    }

    /// Uses the engine chosen now. The text goes to History like any dictation.
    func transcribe(_ id: UUID) {
        guard !transcribing.contains(id), let item = items.first(where: { $0.id == id }), let settings else { return }
        let url = file(id)
        let transcriber = makeTranscriber(), history = history(), show = show
        let language = settings.languagePreferences.singleHint, prompt = settings.vocabularyPrompt
        let keepAlive = settings.modelKeepAliveSeconds, engine = settings.engine.rawValue
        let cleanup = settings.cleanupOptions, replacements = settings.allReplacements
        transcribing.insert(id)
        issues[id] = nil
        jobs[id] = Task {
            defer { transcribing.remove(id); jobs[id] = nil }
            do {
                let samples = try await Task.detached(priority: .userInitiated) { try Self.read(url) }.value
                guard let audio = AudioPreparation.padded(samples) else { throw Silence() }
                let raw = try await transcriber.transcribeRecovering(samples: audio, language: language,
                                                                     prompt: prompt, keepAlive: keepAlive).text
                let filtered = Hallucinations.filter(raw)
                guard !filtered.isEmpty else { throw Silence() }
                let text = TextReplacement.apply(replacements, to: TextCleanup.apply(filtered, options: cleanup))
                try Task.checkCancellation()
                guard items.contains(where: { $0.id == id }) else { return }
                let final = text.isEmpty ? filtered : text
                // The audio goes away only once its words are somewhere.
                if !history.add(final, raw: raw, mode: .transcript, engine: engine, duration: item.duration, date: item.date) {
                    show(final, raw)
                }
                remove(id)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                issues[id] = error.localizedDescription
            }
        }
    }

    func remove(_ id: UUID) {
        jobs[id]?.cancel()
        try? FileManager.default.removeItem(at: file(id))
        items.removeAll { $0.id == id }
        issues[id] = nil
        save()
    }

    func clear() {
        jobs.values.forEach { $0.cancel() }
        for item in items { try? FileManager.default.removeItem(at: file(item.id)) }
        items = []
        issues = [:]
        save()
    }

    private func prune() {
        let days = settings?.historyRetentionDays ?? 0
        let old = items.enumerated().filter { offset, item in
            offset >= Self.limit || (days > 0 && item.date < Date().addingTimeInterval(-Double(days) * 86_400))
        }.map(\.element)
        for item in old where !transcribing.contains(item.id) { try? FileManager.default.removeItem(at: file(item.id)) }
        items.removeAll { item in old.contains(item) && !transcribing.contains(item.id) }
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        if items.isEmpty && !FileManager.default.fileExists(atPath: directory.path) { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        try? data.write(to: index, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: index.path)
    }

    nonisolated static func read(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard file.processingFormat.sampleRate == 16_000, file.processingFormat.channelCount == 1,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try file.read(into: buffer)
        guard let channel = buffer.floatChannelData?[0] else { throw CocoaError(.fileReadCorruptFile) }
        return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }

    struct Silence: LocalizedError {
        var errorDescription: String? { L("No speech found in this recording.") }
    }
}
