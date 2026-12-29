import AppKit
import SwiftUI
import HlasCore

/// Every dictation on this Mac, in the History pane of Settings.
struct HistoryList: View {
    @ObservedObject private var history = History.shared
    @ObservedObject private var unsent = UnsentDictations.shared
    @ObservedObject private var settings = Settings.shared
    @State private var search = ""
    @State private var visibleCount = 20
    @State private var confirmClear = false
    @State private var pendingDelete: History.Entry?
    @State private var deleteFailed = false
    @State private var processingID: UUID?
    @State private var processingTask: Task<Void, Never>?
    @State private var copiedID: UUID?
    @State private var hoveredID: UUID?

    private var entries: [History.Entry] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return history.entries }
        return history.entries.filter { $0.text.localizedCaseInsensitiveContains(query) }
    }

    /// Texts and kept audio together, newest first. Audio has no words to search in.
    enum Row: Identifiable {
        case text(History.Entry), audio(UnsentDictations.Item)
        var id: UUID { switch self { case .text(let entry): entry.id; case .audio(let item): item.id } }
        var date: Date { switch self { case .text(let entry): entry.date; case .audio(let item): item.date } }

        static func merge(_ entries: [History.Entry], _ items: [UnsentDictations.Item]) -> [Row] {
            guard !items.isEmpty else { return entries.map(Row.text) }
            return (items.map(Row.audio) + entries.map(Row.text)).sorted { $0.date > $1.date }
        }
    }
    private var rows: [Row] { Row.merge(entries, search.isEmpty ? unsent.items : []) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("Every dictation, also the ones that were not pasted. Stored only on this Mac.")
                    .font(DS.text(11))
                    .foregroundStyle(DS.fg3)
                Spacer()
                if !history.entries.isEmpty || !unsent.items.isEmpty {
                    Button("Clear…") { confirmClear = true }
                        .buttonStyle(.borderless)
                        .foregroundStyle(DS.destructive)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 14)
            .padding(.bottom, 16)

            TextField("Search transcripts", text: $search)
                .onChange(of: search) { visibleCount = 20 }
                .textFieldStyle(.plain)
                .font(DS.text(12))
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(RoundedRectangle(cornerRadius: DS.radiusSm).fill(DS.surfaceHover))
                .padding(.horizontal, 24)
                .padding(.bottom, 14)

            let rows = rows
            if rows.isEmpty {
                ContentUnavailableView(
                    search.isEmpty ? "No dictations yet" : "No matching dictations",
                    systemImage: search.isEmpty ? "waveform" : "magnifyingglass"
                )
                .foregroundStyle(DS.fg2)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(rows.prefix(visibleCount)) { row in
                            switch row {
                            case .audio(let item): unsentRow(item)
                            case .text(let entry):
                                historyRow(entry)
                                    .contextMenu {
                                        Button("Remember a correction…") { learnTerm(in: entry.text) }
                                        Button("Copy") { copy(entry) }
                                        Divider()
                                        deleteAction(entry)
                                    }
                            }
                        }
                        if rows.count > visibleCount {
                            Button("Load more") { visibleCount += 20 }
                                .buttonStyle(.borderless).foregroundStyle(DS.brand).padding(10)
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 24)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                    Toggle("Save dictations", isOn: $settings.historyEnabled)
                    Text("When off, the last result stays available until Hlas quits.")
                        .font(DS.text(11)).foregroundStyle(DS.fg3)
                        .padding(.bottom, 8)
                    Picker("When you cancel with Esc", selection: $settings.cancelledDictations) {
                        ForEach(CancelledDictations.allCases, id: \.self) { Text(L($0.title)).tag($0) }
                    }
                    .fixedSize().disabled(!settings.historyEnabled)
                    Text(cancelNote).font(DS.text(11)).foregroundStyle(DS.fg3)
                }
            .padding(.horizontal, 24).padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { Rectangle().fill(DS.border).frame(height: 1) }
        }
        .onDisappear { processingTask?.cancel() }
        .alert("Delete this transcript?", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
        ), presenting: pendingDelete) { entry in
            Button("Cancel", role: .cancel) {}
            Button("Delete transcript", role: .destructive) {
                if processingID == entry.id { processingTask?.cancel(); processingID = nil }
                do { try history.delete(entry.id) } catch { deleteFailed = true }
            }
        } message: { entry in
            Text(L("This removes just this entry and its original text from History.") + "\n\n" +
                 String(entry.text.prefix(110)) + (entry.text.prefix(111).count > 110 ? "…" : ""))
        }
        .alert("Could not save changes to History.", isPresented: $deleteFailed) { Button("OK") {} }
        .alert("Delete all transcripts in History?", isPresented: $confirmClear) {
            Button("Cancel", role: .cancel) {}
            Button("Delete All", role: .destructive) { processingTask?.cancel(); history.clear(); unsent.clear() }
        } message: {
            Text("This permanently deletes every dictation in History, including those outside the current search and the audio of cancelled dictations. Meeting notes and audio recordings are kept.")
        }
    }

    private var cancelNote: String {
        switch settings.cancelledDictations {
        case .discard: L("A dictation whose transcription failed keeps its audio, so you can try again.")
        case .keep: L("The audio stays on this Mac, up to 20 dictations.")
        case .transcribe: L("The current engine writes the text after you cancel. A cloud engine gets the audio.")
        }
    }

    private func deleteAction(_ entry: History.Entry) -> some View {
        Button("Delete transcript…", role: .destructive) { pendingDelete = entry }
    }

    private func makeSmart(_ entry: History.Entry) {
        guard let processor = SmartTextProcessor.configured() else {
            ResultWindow.shared.show(text: entry.original, original: entry.original, message: SmartTextError.missingKey.localizedDescription)
            return
        }
        processingID = entry.id
        processingTask = Task { @MainActor in
            defer { if processingID == entry.id { processingID = nil } }
            do {
                let text = try await processor.process(entry.original)
                try Task.checkCancellation()
                history.update(entry.id, text: text)
                ResultWindow.shared.show(text: text, original: entry.original, message: "Smart text is ready")
            } catch {
                guard !Task.isCancelled else { return }
                ResultWindow.shared.show(text: entry.original, original: entry.original, message: error.localizedDescription)
            }
        }
    }

    private func unsentRow(_ item: UnsentDictations.Item) -> some View {
        let busy = unsent.transcribing.contains(item.id)
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: item.reason == .cancelled ? "xmark.circle" : "exclamationmark.triangle")
                .foregroundStyle(DS.fg2).frame(width: 18).padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.reason == .cancelled ? L("Cancelled, not transcribed · %@", RecordingPlayer.time(item.duration))
                                               : L("Transcription failed · %@", RecordingPlayer.time(item.duration)))
                    .font(DS.text(13, weight: .medium)).foregroundStyle(DS.fg)
                Text(item.date.formatted(date: .abbreviated, time: .shortened))
                    .font(DS.text(10)).foregroundStyle(DS.fg3)
                if let issue = unsent.issues[item.id] {
                    Text(L(issue)).font(DS.text(11)).foregroundStyle(DS.fg2)
                }
            }
            Spacer(minLength: 8)
            if busy {
                ProgressView().controlSize(.small).frame(height: 28)
            } else {
                Button("Transcribe") { unsent.transcribe(item.id) }
                    .buttonStyle(.borderless).foregroundStyle(DS.brand)
                    .help("Turn this audio into text with the current engine")
            }
            Button { unsent.remove(item.id) } label: {
                Image(systemName: "trash").frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.borderless).foregroundStyle(DS.fg2).disabled(busy)
            .help("Delete this audio").accessibilityLabel("Delete this audio")
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: DS.radiusSm).strokeBorder(DS.border, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
    }

    private func historyRow(_ entry: History.Entry) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                TranscriptPreview(text: entry.text)
                    .font(DS.text(13)).foregroundStyle(DS.fg).tint(DS.brand)
                Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                    .font(DS.text(10))
                    .foregroundStyle(DS.fg3)
            }
            HStack(spacing: 4) {
                Menu {
                    Button("Remember a correction…") { learnTerm(in: entry.text) }
                    Button("View original") { ResultWindow.shared.show(text: entry.original, original: entry.original, message: "Original transcript") }
                    Button("Make smart text") { makeSmart(entry) }.disabled(processingID != nil)
                    if processingID == entry.id { Button("Cancel") { processingTask?.cancel(); processingID = nil } }
                    Divider()
                    deleteAction(entry)
                } label: { Image(systemName: processingID == entry.id ? "hourglass" : "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .frame(width: 28, height: 28).accessibilityLabel("Transcript actions")
                Button { copy(entry) } label: {
                    Image(systemName: copiedID == entry.id ? "checkmark" : "doc.on.doc")
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(copiedID == entry.id ? DS.brand : DS.fg2)
                .help("Copy transcript")
                .accessibilityLabel(copiedID == entry.id ? "Copied" : "Copy transcript")
            }.font(.system(size: 14)).foregroundStyle(DS.fg2).padding(.top, -6)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: DS.radiusSm).fill(hoveredID == entry.id ? DS.surfaceHover : DS.surface))
        .overlay(alignment: .bottomTrailing) {
            if copiedID == entry.id {
                Text("Copied").font(DS.text(10).weight(.semibold)).foregroundStyle(DS.brand).padding(12)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { copy(entry) }
        .onHover { inside in
            if inside { hoveredID = entry.id } else if hoveredID == entry.id { hoveredID = nil }
        }
        .help("Click to copy")
    }

    private func copy(_ entry: History.Entry) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(entry.text, forType: .string)
        copiedID = entry.id
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            if copiedID == entry.id { copiedID = nil }
        }
    }
}
