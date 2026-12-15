import AVFoundation
import Foundation
import Testing
import HlasCore
@testable import Hlas

@Suite("Audio file decoding") struct AudioImportTests {
    @Test func resamplesStereoAndHonorsCancellation() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        do {
            var settings = format.settings
            settings[AVLinearPCMIsNonInterleaved] = false
            let file = try AVAudioFile(forWriting: url, settings: settings)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000))
            buffer.frameLength = 48000
            for channel in 0..<2 { for index in 0..<48000 { buffer.floatChannelData![channel][index] = 0.2 } }
            try file.write(from: buffer)
        }
        let samples = try AudioFileImporter.read(url, token: CancellationToken())
        #expect(abs(samples.count - 16000) < 32)
        #expect(abs(samples[8000] - 0.2) < 0.01)
        let token = CancellationToken(); token.cancel()
        #expect(throws: CancellationError.self) { try AudioFileImporter.read(url, token: token) }
    }

    @Test func longRecordingKeepsEveryFrame() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16000))
            buffer.frameLength = 16000
            buffer.floatChannelData![0].initialize(repeating: 0.2, count: 16000)
            for _ in 0..<615 { try file.write(from: buffer) }
        }
        let reader = try AudioFileImporter.Reader(url)
        var total = 0
        while let block = try reader.next(token: CancellationToken()) {
            #expect(block.count <= 120 * 16000)
            total += block.count
        }
        #expect(total == 615 * 16_000)
    }
}

@Test func recordingInboxWaitsForStableAudio() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("test.m4a"), out = file.appendingPathExtension("txt")
    var inbox = RecordingInbox()
    try Data("a".utf8).write(to: file)
    try await inbox.scan(dir) { _ in Issue.record("Too early"); return "" }
    try Data("abcdef".utf8).write(to: file)
    try await inbox.scan(dir) { _ in Issue.record("File is changing"); return "" }
    try await inbox.scan(dir) { _ in Issue.record("File too new"); return "" }
    try await inbox.scan(dir, now: Date().addingTimeInterval(17)) { _ in "Pražský hrad" }
    try await inbox.scan(dir) { _ in Issue.record("Existing text"); return "" }
    #expect(try String(contentsOf: out, encoding: .utf8) == "Pražský hrad")
    let attrs = try FileManager.default.attributesOfItem(atPath: out.path)
    #expect(attrs[.posixPermissions] as? Int == 0o600)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["HLAS_LONG_FILE"] != nil))
func localLongRecording() async throws {
    let url = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["HLAS_LONG_FILE"]))
    let engine = LocalWhisper()
    defer { engine.unloadAndWait() }
    let (text, duration) = try await AudioFileImporter.transcribe(url, with: engine, language: "cs", prompt: nil, keepAlive: 10)
    #expect(duration > 600)
    #expect(text.lowercased().components(separatedBy: "nabídku").count >= 3)
    #expect(!text.lowercased().contains("titulky"))
    print("Long file test", duration, text)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["HLAS_ANDROID_FILE"] != nil))
func androidRecorderFile() throws {
    let path = try #require(ProcessInfo.processInfo.environment["HLAS_ANDROID_FILE"])
    let url = URL(fileURLWithPath: path)
    let file = try AVAudioFile(forReading: url)
    let expected = Double(file.length) / file.processingFormat.sampleRate
    let reader = try AudioFileImporter.Reader(url)
    var total = 0
    while let chunk = try reader.next(token: CancellationToken()) {
        #expect(chunk.count <= 120 * 16_000)
        total += chunk.count
    }
    let duration = Double(total) / 16_000
    print("Android recording", expected, duration)
    #expect(duration > 600)
    #expect(abs(expected - duration) < 0.1)
}

@Test func partialImportsNeverPublish() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let fixtures = root.appendingPathComponent("windows/tests/fixtures")
    var inbox = RecordingInbox()
    let later = Date().addingTimeInterval(60)
    for name in ["czech-48k.wav", "tone.flac", "tone.mp3", "plain.mp3"] {
        let bytes = try Data(contentsOf: fixtures.appendingPathComponent(name))
        let file = dir.appendingPathComponent(name)
        try bytes.dropLast(13).write(to: file)
        #expect(throws: (any Error).self) { try AudioFileImporter.read(file, token: CancellationToken(), complete: true) }
        try bytes.write(to: file)
        #expect(try !AudioFileImporter.read(file, token: CancellationToken()).isEmpty)
    }
    try await inbox.scan(dir, now: later) { _ in Issue.record("Too early"); return "" }
    try await inbox.scan(dir, now: later) { _ in throw AudioFileImporter.IncompleteAudio() }
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == 4)
}

@Test func trimInternalAndTrailingFileSilence() throws {
    var block = [Float](repeating: 0.0, count: 16_000 * 100)
    for index in 0..<16_000 { block[index] = 0.2 }
    block[block.count - 1] = 0.5
    let short = try #require(AudioPreparation.fileInput(block))
    #expect(short.count == 4_000 + 16_000 + 9_600)
    for index in (block.count-1500)..<block.count { block[index] = 0.3 }
    let parts = try #require(AudioPreparation.fileInput(block))
    #expect(parts.filter { $0 > 0.01 }.count == 17_500)
    #expect(parts.count < 16_000 * 4)
}
