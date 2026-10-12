import AppKit
import Carbon.HIToolbox
import Observation

extension Notification.Name {
    static let hiraGlobalShortcut = Notification.Name("com.fateen.Hira.globalShortcut")
    /// Dock or menu-bar presence preference changed; the app delegate applies it.
    static let hiraPresenceChanged = Notification.Name("com.fateen.Hira.presenceChanged")
}

@MainActor @Observable
final class GlobalShortcutManager {
    static let shared = GlobalShortcutManager()

    private(set) var statusMessage = "Not registered"
    private(set) var isRegistered = false
    private(set) var requestedShortcut: GlobalShortcut?
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?

    private init() {}

    func register(_ shortcut: GlobalShortcut) {
        unregister()
        requestedShortcut = shortcut
        if handler == nil {
            var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let callback: EventHandlerUPP = { _, _, _ in
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .hiraGlobalShortcut, object: nil)
                }
                return noErr
            }
            InstallEventHandler(GetApplicationEventTarget(), callback, 1, &eventType, nil, &handler)
        }

        let modifiers: UInt32 = switch shortcut.modifier {
        case .option: UInt32(optionKey)
        case .control: UInt32(controlKey)
        case .commandShift: UInt32(cmdKey | shiftKey)
        }
        var reference: EventHotKeyRef?
        let identifier = EventHotKeyID(signature: fourCharacterCode("Hira"), id: 1)
        let result = RegisterEventHotKey(UInt32(kVK_Space), modifiers, identifier,
                                         GetApplicationEventTarget(), 0, &reference)
        if result == noErr, let reference {
            hotKey = reference
            isRegistered = true
            statusMessage = "Ready"
        } else {
            statusMessage = "Unavailable or used by another shortcut"
        }
    }

    func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        isRegistered = false
    }

    private func fourCharacterCode(_ value: String) -> FourCharCode {
        value.utf8.prefix(4).reduce(0) { ($0 << 8) + FourCharCode($1) }
    }
}
