import AppKit
import SwiftUI

enum ShortcutAction: String, CaseIterable {
    case playPause, previous, next, seekBackward, seekForward, volumeUp, volumeDown, shuffle, repeatMode
    case search, addFolder, refreshLibrary, newPlaylist, playlistFromSelection, foldersTab
    case equalizer, miniPlayer, immersive, settings, closeWindow, userGuide

    var defaultShortcut: KeyboardShortcut {
        switch self {
        case .playPause: KeyboardShortcut(.space, modifiers: [])
        case .previous: KeyboardShortcut(.leftArrow)
        case .next: KeyboardShortcut(.rightArrow)
        case .seekBackward: KeyboardShortcut(.leftArrow, modifiers: [.shift, .command])
        case .seekForward: KeyboardShortcut(.rightArrow, modifiers: [.shift, .command])
        case .volumeUp: KeyboardShortcut(.upArrow)
        case .volumeDown: KeyboardShortcut(.downArrow)
        case .shuffle: KeyboardShortcut("s")
        case .repeatMode: KeyboardShortcut("r")
        case .search: KeyboardShortcut("f")
        case .addFolder: KeyboardShortcut("o")
        case .refreshLibrary: KeyboardShortcut("r", modifiers: [.shift, .command])
        case .newPlaylist: KeyboardShortcut("n")
        case .playlistFromSelection: KeyboardShortcut("n", modifiers: [.shift, .command])
        case .foldersTab: KeyboardShortcut("f", modifiers: [.option, .shift, .command])
        case .equalizer: KeyboardShortcut("e", modifiers: [.option, .command])
        case .miniPlayer: KeyboardShortcut("m", modifiers: [.option, .command])
        case .immersive: KeyboardShortcut("f", modifiers: [.option, .command])
        case .settings: KeyboardShortcut(",")
        case .closeWindow: KeyboardShortcut("w")
        case .userGuide: KeyboardShortcut("?")
        }
    }
}

// AppStorage shares one snapshot between menu commands and settings. A missing
// entry follows the default, while an empty key explicitly unbinds the action.
struct ShortcutSettings: RawRepresentable, Equatable {
    static let storageKey = "keyboardShortcutOverrides"

    private struct Binding: Codable, Equatable {
        let key: String
        let modifiers: Int

        init(_ shortcut: KeyboardShortcut?) {
            key = shortcut.map { String($0.key.character) } ?? ""
            modifiers = shortcut?.modifiers.rawValue ?? 0
        }

        var shortcut: KeyboardShortcut? {
            guard let character = key.first else { return nil }
            return KeyboardShortcut(KeyEquivalent(character), modifiers: EventModifiers(rawValue: modifiers))
        }
    }

    private var overrides: [String: Binding] = [:]

    init() {}

    init?(rawValue: String) {
        guard let values = try? JSONDecoder().decode([String: Binding].self, from: Data(rawValue.utf8)),
              values.values.allSatisfy({ $0.key.count <= 1 }) else { return nil }
        overrides = values
    }

    var rawValue: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(overrides) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    subscript(action: ShortcutAction) -> KeyboardShortcut? {
        get {
            guard let binding = overrides[action.rawValue] else { return action.defaultShortcut }
            return binding.shortcut
        }
        set {
            overrides[action.rawValue] = newValue == action.defaultShortcut ? nil : Binding(newValue)
        }
    }

    func conflict(for shortcut: KeyboardShortcut, excluding action: ShortcutAction) -> ShortcutAction? {
        ShortcutAction.allCases.first { $0 != action && self[$0] == shortcut }
    }

    mutating func assign(_ shortcut: KeyboardShortcut, to action: ShortcutAction) {
        if let previous = conflict(for: shortcut, excluding: action) {
            self[previous] = nil
        }
        self[action] = shortcut
    }
}

enum ShortcutRecording: Equatable {
    case cancel, clear, invalid, reserved
    case assign(KeyboardShortcut)

    @MainActor
    init(event: NSEvent, menu: NSMenu?) {
        switch event.keyCode {
        case 53: // Escape
            self = .cancel
        case 51, 117: // Delete and forward delete (which can include the implicit Fn flag)
            self = event.modifierFlags.shortcutModifiers.isEmpty ? .clear : .reserved
        default:
            guard let shortcut = KeyboardShortcut(recording: event) else {
                self = .invalid
                return
            }
            self = shortcut.isReserved || shortcut.matchesSystemCommand(in: menu) ? .reserved : .assign(shortcut)
        }
    }
}

