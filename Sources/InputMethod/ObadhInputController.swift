import Cocoa
import InputMethodKit

/// The per-client input controller. IMK instantiates one of these for each text
/// client (Notes, Safari, …) and drives it on the main thread. It owns only the
/// active Roman token; all engine state (handles, locks) lives in the shared
/// `ObadhBridgeClient`, so a controller staying thin is cheap to create/destroy
/// as the user switches input methods.
///
/// This is the foundation loop: deterministic transliteration shown as marked
/// (underlined) text, committed on space/return. The candidate window and the
/// autocorrect/autosuggest channels build on top of this (see the module TODOs);
/// they need the FST artifacts bundled in Resources, which transliteration does
/// not — so this works before any model is shipped.
@objc(ObadhInputController)
final class ObadhInputController: IMKInputController {
    /// The active Roman token. Never inserted verbatim — the marked text shows its
    /// transliteration, and commit inserts the Bengali.
    private var roman = ""
    private let engine = ObadhBridgeClient.shared

    private var notFound: NSRange { NSRange(location: NSNotFound, length: 0) }

    // MARK: Lifecycle

    override func activateServer(_ sender: Any!) {
        super.activateServer(sender)
        // Idempotent: opens the deterministic engine handle (and autocorrect /
        // autosuggest if their artifacts are bundled).
        _ = engine.configureModels(in: Bundle.main)
    }

    override func deactivateServer(_ sender: Any!) {
        commitComposition(sender)
        super.deactivateServer(sender)
    }

    // MARK: Input

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event, event.type == .keyDown,
              let client = sender as? IMKTextInput else { return false }

        // Command/Control combos are shortcuts — flush and let them through.
        if !event.modifierFlags.intersection([.command, .control]).isEmpty {
            commit(into: client)
            return false
        }

        switch event.keyCode {
        case 51: // backspace
            guard !roman.isEmpty else { return false }
            roman.removeLast()
            updateMarkedText(client)
            return true

        case 53: // escape
            guard !roman.isEmpty else { return false }
            clear(client)
            return true

        case 49, 36, 76: // space, return, keypad-enter
            guard !roman.isEmpty else { return false }
            let trailing = event.keyCode == 49 ? " " : "\n"
            commit(into: client, trailing: trailing)
            return true

        default:
            // The whole token feeds the engine, which owns the entire scheme — letters,
            // digits, and the symbol keys (. : , ` ^ $) — and passes through whatever it
            // doesn't map, so committed output matches the web playground exactly.
            // Whitespace commits the token (space/return are handled above); anything
            // that isn't a single character flushes and passes through.
            guard let scalar = event.characters?.unicodeScalars.first,
                  event.characters?.count == 1,
                  !CharacterSet.whitespacesAndNewlines.contains(scalar) else {
                if !roman.isEmpty { commit(into: client) }
                return false
            }
            roman.append(Character(scalar))
            updateMarkedText(client)
            return true
        }
    }

    // MARK: Composition

    private func updateMarkedText(_ client: IMKTextInput) {
        guard !roman.isEmpty else {
            client.setMarkedText("", selectionRange: NSRange(location: 0, length: 0), replacementRange: notFound)
            return
        }
        let bangla = engine.transliterate(roman)
        let marked = NSAttributedString(string: bangla, attributes: [
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ])
        client.setMarkedText(
            marked,
            selectionRange: NSRange(location: bangla.utf16.count, length: 0),
            replacementRange: notFound
        )
    }

    private func commit(into client: IMKTextInput, trailing: String = "") {
        guard !roman.isEmpty else {
            if !trailing.isEmpty { client.insertText(trailing, replacementRange: notFound) }
            return
        }
        let bangla = engine.transliterate(roman) + trailing
        client.insertText(bangla, replacementRange: notFound)
        roman = ""
    }

    private func clear(_ client: IMKTextInput) {
        roman = ""
        client.setMarkedText("", selectionRange: NSRange(location: 0, length: 0), replacementRange: notFound)
    }

    override func commitComposition(_ sender: Any!) {
        guard let client = sender as? IMKTextInput else { return }
        commit(into: client)
    }
}
