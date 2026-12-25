// Atajo global configurable (Carbon: no necesita permisos).

import AppKit
import Carbon.HIToolbox

struct Shortcut: Codable, Equatable {
    var keyCode: Int
    var modifiers: UInt        // NSEvent.ModifierFlags
    var key: String            // cómo se escribe la tecla en la distribución de teclado del usuario

    static let standard = Shortcut(keyCode: kVK_ANSI_B, modifiers: NSEvent.ModifierFlags([.command, .option]).rawValue, key: "B")

    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }

    var display: String {
        let names: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        return names.filter { flags.contains($0.0) }.map(\.1).joined() + key
    }

    var carbonModifiers: Int {
        let map: [(NSEvent.ModifierFlags, Int)] = [(.control, controlKey), (.option, optionKey), (.shift, shiftKey), (.command, cmdKey)]
        return map.filter { flags.contains($0.0) }.reduce(0) { $0 | $1.1 }
    }

    private static let special: [Int: String] = [
        kVK_Space: "Espacio", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7",
        kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13",
        kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19",
    ]

    /// `nil` si la combinación no sirve como atajo global. Se piden dos modificadores para no quitarles a las
    /// demás apps combinaciones como ⌘C o ⌥E; las teclas de función valen solas.
    static func from(keyCode: Int, flags: NSEvent.ModifierFlags, characters: String?) -> Shortcut? {
        let mods = flags.intersection([.command, .option, .control, .shift])
        let name = special[keyCode] ?? (characters ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !name.isEmpty else { return nil }
        let isFunctionKey = name.count > 1 && name.hasPrefix("F")
        let count = [NSEvent.ModifierFlags.command, .option, .control, .shift].filter { mods.contains($0) }.count
        guard isFunctionKey || count >= 2 else { return nil }
        return Shortcut(keyCode: keyCode, modifiers: mods.rawValue, key: name)
    }
}

final class HotKey {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void

    init?(_ shortcut: Shortcut, action: @escaping () -> Void) {
        self.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return noErr }
            Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue().action()
            return noErr
        }, 1, &spec, me, &handler)
        let id = EventHotKeyID(signature: OSType(0x5245_5053), id: 1) // 'REPS'
        guard RegisterEventHotKey(UInt32(shortcut.keyCode), UInt32(shortcut.carbonModifiers), id,
                                  GetApplicationEventTarget(), 0, &ref) == noErr else { return nil }
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
    }
}
