import Foundation
import HlasCore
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

    /// What the "this needs…" sheet and the key list promise about each service.
    @Test @MainActor func featuresNameOnlyServicesThatCanDoThem() {
        #expect(Set(Feature.live.providers) == Set(EngineKind.ownKeyProviders))
        #expect(Set(Feature.speakers.providers) == [.elevenlabs, .gemini])
        #expect(Set(Feature.summary.providers) == [.openai, .groq])
        #expect(Feature.smartText.providers == Feature.summary.providers)
        #expect(!Feature.summary.followsEngine && !Feature.smartText.followsEngine)
        #expect(OwnKeys.abilities(.soniox).contains(L("live transcript")))
        #expect(!OwnKeys.abilities(.soniox).contains(L("speakers")))
        #expect(OwnKeys.abilities(.groq).contains(L("summaries")))
    }

    @Test func theCloudHintNeedsRealSpending() {
        let now = Date(timeIntervalSince1970: 1_798_372_800)
        func month(_ hours: Double, daysAgo: Double = 3) -> [UsageBucket] {
            [UsageBucket(hour: now.addingTimeInterval(-daysAgo * 86_400), provider: "OpenAI", model: "gpt-transcribe", requests: 1, seconds: hours * 3600)]
        }
        #expect(!UsageCostSection.offersCloud(month(10), hasCloud: false, now: now))
        #expect(UsageCostSection.offersCloud(month(20), hasCloud: false, now: now))
        #expect(!UsageCostSection.offersCloud(month(20), hasCloud: true, now: now))
        #expect(!UsageCostSection.offersCloud(month(20, daysAgo: 40), hasCloud: false, now: now))
    }
}
