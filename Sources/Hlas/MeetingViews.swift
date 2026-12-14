import Foundation
import HlasCore
import SwiftUI

private func tr(_ cs: String, _ en: String) -> String {
    #if os(iOS)
    cs
    #else
    en
    #endif
}

@MainActor final class MeetingBook: ObservableObject {
    @Published private(set) var meetings: [Meeting] = []
    @Published var warning = ""
    private let files: MeetingFiles
    private var revision = 0

    init(directory: URL = URL.applicationSupportDirectory.appendingPathComponent("Hlas/Meetings")) {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-HlasMeetingFixture") {
            files = MeetingFiles(root: URL.temporaryDirectory.appendingPathComponent(UUID().uuidString))
            let fixture = Meeting(transcript: "Cílem je rychlejší web pro malé týmy. Dohodli jsme se na spuštění v pátek. Petra připraví nové ukázky. Zítra pošlu rozpočet.",
                                  title: "Nový web", folder: "Studio", duration: 3825)
            try? files.put(fixture)
            return
        }
        #endif
        files = MeetingFiles(root: directory)
    }

    func load() async {
        let version = revision
        let files = files
        do {
            let list = try await Task.detached(priority: .utility) { try files.all() }.value
            if version == revision { meetings = list }
        } catch { warning = error.localizedDescription }
    }

    @discardableResult func save(_ value: Meeting) -> Bool {
        do {
            try files.put(value)
            revision += 1
            if let i = meetings.firstIndex(where: { $0.id == value.id }) { meetings[i] = value }
            else { meetings.insert(value, at: 0) }
            warning = ""
            return true
        } catch {
            warning = tr("Zápis se nepodařilo uložit. ", "Could not save notes. ") + error.localizedDescription
            return false
        }
    }

    func remove(_ value: Meeting) {
        do {
            try files.delete(value)
            revision += 1
            meetings.removeAll { $0.id == value.id }
        } catch { warning = error.localizedDescription }
    }

    func create(_ text: String, duration: Double, folder: String) async -> Meeting {
        let date = Date()
        let title = tr("Schůzka ", "Meeting ") + date.formatted(date: .abbreviated, time: .shortened)
        return await Task.detached(priority: .userInitiated) {
            Meeting(transcript: text, title: title, folder: folder, duration: duration, date: date)
        }.value
    }

    var folders: [String] { Set(meetings.map(\.folder).filter { !$0.isEmpty }).sorted() }
}

/// Daily totals only. No audio, words, contact or app identifiers are stored.
@MainActor final class SpeechStats: ObservableObject {
    static let shared = SpeechStats()
    private let key = "speechTotalsV1"
    private let defaults: UserDefaults
    @Published private(set) var days: [SpeechDay]
    var week: [SpeechDay] { SpeechDay.week(days) }

    init(defaults: UserDefaults = .standard) {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-HlasMeetingFixture") {
            self.defaults = UserDefaults(suiteName: UUID().uuidString)!
            days = zip(SpeechDay.week([]), [542, 720, 305, 831, 676, 320, 912]).map {
                SpeechDay(date: $0.date, words: $1, seconds: Double($1) * 0.45, count: 6)
            }
            return
        }
        #endif
        self.defaults = defaults
        days = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([SpeechDay].self, from: $0) } ?? []
    }

    func add(words: Int, seconds: Double) {
        guard words > 0, seconds > 0, seconds.isFinite, !defaults.bool(forKey: "disableLocalStats") else { return }
        var values = week
        guard !values.isEmpty else { return }
        values[values.count - 1].words += words
        values[values.count - 1].seconds += seconds
        values[values.count - 1].count += 1
        days = values
        defaults.set(try? JSONEncoder().encode(values), forKey: key)
    }

    func reset() { days = []; defaults.removeObject(forKey: key) }
}

struct StatsPanel: View {
    @ObservedObject var book: MeetingBook
    @ObservedObject var stats = SpeechStats.shared
    @AppStorage("disableLocalStats") private var disabled = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var entered = false
    @State private var confirm = false
    private let mint = Color(red: 0.1, green: 0.93, blue: 0.67)

