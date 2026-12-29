import Foundation

/// Cloud use in one hour for one provider and model. Amounts only, never text.
public struct UsageBucket: Codable, Equatable, Sendable {
    public var hour: Date
    public var provider: String
    public var model: String
    public var requests: Int
    /// Audio seconds as the provider bills them.
    public var seconds: Double
    public var inputTokens: Int
    public var outputTokens: Int

    public init(hour: Date, provider: String, model: String, requests: Int = 0, seconds: Double = 0,
                inputTokens: Int = 0, outputTokens: Int = 0) {
        self.hour = hour
        self.provider = provider
        self.model = model
        self.requests = requests
        self.seconds = seconds
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
    }
}

/// Vendor list prices in US dollars without VAT. Update `checked` with them.
public enum UsagePricing {
    public static let checked = DateComponents(calendar: Calendar(identifier: .gregorian),
                                               timeZone: TimeZone(identifier: "UTC"), year: 2026, month: 12, day: 29).date!
    static let audioPerHour: [String: Double] = [
        "whisper-large-v3-turbo": 0.04,
        "gpt-transcribe": 0.27,
        "stt-async-v5": 0.10,
        "transcribe-1-pro": 0.36,
        // Measured on Czech; Google's own estimate is $0.19.
        "gemini-transcribe-1": 0.245,
        // Estimated for Czech; Google's own estimate is $0.38.
        "gemini-transcribe-live-1": 0.49,
        "scribe_v3": 0.20,
        "scribe_v3_live": 0.22,
        // With the user's vocabulary (keyterms).
        "scribe_v3+keyterms": 0.25,
    ]
    /// Groq bills every request as at least 10 seconds.
    static let minimumSeconds: [String: Double] = ["whisper-large-v3-turbo": 10]
    static let perMillionTokens: [String: (input: Double, output: Double)] = [
        "gpt-4.1-mini": (0.40, 1.60),
        "openai/gpt-oss-120b": (0.33, 0.71),
    ]
    /// Paid by the Hlas Cloud subscription, not per use.
    public static let subscription: Set<String> = ["hlas-cloud"]

    public static func billedSeconds(_ seconds: Double, model: String) -> Double {
        max(seconds, minimumSeconds[model] ?? 0)
    }

    /// Nil when the price of this model is unknown.
    public static func cost(_ bucket: UsageBucket) -> Double? {
        if subscription.contains(bucket.model) { return 0 }
        if let hourly = audioPerHour[bucket.model] { return bucket.seconds / 3600 * hourly }
        if let tokens = perMillionTokens[bucket.model] {
            return (Double(bucket.inputTokens) * tokens.input + Double(bucket.outputTokens) * tokens.output) / 1_000_000
        }
        return nil
    }
}

public struct UsageSummary: Equatable, Sendable {
    public struct Line: Equatable, Sendable, Identifiable {
        public var provider: String
        public var audio: Bool
        public var seconds: Double
        public var tokens: Int
        public var cost: Double
        public var included: Bool
        public var priced: Bool
        public var id: String { provider + (audio ? "|audio" : "|text") }
    }
    public var lines: [Line]
    public var total: Double { lines.reduce(0) { $0 + $1.cost } }
}

public enum UsageLedger {
    public static func add(_ buckets: inout [UsageBucket], at date: Date, provider: String, model: String,
                           seconds: Double, inputTokens: Int, outputTokens: Int, calendar: Calendar = .current) {
        let hour = calendar.dateInterval(of: .hour, for: date)?.start ?? date
        let billed = seconds > 0 ? UsagePricing.billedSeconds(seconds, model: model) : 0
        if let i = buckets.lastIndex(where: { $0.hour == hour && $0.provider == provider && $0.model == model }) {
            buckets[i].requests += 1
            buckets[i].seconds += billed
            buckets[i].inputTokens += inputTokens
            buckets[i].outputTokens += outputTokens
        } else {
            buckets.append(UsageBucket(hour: hour, provider: provider, model: model, requests: 1, seconds: billed,
                                       inputTokens: inputTokens, outputTokens: outputTokens))
        }
    }

    /// Hours that started before `since` are left out.
    public static func summary(_ buckets: [UsageBucket], since: Date) -> UsageSummary {
        var lines: [String: UsageSummary.Line] = [:]
        var order: [String] = []
        for bucket in buckets where bucket.hour >= since {
            let audio = bucket.seconds > 0 || UsagePricing.audioPerHour[bucket.model] != nil
            let price = UsagePricing.cost(bucket)
            var line = UsageSummary.Line(provider: bucket.provider, audio: audio, seconds: 0, tokens: 0, cost: 0,
                                         included: UsagePricing.subscription.contains(bucket.model), priced: true)
            if let existing = lines[line.id] { line = existing } else { order.append(line.id) }
            line.seconds += bucket.seconds
            line.tokens += bucket.inputTokens + bucket.outputTokens
            line.cost += price ?? 0
            line.priced = line.priced && price != nil
            lines[line.id] = line
        }
        return UsageSummary(lines: order.compactMap { lines[$0] }.sorted { $0.cost > $1.cost })
    }
}

/// Counts cloud use for the cost estimate. Does nothing until `open` gives it a file.
public final class UsageLog: @unchecked Sendable {
    public static let shared = UsageLog()
    public static let keepDays = 120.0

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "hlas.usage")
    private var file: URL?
    private var buckets: [UsageBucket] = []
    private var observers: [@Sendable () -> Void] = []

    public init() {}

    public func open(_ url: URL) {
        let loaded = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([UsageBucket].self, from: $0) } ?? []
        lock.lock()
        file = url
        buckets = loaded
        lock.unlock()
    }

    public func observe(_ change: @escaping @Sendable () -> Void) {
        lock.lock(); observers.append(change); lock.unlock()
    }

    public func record(provider: String, model: String, seconds: Double = 0,
                       inputTokens: Int = 0, outputTokens: Int = 0, at date: Date = Date()) {
        lock.lock()
        guard let file else { lock.unlock(); return }
        UsageLedger.add(&buckets, at: date, provider: provider, model: model,
                        seconds: seconds, inputTokens: inputTokens, outputTokens: outputTokens)
        let cutoff = date.addingTimeInterval(-Self.keepDays * 86_400)
        buckets.removeAll { $0.hour < cutoff }
        // Queued under the lock, so an older copy never overwrites a newer one.
        save(buckets, to: file)
        let notify = observers
        lock.unlock()
        notify.forEach { $0() }
    }

    public func snapshot() -> [UsageBucket] {
        lock.lock(); defer { lock.unlock() }
        return buckets
    }

    public func clear() {
        lock.lock()
        buckets = []
        if let file { save([], to: file) }
        let notify = observers
        lock.unlock()
        notify.forEach { $0() }
    }

    private func save(_ buckets: [UsageBucket], to file: URL) {
        queue.async {
            guard let data = try? JSONEncoder().encode(buckets) else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? data.write(to: file, options: .atomic)) != nil {
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            }
        }
    }
}
