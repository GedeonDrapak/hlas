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
    try await inbox.scan(dir) { _ in "Pražský hrad" }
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
