import Foundation
import HlasCore
import SwiftUI

/// Hands meeting audio from the capture queue to the live transcript. It
/// only copies and enqueues, so the recording never waits for a request.
final class LiveFeed: @unchecked Sendable {
    /// For a connection that listens all the time: every sound at once, and a
    /// mark where a phrase ends.
    enum Piece: Sendable { case audio(start: Double, samples: [Float]), phrase(LiveSegmenter.Chunk), pause }

    private let lock = NSLock()
    private var segmenter = LiveSegmenter()
    private var dropped = false
    private var finished = false
    private var queued = 0
    private let continuation: AsyncStream<LiveSegmenter.Chunk>.Continuation
    let chunks: AsyncStream<LiveSegmenter.Chunk>
    private var pieces: AsyncStream<Piece>.Continuation?

    init() {
        // A preview may skip a phrase when it falls behind. The recording on
        // disk is complete either way.
        (chunks, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(6))
    }

    /// From now on audio goes to the returned stream instead of `chunks`.
    /// Nil while phrases still wait in `chunks`: they come first.
    func startPieces() -> AsyncStream<Piece>? {
        lock.lock()
        defer { lock.unlock() }
        guard queued == 0 else { return nil }
        // About four minutes, for a connection that takes long to open.
        let (stream, continuation) = AsyncStream<Piece>.makeStream(bufferingPolicy: .bufferingNewest(1000))
        let rest = segmenter.rest
        if !rest.samples.isEmpty { continuation.yield(.audio(start: rest.start, samples: rest.samples)) }
        if finished { continuation.finish() } else { pieces = continuation }
        return stream
    }

    /// Back to `chunks`. What the stream still holds stays in it.
    func stopPieces() {
        lock.lock()
        defer { lock.unlock() }
        pieces?.finish()
        pieces = nil
    }

    // Everything below yields while it holds the lock, so a switch between
    // the two streams never reorders or repeats audio.

    func add(_ samples: ArraySlice<Float>) {
        lock.lock()
        defer { lock.unlock() }
        guard let pieces else { segmenter.add(samples).forEach(send); return }
        for from in stride(from: samples.startIndex, to: samples.endIndex, by: 4000) {
            let part = Array(samples[from..<min(samples.endIndex, from + 4000)])
            let rest = segmenter.rest
            if case .dropped = pieces.yield(.audio(start: rest.start + Double(rest.samples.count) / 16_000, samples: part)) { dropped = true }
            segmenter.add(part).forEach { pieces.yield(.phrase($0)) }
        }
    }

    /// On pause, so the last words show up without waiting for more speech.
    func flush() {
        lock.lock()
        defer { lock.unlock() }
        endPhrase()
        pieces?.yield(.pause)
    }

    func finish() {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return }
        endPhrase()
        finished = true
        pieces?.finish()
        pieces = nil
        continuation.finish()
    }

    /// The reader has the next phrase from `chunks`.
    func took() {
        lock.lock()
        queued -= 1
        lock.unlock()
    }

    /// True once since the last call when a phrase had to be skipped.
    func takeDropped() -> Bool {
        lock.lock()
        defer { dropped = false; lock.unlock() }
        return dropped
    }

    private func endPhrase() {
        guard let rest = segmenter.flush() else { return }
        if let pieces { pieces.yield(.phrase(rest)) } else { send(rest) }
    }

    private func send(_ chunk: LiveSegmenter.Chunk) {
        switch continuation.yield(chunk) {
        case .enqueued: queued += 1
        case .dropped: dropped = true
        default: break
        }
    }
}

/// What the user reads while the meeting runs. The notes still come from
/// the full recording when Hlas transcribes it after the stop.
@MainActor final class LiveMeetingTranscript: ObservableObject {
    struct Line: Identifiable, Equatable {
        let id = UUID()
        let start: Double
        let text: String
    }

