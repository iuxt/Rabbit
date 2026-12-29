#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
test_dir=$(mktemp -d)
trap 'rm -rf "$test_dir"' EXIT

cat > "$test_dir/Check.swift" <<'SWIFT'
import SwiftUI
import AppKit

@main struct Check {
    @MainActor static func main() throws {
        let suite = "Rabbit.Shortcuts.Tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        @AppStorage(ShortcutSettings.storageKey, store: defaults) var shortcuts = ShortcutSettings()
        let actions = ShortcutAction.allCases
        precondition(actions.count == 21)
        precondition(Set(actions.map(\.defaultShortcut)).count == actions.count)
        precondition(actions.allSatisfy { shortcuts[$0] == $0.defaultShortcut && !$0.defaultShortcut.isReserved })

        let menu = try String(contentsOfFile: "RabbitApp.swift", encoding: .utf8)
        let settings = try String(contentsOfFile: "Views/Settings/ShortcutsTabView.swift", encoding: .utf8)
        for action in actions {
            precondition(menu.components(separatedBy: ".keyboardShortcut(shortcuts[.\(action.rawValue)])").count == 2)
            precondition(settings.contains("case .\(action.rawValue):"))
        }
        precondition(!settings.contains("DisclosureGroup"))

        func event(_ key: String, _ flags: NSEvent.ModifierFlags, code: UInt16 = 0) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                             timestamp: 0, windowNumber: 0, context: nil, characters: key,
                             charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!
        }
        func record(_ key: String, _ flags: NSEvent.ModifierFlags, code: UInt16 = 0) -> KeyboardShortcut? {
            KeyboardShortcut(recording: event(key, flags, code: code))
        }

        let right = record("\u{f703}", [.command, .function, .numericPad], code: 124)!
        precondition(right == shortcuts[.next])
        precondition(right.keyCaps == ["⌘", "→"])
        precondition(record("\u{f702}", [.command, .shift, .numericPad], code: 123) == shortcuts[.seekBackward])
        precondition(record("R", [.command, .shift]) == shortcuts[.refreshLibrary])
        precondition(record("?", [.command, .shift], code: 44) == shortcuts[.userGuide])
        precondition(record(" ", []) == shortcuts[.playPause])
        precondition(record("\u{f704}", [.function])?.keyCaps == ["F1"])
        precondition(record("x", []) == nil && record("X", [.shift]) == nil)
        precondition(record("\r", [.command]) == nil)
        precondition(record("v", [.command])!.isReserved && record("q", [.command])!.isReserved)
        precondition(record("z", [.shift, .command])!.isReserved)
        precondition(record(" ", [.control, .command])!.isReserved)

        _ = NSApplication.shared
        let main = NSMenu()
        let edit = NSMenu()
        main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
        let system = edit.addItem(withTitle: "System", action: #selector(NSText.copy(_:)), keyEquivalent: "j")
        system.keyEquivalentModifierMask = [.command, .option]
        let candidate = event("j", [.command, .option])
        precondition(ShortcutRecording(event: candidate, menu: main) == .reserved)
        precondition(ShortcutRecording(event: event("j", .command), menu: main) == .assign(KeyboardShortcut("j")))
        system.keyEquivalent = "J"
        system.keyEquivalentModifierMask = .command
        precondition(ShortcutRecording(event: event("J", [.command, .shift]), menu: main) == .reserved)
        system.keyEquivalent = "j"
        system.keyEquivalentModifierMask = [.command, .option]
        let callback = NSObject()
        system.target = callback
        precondition(ShortcutRecording(event: candidate, menu: main) == .assign(KeyboardShortcut("j", modifiers: [.command, .option])))
        system.target = nil
        system.action = nil
        precondition(ShortcutRecording(event: candidate, menu: main) != .reserved)

        precondition(ShortcutRecording(event: event("\u{1b}", [], code: 53), menu: nil) == .cancel)
        for (code, key, flags) in [(UInt16(51), "\u{7f}", NSEvent.ModifierFlags()), (117, "\u{f728}", .function)] {
            precondition(ShortcutRecording(event: event(key, flags, code: code), menu: nil) == .clear)
            for modifier in [NSEvent.ModifierFlags.command, .option, .control, .shift] {
                let modified = event(key, flags.union(modifier), code: code)
                precondition(ShortcutRecording(event: modified, menu: nil) == .reserved)
            }
        }

        let newKey = record("k", [.control, .option, .command, .capsLock])!
        precondition(newKey.keyCaps == ["⌃", "⌥", "⌘", "K"])
        shortcuts.assign(newKey, to: .playPause)
        precondition(shortcuts[.playPause] == newKey)
        precondition(shortcuts.conflict(for: newKey, excluding: .next) == .playPause)
        precondition(shortcuts[.next] == right)
        shortcuts.assign(newKey, to: .next)
        precondition(shortcuts[.playPause] == nil)
        shortcuts[.search] = nil

        @AppStorage(ShortcutSettings.storageKey, store: defaults) var reloaded = ShortcutSettings()
        precondition(reloaded[.playPause] == nil && reloaded[.search] == nil && reloaded[.next] == newKey)
        precondition(reloaded[.previous] == KeyboardShortcut(.leftArrow))
        reloaded.assign(right, to: .previous)
        precondition(reloaded.conflict(for: right, excluding: .next) == .previous)
        for action in actions { reloaded.assign(action.defaultShortcut, to: action) }
        precondition(reloaded == ShortcutSettings())
        reloaded[.closeWindow] = nil
        reloaded = ShortcutSettings()
        precondition(shortcuts[.closeWindow] == KeyboardShortcut("w"))
        precondition(ShortcutSettings(rawValue: "bad data") == nil)
        print("Shortcut recording, menu bindings, conflicts, persistence and reset passed")
    }
}
SWIFT
swiftc Utilities/LocalizationSettings.swift Utilities/ShortcutSettings.swift "$test_dir/Check.swift" -o "$test_dir/check"
"$test_dir/check"
