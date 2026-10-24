import Carbon.HIToolbox
import Foundation

/// Registers a system-wide shortcut through Carbon, which reports both key down and key up
/// and does not require Accessibility permission.
final class HotkeyManager {
    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?

    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let hotKeyID: EventHotKeyID

    /// Each manager needs its own `id`; it only reacts to its own shortcut and passes others on.
    init(id: UInt32 = 1) {
        hotKeyID = EventHotKeyID(signature: OSType(0x564F_434C), id: id) // "VOCL"
        var types = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return noErr }
            let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
            var pressed = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &pressed)
            guard pressed.signature == manager.hotKeyID.signature, pressed.id == manager.hotKeyID.id else {
                return OSStatus(eventNotHandledErr)
            }
            switch Int(GetEventKind(event)) {
            case kEventHotKeyPressed: manager.onPress?()
            case kEventHotKeyReleased: manager.onRelease?()
            default: break
            }
            return noErr
        }, types.count, &types, selfPtr, &handlerRef)
    }

    deinit {
        unregister()
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }

    func register(_ preset: HotkeyPreset) {
        register(keyCode: preset.keyCode, modifiers: preset.modifiers)
    }

    func register(keyCode: UInt32, modifiers: UInt32) {
        unregister()
        RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
    }
}
