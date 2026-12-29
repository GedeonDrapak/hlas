import AppKit
import Testing
@testable import Hlas

@Suite("Dictation key", .serialized) struct HotkeyTests {
    /// Shift counts only while the dictation key is down, and never starts or ends a dictation.
    @MainActor @Test(arguments: [HotkeyChoice.fn, .fnControl, .rightCommand, .f13])
    func shiftWithTheKeyAsksForTranslation(_ choice: HotkeyChoice) async throws {
        let hotkey = Hotkey()
        hotkey.trigger = choice.trigger
        var log = [String]()
        hotkey.onPress = { log.append("press") }
        hotkey.onRelease = { log.append("release") }
        hotkey.onShift = { log.append("shift") }
        hotkey.onChord = { log.append("chord") }
        func send(_ type: CGEventType, _ key: CGKeyCode, _ flags: UInt64) throws {
            let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: type != .keyUp))
            event.type = type
            event.flags = CGEventFlags(rawValue: flags)
            _ = hotkey.handle(type: type, event: event)
        }
        let shift = CGEventFlags.maskShift.rawValue
        let (down, up, key, held): (CGEventType, CGEventType, CGKeyCode, UInt64) = switch choice {
        case .fn: (.flagsChanged, .flagsChanged, 63, CGEventFlags.maskSecondaryFn.rawValue)
        case .fnControl: (.flagsChanged, .flagsChanged, 59, CGEventFlags.maskSecondaryFn.rawValue | CGEventFlags.maskControl.rawValue)
        case .rightCommand: (.flagsChanged, .flagsChanged, 54, 0x10)
        default: (.keyDown, .keyUp, 105, 0)
        }
        try send(.flagsChanged, 56, shift)
        try send(.flagsChanged, 56, 0)
        try send(down, key, held)
        try send(.flagsChanged, 56, held | shift)
        try send(.flagsChanged, 56, held)
        try send(up, key, 0)
        try await Task.sleep(for: .milliseconds(60))
        #expect(log == ["press", "shift", "release"])
    }
}