    @Published private(set) var lines: [Line] = [] { didSet { saveBackup() } }
    /// What the streaming provider hears right now. It becomes a line when the phrase ends.
    @Published private(set) var interim = ""
    @Published private(set) var working = false
    @Published private(set) var skipped = false
    @Published private(set) var issue: String?
    let feed = LiveFeed()
    let provider: String
    private var worker: Task<Void, Never>?
    private let source: LiveSource?
    private let patience: Duration, retryAfter: Duration
    private var session: LiveSession?
    /// Everything up to here has its text from a live connection.
    private var heard = -1.0
    /// Stretches without text from a connection that is gone.
    private var missing: [LiveSegmenter.Chunk] = []
    /// Audio from the time before `begin`, kept in memory.
    private var early: AsyncStream<LiveFeed.Piece>?
    private let transcriber: Transcriber, language: String?, prompt: String?, keepAlive: Double

    var text: String { lines.map(\.text).joined(separator: "\n") }
    /// The text so far, next to the recording, so a crash cannot take it.
    let backup: URL?

    /// With a `source` words appear while people speak. The `transcriber` takes
    /// over phrase by phrase whenever that connection is not there.
    init(source: LiveSource? = nil, transcriber: Transcriber, provider: String, language: String?, prompt: String?, keepAlive: Double,
         backup: URL? = nil, begin: Bool = true, patience: Duration = .seconds(6), retryAfter: Duration = .seconds(60)) {
        self.patience = patience
        self.retryAfter = retryAfter
        self.provider = provider
        self.backup = backup
        self.source = source
        self.transcriber = transcriber
        self.language = language
        self.prompt = prompt
        self.keepAlive = keepAlive
        if source != nil { early = feed.startPieces() }
        if begin { self.begin() }
    }

    /// Until this is called the audio waits in memory and nothing is sent.
    func begin() {
        guard worker == nil else { return }
        worker = Task { [weak self] in await self?.run() }
    }

    private func run() async {
        defer { working = false }
        var chunks = feed.chunks.makeAsyncIterator()
        var source = source, retry = ContinuousClock.now, blocked = 0
        while !Task.isCancelled {
            if let opened = source, retry <= .now, let pieces = early ?? feed.startPieces() {
                early = nil
                let (left, end) = await listen(opened, to: pieces)
                for chunk in missing where !Task.isCancelled { guard await transcribe(chunk, missing: true) else { return } }
                missing = []
                for chunk in left where !Task.isCancelled { guard await transcribe(chunk) else { return } }
                switch end {
                case .finished: return
                case .refused: source = nil
                case .unreachable:
                    // Some networks block the connection. Every try costs live hours, so two are enough.
                    blocked += 1
                    if blocked == 2 { source = nil }
                    retry = .now + retryAfter
                case .failed:
                    blocked = 0
                    retry = .now + retryAfter
                }
                continue
            }
            guard let chunk = await chunks.next() else { return }
            feed.took()
            guard await transcribe(chunk) else { return }
        }
    }

    /// One phrase over the plain request. False when no other one can succeed.
    private func transcribe(_ whole: LiveSegmenter.Chunk, missing: Bool = false) async -> Bool {
        guard !Task.isCancelled else { return false }
        // What is on screen already is not transcribed a second time.
        guard let chunk = missing ? whole : whole.after(heard) else { return true }
        guard let audio = AudioPreparation.padded(chunk.samples) else { return true }
        working = true
        defer { working = false }
        // Keep the current phrase through brief outages. The capture queue is
        // bounded and the complete recording remains on disk during longer ones.
        for delay in [1, 2, 4, 0] {
            do {
                let result = try await transcriber.transcribeRecovering(samples: audio, language: language,
                                                                      prompt: prompt, keepAlive: keepAlive)
                try Task.checkCancellation()
                add(result.text, at: chunk.start)
                issue = nil
                break
            } catch {
                if Task.isCancelled || error is CancellationError { return false }
                issue = error.localizedDescription
                if Self.isFinal(error) { feed.finish(); return false }
                guard case TranscriptionNetworkError.offline = error, delay > 0 else {
                    skipped = true
                    break
                }
                do { try await Task.sleep(for: .seconds(delay)) } catch { return false }
            }
        }
        if feed.takeDropped() { skipped = true }
        return true
    }