private extension NSEvent.ModifierFlags {
    var shortcutModifiers: EventModifiers {
        var modifiers: EventModifiers = []
        if contains(.control) { modifiers.insert(.control) }
        if contains(.option) { modifiers.insert(.option) }
        if contains(.shift) { modifiers.insert(.shift) }
        if contains(.command) { modifiers.insert(.command) }
        return modifiers
    }
}

extension KeyboardShortcut {
    var isReserved: Bool {
        switch modifiers {
        case .command:
            return "acvxyzqhm` ".contains(key.character)
        case [.command, .shift]:
            return key == "z"
        case [.command, .option]:
            return key == "h" || key == .space
        case [.command, .control]:
            return key == "f" || key == "q" || key == .space
        case .control:
            return key == .space
        default:
            return false
        }
    }

    @MainActor
    fileprivate func matchesSystemCommand(in menu: NSMenu?) -> Bool {
        guard let menu else { return false }
        return menu.items.contains { item in
            if let submenu = item.submenu {
                return matchesSystemCommand(in: submenu)
            }
            // AppKit commands use the responder chain or target an NSResponder.
            // Leave SwiftUI buttons to Rabbit's own reassignment dialog.
            guard item.action != nil, item.target == nil || item.target is NSResponder,
                  item.keyEquivalent.lowercased() == String(key.character) else { return false }
            let flags = item.keyEquivalentModifierMask
            if flags.contains(.function), key.character.isASCII { return false }
            var itemModifiers = flags.shortcutModifiers
            if item.keyEquivalent.first?.isUppercase == true { itemModifiers.insert(.shift) }
            return itemModifiers == modifiers
        }
    }

    // Ignore Caps Lock and the implicit fn/numeric-pad flags on arrow keys.
    init?(recording event: NSEvent) {
        var modifiers = event.modifierFlags.shortcutModifiers

        guard let characters = event.charactersIgnoringModifiers, characters.count == 1,
              let character = characters.lowercased().first else { return nil }
        let key = KeyEquivalent(character)
        let isFunctionKey = Self.functionNumber(key) != nil
        let isArrow = [KeyEquivalent.leftArrow, .rightArrow, .upArrow, .downArrow].contains(key)
        guard isFunctionKey || key == .space || !modifiers.intersection([.command, .control, .option]).isEmpty,
              isFunctionKey || isArrow || (character.isASCII && character >= " " && character <= "~") else {
            return nil
        }

        // NSEvent keeps Shift in charactersIgnoringModifiers for punctuation.
        // Use the produced symbol once, including the default ⌘? help shortcut.
        if modifiers.contains(.shift), character.isPunctuation || character.isSymbol,
           event.characters(byApplyingModifiers: []) != characters, !isArrow, !isFunctionKey {
            modifiers.remove(.shift)
        }
        self.init(key, modifiers: modifiers)
    }

    private static func functionNumber(_ key: KeyEquivalent) -> Int? {
        guard let code = key.character.unicodeScalars.first?.value else { return nil }
        let first = UInt32(NSEvent.SpecialKey.f1.rawValue)
        guard (first...UInt32(NSEvent.SpecialKey.f20.rawValue)).contains(code) else { return nil }
        return Int(code - first) + 1
    }

    var keyCaps: [String] {
        var parts: [String] = []
        if modifiers.contains(.control) { parts.append("⌃") }
        if modifiers.contains(.option) { parts.append("⌥") }
        if modifiers.contains(.shift) { parts.append("⇧") }
        if modifiers.contains(.command) { parts.append("⌘") }
        switch key {
        case .leftArrow: parts.append("←")
        case .rightArrow: parts.append("→")
        case .upArrow: parts.append("↑")
        case .downArrow: parts.append("↓")
        case .space: parts.append(String(appLocalized: "Space"))
        default:
            if let number = Self.functionNumber(key) {
                parts.append("F\(number)")
            } else {
                parts.append(key.character.uppercased())
            }
        }
        return parts
    }
}
