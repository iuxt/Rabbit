import SwiftUI

@main
struct RabbitApp: App {
    @StateObject private var startup = LibraryStartup.shared
    private var appCoordinator: AppCoordinator? { startup.coordinator }
    @StateObject private var localizationSettings: LocalizationSettings
    @NSApplicationDelegateAdaptor(AppDelegate.self)
    var appDelegate

    init() {
        AppDelegate.registerUserDefaultsDefaults()
        _localizationSettings = StateObject(wrappedValue: LocalizationSettings())
    }
    
    @AppStorage(ShortcutSettings.storageKey) private var shortcuts = ShortcutSettings()

    @AppStorage(AppPreferences.Key.showFoldersTab)
    private var showFoldersTab = AppPreferences.Default.showFoldersTab
    
    @AppStorage(AppPreferences.Key.closeToMenubar)
    private var closeToMenubar = AppPreferences.Default.closeToMenubar

    @AppStorage(AppPreferences.Key.miniPlayerAlwaysOnTop)
    private var miniPlayerAlwaysOnTop = AppPreferences.Default.miniPlayerAlwaysOnTop

    @AppStorage(AppPreferences.Key.desktopLyricsEnabled)
    private var desktopLyricsEnabled = AppPreferences.Default.desktopLyricsEnabled

    @AppStorage(AppPreferences.Key.desktopLyricsClickThrough)
    private var desktopLyricsClickThrough = AppPreferences.Default.desktopLyricsClickThrough

    @State private var menuUpdateTrigger = UUID()
    @Environment(\.openWindow)
    private var openWindow
    @FocusedValue(\.dismissSettings)
    private var dismissSettings
    @FocusedValue(\.playlistSelection)
    private var playlistSelection

    var body: some Scene {
        WindowGroup {
            if let appCoordinator {
                ContentView()
                    .environmentObject(appCoordinator.playbackManager)
                    .environmentObject(appCoordinator.playbackManager.playbackProgressState)
                    .environmentObject(appCoordinator.libraryManager)
                    .environmentObject(appCoordinator.playlistManager)
                    .environmentObject(localizationSettings)
                    .environment(\.locale, localizationSettings.locale)
                    .onReceive(appCoordinator.playlistManager.$repeatMode) { _ in
                        menuUpdateTrigger = UUID()
                    }
                    .onReceive(appCoordinator.playbackManager.$currentTrack) { _ in
                        menuUpdateTrigger = UUID()
                    }
                    .onReceive(appCoordinator.playlistManager.$isShuffleEnabled) { _ in
                        menuUpdateTrigger = UUID()
                    }
                    .onReceive(localizationSettings.$appLanguage) { _ in
                        menuUpdateTrigger = UUID()
                        DispatchQueue.main.async {
                            appCoordinator.menuBarManager.refreshMenu()
                            MainMenuLocalizer.refresh()
                        }
                    }
                    .onAppear {
                        MainMenuLocalizer.refresh()
                        if desktopLyricsEnabled {
                            DesktopLyricsWindowManager.shared.show()
                        }
                    }
                    .onChange(of: desktopLyricsEnabled) { _, enabled in
                        if enabled {
                            DesktopLyricsWindowManager.shared.show()
                        } else {
                            DesktopLyricsWindowManager.shared.close()
                        }
                    }
                    .onChange(of: desktopLyricsClickThrough) {
                        DesktopLyricsWindowManager.shared.applyCurrentSettings()
                    }
            } else {
                LibraryStartupView(startup: startup)
                    .environment(\.locale, localizationSettings.locale)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1200, height: 800)
        .windowResizability(.contentSize)
        .handlesExternalEvents(matching: ["main"])
        
        equalizerWindow

        .commands {
            // App Menu Commands
            appMenuCommands()
            
            // File Menu Commands
            fileMenuCommands()
            
            // Playback Menu
            playbackMenuCommands()
            
            // View Menu Commands
            viewMenuCommands()
            
            // Window Menu Commands
            windowMenuCommands()
            
            // Help Menu Commands
            helpMenuCommands()
        }

        Window(localizedMenuString("Software Update"), id: WindowIdentifier.appUpdate) {
            AppUpdateView()
                .environment(\.locale, localizationSettings.locale)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .commandsRemoved()
    }
    
    private var equalizerWindow: some Scene {
        WindowGroup(localizedMenuString("Equalizer"), id: "equalizer") {
            if let appCoordinator {
                EqualizerView()
                    .environmentObject(appCoordinator.playbackManager)
                    .environmentObject(localizationSettings)
                    .environment(\.locale, localizationSettings.locale)
            } else {
                LibraryStartupView(startup: startup)
                    .environment(\.locale, localizationSettings.locale)
            }
        }
        .handlesExternalEvents(matching: [])
        .defaultSize(width: 500, height: 300)
        .windowResizability(.contentSize)
    }
}

extension RabbitApp {
    // MARK: - App Menu Commands
    
    @CommandsBuilder
    private func appMenuCommands() -> some Commands {
        CommandGroup(replacing: .appSettings) {}
        
        CommandGroup(replacing: .appInfo) {
            aboutMenuItem()
            Button {
                openWindow(id: WindowIdentifier.appUpdate)
            } label: {
                if #available(macOS 26.0, *) {
                    localizedMenuLabel("Check for Updates…", systemImage: "arrow.down.circle")
                } else {
                    localizedMenuText("Check for Updates…")
                }
            }
        }
        
        CommandGroup(after: .appInfo) {
            settingsMenuItem()
        }
        
    }
    
    private func aboutMenuItem() -> some View {
        Button {
            NotificationCenter.default.post(
                name: NSNotification.Name("OpenSettingsAboutTab"),
                object: nil
            )
        } label: {
            if #available(macOS 26.0, *) {
                localizedMenuLabel("About Rabbit", systemImage: Icons.infoCircle)
            } else {
                localizedMenuText("About Rabbit")
            }
        }
    }
    
