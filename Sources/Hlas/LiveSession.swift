import Foundation
import HlasCore

/// One open connection: sends audio, matches the answers to phrases and knows
/// which phrases have no text yet.
@MainActor final class LiveSession {
    enum News { case interim(String), line(Double, String), speaking(Bool) }

    private let session: LiveSource.Session
    private let news: (News) -> Void
    /// Where this connection starts in the recording.
    private let start: Double
    private let opened = ContinuousClock.now
    private var reader: Task<Void, Never>?
    private var failure: Error?
    private var isClosed = false
    /// Google says so about 50 seconds ahead.
    private(set) var closing = false
    private var interim = ""
    private var speaking = false
    private var speechStart: Double
    private var sent = 0
    private var asked = ContinuousClock.now
    private var waiting: [(chunk: LiveSegmenter.Chunk, since: ContinuousClock.Instant)] = []
    /// Everything said until here has its text.
    private var heard = 0.0

    init(_ session: LiveSource.Session, start: Double, news: @escaping (News) -> Void) {
        self.session = session
        self.start = start
        self.news = news
        speechStart = start
        let socket = session.socket
        reader = Task { [weak self] in
            do {
                while !Task.isCancelled {
                    let events = try await socket.receive()
                    guard let self else { return }
                    events.forEach(self.take)
                }
            } catch { self?.failure = error }
        }
    }

    /// Close to the end of what the service allows.
    func isOld(margin: Double) -> Bool { opened.duration(to: .now) > .seconds(max(0, session.seconds - margin)) }

    /// Phrases without any text. Noise that the service does not take for
    /// speech gets no answer at all, so it is not counted after a while.
    var unheard: [LiveSegmenter.Chunk] {
        waiting.filter { speaking || $0.since.duration(to: .now) < .seconds(6) }.map(\.chunk)
    }

    func send(_ samples: [Float]) async throws {
        if let failure { throw failure }
        sent += samples.count
        for from in stride(from: 0, to: samples.count, by: 4000) {
            try await session.socket.send(GeminiLive.audio(samples[from..<min(samples.count, from + 4000)]))
        }
        // In unbroken speech the service sometimes passes over the end mark.
        if speaking, !waiting.isEmpty, asked.duration(to: .now) > .milliseconds(1500) { try await ask() }
    }

    func end(_ chunk: LiveSegmenter.Chunk) async throws {
        waiting.removeAll { !speaking && $0.since.duration(to: .now) >= .seconds(6) }
        if speaking || Self.voiceEnd(chunk) > heard { waiting.append((chunk, .now)) }
        if let failure { throw failure }
        try await ask()
    }

    private func ask() async throws {
        asked = .now
        try await session.socket.send(GeminiLive.end)
    }

    /// The phrases that still have no text after `seconds`.
    func drain(within seconds: Double = 4) async -> [LiveSegmenter.Chunk] {
        // Closing in the middle of a phrase: ask for what was said so far.
        if waiting.isEmpty, unfinished { try? await ask() }
        let limit = ContinuousClock.now + .seconds(seconds)
        // Nothing heard and nothing being heard: most likely noise, so wait less.
        let quiet = ContinuousClock.now + .seconds(min(2, seconds))
        while !waiting.isEmpty || unfinished, failure == nil, !isClosed, .now < (unfinished ? limit : quiet), !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(40))
        }
        let left = unheard
        // Better the words on screen than none.
        if left.isEmpty, !interim.isEmpty, !isClosed { take(.final(interim)) }
        return left
    }

    private var unfinished: Bool { speaking || !interim.isEmpty }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        reader?.cancel()
        session.socket.close()
        session.closed(Double(sent) / 16_000)
    }

    private func take(_ event: GeminiLive.Event) {
        guard !isClosed else { return }
        switch event {
        case .ready: break
        case .closing: closing = true
        case .interim(let text): interim = text; news(.interim(text))
        case .final(let text):
            news(.line(speechStart, GeminiLive.settled(final: text, interim: interim)))
            interim = ""
        case .speechStarted(let offset):
            speaking = true
            speechStart = start + offset
            news(.speaking(true))
        case .speechEnded(let offset):
            speaking = false
            // The server can end a stretch a moment before the last sound.
            heard = start + offset + 1
            waiting.removeAll { Self.voiceEnd($0.chunk) <= heard }
            news(.speaking(false))
        }
    }

    /// Where the last sound of a phrase is, without the pause after it.
    private static func voiceEnd(_ chunk: LiveSegmenter.Chunk) -> Double {
        chunk.start + Double((chunk.samples.lastIndex { abs($0) > 0.01 } ?? 0) + 1) / 16_000
    }
}
