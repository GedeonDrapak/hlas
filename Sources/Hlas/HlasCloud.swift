#if os(macOS)
import AppKit
#endif
import Foundation
import HlasCore
import SwiftUI

/// Hlas Cloud: the paid subscription. Stripe handles billing; our Worker
/// (cloud/ in this repo) checks the license key and forwards audio to Gemini
/// Transcribe 1 (Groq as fallback).
enum HlasCloud {
    /// One place to switch when the API moves to its own domain.
    static let baseURL = URL(string: "https://api.hlas.dev")!
    /// Checkout for the yearly subscription when the server cannot be asked first.
    static var buyURL: URL {
        var parts = URLComponents(url: baseURL.appendingPathComponent("buy"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "l", value: Locale.current.language.languageCode?.identifier ?? "en")]
        return parts.url!
    }

    /// Checkout page for this install. With a trial key the server makes that
    /// key the paid one, so there is nothing to paste after the payment.
    static func checkoutURL(key: String) async -> URL {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/buy"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["l": Locale.current.language.languageCode?.identifier ?? "en"])
        request.timeoutInterval = 10
        struct Reply: Decodable { let url: String }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let reply = try? JSONDecoder().decode(Reply.self, from: data),
              let url = URL(string: reply.url), url.scheme == "https", url.host?.hasSuffix(".stripe.com") == true else { return buyURL }
        return url
    }
    /// Stripe customer portal sign-in, for people without a working key.
    static let portalLoginURL = URL(string: "https://billing.stripe.com/p/login/5kQ8wIdAe58W1YB1zI3Je00")!

    static var transcriptionEndpoint: URL { baseURL.appendingPathComponent("v1/audio/transcriptions") }

    /// Random id of this install: one free trial per install, and the 5-computer limit.
    static var installID: String {
        let defaults = UserDefaults.standard
        if let id = defaults.string(forKey: "hlasInstallID"), id.count >= 16 { return id }
        #if os(iOS)
        let id = "ios-" + UUID().uuidString
        #else
        let id = "mac-" + UUID().uuidString
        #endif
        defaults.set(id, forKey: "hlasInstallID")
        return id
    }

    /// Adds the install id to requests bound for Hlas Cloud (and only those).
    static func tag(_ request: inout URLRequest) {
        guard request.url?.host == baseURL.host else { return }
        request.setValue(installID, forHTTPHeaderField: "X-Hlas-Device")
    }

    enum TrialResult: Equatable { case started(key: String), ended(key: String), refused(String) }

    /// Free 5-day trial for this install. Asking again returns the same key.
    static func startTrial() async -> TrialResult {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/trial"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["device": installID])
        request.timeoutInterval = 15
        struct Reply: Decodable { let key: String; let active: Bool }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse else { return .refused("Could not reach Hlas Cloud. Check your connection.") }
        if http.statusCode == 429 { return .refused("Too many trials from this network today. Try again tomorrow.") }
        guard http.statusCode == 200, let reply = try? JSONDecoder().decode(Reply.self, from: data),
              let key = normalize(reply.key) else { return .refused("Hlas Cloud could not start a trial. Try again later.") }
        return reply.active ? .started(key: key) : .ended(key: key)
    }
    /// One phrase of a running meeting. The server answers with a faster model
    /// than for dictation and counts it apart from dictation and meeting hours.
    static var liveEndpoint: URL { baseURL.appendingPathComponent("v1/meetings/live") }
    static var summaryEndpoint: URL { baseURL.appendingPathComponent("v1/meetings/summary") }
    static var chatEndpoint: URL { baseURL.appendingPathComponent("v1/chat/completions") }

    /// Accepts the key as shown on the welcome page, lower case or with stray spaces.
    static func normalize(_ raw: String) -> String? {
        var body = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.lowercased().hasPrefix("hlas_") { body.removeFirst(5) }
        body = body.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        guard body.count == 25 else { return nil }
        let groups = stride(from: 0, to: 25, by: 5).map { i -> String in
            let start = body.index(body.startIndex, offsetBy: i)
            return String(body[start..<body.index(start, offsetBy: 5)])
        }
        return "hlas_" + groups.joined(separator: "-")
    }

    struct Account: Decodable {
        let email: String?
        let active: Bool
        let period_end: Double?
        let trial: Bool?
        /// Meetings and imported files. Dictation has no yearly counter.
        let meeting_seconds_left: Double?

        var renews: Date? { period_end.map { Date(timeIntervalSince1970: $0) } }
    }