    var body: some View {
        let week = stats.week
        let words = week.reduce(0) { $0 + $1.words }
        let total = week.reduce(0) { $0 + $1.seconds }
        let most = max(1, week.map(\.words).max() ?? 1)
        let count = week.reduce(0) { $0 + $1.count }
        let open = book.meetings.reduce(0) { $0 + $1.actions.filter { !$0.complete }.count }
        VStack(alignment: .leading, spacing: 14) {
            Text(tr("Posledních 7 dní", "Last 7 days")).font(.headline)
            VStack(alignment: .leading, spacing: 12) {
                Text(tr("Nadiktovaná slova", "Words dictated")).font(.subheadline)
                Text(words.formatted(.number.locale(Locale(identifier: tr("cs_CZ", "en_US"))))).font(.system(size: 45, weight: .semibold, design: .rounded))
                    .contentTransition(.numericText())
                HStack(alignment: .bottom, spacing: 8) {
                    ForEach(week, id: \.date) { day in
                        VStack(spacing: 7) {
                            Capsule().fill(Calendar.current.isDateInToday(day.date) ? mint : Color(white: 0.90))
                                .frame(width: 8, height: 4 + (entered || reduced ? 55 * CGFloat(day.words) / CGFloat(most) : 0))
                            Text(day.date.formatted(.dateTime.weekday(.abbreviated)
                                .locale(Locale(identifier: tr("cs_CZ","en_US")))))
                                .font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(day.date.formatted(date: .abbreviated, time: .omitted) + ", " + String(day.words))
                    }
                }
            }
            .padding(19).background(paint(.indigo, .teal), in: RoundedRectangle(cornerRadius: 24))
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 12) {
                metric(tr("Diktáty", "Dictations"), String(count), "mic", .purple, .pink)
                metric(tr("Slov za minutu", "Words per minute"), total > 0 ? String(Int((60 * Double(words)/total).rounded())) : "-", "waveform", .orange, .pink)
                metric(tr("Schůzky celkem", "Meetings saved"), String(book.meetings.count), "person.2", .blue, .cyan)
                metric(tr("Otevřené úkoly", "Open tasks"), String(open), "checklist", .green, .teal)
            }
            Toggle(tr("Měřit diktování v zařízení", "Track dictation on this device"),
                   isOn: Binding(get: { !disabled }, set: { disabled = !$0 })).tint(mint)
            Text(tr("Graf používá jen místní součty diktátů. Text ani zvuk se do statistik neukládají.",
                    "Only local dictation totals are counted. No text or audio is stored in statistics."))
                .font(.footnote).foregroundStyle(.secondary)
            Button(tr("Vymazat statistiky diktování", "Clear dictation counters"), role: .destructive) { confirm = true }
                .confirmationDialog(tr("Vymazat součty?", "Clear counters?"), isPresented: $confirm) {
                    Button(tr("Vymazat", "Clear"), role: .destructive) { stats.reset() }
                }
        }
        .onAppear { withAnimation(reduced ? nil : .smooth(duration: 0.55)) { entered = true } }
    }

    private func paint(_ a: Color, _ b: Color) -> some ShapeStyle {
        LinearGradient(colors: [a.opacity(0.58), b.opacity(0.26), Color(white: 0.12)],
                       startPoint: .topTrailing, endPoint: .bottomLeading)
    }

    private func metric(_ label: String, _ value: String, _ icon: String, _ a: Color, _ b: Color) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: icon).foregroundStyle(Color(white: 0.90))
            Text(value).font(.system(size: 32, weight: .semibold, design: .rounded))
            Text(label).font(.footnote)
        }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(paint(a, b), in: RoundedRectangle(cornerRadius: 21))
    }
}

