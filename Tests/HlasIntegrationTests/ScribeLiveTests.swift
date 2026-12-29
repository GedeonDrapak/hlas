import Foundation
import HlasCore
import Testing
@testable import Hlas

struct ScribeLiveTests {
    @Test func multilingualRequest() throws {
        let request = ScribeLiveSocket.request(key: "fake-secret", languages: ["cs-CZ", "en", "cs"])
        let url = try #require(request.url)
        let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(url.scheme == "wss" && url.host == "api.elevenlabs.io")
        #expect(!url.absoluteString.contains("fake-secret"))
        #expect(request.value(forHTTPHeaderField: "xi-api-key") == "fake-secret")
        #expect(query.contains(.init(name: "model_id", value: "scribe_v3_live")))
        #expect(query.contains(.init(name: "multilang_mode", value: "true")))
        #expect(query.contains(.init(name: "language_code", value: "cs")))
        #expect(query.filter { $0.name == "secondary_languages" }.map(\.value) == ["en"])
        let auto = ScribeLiveSocket.request(key: "", languages: ["auto"])
        #expect(auto.url?.query?.contains("language_code") == false)
    }

    @Test func partialAndFinalFollowAudioBoundaries() throws {
        var stream = ScribeLiveSocket.Stream()
        func event(_ type: String, _ text: String = "") throws -> [GeminiLive.Event] {
            try stream.events(JSONSerialization.data(withJSONObject: ["message_type":type,"text":text]))
        }
        #expect(try event("session_started") == [.ready])
        #expect(try event("partial_transcript", "Ahoj") == [.interim("Ahoj")])
        stream.frames = 32000
        try stream.mark()
        stream.frames = 80000
        try stream.mark()
        #expect(try event("committed_transcript", "Ahoj team") == [.speechStarted(0),.final("Ahoj team"),.speechEnded(2)])
        #expect(try event("committed_transcript_with_timestamps", "Ahoj team").isEmpty)
        #expect(try event("committed_transcript", "Uvidíme se tomorrow") == [.speechStarted(2),.final("Uvidíme se tomorrow"),.speechEnded(5)])
        #expect(throws: ScribeLiveSocket.Failure.self) { try event("committed_transcript", "duplicate") }
        #expect(throws: LiveSource.Refused.self) { try event("auth_error") }
    }

    @Test func aSilentAnswerLeavesTheStretchOpenAndStallsFail() throws {
        var stream = ScribeLiveSocket.Stream()
        stream.frames = 16000
        try stream.mark()
        #expect(try stream.events(Data(#"{"message_type":"committed_transcript","text":" "}"#.utf8)) == [.speechStarted(0), .speechEnded(1)])
        for _ in 0..<6 { try stream.mark() }
        #expect(throws: ScribeLiveSocket.Failure.self) { try stream.mark() }
        let hour = UsageBucket(hour:Date(),provider:"ElevenLabs",model:ScribeLiveSocket.model,seconds:3600)
        #expect(UsagePricing.cost(hour) == 0.22)
    }
}
