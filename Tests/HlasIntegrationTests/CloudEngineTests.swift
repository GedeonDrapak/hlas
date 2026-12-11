import Foundation
import Testing
import HlasCore
@testable import Hlas

/// Hits the real Soniox, Fish Audio and Gemini APIs. Invalid-key checks need only the network;
/// transcription runs per engine when SONIOX_API_KEY / FISH_API_KEY / GEMINI_API_KEY is set.
/// HLAS_LIVE_LARGE=1 adds the Gemini runs that upload 14-15 MB recordings.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HLAS_LIVE_TESTS"] == "1"))
struct CloudEngineTests {
    private static let env = ProcessInfo.processInfo.environment

    private func jfk() throws -> [Float] {
        let path = Self.env["HLAS_TEST_AUDIO"] ?? URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("whisper.cpp/samples/jfk.wav").path
        return try AudioFileImporter.read(URL(fileURLWithPath: path), token: CancellationToken())
    }

    /// "Petrovi" is in the recording; 48 kHz, resampled by the importer.
    private func czech() throws -> [Float] {
        let path = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("windows/tests/fixtures/czech-48k.wav").path
        return try AudioFileImporter.read(URL(fileURLWithPath: path), token: CancellationToken())
    }

    @Test func rejectsInvalidKeys() async throws {
        let samples = try jfk()
        let engines: [(String, Transcriber)] = [
            ("Soniox", SonioxTranscriber(apiKey: "hlas-invalid-key")),
            ("Fish Audio", FishAudioTranscriber(apiKey: "hlas-invalid-key")),
            ("Gemini", GeminiTranscriber(apiKey: "hlas-invalid-key")),
            // The Files API upload is the first request for long recordings.
            ("Gemini", GeminiTranscriber(apiKey: "hlas-invalid-key", inlineLimit: 0))
        ]
        for (name, engine) in engines {
            do {
                _ = try await engine.transcribe(samples: samples, language: "en", prompt: nil, keepAlive: 0)
                Issue.record("\(name) accepted an invalid key")
            } catch {
                print("CLOUD_INVALID_KEY \(name) | \(error.localizedDescription)")
                #expect(error.localizedDescription == "Your \(name) API key was rejected. Check it in Settings.")
            }
        }
    }

    @Test(.enabled(if: env["SONIOX_API_KEY"] != nil))
    func sonioxTranscribes() async throws {
        let engine = SonioxTranscriber(apiKey: Self.env["SONIOX_API_KEY"]!)
        let text = try await engine.transcribe(samples: try jfk(), language: "en", prompt: "Kennedy", keepAlive: 0)
        print("SONIOX_FIXTURE | \(text)")
        #expect(text.localizedCaseInsensitiveContains("country"))
    }

    @Test(.enabled(if: env["FISH_API_KEY"] != nil))
    func fishAudioTranscribes() async throws {
        let engine = FishAudioTranscriber(apiKey: Self.env["FISH_API_KEY"]!)
        let text = try await engine.transcribe(samples: try jfk(), language: "en", prompt: nil, keepAlive: 0)
        print("FISH_FIXTURE | \(text)")
        #expect(text.localizedCaseInsensitiveContains("country"))
        #expect(!text.contains("<|speaker"))
    }

    @Test(.enabled(if: env["GEMINI_API_KEY"] != nil))
    func geminiTranscribes() async throws {
        let engine = GeminiTranscriber(apiKey: Self.env["GEMINI_API_KEY"]!)
        let text = try await engine.transcribe(samples: try jfk(), language: "en", prompt: "Kennedy", keepAlive: 0)
        print("GEMINI_FIXTURE | \(text)")
        #expect(text.localizedCaseInsensitiveContains("country"))
    }

    @Test(.enabled(if: env["GEMINI_API_KEY"] != nil))
    func geminiTranscribesCzechWithVocabulary() async throws {
        let engine = GeminiTranscriber(apiKey: Self.env["GEMINI_API_KEY"]!)
        let text = try await engine.transcribe(samples: try czech(), language: "cs", prompt: "Petrovi, Edenmakers", keepAlive: 0)
        print("GEMINI_CZECH | \(text)")
        #expect(text.contains("Petrovi"))
    }

    @Test(.enabled(if: env["GEMINI_API_KEY"] != nil))
    func geminiTranscribesThroughFilesAPI() async throws {
        let engine = GeminiTranscriber(apiKey: Self.env["GEMINI_API_KEY"]!, inlineLimit: 0)
        let text = try await engine.transcribe(samples: try jfk(), language: nil, prompt: nil, keepAlive: 0)
        print("GEMINI_UPLOAD | \(text)")
        #expect(text.localizedCaseInsensitiveContains("country"))
    }

    @Test(.enabled(if: env["GEMINI_API_KEY"] != nil))
    func geminiSilenceIsEmpty() async throws {
        let engine = GeminiTranscriber(apiKey: Self.env["GEMINI_API_KEY"]!)
        let text = try await engine.transcribe(samples: [Float](repeating: 0, count: 16_000 * 3), language: "cs", prompt: nil, keepAlive: 0)
        print("GEMINI_SILENCE | \(text)")
        #expect(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    /// Both sides of the 14 MB inline limit, padded with silence: 7 min 15 s inline, 8 min uploaded.
    @Test(.enabled(if: env["GEMINI_API_KEY"] != nil && env["HLAS_LIVE_LARGE"] == "1"),
          arguments: [435, 480])
    func geminiTranscribesLongRecordings(seconds: Int) async throws {
        let engine = GeminiTranscriber(apiKey: Self.env["GEMINI_API_KEY"]!)
        var samples = try czech()
        samples += [Float](repeating: 0, count: seconds * 16_000 - samples.count)
        let bytes = WAVEncoder.encode(samples: samples).count
        let start = ContinuousClock.now
        let text = try await engine.transcribe(samples: samples, language: "cs", prompt: "Petrovi", keepAlive: 0)
        print("GEMINI_LONG \(seconds)s \(bytes) bytes inline=\(GeminiTranscription.sendsInline(wavBytes: bytes)) in \(ContinuousClock.now - start) | \(text)")
        #expect(text.contains("Petrovi"))
        // The upload is deleted by a detached task; give it time before the test process exits.
        try await Task.sleep(for: .seconds(3))
    }
}
