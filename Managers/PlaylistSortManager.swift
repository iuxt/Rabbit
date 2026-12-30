import Combine
import Foundation

struct PlaylistSortPreference: Sendable, Equatable {
    var field: String?
    var ascending: Bool?
}

/// The UI reads synchronously from this cache. The library's single writer
/// persists changes in the order the user made them, including across windows.
@MainActor
final class PlaylistSortManager: ObservableObject {
    static let shared = PlaylistSortManager()

    @Published private var preferences: [UUID: PlaylistSortPreference] = [:]
    private var persist: ((UUID, PlaylistSortPreference?) -> Void)?

    func configure(_ values: [UUID: PlaylistSortPreference],
                   persist: @escaping (UUID, PlaylistSortPreference?) -> Void) {
        preferences = values
        self.persist = persist
    }

    func reset() { preferences.removeAll() }

    func remove(_ id: UUID) {
        preferences.removeValue(forKey: id)
        persist?(id, nil)
    }

    func getSortField(for playlistID: UUID) -> TrackSortField {
        preferences[playlistID]?.field.flatMap(TrackSortField.init(rawValue:)) ?? .dateAdded
    }

    func hasSortPreference(for playlistID: UUID) -> Bool {
        preferences[playlistID]?.field != nil
    }

    func getSortAscending(for playlistID: UUID) -> Bool {
        preferences[playlistID]?.ascending ?? true
    }

    func setSortField(_ field: TrackSortField, for playlistID: UUID) {
        preferences[playlistID, default: PlaylistSortPreference()].field = field.rawValue
        persist?(playlistID, preferences[playlistID])
    }

    func setSortAscending(_ ascending: Bool, for playlistID: UUID) {
        preferences[playlistID, default: PlaylistSortPreference()].ascending = ascending
        persist?(playlistID, preferences[playlistID])
    }
}
