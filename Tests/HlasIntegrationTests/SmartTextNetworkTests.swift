import Foundation
import Testing
import HlasCore
@testable import Hlas

private final class StubProtocol: URLProtocol {
    nonisolated(unsafe) static var summaryRequest: [String: Any]?
    nonisolated(unsafe) static var translateRequest: [String: Any]?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url!.path
        if path == "/summary" || path == "/translate", let stream = request.httpBodyStream {
            stream.open()
            var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { data.append(buffer, count: n) }
            let sent = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            if path == "/summary" { Self.summaryRequest = sent } else { Self.translateRequest = sent }
        }
        let body = path == "/truncated"
            ? "{\"choices\":[{\"message\":{\"content\":\"partial\"},\"finish_reason\":\"length\"}]}"
            : "{\"choices\":[{\"message\":{\"content\":\"- Zavolat Petrovi.\\n- Poslat nabídku.\\n- Ověřit rozpočet.\"},\"finish_reason\":\"stop\"}]}"
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: path == "/unauthorized" ? 401 : 200,
            httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite("Smart text network contract") struct SmartTextNetworkTests {
    private func run(_ path: String) async throws -> String {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let processor = SmartTextProcessor(endpoint: URL(string: "https://example.invalid/\(path)")!,
            apiKey: "synthetic-test-key", model: "test", provider: "OpenAI")
        return try await processor.process("Zavolat Petrovi poslat nabídku ověřit rozpočet", session: session)
    }
    @Test func completeResult() async throws { #expect(try await run("complete").contains("Petrovi")) }
    /// Hlas Cloud gets the transcript and the user's words, no prompt or model of ours.
    @Test func cloudSummarySendsOnlyTranscriptAndInstructions() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let cloud = SmartTextProcessor(endpoint: URL(string: "https://example.invalid/summary")!,
            apiKey: "synthetic-test-key", model: "hlas-cloud", provider: "Hlas Cloud")
        #expect(try await cloud.summarize("Petr pošle rozpočet.", instructions: " Jen úkoly. ", session: session).contains("Petrovi"))
        #expect(StubProtocol.summaryRequest as? [String: String] == ["transcript": "Petr pošle rozpočet.", "instructions": "Jen úkoly."])
        _ = try await cloud.summarize("Ahoj.", instructions: "  ", session: session)
        #expect(StubProtocol.summaryRequest?["instructions"] as? String == MeetingSummaryRules.defaultInstructions(czech: false))
    }

    /// Hlas Cloud gets a language code, other services our translation prompt.
    @Test func translationNamesTheLanguage() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let url = URL(string: "https://example.invalid/translate")!
        _ = try await SmartTextProcessor(endpoint: url, apiKey: "synthetic-test-key", model: "hlas-cloud", provider: "Hlas Cloud")
            .process("Pošlu to zítra.", translate: "en", session: session)
        #expect(StubProtocol.translateRequest?["translate"] as? String == "en")
        _ = try await SmartTextProcessor(endpoint: url, apiKey: "synthetic-test-key", model: "test", provider: "OpenAI")
            .process("Pošlu to zítra.", style: .chat, translate: "de", session: session)
        let system = ((StubProtocol.translateRequest?["messages"] as? [[String: String]])?.first?["content"]) ?? ""
        #expect(StubProtocol.translateRequest?["translate"] == nil)
        #expect(system.contains("dictated text into German and") && system.contains(WritingContext.chat.instruction))
    }

    @Test func aCutSummarySaysToAskForLess() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let cloud = SmartTextProcessor(endpoint: URL(string: "https://example.invalid/truncated")!,
            apiKey: "synthetic-test-key", model: "hlas-cloud", provider: "Hlas Cloud")
        await #expect(throws: MeetingSummaryRules.Unfinished.self) {
            _ = try await cloud.summarize("Ahoj.", instructions: "Dlouze.", session: session)
        }
    }

    @Test func refusesTruncatedResult() async {
        do { _ = try await run("truncated"); Issue.record("Truncated result accepted") }
        catch { #expect(error is SmartTextError) }
    }
    @Test func exposesAuthenticationFailure() async {
        do { _ = try await run("unauthorized"); Issue.record("401 accepted") }
        catch { #expect(error.localizedDescription.contains("key was rejected")) }
    }
}
