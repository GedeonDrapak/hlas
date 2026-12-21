import Foundation
import HlasCore
import SwiftUI

private func tr(_ cs: String, _ en: String) -> String {
    #if os(iOS)
    cs
    #else
    if en == "en_US" { return InterfaceLanguage.code }
    return InterfaceLanguage.code == "cs" ? cs : L(en)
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

    func path(for item: Meeting) -> String { files.root.appendingPathComponent(item.id.uuidString + ".json").path }

    func markdown(for id: UUID) async -> String? {
        let files = files
        return await Task.detached(priority: .utility) { files.get(id)?.markdown(czech: false) }.value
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

    @discardableResult func remove(_ value: Meeting) -> Bool {
        do {
            try files.delete(value)
            revision += 1
            meetings.removeAll { $0.id == value.id }
            warning = ""
            return true
        } catch { warning = error.localizedDescription; return false }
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
    private let mint = Color(hue: 153 / 360, saturation: 1, brightness: 0.90)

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
            .padding(19).background(LinearGradient(colors: [mint.opacity(0.28), Color(white: 0.10)], startPoint: .topTrailing, endPoint: .bottomLeading), in: RoundedRectangle(cornerRadius: 24))
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 12) {
                metric(tr("Diktáty", "Dictations"), String(count), "mic")
                metric(tr("Slov za minutu", "Words per minute"), total > 0 ? String(Int((60 * Double(words)/total).rounded())) : "-", "waveform")
                metric(tr("Schůzky celkem", "Meetings saved"), String(book.meetings.count), "person.2")
                metric(tr("Otevřené úkoly", "Open tasks"), String(open), "checklist")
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

    private func metric(_ label: String, _ value: String, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: icon).foregroundStyle(mint)
            Text(value).font(.system(size: 32, weight: .semibold, design: .rounded))
            Text(label).font(.footnote)
        }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 16))
    }
}

struct MeetingShelf: View {
    @ObservedObject var book: MeetingBook
    @State private var filter = ""
    @State private var search = ""
    @State private var expanded = false
    @State private var removing: Meeting?
    @Binding var selected: Meeting?
    private var visible: [Meeting] {
        if filter.isEmpty && search.isEmpty { return book.meetings }
        return book.meetings.filter {
            (filter.isEmpty || $0.folder == filter) &&
            (search.isEmpty || $0.title.localizedCaseInsensitiveContains(search)
             || $0.transcript.localizedCaseInsensitiveContains(search)
             || $0.personalNotes.localizedCaseInsensitiveContains(search))
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !book.warning.isEmpty { Text(L(book.warning)).foregroundStyle(.primary) }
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
                let results = visible
                #if os(macOS)
                let collapsed = !expanded && results.count > 3
                #else
                let collapsed = false
                #endif
                LazyVStack(spacing: 10) {
                    ForEach(results.prefix(collapsed ? 3 : results.count)) { item in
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
                        }.padding(15)
                        #if os(macOS)
                        .background(Color(white: 0.15), in: RoundedRectangle(cornerRadius: 19))
                        .contentShape(Rectangle())
                        .contextMenu {
                            MeetingActions(item: item, selected: $selected) { removing = item }
                        }
                        #else
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 19))
                        #endif
                    }
                }
                #if os(macOS)
                .mask {
                    if collapsed {
                        VStack(spacing: 0) {
                            Color.primary
                            LinearGradient(colors: [.primary, .primary.opacity(0.12)], startPoint: .top, endPoint: .bottom)
                                .frame(height: 40)
                        }
                    } else { Color.primary }
                }
                #endif
                #if os(macOS)
                if results.count > 3 {
                    Button {
                        expanded.toggle()
                    } label: {
                        Label(expanded ? "View less" : "View more (\(results.count - 3))",
                              systemImage: expanded ? "chevron.up" : "chevron.down")
                            .frame(maxWidth: .infinity, minHeight: 32).contentShape(Rectangle())
                    }.buttonStyle(.plain).foregroundStyle(DS.brand)
                }
                #endif
                if results.isEmpty { Text(tr("Nic jsem nenašel.", "No matches.")) }
            }
        }
        .onChange(of: search) { expanded = false }
        .onChange(of: filter) { expanded = false }
        .onChange(of: book.folders) { if !book.folders.contains(filter) { filter = "" } }
        .alert(tr("Smazat zápis a úkoly?", "Delete notes and tasks?"),
               isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { value in
            Button(tr("Smazat", "Delete"), role: .destructive) { book.remove(value) }
            Button(tr("Zrušit", "Cancel"), role: .cancel) {}
        } message: { _ in Text(tr("Původní zvuk zůstane uložený.", "The original recording is kept.")) }
    }
}

