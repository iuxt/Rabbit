//
// AutomationManager extension - Content
//
// Starts or queues playback of library content (any LibraryFilterType category
// or a playlist) for the content App Intents. All seven category types share one
// path: hydrate tracks via LibraryManager.getTracksBy(filterType:value:) - the
// entity's own `tracks` may be empty (lazy) - then hand them to PlaylistManager.
//

import Foundation

@MainActor
extension AutomationManager {
    func play(filterType: LibraryFilterType, value: String) async throws {
        try await playNow(tracks(filterType: filterType, value: value))
    }

    func playPlaylist(id: UUID) async throws {
        try await playNow(playlistTracks(id: id))
    }

    func playAlbum(name: String, albumId: Int64?) async throws {
        try await playNow(albumTracks(name: name, albumId: albumId))
    }

    func enqueue(filterType: LibraryFilterType, value: String, playNext: Bool) async throws {
        try await enqueue(tracks(filterType: filterType, value: value), playNext: playNext)
    }

    func enqueueAlbum(name: String, albumId: Int64?, playNext: Bool) async throws {
        try await enqueue(albumTracks(name: name, albumId: albumId), playNext: playNext)
    }

    func enqueuePlaylist(id: UUID, playNext: Bool) async throws {
        try await enqueue(playlistTracks(id: id), playNext: playNext)
    }

    // MARK: - Helpers

    private func tracks(filterType: LibraryFilterType, value: String) async throws -> [Track] {
        try await Self.readLibrary { coordinator in
            let library = coordinator.libraryManager
            return await Task.detached(priority: .userInitiated) {
                library.getTracksBy(filterType: filterType, value: value)
            }.value
        }
    }

    private func albumTracks(name: String, albumId: Int64?) async throws -> [Track] {
        try await Self.readLibrary { coordinator in
            let database = coordinator.libraryManager.databaseManager
            // Preserve disc/track order and distinguish albums with duplicate titles.
            return await Task.detached(priority: .userInitiated) {
                let entity = AlbumEntity(name: name, trackCount: 0, albumId: albumId)
                return database.getTracksForAlbumEntity(entity)
            }.value
        }
    }

    private func playlistTracks(id: UUID) async throws -> [Track] {
        try await Self.readLibrary { coordinator in
            let tracks = try await coordinator.playlistManager.tracksForPlayback(playlistID: id)
            guard !tracks.isEmpty else { throw PlaylistPlaybackError.empty }
            return tracks
        }
    }

    private func playNow(_ tracks: [Track]) throws {
        guard let playlist else { throw AutomationLibraryError.unavailable }
        guard let first = tracks.first else { throw AutomationLibraryError.noTracks }
        playlist.playTrack(first, fromTracks: tracks)
    }

    private func enqueue(_ tracks: [Track], playNext: Bool) throws {
        guard let playlist else { throw AutomationLibraryError.unavailable }
        guard !tracks.isEmpty else { throw AutomationLibraryError.noTracks }
        playlist.enqueue(tracks, playNext: playNext)
    }
}
