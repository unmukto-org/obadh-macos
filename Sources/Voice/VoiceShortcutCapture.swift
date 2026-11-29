import Foundation

/// Reads a shortcut out of the events the recorder in Settings sees while it is
/// recording. Pure, so what counts as "a lone modifier key" is tested without a
/// window.
///
/// A chord is captured at its key down. A lone modifier key is captured when it
/// comes back up having been pressed alone, with no other key or modifier in
/// between, so pressing ⌃ on the way to ⌃⌥V does not record Control.
struct VoiceShortcutCapture {
    enum Outcome: Equatable {
        case nothing
        /// Escape: stop recording, keep what was set.
        case cancel
        /// Delete: no shortcut.
        case clear
        /// A shortcut to validate. Not yet known to be usable.
        case candidate(VoiceShortcut)
    }

    private var loneKey: VoiceShortcut.ModifierKey?
    private var downKeys: Set<UInt16> = []

    mutating func keyDown(keyCode: UInt16, flags: UInt, characters: String?) -> Outcome {
        loneKey = nil
        let modifiers = VoiceShortcut.Modifiers(cocoaFlags: flags)
        if modifiers.isEmpty {
            if keyCode == 53 { return .cancel }
            if keyCode == 51 || keyCode == 117 { return .clear }
        }
        let label = characters.flatMap { text -> String? in
            guard text.count == 1, let scalar = text.unicodeScalars.first,
                  scalar.value > 0x20, scalar.value != 0x7F, !(0xF700...0xF8FF).contains(scalar.value) else { return nil }
            return text.uppercased()
        }
        return .candidate(.chord(keyCode, modifiers, label: label))
    }

    mutating func flagsChanged(keyCode: UInt16, flags: UInt) -> Outcome {
        guard let key = VoiceShortcut.ModifierKey(keyCode: keyCode) else { return .nothing }
        let isDown = flags & key.cocoaFlag != 0 && !downKeys.contains(keyCode)
        if isDown {
            downKeys.insert(keyCode)
            // Alone only if it is the first one down.
            loneKey = downKeys.count == 1 ? key : nil
            return .nothing
        }
        downKeys.remove(keyCode)
        defer { if downKeys.isEmpty { loneKey = nil } }
        if downKeys.isEmpty, loneKey == key {
            return .candidate(.modifier(key))
        }
        return .nothing
    }

    mutating func reset() {
        loneKey = nil
        downKeys = []
    }
}