struct MeetingShelf: View {
    @ObservedObject var book: MeetingBook
    @State private var filter = ""
    @State private var search = ""
    @State private var removing: Meeting?
    @Binding var selected: Meeting?
    private var visible: [Meeting] {
        book.meetings.filter {
            (filter.isEmpty || $0.folder == filter) &&
            (search.isEmpty || $0.title.localizedCaseInsensitiveContains(search)
             || $0.transcript.localizedCaseInsensitiveContains(search)
             || $0.personalNotes.localizedCaseInsensitiveContains(search))
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !book.warning.isEmpty { Text(book.warning).foregroundStyle(.orange) }
            if book.meetings.isEmpty {
                ContentUnavailableView(tr("Zatím bez zápisů", "No notes yet"), systemImage: "waveform",
                    description: Text(tr("Po přepisu schůzky tady najdeš shrnutí, úkoly i původní text.",
                                         "Transcribe a meeting to save highlights, tasks and the original text.")))
            } else {
                HStack {
                    TextField(tr("Hledat v zápisech", "Search meeting notes"), text: $search)
                        .textFieldStyle(.roundedBorder)
                    Menu {
                        Button(tr("Všechny složky", "All folders")) { filter = "" }
                        ForEach(book.folders, id: \.self) { folder in Button(folder) { filter = folder } }
                    } label: { Label(filter.isEmpty ? tr("Složky", "Folders") : filter, systemImage: "folder") }
                }
                LazyVStack(spacing: 10) {
                    ForEach(visible) { item in
                        HStack(spacing: 8) {
                            Button { selected = item } label: {
                                VStack(alignment: .leading, spacing: 7) {
                                    Text(item.title).font(.headline).lineLimit(2)
                                    Text([item.folder, item.date.formatted(date: .numeric, time: .shortened),
                                          "\(Int(item.duration / 60)) min"].filter { !$0.isEmpty }.joined(separator: " · "))
                                        .font(.caption).foregroundStyle(.secondary)
                                    if let line = item.highlights.first {
                                        Text(line).font(.subheadline).lineLimit(2).foregroundStyle(.secondary)
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.multilineTextAlignment(.leading).buttonStyle(.plain)
                            Button { removing = item } label: {
                                Image(systemName: "trash").frame(width: 44, height: 44)
                            }.buttonStyle(.plain).accessibilityLabel(tr("Smazat zápis", "Delete notes"))
                        }.padding(15).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 19))
                    }
                }
                if visible.isEmpty { Text(tr("Nic jsem nenašel.", "No matches.")) }
            }
        }
        .onChange(of: book.folders) { if !book.folders.contains(filter) { filter = "" } }
        .alert(tr("Smazat zápis a úkoly?", "Delete notes and tasks?"),
               isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { value in
            Button(tr("Smazat", "Delete"), role: .destructive) { book.remove(value) }
            Button(tr("Zrušit", "Cancel"), role: .cancel) {}
        } message: { _ in Text(tr("Původní zvuk zůstane uložený.", "The original recording is kept.")) }
    }
}

struct MeetingDetail: View {
    @ObservedObject var book: MeetingBook
    @State var item: Meeting
    @State private var newTask = ""
    @State private var changed = false
    @State private var saved = false
    @State private var expanded = false
    private var czech: Bool { tr("cs", "en") == "cs" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                TextField(tr("Název", "Title"), text: $item.title).font(.title2.bold()).textFieldStyle(.plain)
                HStack {
                    Image(systemName: "folder")
                    TextField(tr("Složka", "Folder"), text: $item.folder)
                    if !book.folders.isEmpty {
                        Menu {
                            ForEach(book.folders, id: \.self) { f in Button(f) { item.folder = f } }
                        } label: { Image(systemName: "chevron.down") }
                    }
                }
                .padding(12).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
                HStack {
                    Button(saved ? tr("Uloženo", "Saved") : tr("Uložit", "Save")) { save() }
                        .buttonStyle(.borderedProminent).foregroundStyle(Color(white: 0.09))
                    Spacer()
                    ShareLink(item: item.markdown(czech: czech)) {
                        Label(tr("Sdílet zápis", "Share notes"), systemImage: "square.and.arrow.up")
                    }
                }
                if !book.warning.isEmpty { Text(book.warning).foregroundStyle(.orange) }
                if !item.highlights.isEmpty { block(tr("Hlavní body", "Highlights"), item.highlights) }
                if !item.decisions.isEmpty { block(tr("Rozhodnutí", "Decisions"), item.decisions) }
                Text(tr("Úkoly", "Tasks")).font(.title3.bold())
                ForEach($item.actions) { $action in
                    HStack(alignment: .top) {
                        Button { action.complete.toggle() } label: {
                            Image(systemName: action.complete ? "checkmark.circle.fill" : "circle")
                                .font(.title2).frame(width: 34, height: 36)
                        }.buttonStyle(.plain).accessibilityLabel(action.complete ? tr("Vrátit", "Reopen") : tr("Splnit", "Complete"))
                        TextField(tr("Úkol", "Task"), text: $action.text, axis: .vertical)
                            .textFieldStyle(.plain).padding(.top, 6).strikethrough(action.complete)
                        Button { let id = action.id; item.actions.removeAll { $0.id == id } } label: {
                            Image(systemName: "minus.circle").frame(width: 32, height: 36)
                        }.buttonStyle(.plain).accessibilityLabel(tr("Odstranit úkol", "Remove task"))
                    }
                }
                HStack {
                    TextField(tr("Přidat úkol", "Add task"), text: $newTask).onSubmit { appendTask() }
                    Button { appendTask() } label: { Image(systemName: "plus.circle.fill").font(.title2) }
                        .disabled(newTask.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Text(tr("Moje poznámky", "My notes")).font(.headline)
                TextField(tr("Doplnit kontext", "Add context"), text: $item.personalNotes, axis: .vertical)
                    .lineLimit(2...12).textFieldStyle(.roundedBorder)
                Text(tr("Hlavní body a návrhy úkolů jsou vybrané věty z přepisu. Před sdílením je zkontroluj.",
                        "Highlights and suggested tasks are extracted sentences. Review them before sharing."))
                    .font(.footnote).foregroundStyle(.secondary)
                DisclosureGroup(tr("Celý přepis", "Full transcript"), isExpanded: $expanded) {
                    if expanded { Text(item.transcript).textSelection(.enabled).padding(.top, 8) }
                }
            }.frame(maxWidth: 650, alignment: .leading).padding(20)
        }
        .onChange(of: item) { changed = true; saved = false }
        .onDisappear { if changed { save() } }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func save() { saved = book.save(item); changed = !saved }
    private func appendTask() {
        let value = newTask.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        item.actions.append(.init(value))
        newTask = ""
    }
    private func block(_ title: String, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.title3.bold())
            ForEach(lines.indices, id: \.self) { i in Text("• " + lines[i]).textSelection(.enabled) }
        }
    }
}
