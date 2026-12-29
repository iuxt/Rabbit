#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
test_dir=$(mktemp -d)
trap 'rm -rf "$test_dir"' EXIT

sed '/^\/\/ MARK: - Preview/,$d' Views/Components/Widgets/SearchInputField.swift > "$test_dir/Search.swift"
cat > "$test_dir/main.swift" <<'SWIFT'
import AppKit

extension String {
    init(appLocalized key: String) { self = key }
}

_ = NSApplication.shared
let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 80),
                      styleMask: .titled, backing: .buffered, defer: false)
let field = LibrarySearchField(frame: NSRect(x: 10, y: 10, width: 250, height: 24))
field.stringValue = "兔子 Rabbit"
window.contentView!.addSubview(field)

func arrow(left: Bool, shift: Bool = false) -> NSEvent {
    let key = left ? "\u{f702}" : "\u{f703}"
    var flags: NSEvent.ModifierFlags = [.command, .function, .numericPad]
    if shift { flags.insert(.shift) }
    return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                            timestamp: 0, windowNumber: window.windowNumber, context: nil,
                            characters: key, charactersIgnoringModifiers: key,
                            isARepeat: false, keyCode: left ? 123 : 124)!
}

precondition(window.makeFirstResponder(field))
let editor = field.currentEditor()!
for left in [true, false] {
    editor.selectedRange = NSRange(location: 3, length: 0)
    precondition(window.performKeyEquivalent(with: arrow(left: left)))
    let end = left ? 0 : field.stringValue.utf16.count
    precondition(editor.selectedRange == NSRange(location: end, length: 0))
    precondition(!window.performKeyEquivalent(with: arrow(left: left, shift: true)))
}
precondition(field.stringValue == "兔子 Rabbit")
precondition(window.makeFirstResponder(nil))
for left in [true, false] {
    precondition(!window.performKeyEquivalent(with: arrow(left: left)))
}
print("Search field shortcut checks passed")
SWIFT
swiftc "$test_dir/Search.swift" "$test_dir/main.swift" -o "$test_dir/test"
"$test_dir/test"
