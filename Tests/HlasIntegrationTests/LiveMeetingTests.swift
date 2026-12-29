import Foundation
import HlasCore
import Testing
@testable import Hlas

private struct FakeTranscriber: Transcriber {
    var delay: Duration = .zero
    func transcribe(samples: [Float], language: String?, prompt: String?, keepAlive: Double) async throws -> String {
        try await Task.sleep(for: delay)
        return String(format: "%.1f s of speech", Double(samples.count) / 16_000)
    }
}

private struct RefusingTranscriber: Transcriber {
    func transcribe(samples: [Float], language: String?, prompt: String?, keepAlive: Double) async throws -> String {
        throw TranscriptionNetworkError.http(statusCode: 401, provider: "Test")
    }
}

@Suite("Live meeting transcript", .serialized)
struct LiveMeetingTests {
    private let speech = [Float](repeating: 0.1, count: 80_000)
    private let pause = [Float](repeating: 0, count: 16_000)

    private func give(_ feed: LiveFeed, _ audio: [Float]) {
        for start in stride(from: 0, to: audio.count, by: 16_000) {
            feed.add(audio[start..<min(audio.count, start + 16_000)])
        }
    }

    @MainActor @Test func phrasesBecomeTimedLinesAndFinishDrainsTheQueue() async {
        let live = LiveMeetingTranscript(transcriber: FakeTranscriber(), provider: "Test", language: "cs",
                                         prompt: nil, keepAlive: 0)
        give(live.feed, speech + pause + speech)
        await live.finish()
        #expect(live.lines.count == 2)
        #expect(live.lines.first?.start == 0)
        #expect((live.lines.last?.start ?? 0) > 5)
        #expect(live.text.components(separatedBy: "\n").count == 2)
        #expect(!live.working)
    }

    @MainActor @Test func cancelStopsSendingAudio() async throws {
        let live = LiveMeetingTranscript(transcriber: FakeTranscriber(delay: .seconds(30)), provider: "Test",
                                         language: nil, prompt: nil, keepAlive: 0)
        give(live.feed, speech + pause)
        try await Task.sleep(for: .milliseconds(50))
        live.cancel()
        give(live.feed, speech + pause)
        let began = ContinuousClock.now
        await live.finish(within: 5)
        #expect(began.duration(to: .now) < .seconds(2))
        #expect(live.lines.isEmpty)
    }

    @MainActor @Test func aSlowProviderSkipsPhrasesInsteadOfGrowingMemory() async throws {
        let live = LiveMeetingTranscript(transcriber: FakeTranscriber(delay: .milliseconds(200)), provider: "Test",
                                         language: nil, prompt: nil, keepAlive: 0)
        for _ in 0..<12 { give(live.feed, speech + pause) }
        await live.finish(within: 10)
        #expect(live.lines.count < 12)
        #expect(live.skipped)
    }

