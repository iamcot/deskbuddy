import AppKit
import Carbon

// Carbon modifier constants (used in RegisterEventHotKey).
// optionKey = 0x0800, shiftKey = 0x0200 (from Events.h via Carbon).
extension GlobalHotkey {
    struct Modifiers: OptionSet {
        let rawValue: UInt32
        static let option = Modifiers(rawValue: UInt32(optionKey))
        static let shift  = Modifiers(rawValue: UInt32(shiftKey))
        static let control = Modifiers(rawValue: UInt32(controlKey))
        static let command = Modifiers(rawValue: UInt32(cmdKey))
    }
}

/// Registers a global hotkey using Carbon's RegisterEventHotKey.
/// The hotkey fires even when the app is not in the foreground.
///
/// Default: ⌥Space (Option+Space) — unlikely to clash with system shortcuts.
final class GlobalHotkey: @unchecked Sendable {
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    private let handler: () -> Void

    private let keyCode: UInt32
    private let modifiers: Modifiers
    private let hotkeyID: EventHotKeyID

    init(keyCode: UInt32 = UInt32(kVK_Space),
         modifiers: Modifiers = .option,
         id: UInt32 = 1,
         handler: @escaping () -> Void) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.handler = handler
        self.hotkeyID = EventHotKeyID(signature: OSType(0x4442_484B), id: id) // 'DBHK'
    }

    func register() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))

        let selfPtr = Unmanaged.passRetained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { (_, event, userData) -> OSStatus in
                guard let userData else { return OSStatus(eventNotHandledErr) }
                var hkID = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                  EventParamType(typeEventHotKeyID), nil,
                                  MemoryLayout<EventHotKeyID>.size, nil, &hkID)
                let hotkey = Unmanaged<GlobalHotkey>.fromOpaque(userData).takeUnretainedValue()
                // Mỗi hotkey cài một handler riêng trên cùng application target; Carbon gọi handler
                // cài sau trước. Không phải phím của mình thì PHẢI trả eventNotHandledErr để event đi
                // tiếp, nếu trả noErr thì handler cuối (⌘⇧K) nuốt luôn ⌥Space và ⌘⇧R.
                guard hkID.signature == hotkey.hotkeyID.signature && hkID.id == hotkey.hotkeyID.id else {
                    return OSStatus(eventNotHandledErr)
                }
                DispatchQueue.main.async { hotkey.handler() }
                return noErr
            },
            1, &eventType, selfPtr, &eventHandler)

        let status = RegisterEventHotKey(keyCode, modifiers.rawValue, hotkeyID,
                                         GetApplicationEventTarget(), 0, &hotKeyRef)
        if status != noErr {
            // Thường là eventHotKeyExistsErr (-9878): app khác (Raycast, ChatGPT, Spotlight…) đã giữ tổ hợp này.
            DiagLog.write("hotkey", "register id=\(hotkeyID.id) key=\(keyCode) mods=\(modifiers.rawValue) failed status=\(status)")
        }
    }

    func unregister() {
        if let ref = hotKeyRef { UnregisterEventHotKey(ref); hotKeyRef = nil }
        if let eh = eventHandler { RemoveEventHandler(eh); eventHandler = nil }
    }

    deinit { unregister() }
}
