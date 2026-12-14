import Foundation
import UIKit

@MainActor final class KeyboardSession {
    private let bridge: KeyboardBridge
    private weak var owner: Dictation?
    private let id = UUID()
    private var engine: String
    let deadline = Date().addingTimeInterval(300)
    private let end = ContinuousClock.now.advanced(by: .seconds(300))
    private var state: VoiceStatus?
    private var timer: Timer?
    private var events: DispatchSourceFileSystemObject?
    private var clearTextAt: Date?
    private var stopped = false

    init(owner: Dictation, bridge: KeyboardBridge, engine: String) {
        self.owner = owner
        self.bridge = bridge
        self.engine = engine
    }

    func activate() throws {
        bridge.reset()
        let initial = VoiceStatus(session: id, request: nil, phase: .ready, engine: engine,
                                  until: deadline, heartbeat: Date())
        try bridge.publish(initial)
        state = initial
        events = bridge.observe { [weak self] in
            Task { @MainActor in self?.receive() }
        }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func update(_ phase: VoiceStatus.Phase, request: UUID? = nil, started: Date? = nil,
                text: String? = nil, message: String? = nil) {
        guard !stopped else { return }
        let now = Date()
        clearTextAt = phase == .result ? now.addingTimeInterval(60) : nil
        let status = VoiceStatus(session: id, request: request, phase: phase, engine: engine,
            until: deadline, heartbeat: now, started: started, text: text, message: message)
        write(status)
    }

    private func write(_ status: VoiceStatus) {
        do {
            try bridge.publish(status)
            state = status
        } catch {
            owner?.endKeyboard()
            owner?.note = "Připojení ke klávesnici se přerušilo."
        }
    }

    private func tick() {
        guard !stopped, let state else { return }
        let now = Date()
        guard now < deadline, ContinuousClock.now < end, UIApplication.shared.isProtectedDataAvailable else {
            owner?.endKeyboard()
            return
        }
        if state.phase == .listening, let started = state.started,
            let request = state.request, now.timeIntervalSince(started) >= 4,
            !bridge.present(request, at: now) {
            pause(request)
            return
        }
        if let clearTextAt, clearTextAt <= now {
            update(.ready)
        } else if now.timeIntervalSince(state.heartbeat) >= 1.8 {
            write(VoiceStatus(session: id, request: state.request, phase: state.phase, engine: engine,
                until: deadline, heartbeat: now, started: state.started, text: state.text, message: state.message))
        }
        receive()
    }

    private func receive() {
        guard !stopped, ContinuousClock.now < end, let owner, let state,
            let action = bridge.takeCommand(), state.accepts(action, at: Date()) else { return }
        switch action.action {
        case .language:
            if let display = owner.switchLanguage() {
                engine = display
                update(.ready)
            } else {
                update(.ready, message: "Jazyk není dostupný offline.")
            }
        case .start: owner.beginTake(action.request)
        case .stop: owner.stop()
        case .pause: pause(action.request)
        case .cancel: owner.discard()
        case .retry: owner.transcribe()
        case .consume:
            owner.didInsertDictation()
            update(.ready)
        case .close: owner.endKeyboard()
        }
    }

    private func pause(_ request: UUID?) {
        owner?.stop(keepForReview: true)
        if owner?.hasPending == true { update(.failed, request: request, message: "Diktát čeká na potvrzení.") }
    }

    func close() {
        stopped = true
        events?.cancel()
        timer?.invalidate()
        state = nil
        bridge.reset()
    }
}
