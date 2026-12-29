import AVFoundation
import HlasCore

// Decode bounded chunks off the UI thread; never silently truncate a file.
enum AudioFileImporter {
    static func read(_ url: URL, token: CancellationToken, complete: Bool = false) throws -> [Float] {
        let reader = try Reader(url, complete: complete)
        var samples = [Float]()
        while let block = try reader.next(token: token) {
            guard samples.count + block.count <= AudioPreparation.maxSamples else {
                throw NSError(domain: "Hlas", code: 413)
            }
            samples += block
        }
        return samples
    }

    static func transcribe(_ url: URL, with transcriber: Transcriber, language: String?,
                           prompt: String?, keepAlive: Double, blockSeconds: Int = 120,
                           complete: Bool = false,
                           progress: (@Sendable (Double) -> Void)? = nil) async throws -> (String, Double) {
        let token = CancellationToken()
        return try await withTaskCancellationHandler {
            let reader = try AudioFileImporter.Reader(url, blockSeconds: blockSeconds, complete: complete)
            var parts = [String](), frames = 0
            while let samples = try reader.next(token: token) {
                frames += samples.count
                defer { progress?(min(1, Double(frames) / max(1, reader.duration * 16_000))) }
                guard let audio = AudioPreparation.fileInput(samples) else { continue }
                try Task.checkCancellation()
                let part = try await transcriber.transcribeRecovering(samples: audio, language: language,
                    prompt: prompt, keepAlive: keepAlive)
                if !part.text.isEmpty { parts.append(part.text) }
            }
            return (parts.joined(separator: " "), Double(frames) / 16_000)
        } onCancel: { token.cancel() }
    }

    static func meeting(_ file: URL, with engine: Transcriber, language: String?, prompt: String?,
                        keepAlive: Double, blockSeconds: Int, speakers: Bool,
                        progress: @escaping @Sendable (Double) -> Void) async throws -> (String, Double, SpeakerTranscript?) {
        #if canImport(HlasSpeakers)
        if let local = engine as? PreferredWhisper, UserDefaults.standard.bool(forKey: "localSpeakerLabels"),
           let value = try await localMeeting(file, engine: local, language: language, prompt: prompt,
                                              keepAlive: keepAlive, progress: progress) {
            return value
        }
        #endif
        if let cloud = engine as? OpenAICompatibleTranscriber, cloud.providerName == "Hlas Cloud" {
            let seconds = try Reader(file).duration
            progress(0.05)
            do {
                let reply = try await HlasCloud.meeting(file, key: cloud.apiKey, seconds: seconds, language: language,
                                                        terms: prompt?.components(separatedBy: ", ") ?? [])
                UsageLog.shared.record(provider: cloud.providerName, model: cloud.model, seconds: reply.duration ?? seconds)
                progress(1)
                var speech: SpeakerTranscript?
                if speakers, let turns = reply.turns, !turns.isEmpty {
                    speech = SpeakerTranscript()
                    for turn in turns { speech?.addLocal(speaker: turn.speaker, start: turn.start, text: turn.text) }
                }
                return (reply.text ?? "", reply.duration ?? seconds, speech)
            } catch HlasCloud.MeetingError.unavailable {
                // An older server, a file over 95 MB or an outage: short blocks, no speakers.
            }
        }
        if let scribe = engine as? ElevenLabsTranscriber {
            let seconds = try Reader(file).duration
            progress(0.05)
            if let reply = try await scribe.meeting(file, language: language, prompt: prompt, speakers: speakers) {
                progress(1)
                let turns = reply.turns
                var speech: SpeakerTranscript?
                if !turns.isEmpty {
                    speech = SpeakerTranscript()
                    for turn in turns { speech?.addLocal(speaker: turn.speaker, start: turn.start, text: turn.text) }
                }
                let text = speech == nil ? reply.text.trimmingCharacters(in: .whitespacesAndNewlines) : turns.map(\.text).joined(separator: "\n")
                return (text, reply.audio_duration_secs ?? seconds, speech)
            }
        }
        guard speakers, let gemini = engine as? GeminiTranscriber else {
            let value = try await transcribe(file, with: engine, language: language, prompt: prompt,
                                             keepAlive: keepAlive, blockSeconds: blockSeconds, progress: progress)
            return (value.0, value.1, nil)
        }
        let token = CancellationToken()
        return try await withTaskCancellationHandler {
            // 360 s plus 60 s overlap remains below Gemini's inline WAV limit.
            // Keep silence to preserve alignment with the original recording.
            let reader = try Reader(file, blockSeconds: 360)
            var speech = SpeakerTranscript(), tail = [Float](), frames = 0
            while let block = try reader.next(token: token) {
                try Task.checkCancellation()
                let boundary = Double(frames) / 16000
                let offset = Double(frames-tail.count) / 16000
                frames += block.count
                let end = Double(frames) / 16000
                if block.contains(where: { abs($0) > 0.01 }) {
                    let words = try await gemini.speakerWords(tail + block, language: language, prompt: prompt)
                    try Task.checkCancellation()
                    speech.append(words, offset: offset, boundary: boundary, end: end)
                } else { speech.append([], offset: offset, boundary: boundary, end: end) }
                tail = Array(block.suffix(SpeakerTranscript.overlapSeconds * 16000))
                progress(min(1, end/max(1, reader.duration)))
            }
            return (speech.turns.map(\.text).joined(separator: "\n"), Double(frames)/16000, speech)
        } onCancel: { token.cancel() }
    }

