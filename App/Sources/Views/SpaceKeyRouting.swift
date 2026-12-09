//
// Vespertine: who gets the Space key, the song or a text field.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AppKit

enum SpaceKeyRouting {
    /// Whether Space starts or pauses the song, given what has the keyboard in the window. It does not while text is being
    /// typed: a text view or text editor, a text, search, token or combo field, or the field editor a focused field hands the
    /// keyboard to. There a space is a character.
    static func togglesPlayback(firstResponder: NSResponder?) -> Bool {
        !(firstResponder is NSText || firstResponder is NSTextField || firstResponder is NSTextInputClient)
    }
}
