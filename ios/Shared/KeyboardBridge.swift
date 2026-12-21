import Foundation

/// Only user-requested voice results cross this boundary. Neither keyboard
/// input, audio, nor provider credentials belong in the shared container.
struct VoiceStatus: Codable, Equatable {
    enum Phase: String, Codable { case ready, listening, transcribing, result, failed }
    let session: UUID
    let request: UUID?
    let phase: Phase
    let engine: String
    let until: Date
    let heartbeat: Date
    var started: Date?
    var text: String?
    var message: String?

    func current(at now: Date) -> Bool {
        guard until > now, heartbeat.timeIntervalSince(now) <= 1 else { return false }
        return now.timeIntervalSince(heartbeat) < 6
    }

    func accepts(_ command: VoiceCommand, at now: Date) -> Bool {
        guard current(at: now), session == command.session, command.created <= now.addingTimeInterval(1),
              now.timeIntervalSince(command.created) < 3 else { return false }
        if command.action == .language { return phase == .ready && command.request == nil }
        if command.action == .close { return true }
        if command.action == .start { return phase == .ready && command.request != nil }
        guard let request, command.request == request else { return false }
        switch command.action {
        case .stop, .pause: return phase == .listening
        case .cancel: return phase == .listening || phase == .transcribing || phase == .failed
        case .retry: return phase == .failed
        case .consume: return phase == .result
        default: return false
        }
    }
}

struct VoiceCommand: Codable, Equatable {
    enum Action: String, Codable { case start, stop, pause, cancel, retry, consume, close, language }
    let action: Action
    let session: UUID
    let request: UUID?
    let created: Date
}

struct KeyboardBridge {
    static let group = "group.dev.hlas.HlasPhone"
    static var shared: KeyboardBridge? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
            .map { KeyboardBridge(directory: $0) }
    }
    let directory: URL
    private var statusFile: URL { directory.appendingPathComponent("dictation-state.json") }
    private var commandFile: URL { directory.appendingPathComponent("dictation-control.json") }
    private var presenceFile: URL { directory.appendingPathComponent("dictation-presence.json") }

    private struct Presence: Codable {
        let request: UUID
        let date: Date
    }

    /// The extension may be killed without viewWillDisappear. Never let a
    /// missing keyboard silently finish and submit an abandoned recording.
    func markPresent(_ request: UUID, at date: Date = Date()) {
        try? write(Presence(request: request, date: date), to: presenceFile)
    }

    func present(_ request: UUID, at now: Date = Date()) -> Bool {
        guard let data = try? Data(contentsOf: presenceFile),
            let value = try? JSONDecoder().decode(Presence.self, from: data),
            value.request == request else { return false }
        return (-1..<4).contains(now.timeIntervalSince(value.date))
    }

    private func write<T: Encodable>(_ value: T, to file: URL) throws {
        let data = try JSONEncoder().encode(value)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        var file = file
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try? file.setResourceValues(flags)
    }

    func publish(_ state: VoiceStatus) throws {
        try write(state, to: statusFile)
    }

    func read(at time: Date = Date()) -> VoiceStatus? {
        guard let data = try? Data(contentsOf: statusFile),
              let state = try? JSONDecoder().decode(VoiceStatus.self, from: data),
              state.current(at: time) else { return nil }
        return state
    }

    func send(_ command: VoiceCommand) throws {
        try write(command, to: commandFile)
    }

    /// The app is the only reader. Atomically claim the command so a rapid
    /// second tap cannot be removed while we're decoding the first one.
    func takeCommand() -> VoiceCommand? {
        let claimed = directory.appendingPathComponent("dictation-inflight.json")
        guard rename(commandFile.path, claimed.path) == 0 else { return nil }
        defer { try? FileManager.default.removeItem(at: claimed) }
        guard let data = try? Data(contentsOf: claimed), data.count < 1024 else { return nil }
        return try? JSONDecoder().decode(VoiceCommand.self, from: data)
    }

    func reset() {
        for url in [statusFile, commandFile, presenceFile, directory.appendingPathComponent("dictation-inflight.json")] {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Watch an atomic file replacement without continuous foreground polling.
    func observe(_ change: @escaping () -> Void) -> DispatchSourceFileSystemObject? {
        let fd = open(directory.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler(handler: change)
        source.setCancelHandler { close(fd) }
        source.resume()
        return source
    }
}
