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
    // Gemini can send the activity boundary and the text in either order.
    // A boundary alone must never retire audio from the fallback queue.
    private var pendingEnd: Double?
    private var hasText = false
    private var sent = 0
    private var asked = ContinuousClock.now
    private var waiting: [(chunk: LiveSegmenter.Chunk, since: ContinuousClock.Instant)] = []
    /// Everything said until here has its text, or is in `gaps`.
    private var answered = -1.0
    /// Speech the service heard and gave no text for: a cough, or words it
    /// lost. The two look the same, so the caller transcribes them as phrases
    /// and the connection stays open.
    private var gaps: [(from: Double, to: Double)] = []
    private var ready: [LiveSegmenter.Chunk] = []
    /// Everything said until here needs no more work.
    var heard: Double { min(answered, gaps.first?.from ?? .infinity) }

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

    /// The audio of the stretches without text, once each.
    func takeMissing() -> [LiveSegmenter.Chunk] {
        defer { ready = [] }
        return ready
    }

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
            try await session.socket.sendAudio(samples[from..<min(samples.count, from + 4000)])
        }
        // In unbroken speech the service sometimes passes over the end mark.
        if speaking, !waiting.isEmpty, asked.duration(to: .now) > .milliseconds(1500) { try await ask() }
    }

    func end(_ chunk: LiveSegmenter.Chunk) async throws {
        fill(from: chunk)
        if speaking || chunk.after(answered) != nil { waiting.append((chunk, .now)) }
        if let failure { throw failure }
        try await ask()
    }

    private func ask() async throws {
        asked = .now
        try await session.socket.commit()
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

    private var unfinished: Bool { speaking || pendingEnd != nil || !interim.isEmpty }

    private func confirmSpeech() {
        guard hasText, let end = pendingEnd else { return }
        answered = max(answered, end)
        waiting.removeAll { $0.chunk.after(answered) == nil }
        pendingEnd = nil
        hasText = false
    }

    /// The last stretch ended without text and the next one begins.
    private func skipSpeech(to end: Double) {
        gaps.append((max(speechStart, answered), end))
        waiting.forEach { fill(from: $0.chunk) }
        answered = max(answered, end)
        waiting.removeAll { $0.chunk.after(answered) == nil }
        pendingEnd = nil
        interim = ""
    }

    /// Cuts the gaps out of a phrase. A gap past its end waits for the next one.
    private func fill(from chunk: LiveSegmenter.Chunk) {
        let end = chunk.start + Double(chunk.samples.count) / 16_000
        gaps = gaps.compactMap { gap in
            // The service places the start of speech a moment late.
            if let part = chunk.part(from: gap.from - 0.3, to: gap.to + 0.3) { ready.append(part) }
            return gap.to > end ? (max(gap.from, end), gap.to) : nil
        }
    }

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
            let settled = GeminiLive.settled(final: text, interim: interim)
            guard !settled.isEmpty else { return }
            news(.line(speechStart, settled))
            hasText = true
            confirmSpeech()
            interim = ""
        case .speechStarted(let offset):
            if let end = pendingEnd { skipSpeech(to: end) }
            hasText = false
            speaking = true
            speechStart = start + offset
            news(.speaking(true))
        case .speechEnded(let offset):
            speaking = false
            pendingEnd = start + offset
            confirmSpeech()
            news(.speaking(false))
        }
    }
}