    /// The whole path with real speech: `swift test` with HLAS_MODEL_PATH set.
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["HLAS_MODEL_PATH"] != nil))
    func realSpeechReachesTheLinesAndTheBackup() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let audio = try AudioFileImporter.read(root.appendingPathComponent("windows/tests/fixtures/czech-48k.wav"), token: CancellationToken())
        let backup = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".live.txt")
        defer { try? FileManager.default.removeItem(at: backup) }
        let whisper = LocalWhisper()
        let live = LiveMeetingTranscript(transcriber: whisper, provider: "Test", language: "cs", prompt: nil, keepAlive: 60, backup: backup)
        let whole = try await whisper.transcribe(samples: try #require(AudioPreparation.padded(audio)), language: "cs", prompt: nil, keepAlive: 60)
        give(live.feed, audio + pause + audio + pause)
        await live.finish()
        for line in live.lines { print("LIVE", line.start, line.text) }
        print("WHOLE", whole)
        let words = { (text: String) in Set(text.lowercased().split { !$0.isLetter }.map(String.init).filter { $0.count > 3 }) }
        let expected = words(whole)
        #expect(!expected.isEmpty)
        #expect(Double(words(live.text).intersection(expected).count) >= Double(expected.count) * 0.8)
        #expect(live.lines.count >= 2)
        #expect(live.lines.map(\.start) == live.lines.map(\.start).sorted())
        #expect(try String(contentsOf: backup, encoding: .utf8) == live.text)
        live.discardBackup()
        #expect(!FileManager.default.fileExists(atPath: backup.path))
        whisper.unloadAndWait()
    }

    /// Phrases spoken while the question is open wait on the Mac.
    @MainActor @Test func nothingIsSentBeforeTheUserAgrees() async throws {
        let live = LiveMeetingTranscript(transcriber: FakeTranscriber(), provider: "Test", language: nil,
                                         prompt: nil, keepAlive: 0, begin: false)
        give(live.feed, speech + pause)
        try await Task.sleep(for: .milliseconds(60))
        #expect(live.lines.isEmpty)
        live.begin()
        await live.finish()
        #expect(live.lines.count == 1)
    }

    @MainActor @Test func aRefusedKeyEndsTheLiveTranscript() async {
        let live = LiveMeetingTranscript(transcriber: RefusingTranscriber(), provider: "Test", language: nil, prompt: nil, keepAlive: 0)
        give(live.feed, speech + pause)
        await live.finish()
        #expect(live.issue != nil)
        #expect(LiveMeetingTranscript.isFinal(TranscriptionNetworkError.http(statusCode: 429, provider: "Hlas Cloud")))
        #expect(!LiveMeetingTranscript.isFinal(TranscriptionNetworkError.http(statusCode: 429, provider: "Groq")))
        #expect(!LiveMeetingTranscript.isFinal(TranscriptionNetworkError.offline))
    }

    /// A preview can miss words, so its recording is never cleaned up as done.
    @Test func previewNotesDoNotCountAsTranscribed() {
        var note = Meeting(transcript: "Dohodli jsme se na pátku.", title: "a", duration: 60)
        note.recordingName = "a.m4a"
        #expect(RecordingList.transcribedNames([note]) == ["a.m4a"])
        #expect(note.hasOnlyExtractedPoints)
        note.fromLive = true
        #expect(RecordingList.transcribedNames([note]).isEmpty)
        note.decisions.append("Navíc")
        #expect(!note.hasOnlyExtractedPoints)
    }

    @Test func floatingPanelGrowsOnlyForTheLiveTranscript() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let plain = MeetingCorner.topRight.frame(in: screen, collapsed: false)
        let live = MeetingCorner.topRight.frame(in: screen, collapsed: false, live: true)
        let tiny = MeetingCorner.topRight.frame(in: screen, collapsed: true, live: true)
        #expect(plain.size == CGSize(width: 198, height: 40))
        #expect(live.width > plain.width && live.height > 200)
        #expect(live.maxX == plain.maxX && live.maxY == plain.maxY)
        #expect(tiny.size == CGSize(width: 114, height: 32))
    }
}

@Suite("Cancelled dictations in History", .serialized)
struct UnsentDictationTests {
    @MainActor @Test func keepsOnlyRealSpeechPrivatelyAndBounded() throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = UnsentDictations(directory: root)
        #expect(store.keep([Float](repeating: 0.2, count: 8_000), reason: .cancelled) == nil)
        #expect(store.keep([Float](repeating: 0, count: 48_000), reason: .cancelled) == nil)
        let speech = (0..<40_000).map { Float(sin(Double($0) / 9)) * 0.3 }
        let id = try #require(store.keep(speech, reason: .failed))
        let file = store.file(id)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        let back = try UnsentDictations.read(file)
        #expect(back.count == speech.count)
        #expect(zip(back, speech).allSatisfy { abs($0 - $1) < 0.001 })
        #expect(UnsentDictations(directory: root).items.map(\.id) == [id])

        for _ in 0..<(UnsentDictations.limit + 3) { store.keep(speech, reason: .cancelled) }
        #expect(store.items.count == UnsentDictations.limit)
        #expect(!store.items.contains { $0.id == id })
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let wavs = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".wav") }
        #expect(wavs.count == UnsentDictations.limit)

        store.clear()
        #expect(store.items.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["index.json"])
    }
}

@Suite("Transcribing kept audio", .serialized)
struct UnsentTranscriptionTests {
    private let speech = (0..<40_000).map { Float(sin(Double($0) / 9)) * 0.3 }

