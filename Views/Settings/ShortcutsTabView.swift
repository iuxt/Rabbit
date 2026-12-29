import AppKit
import SwiftUI

struct ShortcutsTabView: View {
    @AppStorage(ShortcutSettings.storageKey) private var shortcuts = ShortcutSettings()
    @State private var recording: ShortcutAction?
    @State private var monitor: Any?
    @State private var errorMessage: String?
    @State private var conflict: Conflict?
    @State private var confirmingReset = false

    private struct Conflict {
        let action: ShortcutAction
        let shortcut: KeyboardShortcut
        let previous: ShortcutAction
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Playback Controls") {
                    rows([.playPause, .previous, .next, .seekBackward, .seekForward,
                          .volumeUp, .volumeDown, .shuffle, .repeatMode])
                }
                Section("Library & Playlists") {
                    rows([.search, .addFolder, .refreshLibrary, .newPlaylist, .playlistFromSelection, .foldersTab])
                }
                Section("Windows & App") {
                    rows([.equalizer, .miniPlayer, .immersive, .settings, .closeWindow, .userGuide])
                }
            }
            .formStyle(.grouped)
            .padding(5)

            Divider()
            footer
        }
        .onDisappear { stopRecording() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            stopRecording()
        }
        .alert("Shortcut Already in Use", isPresented: Binding(
            get: { conflict != nil },
            set: { if !$0 { conflict = nil } }
        ), presenting: conflict) { item in
            Button("Cancel", role: .cancel) {}
            Button("Reassign") { shortcuts.assign(item.shortcut, to: item.action) }
        } message: { item in
            Text(verbatim: String(
                format: String(appLocalized: "“%1$@” is assigned to “%2$@”. Reassign it to “%3$@” and remove it from the previous action?"),
                item.shortcut.keyCaps.joined(), item.previous.label.title, item.action.label.title
            ))
        }
        .alert("Restore All Default Shortcuts?", isPresented: $confirmingReset) {
            Button("Cancel", role: .cancel) {}
            Button("Restore Defaults", role: .destructive) { shortcuts = ShortcutSettings() }
        } message: {
            Text("All custom shortcuts will be removed.")
        }
    }

    private func rows(_ actions: [ShortcutAction]) -> some View {
        ForEach(actions, id: \.self) { action in
            let label = action.label
            let shortcut = shortcuts[action]
            HStack(spacing: 10) {
                Image(systemName: label.icon)
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                Text(verbatim: label.title)
                Spacer()
                if shortcut != action.defaultShortcut && recording != action {
                    Button {
                        request(action.defaultShortcut, for: action)
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                    }
                    .buttonStyle(.borderless)
                    .help("Restore Default Shortcut")
                    .accessibilityLabel("Restore Default Shortcut")
                }
                Button {
                    if recording == action {
                        stopRecording()
                    } else {
                        startRecording(action)
                    }
                } label: {
                    shortcutLabel(shortcut, active: recording == action)
                        .frame(minWidth: 90, minHeight: 26, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: label.title))
                .accessibilityValue(Text(verbatim: shortcut?.keyCaps.joined(separator: " ") ?? String(appLocalized: "Unassigned")))
            }
        }
    }

    @ViewBuilder
    private func shortcutLabel(_ shortcut: KeyboardShortcut?, active: Bool) -> some View {
        if active {
            Text("Press Shortcut…")
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 10)
                .frame(height: 25)
                .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor))
        } else if let shortcut {
            HStack(spacing: 3) {
                ForEach(Array(shortcut.keyCaps.enumerated()), id: \.offset) { _, key in
                    Text(verbatim: key)
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 5)
                        .frame(minWidth: 26, minHeight: 23)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(.primary.opacity(0.15)))
                        .shadow(color: .black.opacity(0.08), radius: 0.5, y: 1)
                }
            }
        } else {
            Text("Record Shortcut").foregroundStyle(Color.accentColor)
        }
    }

    private var footer: some View {
        HStack {
            if let recording {
                if let errorMessage {
                    Text(verbatim: errorMessage).foregroundStyle(.orange)
                } else {
                    Text("Press a shortcut, Esc to cancel, or Delete to clear.")
                }
                Spacer()
                Button("Clear") {
                    stopRecording()
                    shortcuts[recording] = nil
                }
                Button("Cancel") { stopRecording() }
            } else {
                Text("Click a shortcut to change it. In search fields, ⌘← and ⌘→ move the cursor.")
                Spacer()
                Button("Restore All Defaults…") { confirmingReset = true }
                    .disabled(shortcuts == ShortcutSettings())
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
    }

    private func startRecording(_ action: ShortcutAction) {
        stopRecording()
        guard let window = NSApp.keyWindow else { return }
        recording = action
        // Intercept the next key before menu commands, only in this settings sheet.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak window] event in
            guard let window, event.window === window, window.isKeyWindow else { return event }
            guard !event.isARepeat else { return nil }
            switch event.keyCode {
            case 53: // Escape
                stopRecording()
            case 51, 117: // Delete, forward delete
                stopRecording()
                shortcuts[action] = nil
            default:
                guard let shortcut = KeyboardShortcut(recording: event) else {
                    errorMessage = String(appLocalized: "Use ⌘, ⌥ or ⌃ with a key, or press Space or a function key.")
                    return nil
                }
                guard !shortcut.isReserved else {
                    errorMessage = String(appLocalized: "This shortcut is reserved for macOS or text editing.")
                    return nil
                }
                request(shortcut, for: action)
            }
            return nil
        }
    }

    private func stopRecording() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        recording = nil
        errorMessage = nil
    }

    private func request(_ shortcut: KeyboardShortcut, for action: ShortcutAction) {
        stopRecording()
        if let previous = shortcuts.conflict(for: shortcut, excluding: action) {
            conflict = Conflict(action: action, shortcut: shortcut, previous: previous)
        } else {
            shortcuts.assign(shortcut, to: action)
        }
    }
}

