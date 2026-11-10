import Carbon.HIToolbox
import Foundation

/// Глобальные сочетания клавиш через Carbon `RegisterEventHotKey`.
/// Не требует разрешения «Универсальный доступ»: система сама ловит сочетание и шлёт событие приложению.
@MainActor
final class Hotkeys {
    enum Action: UInt32 { case photo = 1, gif = 2 }

    var onAction: ((Action) -> Void)?
    private var refs: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private static let signature: OSType = 0x5347_5242   // 'SGRB'

    /// ⌃⌥⌘S — снимок, ⌃⌥⌘G — гифка.
    /// Returns the shortcuts that could not be registered (already taken by another app).
    @discardableResult
    func register() -> [String] {
        guard handler == nil else { return [] }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData -> OSStatus in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let read = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                         nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard read == noErr, id.signature == Hotkeys.signature, let action = Action(rawValue: id.id) else {
                return OSStatus(eventNotHandledErr)
            }
            let hotkeys = Unmanaged<Hotkeys>.fromOpaque(userData).takeUnretainedValue()
            // Carbon вызывает обработчик на главном потоке.
            MainActor.assumeIsolated { hotkeys.onAction?(action) }
            return noErr
        }, 1, &spec, context, &handler)
        guard status == noErr else { return ["⌃⌥⌘S", "⌃⌥⌘G"] }
        var failed: [String] = []
        let modifiers = UInt32(controlKey | optionKey | cmdKey)
        for (code, action) in [(kVK_ANSI_S, Action.photo), (kVK_ANSI_G, Action.gif)] {
            var ref: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(signature: Self.signature, id: action.rawValue)
            if RegisterEventHotKey(UInt32(code), modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref) == noErr, let ref {
                refs.append(ref)
            } else {
                failed.append(action == .photo ? "⌃⌥⌘S" : "⌃⌥⌘G")
            }
        }
        return failed
    }

    func unregister() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs = []
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }
}
