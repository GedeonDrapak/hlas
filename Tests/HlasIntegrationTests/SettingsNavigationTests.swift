import Testing
@testable import Hlas

@Suite("Settings navigation")
struct SettingsNavigationTests {
    @Test func sectionsAndSearch() {
        for pane in SettingsPane.allCases {
            #expect(SettingsPane.find(pane.rawValue) == pane)
        }
        for item in ["Gemini", "API key", "model", "Whisper", "trial", "Cloud", "OpenAI", "ElevenLabs", "Scribe"] {
            #expect(SettingsPane.find(item) == .engine)
        }
        #expect(SettingsPane.find("LABS") == .output)
        #expect(SettingsPane.find("OUTPUT") == .output)
        #expect(SettingsPane.find("text replacements") == .vocabulary)
        #expect(SettingsPane.find("microphone") == .dictation)
        #expect(SettingsPane.find("diagnostics") == .general)
        for name in ["Meetings", "notes", "recordings", "speakers", "schůzky"] {
            #expect(SettingsPane.find(name) == .meetings)
        }
        #expect(SettingsPane.find("history") == .history)
        #expect(SettingsPane.find("cancelled") == .history)
        #expect(SettingsPane.find("retention") == .privacy)
        #expect(SettingsPane.find("dock") == .general)
        #expect(SettingsPane.find("nonsense") == nil)
    }

    @Test @MainActor func navigateAndBranch() {
        let nav = SettingsNavigation()
        nav.go(.dictation)
        nav.query = "keys"
        nav.go(.engine)
        #expect(nav.query.isEmpty)
        nav.go(.privacy)
        nav.move(backward: true)
        #expect(nav.current == .engine)
        nav.move(backward: false)
        #expect(nav.current == .privacy)
        nav.move(backward: true)
        nav.go(.vocabulary)
        #expect(!nav.canGoForward)
        nav.move(backward: true)
        #expect(nav.current == .engine)
    }

    @Test @MainActor func freeProvidersHaveSeparateKeys() {
        let own = EngineKind.ownKeyProviders
        #expect(Set(own) == Set(EngineKind.allCases.filter(\.isOwnKey)))
        #expect(Set(own.compactMap(\.apiKeyPath)).count == own.count)
        #expect(!own.contains(.hlasCloud))
        #expect(!own.contains(.local))
    }
}
