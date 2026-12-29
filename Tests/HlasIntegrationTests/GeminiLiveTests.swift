import Foundation
import HlasCore
import Synchronization
import Testing
@testable import Hlas

/// Answers like Google: text while it hears sound, done text on the end mark.
private final class FakeSocket: LiveSocket {
    struct Lost: Error {}
    struct State { var sent = 0, voiced = 0, ends = 0, answers = 0, spokenFrom: Int?; var closed = false }
    let state = Mutex(State())
    private let events: AsyncStream<[GeminiLive.Event]>, news: AsyncStream<[GeminiLive.Event]>.Continuation
    let failsAfter: Int, mute: Bool, endFirst: Bool
    /// The stretch of speech, counted from one, that gets no text.
    let wordless: Int?

    init(failsAfter: Int = .max, mute: Bool = false, endFirst: Bool = false, wordless: Int? = nil) {
        (events, news) = AsyncStream.makeStream()
        self.failsAfter = failsAfter
        self.mute = mute
        self.endFirst = endFirst
        self.wordless = wordless
    }

    func sendAudio(_ samples: ArraySlice<Float>) async throws { try await send(GeminiLive.audio(samples)) }
    func commit() async throws { try await send(GeminiLive.end) }

    private func send(_ message: Data) async throws {
        let root = try JSONSerialization.jsonObject(with: message) as! [String: Any]
        let input = root["realtimeInput"] as! [String: Any]
        let answer: [GeminiLive.Event] = try state.withLock { s in
            if s.closed { throw Lost() }
            if let audio = input["audio"] as? [String: Any] {
                let pcm = Data(base64Encoded: audio["data"] as! String)!
                if s.sent + pcm.count / 2 > failsAfter { s.closed = true; news.finish(); throw Lost() }
                let loud = pcm.contains { $0 != 0 }
                defer { s.sent += pcm.count / 2 }
                guard loud else { return [] }
                s.voiced += pcm.count / 2
                let begins = s.spokenFrom == nil
                if begins { s.spokenFrom = s.sent }
                return (begins ? [.speechStarted(Double(s.sent) / 16_000)] : []) + [.interim("hearing")]
            }
            s.ends += 1
            guard let from = s.spokenFrom else { return [] }
            s.spokenFrom = nil
            let to = Double(s.sent) / 16_000
            s.answers += 1
            if s.answers == wordless { return [.speechEnded(to)] }
            return [.final(String(format: "live %.0f", Double(from) / 16_000)), .speechEnded(to)]
        }
        if endFirst, case .speechEnded(let end) = answer.last {
            news.yield([.speechStarted(0), .speechEnded(end)])
            if !mute {
                Task { [news] in
                    try? await Task.sleep(for: .milliseconds(120))
                    news.yield([answer[0]])
                }
            }
        } else if !answer.isEmpty, !mute, !endFirst { news.yield(answer) }
    }

    func receive() async throws -> [GeminiLive.Event] {
        for await next in events { return next }
        throw Lost()
    }

    func close() { state.withLock { $0.closed = true }; news.finish() }
}

private struct Phrases: Transcriber {
    func transcribe(samples: [Float], language: String?, prompt: String?, keepAlive: Double) async throws -> String { "phrase" }
}

@Suite("Gemini Live", .serialized)
struct GeminiLiveTests {
    private let speech = [Float](repeating: 0.1, count: 80_000)
    private let pause = [Float](repeating: 0, count: 16_000)
    private final class Record: Sendable { let opened = Mutex<[FakeSocket]>([]), closed = Mutex<[Double]>([]) }
    private let record = Record()

