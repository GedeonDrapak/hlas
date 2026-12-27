import Foundation
import Testing
@testable import HlasCore

@Suite("Meeting summary")
struct MeetingSummaryTests {
    @Test func notesFromOlderVersionsStillLoad() throws {
        var note = Meeting(transcript: "Dohodli jsme se na pátku.", title: "Starý zápis", duration: 60)
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(note)) as? [String: Any])
        json.removeValue(forKey: "summary")
        json.removeValue(forKey: "summaryPrompt")
        let old = try JSONDecoder().decode(Meeting.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.summary == nil)
        #expect(old == note)
        note.summary = "Spuštění v pátek."
        note.summaryPrompt = "Shrň to."
        let saved = try JSONDecoder().decode(Meeting.self, from: JSONEncoder().encode(note))
        #expect(saved.summary == "Spuštění v pátek.")
        #expect(saved.summaryPrompt == "Shrň to.")
    }

    @Test func markdownPutsTheEditedSummaryFirst() {
        var note = Meeting(transcript: "Dohodli jsme se na pátku. Cílem je nový web.", title: "Web", duration: 60)
        #expect(!note.markdown(czech: true).contains("## Shrnutí"))
        note.summary = "  Web jde ven v pátek.  "
        let text = note.markdown(czech: true)
        let summary = text.range(of: "## Shrnutí\nWeb jde ven v pátek.")
        let highlights = text.range(of: "## Hlavní body")
        #expect(summary != nil)
        #expect(summary.map { s in highlights.map { s.lowerBound < $0.lowerBound } ?? true } == true)
        #expect(note.markdown(czech: false).contains("## Summary\nWeb jde ven v pátek."))
    }
}
