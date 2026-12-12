import Foundation
import AppKit
import Carbon.HIToolbox
import FrameRecCore

/// A global shortcut, stored in the Carbon representation because that is what
/// `RegisterEventHotKey` consumes and it round-trips through JSON cleanly.
///
/// Carbon is not deprecated for hot keys — it remains the only API that works
/// without the Accessibility permission, which matters because recording must
/// not require it.
public struct HotKeySpec: Codable, Hashable, Sendable {
    public var keyCode: UInt32
    public var modifiers: UInt32

    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public init(keyCode: UInt16, command: Bool = true, shift: Bool = true, option: Bool = false, control: Bool = false) {
        var carbon: UInt32 = 0
        if command { carbon |= UInt32(cmdKey) }
        if shift { carbon |= UInt32(shiftKey) }
        if option { carbon |= UInt32(optionKey) }
        if control { carbon |= UInt32(controlKey) }
        self.init(keyCode: UInt32(keyCode), modifiers: carbon)
    }

    public static let recordToggle = HotKeySpec(keyCode: UInt16(kVK_ANSI_R), command: true, shift: false, option: true, control: true)
    public static let pauseResume = HotKeySpec(keyCode: UInt16(kVK_ANSI_P), command: true, shift: false, option: true, control: true)
    public static let cancelRecording = HotKeySpec(keyCode: UInt16(kVK_Escape), command: true, shift: false, option: false, control: false)
    public static let regionCapture = HotKeySpec(keyCode: UInt16(kVK_ANSI_4), command: true, shift: false, option: true, control: true)

    /// `⌘⇧R` style rendering. Falls back to a numeric key label for keys the
    /// table does not know, which is honest rather than wrong.
    public var displayString: String {
        var parts: [String] = []
        if modifiers & UInt32(controlKey) != 0 { parts.append("⌃") }
        if modifiers & UInt32(optionKey) != 0 { parts.append("⌥") }
        if modifiers & UInt32(shiftKey) != 0 { parts.append("⇧") }
        if modifiers & UInt32(cmdKey) != 0 { parts.append("⌘") }
        parts.append(Self.keyLabel(for: keyCode))
        return parts.joined()
    }

    private static func keyLabel(for code: UInt32) -> String {
        let map: [Int: String] = [
            kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E",
            kVK_ANSI_F: "F", kVK_ANSI_G: "G", kVK_ANSI_H: "H", kVK_ANSI_I: "I", kVK_ANSI_J: "J",
            kVK_ANSI_K: "K", kVK_ANSI_L: "L", kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O",
            kVK_ANSI_P: "P", kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T",
            kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X", kVK_ANSI_Y: "Y",
            kVK_ANSI_Z: "Z", kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
            kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8",
            kVK_ANSI_9: "9", kVK_Escape: "Esc", kVK_Space: "Space", kVK_Return: "↩",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6"
        ]
        return map[Int(code)] ?? "Key\(code)"
    }
}

public struct HotKeyBindings: Codable, Hashable, Sendable {
    public var recordToggle: HotKeySpec
    public var pauseResume: HotKeySpec
    public var cancelRecording: HotKeySpec
    public var regionCapture: HotKeySpec
    public var enabled: Bool

    public init(
        recordToggle: HotKeySpec = .recordToggle,
        pauseResume: HotKeySpec = .pauseResume,
        cancelRecording: HotKeySpec = .cancelRecording,
        regionCapture: HotKeySpec = .regionCapture,
        enabled: Bool = true
    ) {
        self.recordToggle = recordToggle
        self.pauseResume = pauseResume
        self.cancelRecording = cancelRecording
        self.regionCapture = regionCapture
        self.enabled = enabled
    }
}

public enum HotKeyAction: String, CaseIterable, Sendable {
    case recordToggle
    case pauseResume
    case cancelRecording
    case regionCapture

    public var displayName: String {
        switch self {
        case .recordToggle: return "Start / stop recording"
        case .pauseResume: return "Pause / resume"
        case .cancelRecording: return "Cancel recording"
        case .regionCapture: return "Record a region"
        }
    }
}

/// Registers global shortcuts through Carbon.
///
/// Registration is best-effort: a shortcut already taken by another app fails to
/// register and is reported back so the settings UI can show a conflict instead
/// of silently doing nothing.
public final class HotKeyCenter {
    public static let shared = HotKeyCenter()

    private var handlers: [UInt32: () -> Void] = [:]
    private var refs: [EventHotKeyRef] = []
    private var eventHandler: EventHandlerRef?
    private var nextID: UInt32 = 1

    private init() {}

    @discardableResult
    public func register(_ spec: HotKeySpec, handler: @escaping () -> Void) -> Bool {
        installHandlerIfNeeded()
        let id = nextID
        nextID += 1

        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x4652_4D52), id: id) // 'FRMR'
        let status = RegisterEventHotKey(
            spec.keyCode,
            spec.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        guard status == noErr, let ref else { return false }
        handlers[id] = handler
        refs.append(ref)
        return true
    }

    public func unregisterAll() {
        for ref in refs {
            UnregisterEventHotKey(ref)
        }
        refs.removeAll()
        handlers.removeAll()
    }

    fileprivate func dispatch(id: UInt32) {
        handlers[id]?()
    }

    private func installHandlerIfNeeded() {
        guard eventHandler == nil else { return }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(
            GetApplicationEventTarget(),
            hotKeyCallback,
            1,
            &eventType,
            Unmanaged.passUnretained(self).toOpaque(),
            &eventHandler
        )
    }
}

private func hotKeyCallback(
    _ callRef: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )
    guard status == noErr else { return status }
    let center = Unmanaged<HotKeyCenter>.fromOpaque(userData).takeUnretainedValue()
    center.dispatch(id: hotKeyID.id)
    return noErr
}