    enum Status: Equatable {
        case unknown, checking, active(email: String?, renews: Date?, remaining: Double?), trial(ends: Date?), inactive(email: String?), trialEnded, invalidKey, unreachable
    }

    static func account(key: String) async -> Status {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/account"))
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 15
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse else { return .unreachable }
        if http.statusCode == 401 { return .invalidKey }
        guard http.statusCode == 200, let account = try? JSONDecoder().decode(Account.self, from: data) else { return .unreachable }
        if account.trial == true { return account.active ? .trial(ends: account.renews) : .trialEnded }
        return account.active ? .active(email: account.email, renews: account.renews, remaining: account.meeting_seconds_left) : .inactive(email: account.email)
    }

    /// A one-time Stripe customer portal link for this key, or the portal sign-in page.
    static func portalURL(key: String) async -> URL {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/portal"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 15
        struct Reply: Decodable { let url: String }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let reply = try? JSONDecoder().decode(Reply.self, from: data),
              let url = URL(string: reply.url) else { return portalLoginURL }
        return url
    }

    enum MeetingError: LocalizedError {
        case unavailable, hoursUsed
        var errorDescription: String? {
            switch self {
            case .unavailable: return "Hlas Cloud could not transcribe this meeting. Try again later."
            case .hoursUsed: return "Your Hlas Cloud meeting hours are used up. Add hours in Settings > Transcription or choose Local."
            }
        }
    }

    /// Below Cloudflare's 100 MB request limit. A meeting is about 22 MB an hour.
    static let maxMeetingBytes = 95 * 1024 * 1024

    struct MeetingReply: Decodable {
        struct Turn: Decodable { let speaker: Int; let start: Double; let text: String }
        struct Failure: Decodable { let code: String }
        let text: String?
        let duration: Double?
        let turns: [Turn]?
        let error: Failure?
    }

    /// The whole recording in one upload, transcribed with speakers by
    /// ElevenLabs Scribe. `.unavailable` means the caller may use the block path.
    static func meeting(_ file: URL, key: String, seconds: Double, language: String?, terms: [String]) async throws -> MeetingReply {
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let types = ["m4a": "audio/mp4", "mp4": "audio/mp4", "aac": "audio/aac", "mp3": "audio/mpeg", "wav": "audio/wav", "flac": "audio/flac", "aiff": "audio/aiff"]
        guard size > 0, size <= maxMeetingBytes, let type = types[file.pathExtension.lowercased()] else { throw MeetingError.unavailable }
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/meetings"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue(type, forHTTPHeaderField: "Content-Type")
        tag(&request)
        var options: [String: Any] = ["seconds": seconds.rounded(.up), "terms": Array(terms.prefix(100))]
        if let language { options["language"] = language }
        let json = String(decoding: try JSONSerialization.data(withJSONObject: options), as: UTF8.self)
        request.setValue(json.addingPercentEncoding(withAllowedCharacters: .alphanumerics), forHTTPHeaderField: "X-Hlas-Options")
        // The server sends a space every 5 s while it works, so this is a
        // limit on silence, not on the length of the meeting.
        request.timeoutInterval = 120
        let data: Data, response: URLResponse
        do { (data, response) = try await URLSession.shared.upload(for: request, fromFile: file) }
        catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw TranscriptionNetworkError.from(error, provider: "Hlas Cloud")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        let reply = try? JSONDecoder().decode(MeetingReply.self, from: data)
        switch (status, reply?.error?.code) {
        case (200, nil): if let reply, reply.text != nil { return reply }; throw MeetingError.unavailable
        case (_, "meeting_limit"): throw MeetingError.hoursUsed
        case (200, _), (404, _), (413, _), (415, _), (500..., _): throw MeetingError.unavailable
        default: throw TranscriptionNetworkError.http(statusCode: status, provider: "Hlas Cloud")
        }
    }

    /// Stripe checkout for more meeting hours, on the subscription's own customer.
    static func packURL(key: String) async -> URL? {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/meetings/pack"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 15
        struct Reply: Decodable { let url: String }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let reply = try? JSONDecoder().decode(Reply.self, from: data),
              let url = URL(string: reply.url), url.scheme == "https", url.host?.hasSuffix("stripe.com") == true else { return nil }
        return url
    }

    /// Last 5 characters of a licence key, enough to tell two keys apart.
    static func hint(_ key: String) -> String {
        "..." + String(key.filter { $0.isLetter || $0.isNumber }.suffix(5))
    }