    private func add(_ raw: String, at start: Double) {
        let text = Hallucinations.filter(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        // A phrase that took the slower way can come after a later one.
        lines.insert(Line(start: start, text: text), at: (lines.lastIndex { $0.start <= start } ?? -1) + 1)
    }

    private enum End { case finished, refused, unreachable, failed }

    /// Streams until the meeting ends or the connection fails. Returns the
    /// phrases that got no text, so nothing said during a failure is lost.
    private func listen(_ source: LiveSource, to pieces: AsyncStream<LiveFeed.Piece>) async -> ([LiveSegmenter.Chunk], End) {
        var left = [LiveSegmenter.Chunk](), end = End.finished
        // A long phrase is cut at a quiet spot up to two seconds back. The next
        // session starts there, so no word falls between the two.
        var recent = [Float](), cut: Double?
        defer { interim = ""; working = false; session?.close(); session = nil }
        for await piece in pieces {
            guard !Task.isCancelled else { return ([], .finished) }
            // After a failure this only collects what was already handed over.
            guard end == .finished else { if case .phrase(let chunk) = piece { left.append(chunk) }; continue }
            do {
                switch piece {
                case .audio(let start, let samples):
                    if let open = session, open.isOld(margin: 15) { await retire(open); cut = start }
                    if session == nil {
                        let missed = recent.suffix(cut.map { max(0, Int(((start - $0) * 16_000).rounded())) } ?? 0)
                        let connection: LiveSource.Session
                        do { connection = try await source.open() }
                        catch { end = error is LiveSource.Refused ? .refused : .unreachable; throw error }
                        let opened = LiveSession(connection, start: start - Double(missed.count) / 16_000, patience: patience) { [weak self] in self?.heard($0) }
                        guard !Task.isCancelled else { opened.close(); return ([], .finished) }
                        session = opened
                        if !missed.isEmpty { try await opened.send(Array(missed)) }
                    }
                    recent = Array((recent + samples).suffix(40_000))
                    if let open = session {
                        try await open.send(samples)
                        await fill(open)
                    }
                case .phrase(let chunk):
                    guard let open = session else { left.append(chunk); break }
                    heard = max(heard, open.heard)
                    for late in open.overdue() { _ = await transcribe(late) }
                    try await open.end(chunk)
                    cut = chunk.start + Double(chunk.samples.count) / 16_000
                    // A pause is the best moment for the next session. Without
                    // one, any phrase will do before the time is up.
                    let pause = !chunk.samples.suffix(4_800).contains { abs($0) > 0.01 }
                    if open.isOld(margin: pause ? 60 : 35) || open.closing { await retire(open) }
                case .pause:
                    // Google closes a silent connection after two minutes anyway.
                    if let open = session { await retire(open) }
                }
            } catch {
                guard !Task.isCancelled else { return ([], .finished) }
                if end == .finished { end = error is LiveSource.Refused ? .refused : .failed }
                left += session?.unheard ?? []
                heard = max(heard, session?.heard ?? -1)
                missing += session?.takeMissing() ?? []
                session?.close()
                session = nil
                interim = ""
                feed.stopPieces()
                Log.write("live transcript: \(end == .refused ? "phrase by phrase from now on" : "connection lost, phrase by phrase for a minute")")
            }
        }
        if let open = session { await retire(open) }
        return (left, end)
    }

    /// Waits a moment for the last words, then closes. Phrases that got no
    /// text by then go the slower way at once.
    private func retire(_ open: LiveSession) async {
        let left = await open.drain()
        heard = max(heard, open.heard)
        await fill(open)
        open.close()
        if session === open { session = nil }
        interim = ""
        for chunk in left where !Task.isCancelled { _ = await transcribe(chunk) }
    }

    /// Stretches of speech the live connection gave no text for.
    private func fill(_ open: LiveSession) async {
        for chunk in open.takeMissing() where !Task.isCancelled { _ = await transcribe(chunk, missing: true) }
    }

    private func heard(_ news: LiveSession.News) {
        switch news {
        case .interim(let text): interim = text.trimmingCharacters(in: .whitespacesAndNewlines)
        case .line(let start, let text): interim = ""; add(text, at: start)
        case .speaking(let on): working = on
        }
    }

    /// A refused key or a used-up allowance answers every phrase the same way,
    /// so the rest of the meeting is not sent for nothing.
    nonisolated static func isFinal(_ error: Error) -> Bool {
        guard case let TranscriptionNetworkError.http(status, provider) = error else { return false }
        return [401, 402, 403].contains(status) || (status == 429 && provider == "Hlas Cloud")
    }

    /// Stops sending in the middle of a meeting and says why.
    func stop(because reason: String) {
        cancel()
        issue = reason
    }

    /// Transcribes what is still queued, then stops. A provider that hangs
    /// cannot hold the notes back for longer than `seconds`.
    func finish(within seconds: Double = 90) async {
        feed.finish()
        guard let worker else { return }
        let limit = Task { try? await Task.sleep(for: .seconds(seconds)); worker.cancel() }
        await worker.value
        limit.cancel()
    }

    /// Once the notes are saved, the copy on disk is not needed.
    func discardBackup() {
        if let backup { try? FileManager.default.removeItem(at: backup) }
    }

    private func saveBackup() {
        guard let backup else { return }
        FileManager.default.createFile(atPath: backup.path, contents: Data(text.utf8),
                                       attributes: [.posixPermissions: 0o600])
    }

    /// Before the full recording is transcribed: frees the engine and stops
    /// sending audio.
    func cancel() {
        feed.finish()
        worker?.cancel()
        session?.close()
        session = nil
        interim = ""
        working = false
    }
}

struct LiveTranscriptView: View {
    @ObservedObject var transcript: LiveMeetingTranscript
    var recording = true
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                if recording {
                    Circle().fill(DS.brand).frame(width: 6, height: 6)
                        .opacity(transcript.working ? 1 : 0.45)
                        .animation(reduced ? nil : .easeInOut(duration: 0.3), value: transcript.working)
                }
                Text(L("LIVE TRANSCRIPT")).font(DS.label(10)).tracking(3).foregroundStyle(DS.fg2)
                Spacer(minLength: 6)
                Text(transcript.provider).font(DS.text(10)).foregroundStyle(DS.fg3).lineLimit(1)
            }
            .padding(.horizontal, 14).padding(.top, 11).padding(.bottom, 7)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 11) {
                        if transcript.lines.isEmpty, transcript.interim.isEmpty {
                            Text(recording ? L("Words appear here as people speak.") : L("No words were transcribed live."))
                                .font(DS.text(12)).foregroundStyle(DS.fg3)
                        }
                        ForEach(transcript.lines) { line in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(RecordingPlayer.time(line.start))
                                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                                    .foregroundStyle(DS.fg3)
                                Text(verbatim: line.text).font(DS.text(13)).foregroundStyle(DS.fg)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .transition(reduced ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
                        }
                        if !transcript.interim.isEmpty {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                // Holds the place of the time, so the words stay put when they become a line.
                                Text(RecordingPlayer.time(transcript.lines.last?.start ?? 0))
                                    .font(.system(size: 10, weight: .medium, design: .monospaced)).opacity(0)
                                Text(verbatim: transcript.interim).font(DS.text(13)).foregroundStyle(DS.fg2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityHidden(true)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(.horizontal, 14).padding(.bottom, 12)
                    .animation(reduced ? nil : .easeOut(duration: 0.22), value: transcript.lines.count)
                }
                .onChange(of: transcript.lines.count) {
                    withAnimation(reduced ? nil : .easeOut(duration: 0.22)) { proxy.scrollTo("end", anchor: .bottom) }
                }
                .onChange(of: transcript.interim) { proxy.scrollTo("end", anchor: .bottom) }
                .onAppear { proxy.scrollTo("end", anchor: .bottom) }
            }
            if let issue = transcript.issue {
                note(L(issue), icon: "exclamationmark.triangle")
            } else if transcript.skipped {
                note(L("Some speech was skipped to keep up. The full recording is saved."), icon: "forward")
            }
        }
        .background(Color(white: 0.145), in: RoundedRectangle(cornerRadius: DS.radius))
        .overlay(RoundedRectangle(cornerRadius: DS.radius).strokeBorder(DS.border))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Live transcript"))
    }

    private func note(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon).font(DS.text(11)).foregroundStyle(DS.fg2)
            .padding(.horizontal, 14).padding(.bottom, 10)
    }
}
