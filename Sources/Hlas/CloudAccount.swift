import AppKit
import SwiftUI

/// One Hlas Cloud state for Settings, the welcome tour and the "this needs…" sheet.
@MainActor final class CloudAccount: ObservableObject {
    static let shared = CloudAccount()
    @Published private(set) var status: HlasCloud.Status = .unknown
    @Published private(set) var starting = false
    @Published var message: String?
    private var checkedKey = ""
    private var check = 0

    /// A licence last seen as ended may have been renewed on the web meanwhile.
    func recheckIfEnded() { if isInactive || status == .invalidKey { refresh() } }

    var isTrial: Bool { if case .trial = status { true } else { status == .trialEnded } }
    var isInactive: Bool { if case .inactive = status { true } else { status == .trialEnded } }
    var works: Bool { switch status { case .active, .trial: true; default: false } }

    func refresh() {
        let key = Settings.shared.hlasCloudKey
        guard HlasCloud.normalize(key) != nil else {
            status = key.isEmpty ? .unknown : .invalidKey
            return
        }
        if status == .unknown || checkedKey != key { status = .checking }
        checkedKey = key
        check += 1
        let current = check
        Task {
            let result = await HlasCloud.account(key: key)
            if current == check, key == Settings.shared.hlasCloudKey { status = result }
        }
    }

    /// Starts the free trial. With `use` dictation and meetings switch to Hlas
    /// Cloud too; without it only features that need a text model use it.
    @discardableResult func startTrial(use: Bool) async -> Bool {
        let settings = Settings.shared
        guard !starting, !settings.offlineOnly else { return false }
        starting = true
        message = nil
        defer { starting = false }
        let engine = settings.engine
        switch await HlasCloud.startTrial() {
        case .started(let key):
            // The user may have chosen something else while the server answered.
            guard !settings.offlineOnly, settings.hlasCloudKey.isEmpty, settings.engine == engine else { return false }
            settings.hlasCloudKey = key
            if use { settings.engine = .hlasCloud }
            Log.write("Hlas Cloud trial key stored")
            refresh()
            return true
        case .ended:
            message = "Your free trial was already used on this Mac. You can buy Hlas Cloud or add your own key."
        case .refused(let reason):
            message = reason
        }
        return false
    }

    func buy() {
        let key = Settings.shared.hlasCloudKey
        Task { NSWorkspace.shared.open(await HlasCloud.checkoutURL(key: key)) }
    }
}

/// First in Settings > Transcription while there is no licence: what Hlas
/// Cloud does, a trial and a purchase, all visible without choosing it first.
struct HlasCloudOffer: View {
    @ObservedObject var settings: Settings
    @ObservedObject private var account = CloudAccount.shared
    @State private var hasKey = false
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Everything works right away, with no keys and no downloads")
                .font(DS.text(15, weight: .bold)).foregroundStyle(DS.fg)
            VStack(alignment: .leading, spacing: 7) {
                point("Fast and accurate dictation, up to 3 hours a day")
                point("Live transcript and summaries of meetings")
                point("30 hours of meetings a year with speakers told apart")
            }
            HStack(spacing: 10) {
                Button(account.starting ? "Starting…" : "Try free for 5 days") { Task { await account.startTrial(use: true) } }
                    .buttonStyle(.borderedProminent).tint(DS.brand.opacity(0.9)).disabled(account.starting)
                Button("Get Hlas Cloud - €35 a year") { account.buy() }.buttonStyle(.bordered)
            }.controlSize(.large)
            if let message = account.message {
                Text(L(message)).font(DS.text(12)).foregroundStyle(DS.destructive).fixedSize(horizontal: false, vertical: true)
            }
            Text("The trial needs no card and has 30 minutes a day. The price is without VAT.")
                .font(.system(size: 11)).foregroundStyle(DS.fg2)
            if hasKey {
                SecureField("Licence key", text: $draft, prompt: Text("Paste licence key"))
                    .labelsHidden().textFieldStyle(.plain).padding(8)
                    .background(RoundedRectangle(cornerRadius: DS.radiusSm).fill(DS.surfaceHover))
                    .onChange(of: draft) {
                        guard let key = HlasCloud.normalize(draft) else { return }
                        settings.hlasCloudKey = key
                        settings.engine = .hlasCloud
                    }
            } else {
                Button("I already have a licence key") { hasKey = true }
                    .buttonStyle(.borderless).foregroundStyle(DS.brand).font(.system(size: 12))
            }
        }
        .padding(.vertical, 4)
        .disabled(settings.offlineOnly).opacity(settings.offlineOnly ? 0.6 : 1)
    }

    private func point(_ text: LocalizedStringKey) -> some View {
        Label { Text(text).foregroundStyle(DS.fg) } icon: { Image(systemName: "checkmark").foregroundStyle(DS.brand) }
            .font(DS.text(13))
    }
}
