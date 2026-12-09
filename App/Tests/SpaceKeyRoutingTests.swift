// Vespertine: tests for who gets the Space key. It starts and pauses the song, except while a text field, a search field or a
// text editor has the keyboard: there a space is a character to type (#555).
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Testing
@testable import Vespertine

@Suite("Space key routing") @MainActor
struct SpaceKeyRoutingTests {
    /// A window with `view` as its first responder, as the Tag editor's fields are while someone types in them.
    private func window(focusing view: NSView) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        let content = NSView(frame: window.contentRect(forFrameRect: window.frame))
        window.contentView = content
        content.addSubview(view)
        _ = window.makeFirstResponder(view)
        return window
    }

    @Test func spaceTogglesPlaybackWhenNothingIsFocused() {
        #expect(SpaceKeyRouting.togglesPlayback(firstResponder: nil))
    }

    @Test func spaceTogglesPlaybackWhenAListOrOtherViewHasTheKeyboard() {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        let table = NSTableView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        #expect(SpaceKeyRouting.togglesPlayback(firstResponder: view))
        #expect(SpaceKeyRouting.togglesPlayback(firstResponder: table))
    }

    @Test func spaceIsTypedInATextView() {
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        let window = window(focusing: textView)
        #expect(window.firstResponder === textView)
        #expect(!SpaceKeyRouting.togglesPlayback(firstResponder: window.firstResponder))
    }

    @Test func spaceIsTypedInATextFieldsFieldEditor() throws {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 22))
        let window = window(focusing: field)
        let editor = try #require(window.firstResponder as? NSTextView)   // what a focused NSTextField (a SwiftUI TextField) hands the keyboard to
        #expect(editor.isFieldEditor)
        #expect(!SpaceKeyRouting.togglesPlayback(firstResponder: window.firstResponder))
    }

    @Test func spaceIsTypedInASearchField() throws {
        let field = NSSearchField(frame: NSRect(x: 0, y: 0, width: 200, height: 22))
        let window = window(focusing: field)
        #expect(!SpaceKeyRouting.togglesPlayback(firstResponder: window.firstResponder))
        #expect(!SpaceKeyRouting.togglesPlayback(firstResponder: field))
    }

    @Test func spaceIsTypedInATextFieldThatIsTheResponderItself() {
        #expect(!SpaceKeyRouting.togglesPlayback(firstResponder: NSTextField(frame: .zero)))
        #expect(!SpaceKeyRouting.togglesPlayback(firstResponder: NSTokenField(frame: .zero)))
        #expect(!SpaceKeyRouting.togglesPlayback(firstResponder: NSComboBox(frame: .zero)))
    }
}
