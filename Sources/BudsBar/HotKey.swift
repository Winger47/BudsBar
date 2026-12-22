import Carbon.HIToolbox
import Foundation

/// A keyboard shortcut that works in every app.
///
/// This uses the older Carbon call on purpose: it needs no Accessibility permission,
/// and BudsBar never sees any key press other than its own shortcut.
final class HotKey {
    private let action: () -> Void
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?

    /// Control + Option + N. Nil if macOS refuses it.
    init?(controlOptionN action: @escaping () -> Void) {
        self.action = action
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context = context else { return noErr }
            let key = Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { key.action() }
            return noErr
        }, 1, &pressed, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard installed == noErr else { return nil }

        let id = EventHotKeyID(signature: 0x4255_4453, id: 1) // "BUDS"
        let registered = RegisterEventHotKey(UInt32(kVK_ANSI_N), UInt32(controlKey | optionKey), id,
                                             GetApplicationEventTarget(), 0, &hotKey)
        guard registered == noErr else { return nil }
    }

    deinit {
        if let hotKey = hotKey { UnregisterEventHotKey(hotKey) }
        if let handler = handler { RemoveEventHandler(handler) }
    }
}
