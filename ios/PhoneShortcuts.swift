import Combine
import AppIntents
import Foundation

/// A deliberate foreground entry point for the Action button or Shortcuts.
/// The keyboard never opens its containing app.
@MainActor final class ShortcutRequest: ObservableObject {
    static let shared = ShortcutRequest()
    @Published var pending: Date?
}

struct ShowKeyboardMode: AppIntent {
    static let title: LocalizedStringResource = "Připravit diktování na klávesnici"
    static let description = IntentDescription("Otevře Hlas a nabídne pětiminutový režim pro klávesnici.")
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        ShortcutRequest.shared.pending = Date()
        return .result()
    }
}

struct HlasShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ShowKeyboardMode(), phrases: ["Připrav klávesnici v \(.applicationName)"],
            shortTitle: "Klávesnice Hlas", systemImageName: "keyboard")
    }
}
