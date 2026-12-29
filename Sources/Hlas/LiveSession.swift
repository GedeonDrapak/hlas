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
    private(set) var heard = -1.0

    init(_ session: LiveSource.Session, start: Double, patience: Duration = .seconds(6), news: @escaping (News) -> Void) {
        self.session = session
        self.start = start
        self.patience = patience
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

    /// Phrases without any text.
    var unheard: [LiveSegmenter.Chunk] { waiting.map(\.chunk) }

    /// Phrases that wait too long although the service hears nobody speak. It
    /// took them for noise or the connection stalled, and the two look the same
    /// from here. They are the caller's now.
    func overdue() -> [LiveSegmenter.Chunk] {
        guard !speaking else { return [] }
        let late = waiting.filter { $0.since.duration(to: .now) >= patience }.map(\.chunk)
        waiting.removeAll { late.contains($0.chunk) }
        return late
    }
    private let patience: Duration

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
        if speaking || chunk.after(heard) != nil { waiting.append((chunk, .now)) }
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
            heard = start + offset
            waiting.removeAll { $0.chunk.after(heard) == nil }
            news(.speaking(false))
        }
    }
}
