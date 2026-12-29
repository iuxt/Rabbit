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

func event(_ key: String, code: UInt16, flags: NSEvent.ModifierFlags, characters: String? = nil) -> NSEvent {
    NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                            timestamp: 0, windowNumber: window.windowNumber, context: nil,
                            characters: characters ?? key, charactersIgnoringModifiers: key,
                            isARepeat: false, keyCode: code)!
}

func arrow(left: Bool, modifiers: NSEvent.ModifierFlags) -> NSEvent {
    event(left ? "\u{f702}" : "\u{f703}", code: left ? 123 : 124,
          flags: modifiers.union([.function, .numericPad]))
}

precondition(window.makeFirstResponder(field))
let editor = field.currentEditor()!
let beginning = event("a", code: 0, flags: .control, characters: "\u{1}")
let end = event("e", code: 14, flags: .control, characters: "\u{5}")
func check(_ key: NSEvent, location: Int, length: Int = 0) {
    editor.selectedRange = NSRange(location: 5, length: 0)
    precondition(window.performKeyEquivalent(with: key))
    precondition(editor.selectedRange == NSRange(location: location, length: length))
}
check(beginning, location: 0)
check(end, location: 9)
check(event("b", code: 11, flags: .control, characters: "\u{2}"), location: 4)
check(event("f", code: 3, flags: .control, characters: "\u{6}"), location: 6)
for left in [true, false] {
    check(arrow(left: left, modifiers: .command), location: left ? 0 : 9)
    check(arrow(left: left, modifiers: .option), location: left ? 3 : 9)
    check(arrow(left: left, modifiers: [.option, .shift]), location: left ? 3 : 5, length: left ? 2 : 4)
    precondition(!window.performKeyEquivalent(with: arrow(left: left, modifiers: [.command, .shift])))
}
precondition(!window.performKeyEquivalent(with: event("k", code: 40, flags: [.command, .option])))
precondition(field.stringValue == "兔子 Rabbit")
precondition(window.makeFirstResponder(nil))
precondition(!window.performKeyEquivalent(with: beginning))
for left in [true, false] {
    precondition(!window.performKeyEquivalent(with: arrow(left: left, modifiers: .command)))
    precondition(!window.performKeyEquivalent(with: arrow(left: left, modifiers: .option)))
}
print("Search field shortcut checks passed")
SWIFT
swiftc "$test_dir/Search.swift" "$test_dir/main.swift" -o "$test_dir/test"
"$test_dir/test"