    /// What to ask before a link stores `key` and switches to Hlas Cloud, or
    /// nil when it changes nothing. Mirrors `activation_question` in the
    /// Windows/Linux core.
    static func activationQuestion(key: String, stored: String, cloudSelected: Bool) -> (title: String, detail: String)? {
        let current = stored.trimmingCharacters(in: .whitespaces)
        if !current.isEmpty, normalize(current) == key {
            return cloudSelected ? nil : ("Switch dictation to Hlas Cloud (licence \(hint(key)))?",
                "Your audio will be sent to Hlas Cloud for transcription instead of your current engine.")
        }
        if !current.isEmpty {
            return ("Replace your Hlas Cloud licence \(hint(current)) with \(hint(key))?",
                    "Hlas Cloud will then be used for dictation. Only continue if you just bought or received this licence.")
        }
        return ("Activate Hlas Cloud with licence \(hint(key))?",
                "Dictation will then be sent to Hlas Cloud instead of your current engine. Only continue if you just bought or received this licence.")
    }

    /// Handles hlas://activate?key=... from the post-checkout page. Any web
    /// page can open that link and the browser's "Open Hlas?" prompt is easy
    /// to click through, so nothing changes until the user confirms here.
#if os(macOS)
    @MainActor static func reportFirstPaste() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "sharedFirstPaste"), !Settings.shared.offlineOnly else { return }
        defaults.set(true, forKey: "sharedFirstPaste")
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/event"))
        request.httpMethod = "POST"
        request.httpBody = Data(#"{"e":"first-paste-mac"}"#.utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let session = URLSession(configuration: .ephemeral)
        session.dataTask(with: request) { _, _, _ in session.finishTasksAndInvalidate() }.resume()
    }
    @MainActor static func handle(_ url: URL) -> Bool {
        guard url.scheme == "hlas", url.host == "activate",
              let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "key" })?.value,
              let key = normalize(raw) else { return false }
        let settings = Settings.shared
        guard !settings.offlineOnly else { return false }
        if let question = activationQuestion(key: key, stored: settings.hlasCloudKey,
                                             cloudSelected: settings.engine == .hlasCloud) {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = question.title
            alert.informativeText = question.detail
            alert.addButton(withTitle: L("Use Hlas Cloud"))
            alert.addButton(withTitle: L("Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else {
                Log.write("Hlas Cloud activation link declined")
                return false
            }
        }
        settings.hlasCloudKey = key
        if !settings.offlineOnly { settings.engine = .hlasCloud }
        Log.write("Hlas Cloud activated from link")
        return true
    }
    #endif
}

