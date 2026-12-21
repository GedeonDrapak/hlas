import AppKit
import SwiftUI
import HlasCore

@MainActor
final class HistoryWindow {
    static let shared = HistoryWindow()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 520, height: 520),
                styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.backgroundColor = .clear
            window.minSize = NSSize(width: 420, height: 360)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: HistoryView().interfaceLocale())
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

private struct HistoryView: View {
    @ObservedObject private var history = History.shared
    @State private var search = ""
    @State private var visibleCount = 7
    @State private var confirmClear = false
    @State private var pendingDelete: History.Entry?
    @State private var deleteFailed = false
    @State private var processingID: UUID?
    @State private var processingTask: Task<Void, Never>?


    private var entries: [History.Entry] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return history.entries }
        return history.entries.filter { $0.text.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("HISTORY")
                        .font(DS.text(18, weight: .bold))
                        .tracking(5)
                        .foregroundStyle(DS.fg)
                    Text("Stored only on this Mac")
                        .font(DS.text(11))
                        .foregroundStyle(DS.fg3)
                }
                Spacer()
                if !history.entries.isEmpty {
                    Button("Clear…") { confirmClear = true }
                        .buttonStyle(.borderless)
                        .foregroundStyle(DS.destructive)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 28)
            .padding(.bottom, 16)

            TextField("Search transcripts", text: $search)
                .onChange(of: search) { visibleCount = 7 }
                .textFieldStyle(.plain)
                .font(DS.text(12))
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(RoundedRectangle(cornerRadius: DS.radiusSm).fill(DS.surfaceHover))
                .padding(.horizontal, 24)
                .padding(.bottom, 14)

            if entries.isEmpty {
                ContentUnavailableView(
                    search.isEmpty ? "No dictations yet" : "No matching dictations",
                    systemImage: search.isEmpty ? "waveform" : "magnifyingglass"
                )
                .foregroundStyle(DS.fg2)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(entries.prefix(visibleCount)) { entry in
                            historyRow(entry)
                                .contextMenu {
                                    Button("Remember a correction…") { learnTerm(in: entry.text) }
                                    Button("Copy") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(entry.text, forType: .string)
                                    }
                                    Divider()
                                    deleteAction(entry)
                                }
                        }
                        if entries.count > visibleCount {
                            Button("Load more") { visibleCount += 7 }
                                .buttonStyle(.borderless).foregroundStyle(DS.brand).padding(10)
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 24)
                }
            }
        }
        .frame(minWidth: 420, minHeight: 360)
        .background(
            ZStack {
                VisualEffectBlur(material: .underWindowBackground)
                DS.bg.opacity(0.5)
            }
            .ignoresSafeArea()
        )
        .preferredColorScheme(.dark)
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
            Button("Delete All", role: .destructive) { processingTask?.cancel(); history.clear() }
        } message: {
            Text("This permanently deletes every dictation in History, including those outside the current search. Meeting notes and audio recordings are kept.")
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
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(entry.text, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc").frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(DS.fg2)
                .help("Copy transcript")
                .accessibilityLabel("Copy transcript")
            }.font(.system(size: 14)).foregroundStyle(DS.fg2).padding(.top, -6)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: DS.radiusSm).fill(DS.surface))
    }
}
