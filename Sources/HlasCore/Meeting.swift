import Foundation

/// Extractive notes keep the original language, names and deadlines. Every
/// suggestion comes from a sentence the user can check in the transcript.
public struct Meeting: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var folder: String
    public var recordingName: String?
    public let date: Date
    public let duration: Double
    public let transcript: String
    public var turns: [SpeakerTranscript.Turn]?
    public var speakerNames: [Int: String]?
    public var uncertainSpeakers: Bool?

    public func labeledText(czech: Bool) -> String {
        guard let turns, !turns.isEmpty else { return transcript }
        return turns.map { turn in
            let t = Int(turn.start)
            let stamp = String(format: "%02d:%02d:%02d", t/3600, t/60%60, t%60)
            let label = speakerNames?[turn.speaker]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let who = label.isEmpty ? (czech ? "Mluvčí " : "Speaker ") + String(turn.speaker) : label
            return "[" + stamp + "] " + who + " · " + turn.text
        }.joined(separator: "\n\n")
    }
    public var highlights: [String]
    public var decisions: [String]
    public var actions: [Action]
    public var personalNotes: String
    public var wordCount: Int
    /// Written by a language model from the user's instructions and editable
    /// afterwards. Optional, so notes saved by older versions still load.
    public var summary: String?
    /// The instructions the summary was written with.
    public var summaryPrompt: String?
    /// Made from the live transcript, which can miss words. The recording still
    /// counts as not transcribed.
    public var fromLive: Bool?
    /// The user changed the summary by hand, so nothing may rewrite it unasked.
    public var summaryEdited: Bool?
    /// The summary was written from a live transcript that full notes replaced.
    public var summaryFromLive: Bool?

    public struct Action: Codable, Equatable, Identifiable, Sendable {
        public var id = UUID()
        public var text: String
        public var complete = false
        public init(_ value: String) { text = value }
    }

    public init(transcript: String, title: String, folder: String = "", duration: Double, date: Date = Date()) {
        self.id = UUID()
        self.title = String(title.prefix(140))
        self.folder = String(folder.prefix(64))
        self.date = date
        self.duration = max(0, duration)
        self.transcript = transcript
        personalNotes = ""
        wordCount = Self.words(transcript)
        let notes = Self.extract(transcript)
        highlights = notes.0
        decisions = notes.1
        actions = notes.2.map(Action.init)
    }

    /// True while highlights, decisions and tasks are still what Hlas picked out itself.
    public var hasOnlyExtractedPoints: Bool {
        let fresh = Self.extract(transcript)
        return highlights == fresh.0 && decisions == fresh.1 && actions.map(\.text) == fresh.2 && !actions.contains(where: \.complete)
    }

    public static func words(_ text: String) -> Int {
        var count = 0, inside = false
        for char in text {
            if char.isWhitespace { inside = false }
            else if !inside { count += 1; inside = true }
        }
        return count
    }

    // Compile the immutable phrase rules once, outside the per-sentence loop.
    private enum Rule {
        static let task = try! NSRegularExpression(pattern: #"\b(ukol|to do|todo|action item|musim|musime|potrebujeme|treba zaridit|zaridim|pripravim|poslu|posli|zajistim|dodelam|zavolam|overim|doda|posle|pripravi|pripravit|udelat|zkontrolovat|prosim o|nezapomen|poslem|zabezpecim|we need to|i will|i'll|we'll|please send|please prepare|follow up|will send|will prepare|will check|assigned to)\b"#)
        static let decision = try! NSRegularExpression(pattern: #"\b(dohodli|domluvili|rozhodli|schvalili|schvaleno|plati ze|dohoda|rozhodnuti|zustaneme|vybrali|potvrdili|approved|we agreed|we decided|decision is|confirmed|we chose)\b"#)
        static let negate = try! NSRegularExpression(pattern: #"\b(nemusime|nemusim|nemusi|nebudeme|neplati|zruseno|zrusili|odmitli|not approved|no need to|do not|don't|cancelled|rejected|not confirmed|not agreed)\b"#)
        static let important = try! NSRegularExpression(pattern: #"\b(cil|tema|plan|termin|rozpocet|cena|problem|pristi|priste|vysledek|dulezite|risk|deadline|budget|next|goal|milestone|problem|plan|project|launch)\b"#)
    }

    private static func extract(_ text: String) -> ([String], [String], [String]) {
        var seen = Set<String>(), decisions = [String](), tasks = [String]()
        var best: [(index: Int, score: Int, line: String)] = []
        let locale = Locale(identifier: "cs_CZ")
        var index = 0
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { value, _, _, _ in
            guard let value else { return }
            for part in value.split(whereSeparator: { $0.isNewline }) {
                let line = part.trimmingCharacters(in: .whitespacesAndNewlines)
                guard line.count >= 4 else { continue }
                let i = index
                index += 1
                let normalized = line.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: locale)
                    .replacingOccurrences(of: "’", with: "'")
                guard seen.insert(normalized).inserted else { continue }
                let range = NSRange(location: 0, length: normalized.utf16.count)
                func matches(_ rule: NSRegularExpression) -> Bool {
                    rule.firstMatch(in: normalized, range: range) != nil
                }
                let decision = matches(Rule.decision)
                let task = matches(Rule.task)
                if (decision || task) && !line.hasSuffix("?") && !matches(Rule.negate) {
                    if decision { decisions.append(line) }
                    if task { tasks.append(line) }
                    continue
                }
                let score = (matches(Rule.important) ? 5 : 0) + (line.contains(where: \.isNumber) ? 2 : 0)
                    + (line.count >= 24 ? 1 : 0) + (i == 0 ? 1 : 0)
                // Keep the five highest scores, preserving the first occurrence on ties.
                let rank = best.firstIndex { $0.score < score } ?? best.count
                if rank < 5 {
                    best.insert((i, score, line), at: rank)
                    if best.count > 5 { best.removeLast() }
                }
            }
        }
        return (best.sorted { $0.index < $1.index }.map(\.line), decisions, tasks)
    }

    public func markdown(czech: Bool) -> String {
        var sections = ["# " + title, date.formatted(date: .abbreviated, time: .shortened)]
        func add(_ name: String, _ lines: [String]) {
            if !lines.isEmpty { sections.append("## " + name + "\n" + lines.joined(separator: "\n")) }
        }
        if let summary = summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            add(czech ? "Shrnutí" : "Summary", [summary])
        }
        func filled(_ lines: [String]) -> [String] {
            lines.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.map { "- " + $0 }
        }
        add(czech ? "Hlavní body" : "Highlights", filled(highlights))
        add(czech ? "Rozhodnutí" : "Decisions", filled(decisions))
        add(czech ? "Úkoly" : "Tasks", actions.map { ($0.complete ? "- [x] " : "- [ ] ") + $0.text })
        if !personalNotes.isEmpty { add(czech ? "Poznámky" : "Notes", [personalNotes]) }
        add(czech ? "Přepis" : "Transcript", [labeledText(czech: czech)])
        return sections.joined(separator: "\n\n")
    }
}

/// A UUID is the only file name. User-entered folders are labels, never paths.
public struct MeetingFiles: Sendable {
    public let root: URL
    public init(root: URL) { self.root = root }
    private func url(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString + ".json") }

    public func put(_ item: Meeting) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        var directory = root
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try directory.setResourceValues(flags)
        let data = try JSONEncoder().encode(item)
        #if os(iOS)
        try data.write(to: url(item.id), options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: url(item.id), options: .atomic)
        #endif
    }

    public func delete(_ item: Meeting) throws { try FileManager.default.removeItem(at: url(item.id)) }

    /// Read one saved note without decoding the rest of the library.
    public func get(_ id: UUID) -> Meeting? {
        let file = url(id)
        guard (try? file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])).map({
            $0.isSymbolicLink == false && $0.isRegularFile == true
        }) == true, let data = try? Data(contentsOf: file),
        let note = try? JSONDecoder().decode(Meeting.self, from: data), note.id == id else { return nil }
        return note
    }

    public func all() throws -> [Meeting] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return [] }
        let urls = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey])
        return urls.compactMap { file -> Meeting? in
            guard file.pathExtension == "json",
                  let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                  (try? file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                  let data = try? Data(contentsOf: file),
                  let value = try? JSONDecoder().decode(Meeting.self, from: data),
                  value.id == id else { return nil }
            return value
        }.sorted { $0.date > $1.date }
    }
}

public struct SpeechDay: Codable, Equatable, Sendable {
    public var date: Date
    public var words: Int
    public var seconds: Double
    public var count: Int

    public init(date: Date, words: Int = 0, seconds: Double = 0, count: Int = 0) {
        self.date = date
        self.words = words
        self.seconds = seconds
        self.count = count
    }

    public static func week(_ history: [SpeechDay], through end: Date = Date(),
                            calendar: Calendar = .current) -> [SpeechDay] {
        let today = calendar.startOfDay(for: end)
        return (-6...0).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: offset, to: today) else { return nil }
            return history.filter { calendar.isDate($0.date, inSameDayAs: date) }
                .reduce(into: SpeechDay(date: date)) { sum, entry in
                    sum.words += entry.words
                    sum.seconds += entry.seconds
                    sum.count += entry.count
                }
        }
    }
}
