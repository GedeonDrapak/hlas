import AVFoundation
import Combine
import HlasCore

/// Dictations that never became text: cancelled with Esc, or the
/// transcription failed. The audio stays on this Mac, next to History, so
/// the user can still get the words. Nothing is sent until they ask, or
/// until they turn on automatic transcription of cancelled dictations.
@MainActor final class UnsentDictations: ObservableObject {
    static let shared = UnsentDictations(
        directory: URL.applicationSupportDirectory.appendingPathComponent("Hlas/Unsent"), settings: .shared)
    static let automaticKey = "transcribeCancelledDictations"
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
    private let settings: Settings?
    private var observer: AnyCancellable?
    private var index: URL { directory.appendingPathComponent("index.json") }

    init(directory: URL, settings: Settings? = nil) {
        self.directory = directory
        self.settings = settings
        items = (try? Data(contentsOf: directory.appendingPathComponent("index.json")))
            .flatMap { try? JSONDecoder().decode([Item].self, from: $0) } ?? []
        items.removeAll { !FileManager.default.fileExists(atPath: file($0.id).path) }
        prune()
        observer = settings?.$historyRetentionDays.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.prune() }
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
        if reason == .cancelled, UserDefaults.standard.bool(forKey: Self.automaticKey) { transcribe(item.id) }
        return item.id
    }

    /// Uses the engine chosen now. The text goes to History like any dictation.
    func transcribe(_ id: UUID) {
        guard !transcribing.contains(id), let item = items.first(where: { $0.id == id }), let settings else { return }
        let url = file(id)
        let transcriber = TranscriberFactory.make()
        let language = settings.languagePreferences.singleHint, prompt = settings.vocabularyPrompt
        let keepAlive = settings.modelKeepAliveSeconds, engine = settings.engine.rawValue
        let cleanup = settings.cleanupOptions, replacements = settings.allReplacements
        transcribing.insert(id)
        issues[id] = nil
        Task {
            defer { transcribing.remove(id) }
            do {
                let samples = try await Task.detached(priority: .userInitiated) { try Self.read(url) }.value
                guard let audio = AudioPreparation.padded(samples) else { throw Silence() }
                let raw = try await transcriber.transcribeRecovering(samples: audio, language: language,
                                                                     prompt: prompt, keepAlive: keepAlive).text
                let filtered = Hallucinations.filter(raw)
                guard !filtered.isEmpty else { throw Silence() }
                let text = TextReplacement.apply(replacements, to: TextCleanup.apply(filtered, options: cleanup))
                History.shared.add(text.isEmpty ? filtered : text, raw: raw, mode: .transcript,
                                   engine: engine, duration: item.duration, date: item.date)
                remove(id)
            } catch {
                issues[id] = error.localizedDescription
            }
        }
    }

    func remove(_ id: UUID) {
        try? FileManager.default.removeItem(at: file(id))
        items.removeAll { $0.id == id }
        issues[id] = nil
        save()
    }

    func clear() {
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