    struct IncompleteAudio: LocalizedError {
        var errorDescription: String? { "Audio is incomplete. Wait for the transfer to finish and try again." }
    }

    /// Core Audio can return a shorter duration without an error for a
    /// truncated WAV or a constant-bitrate MP3 without a duration tag.
    private static func checkContainer(_ url: URL) throws {
        let type = url.pathExtension.lowercased()
        guard type == "wav" || type == "mp3" else { return }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let size = try file.seekToEnd()
        try file.seek(toOffset: 0)
        let header = try file.read(upToCount: 12) ?? Data()
        guard header.count == 12 else { throw IncompleteAudio() }
        if type == "wav" {
            if header.starts(with: "RIFF".utf8) {
                let length = header[4..<8].reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                if length != UInt32.max && length + 8 > size { throw IncompleteAudio() }
            }
            return
        }
        // Walk frame headers in bounded pages. Stop at tags or formats that
        // require the system decoder. A partial final frame is an error.
        var position: UInt64 = 0
        if header.starts(with: "ID3".utf8) {
            position = 10 + header[6..<10].reduce(UInt64(0)) { $0 << 7 | UInt64($1 & 0x7f) }
        }
        let high = [0,32,40,48,56,64,80,96,112,128,160,192,224,256,320,0]
        let low = [0,8,16,24,32,40,48,56,64,80,96,112,128,144,160,0]
        while position < size {
            try file.seek(toOffset: position)
            let page = try file.read(upToCount: 65_536) ?? Data()
            guard page.count >= 4 else {
                if page.first == 0xff { throw IncompleteAudio() }
                return
            }
            var i = 0
            while i + 4 <= page.count {
                guard page[i] == 0xff, page[i+1] & 0xe6 == 0xe2 else { return }
                let version = Int((page[i+1] >> 3) & 3)
                let index = Int(page[i+2] >> 4)
                let rateIndex = Int((page[i+2] >> 2) & 3)
                guard version != 1, index > 0, index < 15, rateIndex < 3 else { return }
                let rate = [44_100,48_000,32_000][rateIndex] / (version == 3 ? 1 : version == 2 ? 2 : 4)
                let bitrate = (version == 3 ? high : low)[index]
                i += (version == 3 ? 144_000 : 72_000) * bitrate / rate + Int((page[i+2] >> 1) & 1)
            }
            position += UInt64(i)
        }
        if position > size { throw IncompleteAudio() }
    }

    /// Consumed serially on a worker task, including while awaiting an engine.
    final class Reader {
        private let file: AVAudioFile
        let duration: Double
        private let limit: Int
        private let converter: AVAudioConverter
        private let input: AVAudioPCMBuffer
        private let output: AVAudioPCMBuffer
        private var pending = [Float]()
        private var eof = false

        private let complete: Bool

        /// `complete` is for a watched folder, which must never publish a transcript
        /// of a half-transferred file. A file the user opens keeps the audio it has.
        init(_ url: URL, blockSeconds: Int = 120, complete: Bool = false) throws {
            if complete { try checkContainer(url) }
            self.complete = complete
            file = try AVAudioFile(forReading: url)
            duration = Double(file.length) / file.processingFormat.sampleRate
            limit = min(360, max(10, blockSeconds)) * 16_000
            guard let target = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
                  let converter = AVAudioConverter(from: file.processingFormat, to: target),
                  let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192),
                  let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 8192) else {
                throw NSError(domain: "Hlas", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unsupported audio format."])
            }
            self.converter = converter
            self.input = input
            self.output = output
        }

