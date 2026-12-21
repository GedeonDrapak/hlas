#if os(iOS)
import ActivityKit
import AppIntents
import Foundation

struct SessionActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable { let since: Date }
    let id: UUID
}

struct StopSession: LiveActivityIntent {
    static var title: LocalizedStringResource = "Zastavit a uložit"
    static var description = IntentDescription("Zastaví právě zobrazenou nahrávku Hlasu a uloží ji do telefonu.")
    @Parameter(title: "Nahrávka") var id: String
    init() {}
    init(_ value: UUID) { id = value.uuidString }

    @MainActor func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .stopHlasSession, object: id)
        return .result()
    }
}
extension Notification.Name {
    static let stopHlasSession = Notification.Name("dev.hlas.stopSession")
}
#endif
