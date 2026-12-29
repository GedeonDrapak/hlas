import Foundation
import HlasCore
import Combine

@MainActor final class History: ObservableObject {
    static let shared = History(url: URL.applicationSupportDirectory.appendingPathComponent("Hlas/history.json"), settings: .shared)
    typealias Entry = TranscriptEntry
    @Published private(set) var entries: [Entry] = []
    /// Enough to find a dictation from last week. The file stays small: text only.
    static let limit = 500
    private let storage = DispatchQueue(label: "hlas.history", qos: .utility)
    private var clearGeneration = 0
    private var observer: AnyCancellable?
    private var expiryTimer: Timer?
    private let url: URL
    private let settings: Settings?

    init(url: URL, settings: Settings? = nil) {
        self.url = url
        self.settings = settings
        storage.async {
            let saved = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
            DispatchQueue.main.async {
                guard self.clearGeneration == 0 else { return }
                do {
                    let current = Set(self.entries.map(\.id))
                    self.entries += saved.filter { !current.contains($0.id) }
                    self.pruneAndSave()
                }
            }
        }
        guard let settings else { return }
        observer = settings.$historyRetentionDays.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.pruneAndSave() }
        }
        expiryTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pruneAndSave() }
        }
    }
    /// False when nothing was kept: History is off, or the entry is older than what it holds.
    @discardableResult func add(_ text: String, raw: String? = nil, mode: OutputMode = .transcript,
             engine: String? = nil, duration: Double? = nil, date: Date = Date()) -> Bool {
        guard settings?.historyEnabled != false else { return false }
        let entry = Entry(text: text, rawText: raw, mode: mode, engine: engine, duration: duration, date: date)
        entries.insert(entry, at: 0)
        pruneAndSave()
        return entries.contains { $0.id == entry.id }
    }
    func update(_ id: UUID, text: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        if entries[index].rawText == nil { entries[index].rawText = entries[index].text }
        entries[index].text = text
        pruneAndSave()
    }
    /// Serialize behind any pending saves and confirm the atomic replacement
    /// before removing the row. The original and edited text share one ID.
    func delete(_ id: UUID) throws {
        guard entries.contains(where: { $0.id == id }) else { return }
        let remaining = entries.filter { $0.id != id }
        let url = url
        try storage.sync { try Self.write(remaining, to: url) }
        entries = remaining
    }

    private nonisolated static func write(_ snapshot: [Entry], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(snapshot)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func pruneAndSave() {
        let days = settings?.historyRetentionDays ?? 0
        if days > 0 { entries.removeAll { $0.date < Date().addingTimeInterval(-Double(days) * 86400) } }
        entries.sort { $0.date > $1.date }
        if entries.count > Self.limit { entries = Array(entries.prefix(Self.limit)) }
        let snapshot = entries; let url = url
        storage.async {
            do {
                try Self.write(snapshot, to: url)
            } catch { Log.write("history write failed") }
        }
    }
    func clear() {
        clearGeneration += 1
        entries = []
        let url = url
        storage.async { try? FileManager.default.removeItem(at: url) }
    }
}