#if os(macOS)
/// Settings > Engine when Hlas Cloud is selected: license key, status, buy/manage.
struct HlasCloudControls: View {
    @ObservedObject var settings: Settings
    var compact = false
    var ready: Binding<Bool> = .constant(false)
    @State private var draft = ""
    @State private var status: HlasCloud.Status = .unknown
    @State private var trialMessage: String?
    @State private var startingTrial = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SecureField("Licence key", text: $draft, prompt: Text("Already subscribed? Paste licence key"))
                .labelsHidden()
                .textFieldStyle(.plain)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: DS.radiusSm).fill(DS.surfaceHover))
                .onSubmit(save)
                .onChange(of: draft) { if draft.isEmpty || HlasCloud.normalize(draft) != nil { save() } }
            if !compact || !settings.hlasCloudKey.isEmpty { statusLine }
            if let trialMessage {
                Text(L(trialMessage)).font(DS.text(11)).foregroundStyle(DS.destructive)
            }
            HStack(spacing: 12) {
                if settings.hlasCloudKey.isEmpty {
                    Button(startingTrial ? "Starting…" : "Try free for 5 days") { startTrial() }
                        .buttonStyle(.borderedProminent).tint(DS.brand.opacity(0.9))
                        .disabled(startingTrial)
                    Button("Get Hlas Cloud - €35 a year") { buy() }
                        .buttonStyle(.borderless).foregroundStyle(DS.fg2)
                } else if status == .invalidKey || isInactive || isTrial {
                    Button("Get Hlas Cloud - €35 a year") { buy() }
                        .buttonStyle(.borderedProminent).tint(DS.brand.opacity(0.9))
                }
                if !settings.hlasCloudKey.isEmpty && !isTrial {
                    Button("Manage subscription") {
                        let key = settings.hlasCloudKey
                        Task { NSWorkspace.shared.open(await HlasCloud.portalURL(key: key)) }
                    }
                    .buttonStyle(.borderless).foregroundStyle(DS.fg2)
                }
            }
            Text("5 days without a card, 30 min/day. Then €35/year + VAT: dictation up to 3 h/day and 30 h of meetings a year. Audio goes via Hlas Cloud to Google or Groq, meetings to ElevenLabs. Smart text uses Groq.")
                .font(.system(size: 10)).foregroundStyle(DS.fg3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear {
            draft = settings.hlasCloudKey
            refresh()
        }
        // Back from the checkout in the browser: the trial key may be paid now.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if isTrial || isInactive { refresh() }
        }
        .onChange(of: status) {
            switch status {
            case .active, .trial: ready.wrappedValue = true
            default: ready.wrappedValue = false
            }
        }
        .onChange(of: settings.hlasCloudKey) {
            if draft != settings.hlasCloudKey { draft = settings.hlasCloudKey }
            refresh()
        }
    }

    private func buy() {
        let key = settings.hlasCloudKey
        Task { NSWorkspace.shared.open(await HlasCloud.checkoutURL(key: key)) }
    }

    private var isInactive: Bool {
        if case .inactive = status { return true }
        return status == .trialEnded
    }

    private var isTrial: Bool {
        if case .trial = status { return true }
        return status == .trialEnded
    }

    private func startTrial() {
        startingTrial = true
        trialMessage = nil
        Task {
            let result = await HlasCloud.startTrial()
            startingTrial = false
            switch result {
            case .ended:
                trialMessage = "Trial ended. Choose Local for free or subscribe."
            case .started(let key):
                guard !settings.offlineOnly, settings.engine == .hlasCloud, settings.hlasCloudKey.isEmpty else { return }
                settings.hlasCloudKey = key
                settings.engine = .hlasCloud
                Log.write("Hlas Cloud trial key stored")
            case .refused(let message):
                trialMessage = message
            }
        }
    }

    @ViewBuilder private var statusLine: some View {
        switch status {
        case .unknown:
            Text(settings.hlasCloudKey.isEmpty
                 ? "Start a free trial, or paste the key from the page you saw after paying."
                 : " ")
                .font(DS.text(11)).foregroundStyle(DS.fg2)
        case .checking:
            Text("Checking license…").font(DS.text(11)).foregroundStyle(DS.fg3)
        case .active(let email, let renews, let remaining):
            Label {
                Text(["Active", remaining.map { L("%@ h of meetings left", String(format: "%.0f", ($0 / 3600).rounded(.down))) }, email, renews.map { "renews \($0.formatted(date: .abbreviated, time: .omitted))" }]
                    .compactMap { $0 }.joined(separator: " · "))
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(DS.brand)
            }
            .font(DS.text(11)).foregroundStyle(DS.fg2)
            if remaining != nil {
                Button("Add 25 hours of meetings - €10") {
                    let key = settings.hlasCloudKey
                    trialMessage = nil
                    Task {
                        if let url = await HlasCloud.packURL(key: key) { NSWorkspace.shared.open(url) }
                        else { trialMessage = L("Meeting hours cannot be bought right now. Try again later.") }
                    }
                }
                .buttonStyle(.borderless).font(DS.text(11)).foregroundStyle(DS.fg2)
            }
        case .trial(let ends):
            Label {
                Text("Free trial" + (ends.map { " until \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "") + " · 30 min a day")
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(DS.brand)
            }
            .font(DS.text(11)).foregroundStyle(DS.fg2)
        case .trialEnded:
            Text("Your free trial has ended. Get Hlas Cloud to keep dictating, or switch back to Local.")
                .font(DS.text(11)).foregroundStyle(DS.destructive)
        case .inactive(let email):
            Text("Subscription not active\(email.map { " for \($0)" } ?? ""). Renew to keep dictating with Hlas Cloud.")
                .font(DS.text(11)).foregroundStyle(DS.destructive)
        case .invalidKey:
            Text("This license key is not recognised.").font(DS.text(11)).foregroundStyle(DS.destructive)
        case .unreachable:
            Text("Could not reach Hlas Cloud to check the license.").font(DS.text(11)).foregroundStyle(DS.fg3)
        }
    }

    private func save() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty || HlasCloud.normalize(trimmed) != nil else { return }
        let normalized = HlasCloud.normalize(trimmed) ?? ""
        if normalized != settings.hlasCloudKey { settings.hlasCloudKey = normalized }
    }

    private func refresh() {
        let key = settings.hlasCloudKey
        guard HlasCloud.normalize(key) != nil else {
            status = key.isEmpty ? .unknown : .invalidKey
            return
        }
        status = .checking
        Task {
            let result = await HlasCloud.account(key: key)
            if key == settings.hlasCloudKey { status = result }
        }
    }
}
#endif
