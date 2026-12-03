// Licensed under GPL-3.0. See LICENSE.
// swiftc Nook/Models/KeyboardShortcut/KeyboardShortcut.swift scripts/tests/PeekShortcutDefaultCheck.swift -o /tmp/nook-peek-shortcut && /tmp/nook-peek-shortcut
//
//  The shortcut map is keyed by key combination, so a default on a key another action holds
//  would drop one of the two. Open Peek as Tab must sit alone on ⌘O, the key the mini window's
//  Open in Space already answers to.

import Foundation

@main
struct PeekShortcutDefaultCheck {
    static func main() {
        let defaults = KeyboardShortcut.defaultShortcuts
        let peek = defaults.filter { $0.action == .openPeekAsTab }
        precondition(peek.count == 1, "Open Peek as Tab needs exactly one default to be rebindable")
        let keys = peek[0].keyCombination
        precondition(keys.displayString == "⌘O", "expected ⌘O, got \(keys.displayString)")
        let sharing = defaults.filter { $0.action != .openPeekAsTab && $0.keyCombination.lookupKey == keys.lookupKey }
        precondition(sharing.isEmpty, "\(sharing.map(\.action.displayName)) already use \(keys.displayString)")
        print("PeekShortcutDefaultCheck ok")
    }
}
