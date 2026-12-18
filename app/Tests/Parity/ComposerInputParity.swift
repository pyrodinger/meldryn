import AppKit

/// Direct input to a detached text editor. No monitor, event posting or windows.
@MainActor func composerInputParity() {
    let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 360, height: 80))
    editor.isRichText = false
    editor.isFieldEditor = true
    func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags) -> Bool {
        let key = code == 76 ? "\u{3}" : code == 36 ? "\r" : "x"
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                          timestamp: 0, windowNumber: 0, context: nil,
                                          characters: key, charactersIgnoringModifiers: key,
                                          isARepeat: false, keyCode: code) else { return false }
        return ComposerInput.insertLineBreak(event, in: editor)
    }
    editor.string = "🦉AB"
    editor.setSelectedRange(NSRange(location: 3, length: 0))
    check("Composer · Shift Return inserts at a Unicode caret",
          press(36, .shift) && editor.string == "🦉A\nB" && editor.selectedRange().location == 4, "")
    editor.setSelectedRange(NSRange(location: 2, length: 2))
    check("Composer · Shift keypad Enter replaces only the selection",
          press(76, [.numericPad, .shift]) && editor.string == "🦉\nB", "")
    for draft in ["@gp", "/help"] {
        editor.string = draft
        editor.setSelectedRange(NSRange(location: draft.utf16.count, length: 0))
        check("Composer · Shift Return keeps \(draft) as text",
              press(36, .shift) && editor.string == draft + "\n", "")
    }
    let before = editor.string
    check("Composer · other shortcuts remain available",
          !press(36, []) && !press(76, .numericPad) && !press(36, .control) &&
          !press(36, .option) && !press(36, [.command, .shift]) && !press(7, .shift) &&
          editor.string == before, "")
    editor.setMarkedText("あ", selectedRange: NSRange(location: 1, length: 0),
                         replacementRange: editor.selectedRange())
    check("Composer · leave marked input to the text system",
          editor.hasMarkedText() && !press(36, .shift) && editor.hasMarkedText(), "")
}
