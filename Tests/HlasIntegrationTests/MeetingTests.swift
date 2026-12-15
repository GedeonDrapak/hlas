import Foundation
import HlasCore
import Testing
@testable import Hlas

@Suite("Meeting capture and storage")
struct MeetingTests {
    @Test func microphoneAndCallShareClock() throws {
        var mixer = MeetingMixer()
        var audio: [Float] = []
        func push(_ value: Float, _ offset: Int, _ mic: Bool) throws {
            let buffer = [Float](repeating: value, count: 1600)
            try buffer.withUnsafeBufferPointer {
                try mixer.add($0, time: Double(offset) * 0.1, mic: mic) { audio.append(contentsOf: $0) }
            }
        }
        for i in 0..<120 {
            try push(0.5, i, true)
            if i >= 2 { try push(i < 42 ? 0.125 : 1, i - 2, false) }
        }
        try mixer.finish { audio.append(contentsOf: $0) }
        #expect(mixer.received == [true, true])
        #expect(audio.count == 12 * 16_000)
        #expect(abs(audio[1] - 0.45) < 0.001)
        #expect(audio[80_000] == 1)
        #expect(abs(audio.last! - 0.36) < 0.001)
        #expect(throws: MeetingMixer.Failure.self) { try push(0.1, 9999, true) }
    }

    @Test func twoHourMixHasBoundedWrites() throws {
        var mixer = MeetingMixer()
        var frames = 0, largest = 0
        let buffer = [Float](repeating: 0.2, count: 16000)
        func write(_ data: ArraySlice<Float>) {
            frames += data.count
            largest = max(largest, data.count)
        }
        try buffer.withUnsafeBufferPointer { ptr in
            for second in 0..<7200 {
                try mixer.add(ptr, time: Double(second), mic: true, write: write)
                try mixer.add(ptr, time: Double(second), mic: false, write: write)
            }
        }
        try mixer.finish(write: write)
        #expect(frames == 7200 * 16_000)
        #expect(largest == 16_000)
    }

    @Test func notesAreGroundedAndRoundTrip() throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = MeetingFiles(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let text = "Cílem je rychlejší web. Dohodli jsme se na pátku. Zítra pošlu návrh. Nemusíme poslat fakturu. Zítra pošlu návrh. I will check the budget. Can we send it?"
        var note = Meeting(transcript: text, title: "Test", folder: "../Workspace", duration: 7200)
        #expect(note.actions.map(\.text) == ["Zítra pošlu návrh.", "I will check the budget."])
        #expect(note.decisions == ["Dohodli jsme se na pátku."])
        #expect(note.highlights.allSatisfy { text.contains($0) })
        try store.put(note)
        note.actions[0].complete = true
        note.personalNotes = "Poznámka"
        try store.put(note)
        #expect(store.get(note.id) == note)
        #expect(store.get(UUID()) == nil)
        #expect(try store.all() == [note])
        #expect(note.markdown(czech: true).contains("- [x] Zítra pošlu návrh."))
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [note.id.uuidString + ".json"])
        try store.delete(note)
        #expect(store.get(note.id) == nil)
        #expect(try store.all().isEmpty)
    }

    @MainActor @Test func totalsAreLocalAndOptional() throws {
        let key = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let counter = SpeechStats(defaults: defaults)
        counter.add(words: 42, seconds: 17)
        defaults.set(true, forKey: "disableLocalStats")
        counter.add(words: 85, seconds: 34)
        #expect(counter.week.count == 7)
        #expect(counter.week.last?.words == 42)
        #expect(counter.week.last?.count == 1)
        counter.reset()
        #expect(SpeechStats(defaults: defaults).week.allSatisfy { $0.count == 0 })
    }
}
