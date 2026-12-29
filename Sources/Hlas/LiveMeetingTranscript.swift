import Foundation
import HlasCore
import SwiftUI

/// Hands meeting audio from the capture queue to the live transcript. It
/// only copies and enqueues, so the recording never waits for a request.
final class LiveFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var segmenter = LiveSegmenter()
    private var dropped = false
    private let continuation: AsyncStream<LiveSegmenter.Chunk>.Continuation
    let chunks: AsyncStream<LiveSegmenter.Chunk>

    init() {
        // A preview may skip a phrase when it falls behind. The recording on
        // disk is complete either way.
        (chunks, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(6))
    }

    func add(_ samples: ArraySlice<Float>) {
        lock.lock()
        let ready = segmenter.add(samples)
        lock.unlock()
        ready.forEach(send)
    }

    /// On pause, so the last words show up without waiting for more speech.
    func flush() {
        lock.lock()
        let rest = segmenter.flush()
        lock.unlock()
        if let rest { send(rest) }
    }

    func finish() {
        flush()
        continuation.finish()
    }

    /// True once since the last call when a phrase had to be skipped.
    func takeDropped() -> Bool {
        lock.lock()
        defer { dropped = false; lock.unlock() }
        return dropped
    }

    private func send(_ chunk: LiveSegmenter.Chunk) {
        if case .dropped = continuation.yield(chunk) {
            lock.lock(); dropped = true; lock.unlock()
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
    @Published private(set) var working = false
    @Published private(set) var skipped = false
    @Published private(set) var issue: String?
    let feed = LiveFeed()
    let provider: String
    private var worker: Task<Void, Never>?
    private let transcriber: Transcriber, language: String?, prompt: String?, keepAlive: Double

    var text: String { lines.map(\.text).joined(separator: "\n") }
    /// The text so far, next to the recording, so a crash cannot take it.
    let backup: URL?

    init(transcriber: Transcriber, provider: String, language: String?, prompt: String?, keepAlive: Double,
         backup: URL? = nil, begin: Bool = true) {
        self.provider = provider
        self.backup = backup
        self.transcriber = transcriber
        self.language = language
        self.prompt = prompt
        self.keepAlive = keepAlive
        if begin { self.begin() }
    }

    /// Until this is called the last few phrases wait in memory and nothing is sent.
    func begin() {
        guard worker == nil else { return }
        let chunks = feed.chunks, feed = feed
        let transcriber = transcriber, language = language, prompt = prompt, keepAlive = keepAlive
        worker = Task { [weak self] in
            for await chunk in chunks {
                guard !Task.isCancelled else { break }
                guard let audio = AudioPreparation.padded(chunk.samples) else { continue }
                self?.working = true
                do {
                    let result = try await transcriber.transcribeRecovering(samples: audio, language: language,
                                                                          prompt: prompt, keepAlive: keepAlive)
                    try Task.checkCancellation()
                    let text = Hallucinations.filter(result.text).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty { self?.lines.append(Line(start: chunk.start, text: text)) }
                    self?.issue = nil
                } catch {
                    if Task.isCancelled || error is CancellationError { break }
                    self?.issue = error.localizedDescription
                    if Self.isFinal(error) { feed.finish(); break }
                }
                if feed.takeDropped() { self?.skipped = true }
                self?.working = false
            }
            self?.working = false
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
                        if transcript.lines.isEmpty {
                            Text(recording ? L("Words appear here a few seconds after they are spoken.") : L("No words were transcribed live."))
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
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(.horizontal, 14).padding(.bottom, 12)
                    .animation(reduced ? nil : .easeOut(duration: 0.22), value: transcript.lines.count)
                }
                .onChange(of: transcript.lines.count) {
                    withAnimation(reduced ? nil : .easeOut(duration: 0.22)) { proxy.scrollTo("end", anchor: .bottom) }
                }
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
