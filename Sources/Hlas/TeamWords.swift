import AppKit
import SwiftUI
import HlasCore

struct TeamWords: View {
    @ObservedObject var settings: Settings
    @State private var message = ""
    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Button("Import team words…", action: load)
                Button("Export words…", action: save).disabled(settings.vocabulary.isEmpty)
            }
            Text(message.isEmpty ? "Share a text file, one word or phrase per line. Only vocabulary is exported." : message)
                .font(.caption).foregroundStyle(DS.fg2)
        }
    }
    private func load() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 65_536,
              let source = try? String(contentsOf: url, encoding: .utf8) else {
            message = "Use UTF-8 text up to 64 KB."; return
        }
        let words = WordList.merged(settings.vocabulary, with: source)
        let added = words.dropFirst(settings.vocabulary.count)
        guard !added.isEmpty else { message = "No new words."; return }
        guard words.joined(separator: ", ").utf8.count <= 1900 else { message = "Use a shorter list for accurate transcription."; return }
        let alert = NSAlert()
        alert.messageText = "Add \(added.count) team terms?"
        alert.informativeText = added.prefix(7).joined(separator: ", ") + (added.count > 7 ? "…" : "") +
            "\nTerms may be sent to your selected cloud engine with dictations."
        alert.addButton(withTitle: L("Add")); alert.addButton(withTitle: L("Cancel"))
        if alert.runModal() == .alertFirstButtonReturn { settings.vocabulary = words; message = "Added \(added.count) terms." }
    }
    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Hlas-team.txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try settings.vocabulary.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
            message = "Vocabulary exported."
        } catch { message = error.localizedDescription }
    }
}

@MainActor func learnTerm(in text: String) {
    let alert = NSAlert()
    alert.messageText = "Remember a correction"
    alert.informativeText = "Only this pair is saved. Vocabulary can be shared with your selected engine."
    let stack = NSStackView()
    stack.orientation = .vertical
    let fields = ["Heard as", "Write instead"].map { label in
        let field = NSTextField()
        field.placeholderString = label
        field.widthAnchor.constraint(equalToConstant: 300).isActive = true
        stack.addArrangedSubview(field)
        return field
    }
    stack.frame.size = stack.fittingSize
    alert.accessoryView = stack
    alert.addButton(withTitle: L("Remember")); alert.addButton(withTitle: L("Cancel"))
    alert.window.initialFirstResponder = fields[0]
    while alert.runModal() == .alertFirstButtonReturn {
        let values = fields.map { $0.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
        let from = values[0], to = values[1]
        guard !from.isEmpty, !to.isEmpty, from != to, text.localizedCaseInsensitiveContains(from),
              max(from.count, to.count) <= 80, !to.contains(",") else {
            alert.informativeText = "Use a word from the transcript and a different spelling, up to 80 characters."
            continue
        }
        let settings = Settings.shared
        if !settings.vocabulary.contains(to) { settings.vocabulary.append(to) }
        for word in Array(settings.vocabularySoundsLike.keys) {
            settings.vocabularySoundsLike[word]?.removeAll { $0.caseInsensitiveCompare(from) == .orderedSame }
        }
        settings.vocabularySoundsLike[to, default: []].append(from)
        break
    }
}