private extension ShortcutAction {
    var label: (title: String, icon: String) {
        switch self {
        case .playPause: (String(appLocalized: "Play/Pause"), Icons.playPauseFill)
        case .previous: (String(appLocalized: "Previous"), Icons.previousFIll)
        case .next: (String(appLocalized: "Next"), Icons.nextFill)
        case .seekBackward: (String(appLocalized: "Seek Backward 10 Seconds"), "gobackward.10")
        case .seekForward: (String(appLocalized: "Seek Forward 10 Seconds"), "goforward.10")
        case .volumeUp: (String(appLocalized: "Volume Up"), Icons.volumeIncrease)
        case .volumeDown: (String(appLocalized: "Volume Down"), Icons.volumeDecrease)
        case .shuffle: (String(appLocalized: "Shuffle"), Icons.shuffleFill)
        case .repeatMode: (String(appLocalized: "Repeat"), Icons.repeatFill)
        case .search: (String(appLocalized: "Search Library"), Icons.magnifyingGlass)
        case .addFolder: (String(appLocalized: "Add Folder(s) to Library"), Icons.folderBadgePlus)
        case .refreshLibrary: (String(appLocalized: "Refresh Library Folders"), Icons.arrowClockwise)
        case .newPlaylist: (String(appLocalized: "New Playlist"), Icons.musicNoteList)
        case .playlistFromSelection: (String(appLocalized: "Playlist from Selection"), "text.badge.plus")
        case .foldersTab: (String(appLocalized: "Folders Tab"), Icons.folder)
        case .equalizer: (String(appLocalized: "Equalizer"), "slider.vertical.3")
        case .miniPlayer: (String(appLocalized: "Mini Player"), Icons.miniPlayer)
        case .immersive: (String(appLocalized: "Immersive Mode"), Icons.immersive)
        case .settings: (String(appLocalized: "Settings"), Icons.settings)
        case .closeWindow: (String(appLocalized: "Close Window"), Icons.xmarkCircleFill)
        case .userGuide: (String(appLocalized: "Rabbit User Guide"), "book.pages")
        }
    }
}
