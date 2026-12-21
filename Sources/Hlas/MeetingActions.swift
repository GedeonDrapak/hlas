import AppKit
import HlasCore
import SwiftUI

/// The filename is also the persistent recording ID used by MCP. Keep
/// display names separate until a saved note can own the title.
struct RecordingNames {
    let directory: URL
    private func path(_ file: URL) -> URL {
        directory.appendingPathComponent(file.lastPathComponent + ".title")
    }

    func read(_ file: URL) -> String? {
        let url = path(file)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink == false, let size = values.fileSize, size <= 4096 else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    func write(_ value: String, for file: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try value.write(to: path(file), atomically: true, encoding: .utf8)
    }

    func remove(_ file: URL) { try? FileManager.default.removeItem(at: path(file)) }
}

extension MacMeetings {
    var names: RecordingNames { RecordingNames(directory: root.appendingPathComponent(".titles")) }

    func displayName(_ file: URL) -> String {
        if let title = book.meetings.first(where: { $0.recordingName == file.lastPathComponent })?.title,
           !title.isEmpty { return title }
        if let title = names.read(file) { return title }
        let base = file.deletingPathExtension().lastPathComponent
        return base.count == 26 ? String(base.dropLast(7)) : base
    }

    func editLabel(note: Meeting?, file: URL?, folder: Bool = false) {
        guard !busy, note != nil || file != nil else { return }
        let alert = NSAlert()
        alert.messageText = L(folder ? "Move to folder…" : "Rename…")
        alert.informativeText = L(folder ? "Leave blank to remove the folder." :
            "This changes the name in Hlas. The audio file keeps its original name.")
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 26))
        input.stringValue = folder ? (note?.folder ?? "") : (note?.title ?? file.map(displayName) ?? "")
        input.placeholderString = L(folder ? "Folder" : "Title")
        alert.accessoryView = input
        alert.window.initialFirstResponder = input
        alert.addButton(withTitle: L(folder ? "Save" : "Rename"))
        alert.addButton(withTitle: L("Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn, !busy else { return }
        let value = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard folder || !value.isEmpty else { return }
        if let id = note?.id, var latest = book.meetings.first(where: { $0.id == id }) {
            if folder { latest.folder = String(value.prefix(64)) }
            else { latest.title = String(value.prefix(140)) }
            if !book.save(latest) { message = book.warning }
        } else if note == nil, let file, savedAudio().contains(file) {
            do {
                try names.write(String(value.prefix(140)), for: file)
                objectWillChange.send()
            } catch { message = error.localizedDescription }
        }
    }
}

struct MeetingActions: View {
    let item: Meeting
    @Binding var selected: Meeting?
    let remove: () -> Void
    private var model: MacMeetings { .shared }

    var body: some View {
        Button("Rename…") { model.editLabel(note: item, file: nil) }
        Button("Edit notes…") { model.page = .notes; selected = item }
        Button("Move to folder…") { model.editLabel(note: item, file: nil, folder: true) }
        Divider()
        Button("Copy full transcript") { copy(item.labeledText(czech: InterfaceLanguage.code == "cs")) }
        Button("Copy notes") { copy(item.markdown(czech: InterfaceLanguage.code == "cs")) }
        if let file = model.audio.first(where: { $0.lastPathComponent == item.recordingName }) {
            Divider()
            Button("Play recording") { model.play(file) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
        }
        Divider()
        Button("Delete notes…", role: .destructive, action: remove)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
