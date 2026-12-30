import Foundation

/// Shared keys keep SwiftUI bindings, AppKit and background reads in the same domain.
/// Domain-specific settings (language, shortcuts, downloads) own their own migrations.
enum AppPreferences {
    enum Key {
        static let albumSortBy = "albumSortBy"
        static let autoScanInterval = "autoScanInterval"
        static let closeToMenubar = "closeToMenubar"
        static let colorMode = "colorMode"
        static let customEQGains = "customEQGains"
        static let desktopLyricsBackgroundOpacity = "desktopLyricsBackgroundOpacity"
        static let desktopLyricsClickThrough = "desktopLyricsClickThrough"
        static let desktopLyricsColor = "desktopLyricsColor"
        static let desktopLyricsEnabled = "desktopLyricsEnabled"
        static let desktopLyricsFontName = "desktopLyricsFontName"
        static let discoverTrackCount = "discoverTrackCount"
        static let discoverUpdateInterval = "discoverUpdateInterval"
        static let entitySortAscending = "entitySortAscending"
        static let eqEnabled = "eqEnabled"
        static let eqPreset = "eqPreset"
        static let hideDuplicateTracks = "hideDuplicateTracks"
        static let immersiveLyricsFontName = "immersiveLyricsFontName"
        static let immersiveLyricsFontSize = "immersiveLyricsFontSize"
        static let librarySelectedFilterType = "librarySelectedFilterType"
        static let menuBarLyricsEnabled = "menuBarLyricsEnabled"
        static let menuBarLyricsScroll = "menuBarLyricsScroll"
        static let menuBarLyricsShowTrack = "menuBarLyricsShowTrack"
        static let menuBarLyricsWidth = "menuBarLyricsWidth"
        static let miniPlayerAlwaysOnTop = "miniPlayerAlwaysOnTop"
        static let playerBarBackgroundStyle = "playerBarBackgroundStyle"
        static let playlistSidebarOrder = "playlistSidebarOrder"
        static let preampGain = "preampGain"
        static let showFoldersTab = "showFoldersTab"
        static let showTrackTechnicalInfo = "showTrackTechnicalInfo"
        static let sidePanelLyricsFontName = "sidePanelLyricsFontName"
        static let sidePanelLyricsFontSize = "sidePanelLyricsFontSize"
        static let sidePanelLyricsHighlight = "sidePanelLyricsHighlight"
        static let startAtLogin = "startAtLogin"
        static let stereoWideningEnabled = "stereoWideningEnabled"
        static let tintNowPlayingBackground = "tintNowPlayingBackground"
        static let tintPlaybackControls = "tintPlaybackControls"
        static let trackTableRowSize = "trackTableRowSize"
        static let trackTableSortOrder = "trackTableSortOrder"
        static let useArtworkColors = "useArtworkColors"
    }

    enum Default {
        static let startAtLogin = false
        static let closeToMenubar = true
        static let hideDuplicateTracks = false
        static let showFoldersTab = true
        static let showTrackTechnicalInfo = true
        static let useArtworkColors = true
        static let tintPlaybackControls = true
        static let tintNowPlayingBackground = true
        static let miniPlayerAlwaysOnTop = false
        static let desktopLyricsEnabled = false
        static let desktopLyricsClickThrough = false
        static let desktopLyricsBackgroundOpacity = 1.0
        static let menuBarLyricsEnabled = false
        static let menuBarLyricsWidth = 200.0
        static let menuBarLyricsScroll = true
        static let menuBarLyricsShowTrack = true
        static let immersiveLyricsFontSize = 20.0
        static let sidePanelLyricsHighlight = true
        static let discoverTrackCount = 50
    }

    static var registeredDefaults: [String: Any] {
        [
            Key.startAtLogin: Default.startAtLogin,
            Key.closeToMenubar: Default.closeToMenubar,
            Key.hideDuplicateTracks: Default.hideDuplicateTracks,
            Key.showFoldersTab: Default.showFoldersTab,
            Key.showTrackTechnicalInfo: Default.showTrackTechnicalInfo,
            Key.useArtworkColors: Default.useArtworkColors,
            Key.tintPlaybackControls: Default.tintPlaybackControls,
            Key.tintNowPlayingBackground: Default.tintNowPlayingBackground,
            Key.miniPlayerAlwaysOnTop: Default.miniPlayerAlwaysOnTop,
            Key.desktopLyricsEnabled: Default.desktopLyricsEnabled,
            Key.desktopLyricsClickThrough: Default.desktopLyricsClickThrough,
            Key.desktopLyricsBackgroundOpacity: Default.desktopLyricsBackgroundOpacity,
            Key.menuBarLyricsEnabled: Default.menuBarLyricsEnabled,
            Key.menuBarLyricsWidth: Default.menuBarLyricsWidth,
            Key.menuBarLyricsScroll: Default.menuBarLyricsScroll,
            Key.menuBarLyricsShowTrack: Default.menuBarLyricsShowTrack,
            Key.immersiveLyricsFontSize: Default.immersiveLyricsFontSize,
            Key.sidePanelLyricsHighlight: Default.sidePanelLyricsHighlight,
            Key.discoverTrackCount: Default.discoverTrackCount
        ]
    }

    static var hideDuplicates: Bool {
        UserDefaults.standard.object(forKey: Key.hideDuplicateTracks) as? Bool ?? Default.hideDuplicateTracks
    }
}