    @MainActor private func store(_ root: URL, delay: Duration = .zero) -> (UnsentDictations, History) {
        let history = History(url: root.appendingPathComponent("history.json"))
        let store = UnsentDictations(directory: root.appendingPathComponent("Unsent"), settings: .shared)
        store.makeTranscriber = { FakeTranscriber(delay: delay) }
        store.history = { history }
        return (store, history)
    }

    @MainActor private func settle(_ store: UnsentDictations) async throws {
        for _ in 0..<100 where !store.transcribing.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
    }

    @MainActor @Test func theTextIsKeptBeforeTheAudioGoes() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, history) = store(root)
        store.transcribe(try #require(store.keep(speech, reason: .failed)))
        try await settle(store)
        #expect(history.entries.count == 1 && store.items.isEmpty)

        // Older than everything a full History holds: the text goes to a window instead.
        for i in 0..<History.limit { history.add("t\(i)") }
        var shown = [String]()
        store.show = { text, _ in shown.append(text) }
        store.transcribe(try #require(store.keep(speech, reason: .failed, at: Date(timeIntervalSinceNow: -90_000))))
        try await settle(store)
        #expect(shown.count == 1 && store.items.isEmpty)
    }

    @MainActor @Test func deletedAudioNeverComesBackAsText() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, history) = store(root, delay: .milliseconds(150))
        store.transcribe(try #require(store.keep(speech, reason: .failed)))
        try await Task.sleep(for: .milliseconds(40))
        store.clear()
        try await Task.sleep(for: .milliseconds(300))
        #expect(history.entries.isEmpty && store.items.isEmpty && store.transcribing.isEmpty)
    }
}

struct HistoryRowTests {
    @Test func keptAudioSitsBetweenTextsByTime() {
        let now = Date()
        let texts = [0.0, 100].map { History.Entry(text: "t\(Int($0))", rawText: nil, mode: .transcript, engine: nil, duration: nil, date: now.addingTimeInterval(-$0)) }
        let audio = UnsentDictations.Item(id: UUID(), date: now.addingTimeInterval(-50), duration: 3, reason: .failed)
        #expect(HistoryList.Row.merge(texts, [audio]).map(\.id) == [texts[0].id, audio.id, texts[1].id])
        #expect(HistoryList.Row.merge(texts, []).count == 2)
    }
}

struct DeliveryFallbackTests {
    /// Both defaults are the careful choice: no text in a place the user did
    /// not dictate into, and no audio kept after Esc.
    @Test func defaultsNeitherPasteElsewhereNorKeepCancelledAudio() {
        #expect(SwitchedAppDelivery.standard == .window)
        #expect(CancelledDictations.standard == .discard)
    }

    @Test func pastingIntoTheAppInFrontIsAChoice() {
        #expect(DeliveryFallback.choose(hasTarget: true, setting: .paste, saved: true, frontAcceptsPaste: true) == .pasteFront)
        #expect(DeliveryFallback.choose(hasTarget: true, setting: .paste, saved: false, frontAcceptsPaste: true) == .pasteFront)
    }

    @Test func aLockedScreenNeverGetsTheText() {
        #expect(DeliveryFallback.choose(hasTarget: true, setting: .paste, saved: true, frontAcceptsPaste: false) == .history)
        #expect(DeliveryFallback.choose(hasTarget: true, setting: .paste, saved: false, frontAcceptsPaste: false) == .window)
    }

    @Test func historyOnlyNeedsHistoryOtherwiseTheWindowKeepsTheText() {
        #expect(DeliveryFallback.choose(hasTarget: true, setting: .history, saved: true, frontAcceptsPaste: true) == .history)
        #expect(DeliveryFallback.choose(hasTarget: true, setting: .history, saved: false, frontAcceptsPaste: true) == .window)
    }

    @Test func theWindowChoiceAndImportsKeepTheWindow() {
        #expect(DeliveryFallback.choose(hasTarget: true, setting: .window, saved: true, frontAcceptsPaste: true) == .window)
        for setting in SwitchedAppDelivery.allCases {
            #expect(DeliveryFallback.choose(hasTarget: false, setting: setting, saved: true, frontAcceptsPaste: true) == .window)
        }
    }
}