    @MainActor private func live(seconds: Double = 600, begin: Bool = true, refuse: Bool = false, blocked: Bool = false,
                                 patience: Duration = .seconds(6),
                                 socket: @escaping @Sendable (Int) -> FakeSocket = { _ in FakeSocket() }) -> LiveMeetingTranscript {
        let record = record
        let source = LiveSource {
            if refuse { throw LiveSource.Refused() }
            if blocked { record.opened.withLock { $0.append(FakeSocket()) }; throw FakeSocket.Lost() }
            let next = record.opened.withLock { all in all.append(socket(all.count)); return all.last! }
            return .init(socket: next, seconds: seconds) { used in record.closed.withLock { $0.append(used) } }
        }
        return LiveMeetingTranscript(source: source, transcriber: Phrases(), provider: "Test", language: nil, prompt: nil, keepAlive: 0, begin: begin, patience: patience, retryAfter: .milliseconds(blocked ? 1 : 60_000))
    }

    private func give(_ feed: LiveFeed, _ audio: [Float]) {
        for start in stride(from: 0, to: audio.count, by: 4000) { feed.add(audio[start..<min(audio.count, start + 4000)]) }
    }

    @MainActor private func until(_ done: () -> Bool) async throws {
        for _ in 0..<150 where !done() { try await Task.sleep(for: .milliseconds(20)) }
        #expect(done())
    }

    @MainActor @Test func delayedFinalAfterActivityEnd() async throws {
        let live = live { _ in FakeSocket(endFirst: true) }
        give(live.feed, speech + pause)
        await live.finish()
        #expect(live.lines.map(\.text) == ["live 0"])
    }

    @MainActor @Test func missingFinalAfterActivityEnd() async throws {
        let live = live { _ in FakeSocket(mute: true, endFirst: true) }
        give(live.feed, speech + pause)
        await live.finish()
        #expect(live.lines.map(\.text) == ["phrase"])
    }

    private final class Intermittent: Transcriber, Sendable {
        let attempts = Mutex(0)
        func transcribe(samples: [Float], language: String?, prompt: String?, keepAlive: Double) async throws -> String {
            let count = attempts.withLock { $0 += 1; return $0 }
            if count == 1 { throw TranscriptionNetworkError.offline }
            return "recovered"
        }
    }

    @MainActor @Test func aNewUtteranceCannotAcknowledgeMissingText() async {
        let live = live { _ in FakeSocket(mute: true, endFirst: true) }
        give(live.feed, speech + pause + speech + pause)
        await live.finish()
        #expect(live.lines.map(\.text) == ["phrase", "phrase"])
    }

    // A cough or a slammed door: speech for the service, no words in it.
    @MainActor @Test func aSoundWithoutWordsKeepsTheConnection() async {
        let live = live { _ in FakeSocket(wordless: 2) }
        for _ in 0..<4 { give(live.feed, speech + pause); try? await Task.sleep(for: .milliseconds(60)) }
        await live.finish()
        // Only the stretch without text went the slower way, in its place.
        #expect(live.lines.map(\.text) == ["live 0", "phrase", "live 12", "live 18"])
        #expect(record.opened.withLock { $0.count } == 1)
    }

    @MainActor @Test func aSoundWithoutWordsAtTheEndGoesTheSlowerWay() async {
        let live = live { _ in FakeSocket(wordless: 2) }
        for _ in 0..<2 { give(live.feed, speech + pause); try? await Task.sleep(for: .milliseconds(60)) }
        await live.finish(within: 10)
        #expect(live.lines.map(\.text) == ["live 0", "phrase"])
    }

    @MainActor @Test func aSoundWithoutWordsBeforeAFailureIsNotLost() async {
        let live = live { _ in FakeSocket(failsAfter: 208_000, wordless: 2) }
        for _ in 0..<4 { give(live.feed, speech + pause); try? await Task.sleep(for: .milliseconds(60)) }
        await live.finish(within: 10)
        #expect(live.lines.map(\.text) == ["live 0", "phrase", "phrase", "phrase"])
    }

