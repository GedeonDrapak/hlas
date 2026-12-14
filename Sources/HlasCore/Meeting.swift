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

    public static func words(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace }).count
    }

    private static func extract(_ text: String) -> ([String], [String], [String]) {
        var lines: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { value, _, _, _ in
            guard let value else { return }
            for part in value.split(whereSeparator: { $0.isNewline }) {
                let sentence = part.trimmingCharacters(in: .whitespacesAndNewlines)
                if sentence.count >= 4 { lines.append(sentence) }
            }
        }
        let task = /\b(ukol|to do|todo|action item|musim|musime|potrebujeme|treba zaridit|zaridim|pripravim|poslu|posli|zajistim|dodelam|zavolam|overim|doda|posle|pripravi|pripravit|udelat|zkontrolovat|prosim o|nezapomen|poslem|zabezpecim|we need to|i will|i'll|we'll|please send|please prepare|follow up|will send|will prepare|will check|assigned to)\b/
        let decision = /\b(dohodli|domluvili|rozhodli|schvalili|schvaleno|plati ze|dohoda|rozhodnuti|zustaneme|vybrali|potvrdili|approved|we agreed|we decided|decision is|confirmed|we chose)\b/
        let negate = /\b(nemusime|nemusim|nemusi|nebudeme|neplati|zruseno|zrusili|odmitli|not approved|no need to|do not|don't|cancelled|rejected|not confirmed|not agreed)\b/
        let important = /\b(cil|tema|plan|termin|rozpocet|cena|problem|pristi|priste|vysledek|dulezite|risk|deadline|budget|next|goal|milestone|problem|plan|project|launch)\b/
        var seen = Set<String>(), decisions = [String](), tasks = [String]()
        var candidates: [(index: Int, score: Int)] = []
        let locale = Locale(identifier: "cs_CZ")
        for (i, line) in lines.enumerated() {
            let normalized = line.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: locale)
                .replacingOccurrences(of: "’", with: "'")
            guard seen.insert(normalized).inserted else { continue }
            let positive = !normalized.contains(negate) && !line.hasSuffix("?")
            let isDecision = positive && normalized.contains(decision)
            let isTask = positive && normalized.contains(task)
            if isDecision { decisions.append(line) }
            if isTask { tasks.append(line) }
            if isDecision || isTask { continue }
            let score = (normalized.contains(important) ? 5 : 0) + (line.contains(where: \.isNumber) ? 2 : 0)
                + (line.count >= 24 ? 1 : 0) + (i == 0 ? 1 : 0)
            candidates.append((i, score))
        }
        let best = candidates.sorted { $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score }
            .prefix(5).map(\.index).sorted().map { lines[$0] }
        return (best, decisions, tasks)
    }

    public func markdown(czech: Bool) -> String {
        var sections = ["# " + title, date.formatted(date: .abbreviated, time: .shortened)]
        func add(_ name: String, _ lines: [String]) {
            if !lines.isEmpty { sections.append("## " + name + "\n" + lines.joined(separator: "\n")) }
        }
        add(czech ? "Shrnutí" : "Highlights", highlights.map { "- " + $0 })
        add(czech ? "Rozhodnutí" : "Decisions", decisions.map { "- " + $0 })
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
