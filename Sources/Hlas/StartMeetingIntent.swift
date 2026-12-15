import AppIntents

// Shared with WidgetKit. The recording intent is handled in the host app.
// A public URL must never be enough to turn on a microphone.
struct StartMeetingIntent: AudioRecordingIntent {
    static let title: LocalizedStringResource = "Start Meeting"
    static var openAppWhenRun: Bool { true }
    static var isDiscoverable: Bool { false }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

    @MainActor func perform() async throws -> some IntentResult {
        #if !HLAS_WIDGET
        let meetings = MacMeetings.shared
        if meetings.busy { meetings.show() }
        else { await meetings.quickStart(system: meetings.includeSystem) }
        #endif
        return .result()
    }
}