    private func settingsMenuItem() -> some View {
        Button {
            NotificationCenter.default.post(
                name: NSNotification.Name("OpenSettings"),
                object: nil
            )
        } label: {
            if #available(macOS 26.0, *) {
                localizedMenuLabel("Settings", systemImage: Icons.settings)
            } else {
                localizedMenuText("Settings")
            }
        }
        .keyboardShortcut(shortcuts[.settings])
    }
    
    // MARK: - File Menu Commands

    @CommandsBuilder
    private func fileMenuCommands() -> some Commands {
        CommandGroup(replacing: .saveItem) {}

        CommandGroup(replacing: .newItem) {
            // New submenu
            Menu {
                newPlaylistMenuItem()
                newPlaylistFromSelectionMenuItem()
            } label: {
                if #available(macOS 26.0, *) {
                    localizedMenuLabel("New", systemImage: "plus.square")
                } else {
                    localizedMenuText("New")
                }
            }
            
            Divider()
            
            // Library submenu
            Menu {
                addFolderMenuItem()
                refreshLibraryMenuItem()
            } label: {
                if #available(macOS 26.0, *) {
                    localizedMenuLabel("Library", image: "custom.music.note.rectangle.stack")
                } else {
                    localizedMenuText("Library")
                }
            }
            
            Divider()
            
            closeWindowMenuItem()
        }
    }
    
    private func closeWindowMenuItem() -> some View {
        Button {
            closeWindow()
        } label: {
            if #available(macOS 26.0, *) {
                localizedMenuLabel("Close", systemImage: "xmark")
            } else {
                localizedMenuText("Close")
            }
        }
        .keyboardShortcut(shortcuts[.closeWindow])
    }
    
    private func closeWindow() {
        if let dismissSettings {
            dismissSettings()
            return
        }

        guard let window = NSApp.keyWindow else { return }
        
        let isMainWindow = window.identifier?.rawValue == WindowIdentifier.mainWindow
        
        if closeToMenubar && isMainWindow {
            appCoordinator?.savePlaybackState()
            window.orderOut(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                NSApp.setActivationPolicy(.accessory)
            }
        } else {
            window.close()
        }
    }

    // MARK: - New Menu Items

    private func newPlaylistMenuItem() -> some View {
        Button {
            appCoordinator?.playlistManager.showCreatePlaylistModal()
        } label: {
            if #available(macOS 26.0, *) {
                localizedMenuLabel("Playlist", systemImage: Icons.musicNoteList)
            } else {
                localizedMenuText("Playlist")
            }
        }
        .keyboardShortcut(shortcuts[.newPlaylist])
    }

    private func newPlaylistFromSelectionMenuItem() -> some View {
        Button {
            guard let tracks = playlistSelection?.selectedTracks, !tracks.isEmpty else { return }
            appCoordinator?.playlistManager.showCreatePlaylistModal(with: tracks)
        } label: {
            if #available(macOS 26.0, *) {
                localizedMenuLabel("Playlist from Selection", systemImage: Icons.musicNoteList)
            } else {
                localizedMenuText("Playlist from Selection")
            }
        }
        .keyboardShortcut(shortcuts[.playlistFromSelection])
        .disabled(playlistSelection == nil)
    }

    // MARK: - Library Menu Items

    private func addFolderMenuItem() -> some View {
        Button {
            appCoordinator?.libraryManager.addFolder()
        } label: {
            if #available(macOS 26.0, *) {
                localizedMenuLabel("Add Folder(s) to Library", systemImage: Icons.folderBadgePlus)
            } else {
                localizedMenuText("Add Folder(s) to Library")
            }
        }
        .keyboardShortcut(shortcuts[.addFolder])
    }

    private func refreshLibraryMenuItem() -> some View {
        Button {
            appCoordinator?.libraryManager.refreshLibrary()
        } label: {
            if #available(macOS 26.0, *) {
                localizedMenuLabel("Refresh Library Folders", systemImage: Icons.arrowClockwise)
            } else {
                localizedMenuText("Refresh Library Folders")
            }
        }
        .keyboardShortcut(shortcuts[.refreshLibrary])
    }

    // MARK: - Playback Menu Commands
    
    @CommandsBuilder
    private func playbackMenuCommands() -> some Commands {
        CommandMenu(localizedMenuString("Playback")) {
            playPauseMenuItem()
            
            Divider()
            
            shuffleMenuItem()
            repeatMenuItem()
            
            Divider()
            
            navigationMenuItems()
            
            Divider()
            
            volumeMenuItems()
        }
    }
    
    private func playPauseMenuItem() -> some View {
        Button {
            if appCoordinator?.playbackManager.currentTrack != nil {
                appCoordinator?.playbackManager.togglePlayPause()
            }
        } label: {
            if #available(macOS 26.0, *) {
                Label(
                    title: { localizedMenuText("Play/Pause") },
                    icon: { Image(systemName: Icons.playPauseFill) }
                )
            } else {
                localizedMenuText("Play/Pause")
            }
        }
        .keyboardShortcut(shortcuts[.playPause])
        .disabled(appCoordinator?.playbackManager.currentTrack == nil)
    }
    
    private func shuffleMenuItem() -> some View {
        Toggle(isOn: Binding(
            get: { appCoordinator?.playlistManager.isShuffleEnabled ?? false },
            set: { _ in
                appCoordinator?.playlistManager.toggleShuffle()
                menuUpdateTrigger = UUID()
            }
        )) {
            if #available(macOS 26.0, *) {
                localizedMenuLabel("Shuffle", systemImage: Icons.shuffleFill)
            } else {
                localizedMenuText("Shuffle")
            }
        }
        .keyboardShortcut(shortcuts[.shuffle])
        .id(menuUpdateTrigger)
    }
    
    private func repeatMenuItem() -> some View {
        Button {
            appCoordinator?.playlistManager.toggleRepeatMode()
            menuUpdateTrigger = UUID()
        } label: {
            if #available(macOS 26.0, *) {
                menuLabel(repeatModeLabel, systemImage: Icons.repeatFill)
            } else {
                Text(repeatModeLabel)
            }
        }
        .keyboardShortcut(shortcuts[.repeatMode])
        .id(menuUpdateTrigger)
    }
    
    @ViewBuilder
    private func navigationMenuItems() -> some View {
        nextMenuItem()
        previousMenuItem()
        seekForwardMenuItem()
        seekBackwardMenuItem()
    }
    
    private func nextMenuItem() -> some View {
        Button {
            appCoordinator?.playlistManager.playNextTrack()
        } label: {
            if #available(macOS 26.0, *) {
                Label(
                    title: { localizedMenuText("Next") },
                    icon: { Image(systemName: Icons.nextFill) }
                )
            } else {
                localizedMenuText("Next")
            }
        }
        .keyboardShortcut(shortcuts[.next])
        .disabled(appCoordinator?.playbackManager.currentTrack == nil)
    }
    
    private func previousMenuItem() -> some View {
        Button {
            appCoordinator?.playlistManager.playPreviousTrack()
        } label: {
            if #available(macOS 26.0, *) {
                Label(
                    title: { localizedMenuText("Previous") },
                    icon: { Image(systemName: Icons.previousFIll) }
                )
            } else {
                localizedMenuText("Previous")
            }
        }
        .keyboardShortcut(shortcuts[.previous])
        .disabled(appCoordinator?.playbackManager.currentTrack == nil)
    }
    
    private func seekForwardMenuItem() -> some View {
        Button {
            guard let appCoordinator else { return }
            if let currentTrack = appCoordinator.playbackManager.currentTrack {
                let newTime = min(
                    appCoordinator.playbackManager.actualCurrentTime + 10,
                    currentTrack.duration
                )
                appCoordinator.playbackManager.seekTo(time: newTime)
            }
        } label: {
            if #available(macOS 26.0, *) {
                Label(
                    title: { localizedMenuText("Seek Forward") },
                    icon: { Image(systemName: Icons.forwardFill) }
                )
            } else {
                localizedMenuText("Seek Forward")
            }
        }
        .keyboardShortcut(shortcuts[.seekForward])
        .disabled(appCoordinator?.playbackManager.currentTrack == nil)
    }
    
    private func seekBackwardMenuItem() -> some View {
        Button {
            guard let appCoordinator else { return }
            if appCoordinator.playbackManager.currentTrack != nil {
                let newTime = max(
                    appCoordinator.playbackManager.actualCurrentTime - 10,
                    0
                )
                appCoordinator.playbackManager.seekTo(time: newTime)
            }
        } label: {
            if #available(macOS 26.0, *) {
                Label(
                    title: { localizedMenuText("Seek Backward") },
                    icon: { Image(systemName: Icons.backwardFill) }
                )
            } else {
                localizedMenuText("Seek Backward")
            }
        }
        .keyboardShortcut(shortcuts[.seekBackward])
        .disabled(appCoordinator?.playbackManager.currentTrack == nil)
    }
    
    @ViewBuilder
    private func volumeMenuItems() -> some View {
        volumeUpMenuItem()
        volumeDownMenuItem()
    }
    
    private func volumeUpMenuItem() -> some View {
        Button {
            guard let appCoordinator else { return }
            let newVolume = min(appCoordinator.playbackManager.volume + 0.05, 1.0)
            appCoordinator.playbackManager.setVolume(newVolume)
        } label: {
            if #available(macOS 26.0, *) {
                Label(
                    title: { localizedMenuText("Volume Up") },
                    icon: { Image(systemName: Icons.volumeIncrease) }
                )
            } else {
                localizedMenuText("Volume Up")
            }
        }
        .keyboardShortcut(shortcuts[.volumeUp])
    }
    
    private func volumeDownMenuItem() -> some View {
        Button {
            guard let appCoordinator else { return }
            let newVolume = max(appCoordinator.playbackManager.volume - 0.05, 0.0)
            appCoordinator.playbackManager.setVolume(newVolume)
        } label: {
            if #available(macOS 26.0, *) {
                Label(
                    title: { localizedMenuText("Volume Down") },
                    icon: { Image(systemName: Icons.volumeDecrease) }
                )
            } else {
                localizedMenuText("Volume Down")
            }
        }
        .keyboardShortcut(shortcuts[.volumeDown])
    }
    
    // MARK: - Window Menu Commands
    
    @CommandsBuilder
    private func windowMenuCommands() -> some Commands {
        CommandGroup(before: .windowList) {
            Button {
                openWindow(id: "equalizer")
            } label: {
                if #available(macOS 26.0, *) {
                    Label(
                        title: { localizedMenuText("Equalizer") },
                        icon: { Image(systemName: "slider.vertical.3") }
                    )
                } else {
                    localizedMenuText("Equalizer")
                }
            }
            .keyboardShortcut(shortcuts[.equalizer])

            Button {
                MiniPlayerWindowManager.shared.show()
            } label: {
                if #available(macOS 26.0, *) {
                    Label(
                        title: { localizedMenuText("Mini Player") },
                        icon: { Image(systemName: Icons.miniPlayer) }
                    )
                } else {
                    localizedMenuText("Mini Player")
                }
            }
            .keyboardShortcut(shortcuts[.miniPlayer])
            .disabled(appCoordinator?.playbackManager.currentTrack == nil)

            Button {
                NotificationCenter.default.post(name: .toggleImmersivePlayer, object: nil)
            } label: {
                if #available(macOS 26.0, *) {
                    Label(
                        title: { localizedMenuText("Immersive Mode") },
                        icon: { Image(systemName: Icons.immersive) }
                    )
                } else {
                    localizedMenuText("Immersive Mode")
                }
            }
            .keyboardShortcut(shortcuts[.immersive])
            .disabled(appCoordinator?.playbackManager.currentTrack == nil)

            Divider()
        }
    }
    
    // MARK: - View Menu Commands
    
    @CommandsBuilder
    private func viewMenuCommands() -> some Commands {
        CommandGroup(after: .toolbar) {
            focusSearchMenuItem()
            foldersTabToggle()
            miniPlayerOnTopToggle()
        }
    }

    private func miniPlayerOnTopToggle() -> some View {
        Toggle(isOn: $miniPlayerAlwaysOnTop) {
            if #available(macOS 26.0, *) {
                localizedMenuLabel("Keep Mini Player always on top", systemImage: Icons.miniPlayer)
            } else {
                localizedMenuText("Keep Mini Player always on top")
            }
        }
    }
    
    private func focusSearchMenuItem() -> some View {
        Button {
            NotificationCenter.default.post(name: .focusSearchField, object: nil)
        } label: {
            if #available(macOS 26.0, *) {
                Label(
                    title: { localizedMenuText("Search Library") },
                    icon: { Image(systemName: Icons.magnifyingGlass) }
                )
            } else {
                localizedMenuText("Search Library")
            }
        }
        .keyboardShortcut(shortcuts[.search])
    }
    
    private func foldersTabToggle() -> some View {
        Toggle(isOn: $showFoldersTab) {
            if #available(macOS 26.0, *) {
                localizedMenuLabel("Folders Tab", systemImage: Icons.folderFill)
            } else {
                localizedMenuText("Folders Tab")
            }
        }
        .keyboardShortcut(shortcuts[.foldersTab])
    }
    
    // MARK: - Help Menu Commands
    
    @CommandsBuilder
    private func helpMenuCommands() -> some Commands {
        CommandGroup(replacing: .help) {
            projectHomepageMenuItem()
            sponsorProjectMenuItem()
            Divider()
            helpMenuItem()
        }
    }
    
    private func projectHomepageMenuItem() -> some View {
        Button {
            if let url = URL(string: About.appWebsite) {
                NSWorkspace.shared.open(url)
            }
        } label: {
            if #available(macOS 26.0, *) {
                Label(
                    title: { localizedMenuText("Project Homepage") },
                    icon: { Image(systemName: "globe") }
                )
            } else {
                localizedMenuText("Project Homepage")
            }
        }
    }
    
    private func sponsorProjectMenuItem() -> some View {
        Button {
            if let url = URL(string: About.sponsor) {
                NSWorkspace.shared.open(url)
            }
        } label: {
            if #available(macOS 26.0, *) {
                Label(
                    title: { localizedMenuText("Support Development") },
                    icon: { Image(systemName: "dollarsign.circle") }
                )
            } else {
                localizedMenuText("Support Development")
            }
        }
    }
    
    private func helpMenuItem() -> some View {
        Button {
            if let url = URL(string: About.appWiki) {
                NSWorkspace.shared.open(url)
            }
        } label: {
            if #available(macOS 26.0, *) {
                Label(
                    title: { localizedMenuText("Rabbit User Guide") },
                    icon: { Image(systemName: "book.pages") }
                )
            } else {
                localizedMenuText("Rabbit User Guide")
            }
        }
        .keyboardShortcut(shortcuts[.userGuide])
    }
    
    // MARK: - Helper Properties

    private func localizedMenuString(_ key: String.LocalizationValue) -> String {
        _ = localizationSettings.appLanguage
        return String(appLocalized: key)
    }

    private func localizedMenuText(_ key: String.LocalizationValue) -> Text {
        Text(localizedMenuString(key))
    }

    private func localizedMenuLabel(_ key: String.LocalizationValue, systemImage: String) -> some View {
        Label {
            localizedMenuText(key)
        } icon: {
            Image(systemName: systemImage)
        }
    }

    private func localizedMenuLabel(_ key: String.LocalizationValue, image: String) -> some View {
        Label {
            localizedMenuText(key)
        } icon: {
            Image(image)
        }
    }

    private func menuLabel(_ title: String, systemImage: String) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: systemImage)
        }
    }
    
    private var repeatModeLabel: String {
        switch appCoordinator?.playlistManager.repeatMode ?? .off {
        case .off: return String(appLocalized: "Repeat: Off")
        case .one: return String(appLocalized: "Repeat: Current Track")
        case .all: return String(appLocalized: "Repeat: All")
        }
    }
}
