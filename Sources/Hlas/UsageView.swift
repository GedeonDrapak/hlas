import SwiftUI
import HlasCore

@MainActor final class UsageModel: ObservableObject {
    static let shared = UsageModel()
    @Published private(set) var buckets: [UsageBucket] = UsageLog.shared.snapshot()

    private init() {
        UsageLog.shared.observe { Task { @MainActor in UsageModel.shared.reload() } }
    }

    func reload() { buckets = UsageLog.shared.snapshot() }
}

/// What cloud transcription and text editing cost, from vendor list prices.
struct UsageCostSection: View {
    @ObservedObject private var model = UsageModel.shared
    @AppStorage("usagePeriodDays") private var days = 1
    @State private var confirmReset = false
    @ObservedObject private var settings = Settings.shared

    var body: some View {
        let start = Date().addingTimeInterval(-Double(days) * 86_400)
        let since = Calendar.current.dateInterval(of: .hour, for: start)?.start ?? start
        let summary = UsageLedger.summary(model.buckets, since: since)
        Section("Estimated cost") {
            Picker("Period", selection: $days) {
                Text("Last 24 hours").tag(1)
                Text("7 days").tag(7)
                Text("30 days").tag(30)
            }
            .pickerStyle(.segmented).labelsHidden()
            Text(Self.money(summary.total))
                .font(DS.text(28, weight: .bold)).foregroundStyle(DS.fg)
                .accessibilityLabel(L("Estimated cost: %@", Self.money(summary.total)))
            if summary.lines.isEmpty {
                Text("No cloud use in this period.").foregroundStyle(DS.fg2)
            }
            ForEach(summary.lines) { line in
                HStack(spacing: 10) {
                    Text(verbatim: line.provider + " · " + (line.audio ? L("transcription") : L("smart text and summaries")))
                        .foregroundStyle(DS.fg)
                    Spacer(minLength: 8)
                    Text(Self.amount(line)).foregroundStyle(DS.fg2).monospacedDigit()
                    Text(line.included ? L("in subscription") : line.priced ? Self.money(line.cost) : L("price unknown"))
                        .foregroundStyle(DS.fg).monospacedDigit()
                        .frame(minWidth: 70, alignment: .trailing)
                }
            }
            Text(L("Estimate from vendor list prices on %@, without VAT. The exact amount is on your provider's bill. Offline Whisper is free. Counting since %@.",
                   UsagePricing.checked.formatted(date: .abbreviated, time: .omitted),
                   (model.buckets.map(\.hour).min() ?? Date()).formatted(date: .abbreviated, time: .omitted)))
                .font(.caption).foregroundStyle(DS.fg2)
            if Self.offersCloud(model.buckets, hasCloud: !settings.hlasCloudKey.isEmpty) {
                let month = UsageLedger.summary(model.buckets, since: Date().addingTimeInterval(-30 * 86_400)).total
                HStack(alignment: .firstTextBaseline) {
                    Text(L("The last 30 days came to about %@. Hlas Cloud costs €35 for a whole year, without VAT.", Self.money(month)))
                        .foregroundStyle(DS.fg).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Get Hlas Cloud") { CloudAccount.shared.buy() }
                }
            }
            Button("Reset estimate…") { confirmReset = true }
                .disabled(model.buckets.isEmpty)
                .confirmationDialog("Reset the cost estimate?", isPresented: $confirmReset) {
                    Button("Reset estimate", role: .destructive) { UsageLog.shared.clear() }
                    Button("Cancel", role: .cancel) {}
                }
        }
        .onAppear { model.reload() }
    }

    /// Only when it would save money: a month with own keys above a twelfth of the yearly price.
    static func offersCloud(_ buckets: [UsageBucket], hasCloud: Bool, now: Date = Date()) -> Bool {
        !hasCloud && UsageLedger.summary(buckets, since: now.addingTimeInterval(-30 * 86_400)).total >= 5
    }

    static func money(_ value: Double) -> String {
        if value > 0 && value < 0.01 { return "< " + 0.01.formatted(.currency(code: "USD")) }
        return value.formatted(.currency(code: "USD").precision(.fractionLength(2)))
    }

    static func amount(_ line: UsageSummary.Line) -> String {
        guard line.audio else { return L("%@ tokens", line.tokens.formatted()) }
        let minutes = Int((line.seconds / 60).rounded())
        if line.seconds < 60 { return L("%@ s", Int(line.seconds.rounded()).formatted()) }
        if minutes < 60 { return L("%@ min", minutes.formatted()) }
        return L("%@ h %@ min", (minutes / 60).formatted(), (minutes % 60).formatted())
    }
}