    // The service hears two stretches in one phrase and has words for the second.
    @MainActor @Test func aGapInsideAPhraseKeepsItsAudio() async throws {
        let (stream, news) = AsyncStream<[GeminiLive.Event]>.makeStream()
        final class Quiet: LiveSocket {
            let stream: AsyncStream<[GeminiLive.Event]>
            init(_ stream: AsyncStream<[GeminiLive.Event]>) { self.stream = stream }
            func sendAudio(_ samples: ArraySlice<Float>) async throws {}
            func commit() async throws {}
            func receive() async throws -> [GeminiLive.Event] { for await next in stream { return next }; throw FakeSocket.Lost() }
            func close() {}
        }
        let session = LiveSession(.init(socket: Quiet(stream), seconds: 600, closed: { _ in }), start: 0) { _ in }
        news.yield([.speechStarted(1), .speechEnded(3), .speechStarted(5), .final("Ahoj"), .speechEnded(8)])
        try await until { session.heard >= 1 }
        // Not past the gap while its audio is still to come.
        #expect(session.heard == 1 && session.takeMissing().isEmpty)
        var segmenter = LiveSegmenter()
        #expect(segmenter.add([Float](repeating: 0.1, count: 128_000)).isEmpty)
        try await session.end(#require(segmenter.flush()))
        let missing = session.takeMissing()
        #expect(missing.count == 1 && abs(missing[0].start - 0.7) < 0.01 && abs(missing[0].voiceEnd - 3.3) < 0.01)
        #expect(session.takeMissing().isEmpty && session.unheard.isEmpty && session.heard == 8)
    }

    @MainActor @Test func audioQueuesWhileBothRoutesAreOffline() async throws {
        let fallback = Intermittent()
        let source = LiveSource {
            .init(socket: FakeSocket(failsAfter: 16_000), seconds: 600, closed: { _ in })
        }
        let live = LiveMeetingTranscript(source: source, transcriber: fallback, provider: "Test", language: nil,
                                         prompt: nil, keepAlive: 0)
        give(live.feed, speech + pause)
        try await until { live.issue != nil }
        for _ in 0..<5 { give(live.feed, speech + pause) }
        await live.finish()
        #expect(live.lines.count == 6 && live.issue == nil && !live.skipped)
        #expect(fallback.attempts.withLock { $0 } == 7)
    }

    // Accelerated 16 kHz PCM. Fail the socket mid-phrase and the first HTTP
    // request, then reconnect. No microphone, live accounts or network.
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["HLAS_STRESS"] == "1"))
    func twoHourMeeting() async throws {
        let record = record, fallback = Intermittent()
        let source = LiveSource {
            let next = record.opened.withLock { all in
                let s = FakeSocket(failsAfter: all.count == 3 ? 50 * 96_000 + 32_000 : .max)
                all.append(s)
                return s
            }
            return .init(socket: next, seconds: 600) { used in record.closed.withLock { $0.append(used) } }
        }
        let backup = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: backup) }
        let live = LiveMeetingTranscript(source: source, transcriber: fallback, provider: "Test", language: nil,
                                         prompt: nil, keepAlive: 0, backup: backup, retryAfter: .milliseconds(5))
        let phrase = speech + pause
        for i in 1...1200 {
            give(live.feed, phrase)
            for _ in 0..<5000 {
                if live.lines.count >= i { break }
                try await Task.sleep(for: .milliseconds(1))
            }
            try #require(live.lines.count == i)
            if i % 100 == 0 { live.feed.flush() }
            if i == 1 || i % 100 == 0 {
                var usage = rusage()
                getrusage(RUSAGE_SELF, &usage)
                print("STRESS minutes=\(Double(i)/10) peakRSS=\(usage.ru_maxrss) sessions=\(record.opened.withLock { $0.count })")
            }
        }
        await live.finish()
        #expect(live.lines.count == 1200 && live.issue == nil && !live.skipped)
        #expect(live.lines[350].text == "recovered" && live.lines.last!.text.hasPrefix("live"))
        #expect(live.lines.last!.start > 7190)
        #expect(zip(live.lines, live.lines.dropFirst()).allSatisfy { $0.start < $1.start })
        #expect(record.closed.withLock { $0.count } == record.opened.withLock { $0.count })
        let saved = try String(contentsOf: backup, encoding: .utf8)
        #expect(saved == live.text)
        print("STRESS lines=\(live.lines.count) fallbackAttempts=\(fallback.attempts.withLock { $0 }) backupBytes=\(saved.utf8.count)")
    }

    @MainActor @Test func wordsAppearBeforeThePhraseEnds() async throws {
        let live = live()
        give(live.feed, Array(speech.prefix(16_000)))
        try await until { live.interim == "hearing" && live.working }
        #expect(live.lines.isEmpty)
        give(live.feed, speech + pause + speech)
        await live.finish()
        #expect(live.lines.map(\.text) == ["live 0", "live 7"])
        #expect(live.interim.isEmpty && !live.working && live.issue == nil && !live.skipped)
        #expect(record.opened.withLock { $0.count } == 1)
        #expect(record.closed.withLock { $0 } == [12])
    }

    /// Nobody pauses, so Hlas asks for the done text itself.
    @MainActor @Test func speechWithoutPausesStillBecomesLines() async {
        let live = live()
        for _ in 0..<12 { give(live.feed, speech) }
        await live.finish()
        #expect(live.lines.count >= 3)
        #expect(record.opened.withLock { $0[0].state.withLock { $0.voiced } } == 12 * 80_000)
    }

    @MainActor @Test func aLostConnectionLosesNoPhrase() async throws {
        // Fails in the middle of the second phrase.
        let live = live { _ in FakeSocket(failsAfter: 130_000) }
        for _ in 0..<4 { give(live.feed, speech + pause); try await Task.sleep(for: .milliseconds(60)) }
        await live.finish()
        #expect(live.lines.map(\.text) == ["live 0", "phrase", "phrase", "phrase"])
        #expect(live.lines.map(\.start) == live.lines.map(\.start).sorted())
        #expect(live.issue == nil)
        #expect(record.opened.withLock { $0.count } == 1) // the next try waits a minute
        #expect(record.closed.withLock { $0.count } == 1)
    }

    @MainActor @Test func aServiceThatRefusesMeansPhrases() async {
        let live = live(refuse: true)
        give(live.feed, speech + pause + speech + pause)
        await live.finish()
        #expect(live.lines.map(\.text) == ["phrase", "phrase"])
        #expect(live.issue == nil)
    }

    @MainActor @Test func aConnectionThatHearsNothingLosesNoPhrase() async {
        let live = live { _ in FakeSocket(mute: true) }
        give(live.feed, speech + pause)
        await live.finish()
        #expect(live.lines.map(\.text) == ["phrase"])
    }

    /// A stalled connection takes audio and answers nothing.
    @MainActor @Test func aStalledConnectionLosesNoPhrase() async throws {
        let live = live(patience: .milliseconds(50)) { _ in FakeSocket(mute: true) }
        for _ in 0..<4 { give(live.feed, speech + pause); try await Task.sleep(for: .milliseconds(80)) }
        await live.finish()
        #expect(live.lines.map(\.text) == ["phrase", "phrase", "phrase", "phrase"])
        #expect(live.lines.map(\.start) == live.lines.map(\.start).sorted())
    }

    @MainActor @Test func aBlockedNetworkIsNotTriedForever() async throws {
        let live = live(blocked: true)
        for _ in 0..<5 { give(live.feed, speech + pause); try await Task.sleep(for: .milliseconds(40)) }
        await live.finish()
        #expect(live.lines.count == 5)
        #expect(record.opened.withLock { $0.count } == 2)
    }

    /// Only the part without text is sent the slower way.
    @Test func aPhraseIsTrimmedToWhatHasNoText() throws {
        var cutter = LiveSegmenter()
        let quiet = [Float](repeating: 0, count: 48_000)
        #expect(cutter.add(Array(speech.prefix(32_000))).isEmpty)
        _ = cutter.add(Array(quiet.prefix(4_000)))
        let last = cutter.flush()
        let chunk = try #require(last)
        #expect(chunk.after(-1) == chunk)
        #expect(chunk.after(1.5) == nil)
        #expect(chunk.after(0.5)?.start == 0.5)
        #expect(chunk.after(0.5)?.samples.count == 28_000)
    }

    @MainActor @Test func aLongMeetingMovesToTheNextSession() async throws {
        let live = live(seconds: 60.2) // old after 0.2 s
        give(live.feed, speech + pause)
        try await until { live.lines.count == 1 }
        try await Task.sleep(for: .milliseconds(250))
        give(live.feed, speech + pause)
        try await until { live.lines.count == 2 }
        give(live.feed, speech + pause)
        await live.finish()
        #expect(live.lines.map(\.text) == ["live 0", "live 6", "live 0"])
        #expect(live.lines.map(\.start) == live.lines.map(\.start).sorted())
        #expect((live.lines.last?.start ?? 0) > 11)
        #expect(record.opened.withLock { $0.count } == 2)
        #expect(record.closed.withLock { $0.count } == 2)
    }

    /// Nobody pauses: the cut lies up to two seconds back and the next session starts there.
    @MainActor @Test func aChangeInTheMiddleOfSpeechSkipsNoSound() async throws {
        let live = live(seconds: 35.1)
        give(live.feed, speech)
        try await until { live.working }
        try await Task.sleep(for: .milliseconds(150))
        for _ in 0..<6 { give(live.feed, speech) } // 35 s in all, one cut before 25 s
        await live.finish()
        #expect(record.opened.withLock { $0.count } == 2)
        let voiced = record.opened.withLock { $0.reduce(0) { $0 + $1.state.withLock { $0.voiced } } }
        #expect(voiced > 7 * 80_000 && voiced <= 7 * 80_000 + 36_000)
        #expect(live.lines.count == 2 && live.lines.last!.start < 25)
    }

    @MainActor @Test func timeRunningOutInTheMiddleOfAPhraseKeepsItsWords() async throws {
        let live = live(seconds: 15.1)
        give(live.feed, Array(speech.prefix(48_000)))
        try await until { live.interim == "hearing" }
        try await Task.sleep(for: .milliseconds(150))
        give(live.feed, Array(speech.prefix(48_000)))
        await live.finish()
        #expect(live.lines.map(\.text) == ["live 0", "live 0"])
        #expect(live.lines.map(\.start) == [0, 3])
        #expect(record.opened.withLock { $0.reduce(0) { $0 + $1.state.withLock { $0.voiced } } } == 96_000)
    }

    @MainActor @Test func aPauseClosesTheConnectionAndSpeechOpensTheNext() async throws {
        let live = live()
        give(live.feed, speech)
        live.feed.flush()
        try await until { record.closed.withLock { $0.count } == 1 }
        #expect(live.lines.map(\.text) == ["live 0"])
        give(live.feed, speech)
        await live.finish()
        #expect(live.lines.map(\.text) == ["live 0", "live 0"])
        #expect(live.lines.last?.start == 5)
    }

    @MainActor @Test func nothingIsOpenedBeforeTheUserAgreesAndNothingIsLost() async throws {
        let live = live(begin: false)
        give(live.feed, speech + pause + speech)
        try await Task.sleep(for: .milliseconds(60))
        #expect(record.opened.withLock { $0.isEmpty })
        live.begin()
        await live.finish()
        #expect(live.lines.map(\.text) == ["live 0", "live 6"] || live.lines.count == 2)
    }

    @MainActor @Test func cancelClosesTheConnectionAtOnce() async throws {
        let live = live()
        give(live.feed, speech)
        try await until { live.working }
        live.cancel()
        #expect(record.opened.withLock { $0[0].state.withLock { $0.closed } })
        #expect(live.interim.isEmpty && !live.working)
        give(live.feed, speech + pause)
        await live.finish(within: 2)
        #expect(live.lines.isEmpty)
        #expect(record.opened.withLock { $0.count } == 1)
    }

    /// The real service: HLAS_LIVE_SERVER, HLAS_LIVE_KEY_FILE and HLAS_LIVE_AUDIO (speech at normal speed).
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["HLAS_LIVE_KEY_FILE"] != nil))
    func theRealServiceWritesWhilePeopleSpeak() async throws {
        let env = ProcessInfo.processInfo.environment
        let key = try String(contentsOfFile: #require(env["HLAS_LIVE_KEY_FILE"]), encoding: .utf8)
        let server = try #require(URL(string: env["HLAS_LIVE_SERVER"] ?? HlasCloud.baseURL.absoluteString))
        let audio = try AudioFileImporter.read(URL(fileURLWithPath: #require(env["HLAS_LIVE_AUDIO"])), token: CancellationToken())
        let source = GeminiLiveSocket.cloud(key: key, languages: ["cs", "sk"], vocabulary: ["Edenmakers"], server: server)
        // A short limit moves the meeting to the next session on the way.
        let limit = Double(env["HLAS_LIVE_SECONDS"] ?? "600") ?? 600
        let short = LiveSource { let s = try await source.open(); return .init(socket: s.socket, seconds: limit, closed: s.closed) }
        let live = LiveMeetingTranscript(source: short, transcriber: Phrases(), provider: "Test", language: "cs", prompt: nil, keepAlive: 0)
        let began = ContinuousClock.now
        var first: Duration?
        for (index, start) in stride(from: 0, to: audio.count, by: 4000).enumerated() {
            live.feed.add(audio[start..<min(audio.count, start + 4000)])
            try await Task.sleep(until: began + .milliseconds(250 * (index + 1)), clock: .continuous)
            if first == nil, !live.interim.isEmpty { first = began.duration(to: .now) }
        }
        let ended = ContinuousClock.now
        await live.finish()
        print("LIVE first words", first ?? .zero, "finish took", ended.duration(to: .now))
        for line in live.lines { print("LIVE", String(format: "%.1f", line.start), line.text) }
        #expect(first != nil)
        #expect(!live.text.contains("phrase"))
        #expect(live.issue == nil)
    }

    @Test func readsTheMessagesGoogleSends() {
        let read = { (text: String) in GeminiLive.events(Data(text.utf8)) }
        #expect(read(#"{"setupComplete":{}}"#) == [.ready])
        #expect(read(#"{"serverContent":{"interimInputTranscription":{"text":"Dobrý"}}}"#) == [.interim("Dobrý")])
        #expect(read(#"{"serverContent":{"inputTranscription":{"text":" Dobrý den.","languageCode":"cs"}}}"#) == [.final(" Dobrý den.")])
        #expect(read(#"{"serverContent":{},"voiceActivity":{"type":"ACTIVITY_START","audioOffset":"18.320s"}}"#) == [.speechStarted(18.32)])
        #expect(read(#"{"serverContent":{},"voiceActivity":{"type":"ACTIVITY_END","audioOffset":"18s"}}"#) == [.speechEnded(18)])
        #expect(read(#"{"serverContent":{"generationComplete":true}}"#).isEmpty)
        #expect(read("nonsense").isEmpty)
    }

    @Test func aDoneTextThatLostMostWordsIsNotUsed() {
        let heard = "Dobrý den, tohle je zkouška. Zítra ráno pošlu nabídku Petrovi."
        #expect(GeminiLive.settled(final: "Dobrý den.", interim: heard) == heard)
        #expect(GeminiLive.settled(final: " , tohle je zkouška. Zítra ráno pošlu nabídku Petrovi.", interim: heard) == "tohle je zkouška. Zítra ráno pošlu nabídku Petrovi.")
        #expect(GeminiLive.settled(final: "Ano.", interim: "Ano ano") == "Ano.")
    }
}
