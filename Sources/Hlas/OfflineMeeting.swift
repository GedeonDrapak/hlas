#if canImport(HlasSpeakers)
import HlasSpeakers
import Foundation
import HlasCore

extension AudioFileImporter {
    /// Cluster the recording once so speaker IDs are stable for the whole
    /// meeting. Stream Whisper input in small blocks, including gaps that
    /// the segmentation model might have missed.
    static func localMeeting(_ file: URL, engine: PreferredWhisper, language: String?,
                             prompt: String?, keepAlive: Double,
                             progress: @escaping @Sendable (Double) -> Void) async throws -> (String, Double, SpeakerTranscript?)? {
        let spans: [VoiceSpan]
        do { spans = try await LocalSpeakers.shared.analyze(file) }
        catch {
            try Task.checkCancellation()
            return nil
        }
        try Task.checkCancellation()
        guard let first = spans.first else { return nil }
        var changes: [(time: Double, id: Int)] = [(0,1)]
        var ids = [first.voice: 1]
        var prior = first
        for span in spans.dropFirst() {
            if prior.voice != span.voice {
                let split = min(span.start, (prior.end + span.start) / 2)
                if ids[span.voice] == nil { ids[span.voice] = ids.count + 1 }
                changes.append((split, ids[span.voice]!))
            }
            prior = span
        }
        let reader = try Reader(file, blockSeconds: 30)
        let token = CancellationToken()
        var speech = SpeakerTranscript()
        var index = 0, frames = 0
        progress(0.2)
        while let block = try reader.next(token: token) {
            var offset = 0
            while offset < block.count {
                try Task.checkCancellation()
                let position = frames + offset
                while index + 1 < changes.count && changes[index + 1].time * 16000 <= Double(position) { index += 1 }
                let stop = index + 1 < changes.count ?
                    min(block.count, max(offset + 1, Int((changes[index + 1].time * 16000).rounded(.up)) - frames)) : block.count
                defer { offset = stop }
                guard let audio = AudioPreparation.fileInput(Array(block[offset..<stop])) else { continue }
                let part = try await engine.transcribeRecovering(samples: audio, language: language, prompt: prompt, keepAlive: keepAlive)
                let clean = Hallucinations.filter(part.text).trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty {
                    speech.addLocal(speaker: changes[index].id, start: Double(position)/16000, text: clean)
                }
            }
            frames += block.count
            progress(min(1, 0.2 + 0.8 * Double(frames) / max(1, reader.duration * 16000)))
        }
        guard !speech.turns.isEmpty else { return nil }
        return (speech.turns.map(\.text).joined(separator: "\n"), Double(frames)/16000, speech)
    }
}
#endif