/// Compare four and five lines at the actual available width. This keeps
/// the control off short entries without laying out a whole meeting twice.
struct TranscriptPreview: View {
    let text: String
    @State private var expanded = false
    @State private var clippedHeight: CGFloat = 0
    @State private var sampleHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var truncated: Bool { sampleHeight > clippedHeight + 1 }
    private var sample: Text { Text(verbatim: String(text.prefix(2048))) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                if expanded {
                    Text(verbatim: text).textSelection(.enabled)
                } else {
                    sample.lineLimit(4)
                        .mask(LinearGradient(stops: [
                            .init(color: .primary, location: 0.54),
                            .init(color: .primary.opacity(truncated ? 0.06 : 1), location: 1)
                        ], startPoint: .top, endPoint: .bottom))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack {
                    sample.lineLimit(4).fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { clippedHeight = $0 }
                    sample.lineLimit(5).fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { sampleHeight = $0 }
                }.hidden().accessibilityHidden(true)
            }
            if truncated || expanded || text.prefix(2049).count > 2048 {
                Button(expanded ? tr("Zobrazit méně", "View less") : tr("Zobrazit více", "View more")) {
                    withAnimation(reduced ? nil : .easeOut(duration: 0.18)) { expanded.toggle() }
                }.buttonStyle(.borderless).font(.callout.weight(.medium)).foregroundStyle(Color(hue: 153 / 360, saturation: 1, brightness: 0.90))
            }
        }
    }

}

struct MeetingDetail: View {
    @ObservedObject var book: MeetingBook
    @State var item: Meeting
    @State private var newTask = ""
    @State private var copied = false
    @State private var changed = false
    @State private var pendingSave: Task<Void, Never>?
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
                    if changed && !book.warning.isEmpty {
                        Button(tr("Uložit znovu", "Retry save")) { save() }
                    } else {
                        Label(changed ? tr("Ukládám…", "Saving…") : tr("Uloženo", "Saved"),
                              systemImage: changed ? "clock" : "checkmark.circle")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    ShareLink(item: item.markdown(czech: czech)) {
                        Label(tr("Sdílet zápis", "Share notes"), systemImage: "square.and.arrow.up")
                    }
                }
                if !book.warning.isEmpty { Text(L(book.warning)).foregroundStyle(.primary) }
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
                HStack {
                    Text(tr("Celý přepis", "Full transcript")).font(.headline)
                    Spacer()
                    Button {
                        let value = item.labeledText(czech: czech)
                        #if os(macOS)
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(value, forType: .string)
                        #else
                        UIPasteboard.general.setItems([["public.utf8-plain-text": value]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)])
                        copied = true
                        #endif
                    } label: {
                        Label(copied ? tr("Zkopírováno", "Copied") : tr("Kopírovat vše", "Copy full transcript"),
                              systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .task(id: copied) {
                        if copied {
                            try? await Task.sleep(for: .seconds(2))
                            if !Task.isCancelled { copied = false }
                        }
                    }
                }
                if let turns = item.turns, !turns.isEmpty {
                    DisclosureGroup(tr("Pojmenovat mluvčí", "Name speakers")) {
                        ForEach(Set(turns.map(\.speaker)).sorted(), id: \.self) { id in
                            HStack {
                                Text((czech ? "Mluvčí " : "Speaker ") + String(id))
                                TextField(tr("Jméno", "Name"), text: Binding(get: { item.speakerNames?[id] ?? "" }, set: { name in
                                    var names = item.speakerNames ?? [:]
                                    names[id] = String(name.prefix(80))
                                    item.speakerNames = names
                                })).textFieldStyle(.roundedBorder)
                            }
                        }
                    }
                    if item.uncertainSpeakers == true {
                        Text(tr("U některých částí se nepodařilo navázat hlasy. Zkontroluj označení mluvčích.",
                                "Some voices could not be matched across segments. Review the speaker labels."))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                TranscriptPreview(text: item.labeledText(czech: czech))
            }.frame(maxWidth: 650, alignment: .leading).padding(20)
        }
        #if os(macOS)
        .meetingEdges()
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0),
            .init(color: .primary, location: 0.045), .init(color: .primary, location: 0.96),
            .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
        #endif
        .onChange(of: item) {
            changed = true
            pendingSave?.cancel()
            pendingSave = Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                save()
            }
        }
        .onDisappear { pendingSave?.cancel(); if changed { save() } }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func save() {
        // A delayed save or onDisappear must not recreate a removed meeting.
        guard book.meetings.contains(where: { $0.id == item.id }) else { return }
        changed = !book.save(item)
    }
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

#if os(macOS)
private extension View {
    @ViewBuilder func meetingEdges() -> some View {
        if #available(macOS 26, *) {
            scrollEdgeEffectStyle(.soft, for: .vertical)
        } else {
            self
        }
    }
}
#endif
