import AVFoundation
import HlasCore

// Decode bounded chunks off the UI thread; never silently truncate a file.
enum AudioFileImporter {
    static func read(_ url: URL, token: CancellationToken) throws -> [Float] {
        let reader = try Reader(url)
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
                           prompt: String?, keepAlive: Double) async throws -> (String, Double) {
        let token = CancellationToken()
        return try await withTaskCancellationHandler {
            let reader = try AudioFileImporter.Reader(url)
            var parts = [String](), frames = 0
            while let samples = try reader.next(token: token) {
                frames += samples.count
                // A long pause can span multiple blocks. Leave a short lead-in for
                // quiet consonants but never ask Whisper to decode a minute of silence.
                guard let first = samples.firstIndex(where: { abs($0) > 0.01 }) else { continue }
                var speech = Array(samples.dropFirst(max(0, first - 9600)))
                if speech.count <= 4800 { speech += repeatElement(0, count: 4801 - speech.count) }
                guard let audio = AudioPreparation.padded(speech) else { continue }
                try Task.checkCancellation()
                let part = try await transcriber.transcribeRecovering(samples: audio, language: language,
                    prompt: prompt, keepAlive: keepAlive)
                if !part.text.isEmpty { parts.append(part.text) }
            }
            return (parts.joined(separator: " "), Double(frames) / 16_000)
        } onCancel: { token.cancel() }
    }

    /// Consumed serially on a worker task, including while awaiting an engine.
    final class Reader {
        private let file: AVAudioFile
        private let converter: AVAudioConverter
        private let input: AVAudioPCMBuffer
        private let output: AVAudioPCMBuffer
        private var pending = [Float]()
        private var eof = false

        init(_ url: URL) throws {
            file = try AVAudioFile(forReading: url)
            guard let converter = AVAudioConverter(from: file.processingFormat, to: AudioRecorder.targetFormat),
                  let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192),
                  let output = AVAudioPCMBuffer(pcmFormat: AudioRecorder.targetFormat, frameCapacity: 8192) else {
                throw NSError(domain: "Hlas", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unsupported audio format."])
            }
            self.converter = converter
            self.input = input
            self.output = output
        }

        func next(token: CancellationToken) throws -> [Float]? {
            let limit = 120 * 16_000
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
                if let readError { throw readError }
                if let convertError { throw convertError }
                if let channel = output.floatChannelData?[0] {
                    pending.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
                }
                eof = status == .endOfStream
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

    mutating func scan(_ folder: URL, transcribe: (URL) async throws -> String) async throws {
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
            guard seen[file] == before, attempted[file] != before else { continue }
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
            catch { failed = true }
        }
        seen = current
        attempted = attempted.filter { current[$0.key] == $0.value }
        if failed { throw NSError(domain: "Hlas", code: 422, userInfo: [
            NSLocalizedDescriptionKey: "Some recordings could not be transcribed. Check the original files and folder permissions."
        ]) }
    }
}
