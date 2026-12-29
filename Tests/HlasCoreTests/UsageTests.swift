import Foundation
import Testing
@testable import HlasCore

@Suite("Cost estimate")
struct UsageTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    private let noon = Date(timeIntervalSince1970: 1_798_372_800) // 2026-12-27 12:00 UTC

    @Test func audioIsPricedPerHour() {
        var buckets: [UsageBucket] = []
        UsageLedger.add(&buckets, at: noon, provider: "OpenAI", model: "gpt-transcribe",
                        seconds: 3600, inputTokens: 0, outputTokens: 0, calendar: calendar)
        let summary = UsageLedger.summary(buckets, since: noon.addingTimeInterval(-86_400))
        #expect(abs(summary.total - 0.27) < 0.0001)
        #expect(summary.lines.first?.audio == true)
    }

    @Test func groqBillsTenSecondsAtLeast() {
        var buckets: [UsageBucket] = []
        for _ in 0..<6 {
            UsageLedger.add(&buckets, at: noon, provider: "Groq", model: "whisper-large-v3-turbo",
                            seconds: 3, inputTokens: 0, outputTokens: 0, calendar: calendar)
        }
        #expect(buckets.count == 1)
        #expect(buckets[0].requests == 6)
        #expect(buckets[0].seconds == 60)
    }

    @Test func tokensArePricedPerMillion() {
        var buckets: [UsageBucket] = []
        UsageLedger.add(&buckets, at: noon, provider: "OpenAI", model: "gpt-4.1-mini",
                        seconds: 0, inputTokens: 1_000_000, outputTokens: 1_000_000, calendar: calendar)
        let line = UsageLedger.summary(buckets, since: .distantPast).lines[0]
        #expect(abs(line.cost - 2.0) < 0.0001)
        #expect(line.audio == false)
        #expect(line.tokens == 2_000_000)
    }

    @Test func vocabularyMakesScribeDearer() {
        for (model, price) in [("scribe_v3", 0.20), ("scribe_v3+keyterms", 0.25)] {
            var buckets: [UsageBucket] = []
            UsageLedger.add(&buckets, at: noon, provider: "ElevenLabs", model: model,
                            seconds: 3600, inputTokens: 0, outputTokens: 0, calendar: calendar)
            #expect(abs(UsageLedger.summary(buckets, since: .distantPast).total - price) < 0.0001)
        }
    }

    @Test func subscriptionAndUnknownModels() {
        var buckets: [UsageBucket] = []
        UsageLedger.add(&buckets, at: noon, provider: "Hlas Cloud", model: "hlas-cloud",
                        seconds: 600, inputTokens: 0, outputTokens: 0, calendar: calendar)
        UsageLedger.add(&buckets, at: noon, provider: "Other", model: "new-model",
                        seconds: 0, inputTokens: 500, outputTokens: 500, calendar: calendar)
        let lines = UsageLedger.summary(buckets, since: .distantPast).lines
        #expect(lines.first { $0.provider == "Hlas Cloud" }?.included == true)
        #expect(lines.first { $0.provider == "Other" }?.priced == false)
        #expect(UsageLedger.summary(buckets, since: .distantPast).total == 0)
    }

    @Test func periodLeavesOutOlderHours() {
        var buckets: [UsageBucket] = []
        UsageLedger.add(&buckets, at: noon.addingTimeInterval(-3 * 86_400), provider: "OpenAI", model: "gpt-transcribe",
                        seconds: 3600, inputTokens: 0, outputTokens: 0, calendar: calendar)
        UsageLedger.add(&buckets, at: noon.addingTimeInterval(-1800), provider: "OpenAI", model: "gpt-transcribe",
                        seconds: 3600, inputTokens: 0, outputTokens: 0, calendar: calendar)
        #expect(buckets.count == 2)
        #expect(abs(UsageLedger.summary(buckets, since: noon.addingTimeInterval(-86_400)).total - 0.27) < 0.0001)
        #expect(abs(UsageLedger.summary(buckets, since: noon.addingTimeInterval(-7 * 86_400)).total - 0.54) < 0.0001)
    }

    @Test func logKeepsNothingWithoutFileAndPersists() throws {
        let log = UsageLog()
        log.record(provider: "OpenAI", model: "gpt-transcribe", seconds: 60)
        #expect(log.snapshot().isEmpty)

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("usage-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        log.open(file)
        log.record(provider: "OpenAI", model: "gpt-transcribe", seconds: 60)
        #expect(log.snapshot().count == 1)
        for _ in 0..<50 where !FileManager.default.fileExists(atPath: file.path) { Thread.sleep(forTimeInterval: 0.02) }
        let again = UsageLog()
        again.open(file)
        #expect(again.snapshot().count == 1)
    }
}
