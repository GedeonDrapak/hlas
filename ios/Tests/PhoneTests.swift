import AVFoundation
import HlasCore
import XCTest
import Speech
@testable import HlasPhone

final class InputTests: XCTestCase {
    func testOfflineSpeechCapability() async {
        if #available(iOS 26, *) {
            let cs = await InstalledSpeech.available("cs-CZ")
            let installed = await SpeechTranscriber.installedLocales
            if let cs { XCTAssertTrue(installed.contains { $0.identifier(.bcp47) == cs.identifier(.bcp47) }) }
            print("Device speech capability: cs installed", cs != nil)
        }
    }

    func testNoSmartFormattingOutsideOptedInEngine() throws {
        let suite = UUID().uuidString
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        d.set("groq", forKey: "mode")
        XCTAssertNil(PhonePreferences(defaults: d).style)
        d.set("email", forKey: "phoneStyle")
        XCTAssertEqual(PhonePreferences(defaults: d).style, .email)
        for engine in ["local", "gemini", "fish", "soniox"] {
            d.set(engine, forKey: "mode")
            XCTAssertNil(PhonePreferences(defaults: d).style)
        }
    }

    func testCzechLayoutAndMarks() {
        let letters = KeyLayout.rows(.letters)
        XCTAssertEqual(letters.count, 3)
        XCTAssertEqual(letters[0].joined(), "qwertzuiop")
        XCTAssertEqual(letters[1].joined(), "asdfghjkl´")
        XCTAssertEqual(letters[2].joined(), "yxcvbnm")
        XCTAssertEqual(KeyLayout.alternatives("r").first, "ř")
        XCTAssertEqual(KeyLayout.alternatives("I").first, "Í")
        XCTAssertEqual(KeyLayout.alternatives("u").prefix(2), ["ú", "ů"])
        XCTAssertEqual(KeyLayout.marked("r", with: .caron), "ř")
        XCTAssertEqual(KeyLayout.marked("U", with: .ring), "Ů")
        XCTAssertEqual(KeyLayout.marked("i", with: .acute), "í")
        for page in [KeyLayout.Page.letters, .numbers, .symbols, .emoji] {
            XCTAssertLessThanOrEqual(KeyLayout.rows(page).flatMap { $0 }.count + 6, 34)
        }
    }

    func testPreferencesStayLocalUntilSelected() throws {
        let name = "dev.hlas.tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(PhonePreferences(defaults: defaults).mode, .local)
        defaults.set("other", forKey: "mode")
        XCTAssertEqual(PhonePreferences(defaults: defaults).mode, .local)
        defaults.set("cs-CZ,en-US,cs", forKey: "preferredSpeech")
        defaults.set("Hlas\nOpenAI\nHlas", forKey: "words")
        let settings = PhonePreferences(defaults: defaults)
        XCTAssertEqual(settings.preferred.codes, ["cs","en"])
        XCTAssertEqual(settings.words, ["Hlas","OpenAI"])
        XCTAssertEqual(PhoneEngine.allCases.filter(\.ownKey).count, 5)
    }

    @MainActor func testTwoHoursInBoundedChunks() async throws {
        guard ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "Hlas Keyboard QA" else { throw XCTSkip() }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let file = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000
            ])
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44100))
            buffer.frameLength = 44100
            for second in 0..<7200 {
                if [0, 1, 3599, 3600, 7199].contains(second) {
                    let audible = second == 0 || second == 3599 || second == 7199
                    for i in 0..<44100 { buffer.floatChannelData![0][i] = audible ? 0.1 * sin(Float(i) * 0.1) : 0 }
                }
                try file.write(from: buffer)
            }
        }
        let (text, duration) = try await AudioFileImporter.transcribe(url, with: EchoTranscriber(),
            language: "cs", prompt: nil, keepAlive: 0, blockSeconds: 50)
        XCTAssertEqual(duration, 7200, accuracy: 1)
        XCTAssertEqual(text.components(separatedBy: "recorded").count, 4)
    }

    @MainActor func testBoundedM4AAndLocalDeletion() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Hlas Test.m4a")
        do {
            let file = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96000
            ])
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44100))
            buffer.frameLength = 44100
            for second in 0..<615 {
                let active = second == 0 || second == 614
                for i in 0..<44100 {
                    buffer.floatChannelData![0][i] = active ? 0.1 * sin(Float(i) * 0.1) : 0
                }
                try file.write(from: buffer)
            }
        }
        let model = AudioNotes(folder: folder)
        XCTAssertEqual(model.notes, [url])
        let source = try AudioFileImporter.Reader(url, blockSeconds: 50)
        var count = 0
        while let block = try source.next(token: CancellationToken()) {
            XCTAssertLessThanOrEqual(block.count, 50 * 16000)
            count += block.count
        }
        XCTAssertGreaterThan(count, 610 * 16000)
        let (text, duration) = try await AudioFileImporter.transcribe(url, with: EchoTranscriber(),
            language: "cs", prompt: nil, keepAlive: 0, blockSeconds: 50)
        XCTAssertGreaterThan(duration, 610)
        XCTAssertEqual(text.components(separatedBy: "recorded").count, 3)
        model.remove(url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}