        func next(token: CancellationToken) throws -> [Float]? {
            let file = self.file, input = self.input
            try token.check()
            while !eof && pending.count < limit {
                try token.check()
                var readError: Error?
                var convertError: NSError?
                let status = converter.convert(to: output, error: &convertError) { requested, state in
                    guard file.framePosition < file.length, requested > 0 else { state.pointee = .endOfStream; return nil }
                    do {
                        try file.read(into: input, frameCount: min(requested, input.frameCapacity))
                        state.pointee = input.frameLength == 0 ? .endOfStream : .haveData
                        return input.frameLength == 0 ? nil : input
                    } catch { readError = error; state.pointee = .endOfStream; return nil }
                }
                if let readError {
                    guard (readError as NSError).code == -39 else { throw readError }
                    if complete { throw IncompleteAudio() }
                    eof = true
                }
                if let convertError { throw convertError }
                if let channel = output.floatChannelData?[0] {
                    pending.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
                }
                // A cut-off read above already ended the stream.
                eof = eof || status == .endOfStream
                if complete && eof && file.framePosition < file.length { throw IncompleteAudio() }
                if status == .error || (!eof && output.frameLength == 0) {
                    throw NSError(domain: "Hlas", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not decode audio."])
                }
            }
            guard !pending.isEmpty else { return nil }
            guard pending.count >= limit else {
                defer { pending = [] }
                return pending
            }
            // Cut inside a pause, or the quietest 200 ms in the last eight seconds.
            var cut = limit, best = Int.max
            for i in stride(from: limit - 8 * 16_000, to: limit, by: 3200) {
                let score = pending[i..<(i + 3200)].reduce(0) { $0 + (abs($1) > 0.01 ? 1 : 0) }
                if score < best { best = score; cut = i + 1600 }
                if best == 0 { break }
            }
            defer { pending = Array(pending.dropFirst(cut)) }
            return Array(pending.prefix(cut))
        }
    }
}

#if os(macOS)
/// Only runs while explicitly enabled, with local Whisper, outside history.
struct RecordingInbox {
    private struct Stamp: Equatable {
        let size: Int
        let date: Date
    }
    private var seen = [URL: Stamp]()
    private var attempted = [URL: Stamp]()

    private func stamp(_ url: URL) -> Stamp? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]),
              values.isRegularFile == true, values.isSymbolicLink == false, let size = values.fileSize, size > 0,
              let date = values.contentModificationDate else { return nil }
        return Stamp(size: size, date: date)
    }

    mutating func scan(_ folder: URL, now: Date = Date(), transcribe: (URL) async throws -> String) async throws {
        let fm = FileManager.default
        let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        let types = ["wav", "aac", "mp3", "m4a", "flac", "caf", "aiff", "mp4"]
        var current = [URL: Stamp]()
        var failed = false
        for file in files where types.contains(file.pathExtension.lowercased()) {
            try Task.checkCancellation()
            let output = file.appendingPathExtension("txt")
            guard !fm.fileExists(atPath: output.path), let before = stamp(file) else { continue }
            current[file] = before
            guard now.timeIntervalSince(before.date) >= 16, seen[file] == before, attempted[file] != before else { continue }
            attempted[file] = before
            do {
                let text = try await transcribe(file)
                try Task.checkCancellation()
                guard stamp(URL(fileURLWithPath: file.path)) == before else { continue }
                guard !text.isEmpty else { failed = true; continue }
                let tmp = folder.appendingPathComponent("." + UUID().uuidString + ".part")
                guard fm.createFile(atPath: tmp.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                defer { try? fm.removeItem(at: tmp) }
                let handle = try FileHandle(forWritingTo: tmp)
                defer { try? handle.close() }
                try handle.write(contentsOf: Data(text.utf8))
                try handle.synchronize()
                try Task.checkCancellation()
                try fm.linkItem(at: tmp, to: output)
            } catch is CancellationError { throw CancellationError() }
            catch is AudioFileImporter.IncompleteAudio {
                // A sync client may pause mid-file. Retry when the stamp changes.
                continue
            }
            catch { failed = true }
        }
        seen = current
        attempted = attempted.filter { current[$0.key] == $0.value }
        if failed { throw NSError(domain: "Hlas", code: 422, userInfo: [
            NSLocalizedDescriptionKey: "Some recordings could not be transcribed. Check the original files and folder permissions."
        ]) }
    }
}
#endif
