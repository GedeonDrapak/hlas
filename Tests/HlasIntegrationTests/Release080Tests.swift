import AVFoundation
import Foundation
import Testing
@testable import Hlas

@Test func anUpdateKeepsTheLanguageOfTheOldVersion() {
    func languages(_ primary: String?, _ favorites: [String]?, onboarded: Bool, _ system: [String]) -> [String] {
        Settings.initialLanguages(primary: primary, favorites: favorites, onboarded: onboarded, system: system)
    }
    // 0.7 dictated in Czech without ever writing it down, also on an English Mac.
    #expect(languages(nil, nil, onboarded: true, ["en-US"]) == ["cs"])
    #expect(languages("de", ["cs", "en"], onboarded: true, ["de-DE"]) == ["de"])
    #expect(languages("auto", ["cs", "sk"], onboarded: true, ["cs-CZ"]) == ["cs", "sk"])
    #expect(languages("auto", nil, onboarded: true, ["cs-CZ"]).isEmpty)
    #expect(languages(nil, nil, onboarded: false, ["sk-SK"]) == ["sk-SK", "en"])
}

@Test func anInterruptedRecordingIsRecoveredOnce() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("hlas-recover-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let raw = root.appendingPathComponent("2026-12-22 09.00.00 AB12EF.aac")
    try autoreleasepool {
        let file = try AVAudioFile(forWriting: raw, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 48_000])
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16_000))
        buffer.frameLength = 16_000
        for i in 0..<16_000 { buffer.floatChannelData![0][i] = sin(Float(i) / 12) * 0.3 }
        for _ in 0..<20 { try file.write(from: buffer) }
    }
    // Power loss: the last frame is cut in the middle.
    let bytes = try Data(contentsOf: raw)
    try bytes.dropLast(37).write(to: raw)
    // Not ours, and an empty leftover of a recording that never started.
    try Data("x".utf8).write(to: root.appendingPathComponent("song.aac"))
    try Data().write(to: root.appendingPathComponent("2026-12-22 08.00.00 AB12EF.aac"))

    #expect(RecordingList.files(in: root, excluding: nil).isEmpty)
    #expect(await RecordingList.recover(in: root) == 1)
    let saved = try #require(RecordingList.files(in: root, excluding: nil).first)
    #expect(saved.lastPathComponent == "2026-12-22 09.00.00 AB12EF.m4a")
    let audio = try AVAudioFile(forReading: saved)
    #expect(Double(audio.length) / audio.processingFormat.sampleRate > 19)
    #expect(!FileManager.default.fileExists(atPath: raw.path))
    #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("song.aac").path))
    #expect(await RecordingList.recover(in: root) == 0)
}

@Test func machineTranslationIsNeverChosenForTheUser() {
    let all = ["cs", "de", "en"]
    #expect(InterfaceLanguage.resolve("system", preferred: ["de-DE"], available: all) == "en")
    #expect(InterfaceLanguage.resolve("system", preferred: ["cs-CZ"], available: all) == "cs")
    #expect(InterfaceLanguage.resolve("de", preferred: ["cs-CZ"], available: all) == "de")
}

@Test func meetingAnswerFromCloud() throws {
    // Spaces keep the connection open while the server waits.
    let ok = Data(#"    {"text":"Ahoj.\nPošlu to.","duration":61.5,"language":"ces","turns":[{"speaker":1,"start":0,"text":"Ahoj."},{"speaker":2,"start":2.5,"text":"Pošlu to."}]}"#.utf8)
    let reply = try JSONDecoder().decode(HlasCloud.MeetingReply.self, from: ok)
    #expect(reply.turns?.map(\.speaker) == [1, 2])
    #expect(reply.error == nil)
    let failed = try JSONDecoder().decode(HlasCloud.MeetingReply.self, from: Data(#"  {"error":{"code":"upstream_error","message":"x"}}"#.utf8))
    #expect(failed.error?.code == "upstream_error")
}
