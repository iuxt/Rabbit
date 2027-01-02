//
// Automation App Intents - Entities & lookups
//
// The AppEntity / AppEnum types the App Intents surface exposes, plus the
// EntityQuery types that feed Shortcuts/Spotlight pickers and resolve spoken or
// typed names (EntityStringQuery) for Siri. These are independent SDK types, so
// they keep plain `Automation*` names rather than the `AM*` facade-extension
// prefix. All reads go through AutomationManager / AppCoordinator on the main
// actor.
//

import AppIntents
import Foundation

// MARK: - Library lookups

enum AutomationLibrary {
    /// Distinct values for a category (artist/genre/decade/...), excluding the "All" row.
    @MainActor
    static func values(for filterType: LibraryFilterType) async throws -> [String] {
        try await AutomationManager.readLibrary { coordinator in
            let library = coordinator.libraryManager
            let items: [LibraryFilterItem]
            if let cached = library.cachedLibraryCategories[filterType] {
                items = cached
            } else {
                items = await Task.detached(priority: .userInitiated) {
                    library.getLibraryFilterItemsFromDatabase(for: filterType)
                }.value
            }
            return items.filter { !$0.isAllItem }.map(\.name)
        }
    }

    /// ArtistParser-style normalization: lowercased, diacritics folded, a leading
    /// "the " dropped, surrounding whitespace trimmed.
    static func normalize(_ value: String) -> String {
        var result = value.lowercased()
            .folding(options: .diacriticInsensitive, locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if result.hasPrefix("the ") { result.removeFirst(4) }
        return result
    }

    /// Loose name filter over an entity list, applied before any mapping so we don't
    /// allocate AppEntities for non-matches. Empty query returns everything so the
    /// full picker still shows.
    static func filterByName<T>(_ items: [T], matching string: String, name: (T) -> String) -> [T] {
        let query = normalize(string)
        guard !query.isEmpty else { return items }
        return items.filter { normalize(name($0)).contains(query) }
    }

    /// Wait for the actual cache load, including a replacement refresh. A
    /// failed snapshot must not look like a successfully loaded empty library.
    @MainActor
    static func albumEntities() async throws -> [AlbumEntity] {
        try await AutomationManager.readLibrary { coordinator in
            let library = coordinator.libraryManager
            library.loadEntities()
            while !library.entitiesLoaded {
                guard let load = library.entityLoadTask else { throw AutomationLibraryError.unavailable }
                await load.value
                try Task.checkCancellation()
            }
            return library.albumEntities
        }
    }

    /// Picker suggestions for a category, mapped into its AppEntity.
    @MainActor
    static func suggestions<E>(_ filterType: LibraryFilterType, _ make: (String) -> E) async throws -> [E] {
        try await values(for: filterType).map(make)
    }

    /// Spoken/typed name matches for a category, mapped into its AppEntity.
    @MainActor
    static func matches<E>(_ filterType: LibraryFilterType, _ string: String, _ make: (String) -> E) async throws -> [E] {
        let all = try await values(for: filterType)
        return filterByName(all, matching: string, name: { $0 }).map(make)
    }
}

// MARK: - Now Playing

struct TrackEntity: AppEntity {
    static let currentID = "now-playing"
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Track")
    static var defaultQuery = TrackEntityQuery()

    var id: String

    @Property(title: "Title")
    var title: String

    @Property(title: "Artist")
    var artist: String

    @Property(title: "Album")
    var album: String

    @Property(title: "Duration (seconds)")
    var duration: Double

    @Property(title: "Position (seconds)")
    var position: Double

    @Property(title: "Is Playing")
    var isPlaying: Bool

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(artist)")
    }

    init(snapshot: NowPlayingSnapshot) {
        self.id = TrackEntity.currentID
        self.title = snapshot.title
        self.artist = snapshot.artist
        self.album = snapshot.album
        self.duration = snapshot.duration
        self.position = snapshot.position
        self.isPlaying = snapshot.isPlaying
    }
}

struct TrackEntityQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [TrackEntity] {
        guard identifiers.contains(TrackEntity.currentID),
              let snapshot = AutomationManager.shared.nowPlayingSnapshot() else { return [] }
        return [TrackEntity(snapshot: snapshot)]
    }

    @MainActor
    func suggestedEntities() async throws -> [TrackEntity] {
        AutomationManager.shared.nowPlayingSnapshot().map { [TrackEntity(snapshot: $0)] } ?? []
    }
}

// MARK: - Repeat mode

enum RepeatModeOption: String, AppEnum {
    case off
    case all
    case one

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Repeat Mode")
    static var caseDisplayRepresentations: [RepeatModeOption: DisplayRepresentation] = [
        .off: "Off",
        .all: "Repeat All",
        .one: "Repeat One"
    ]

    var repeatMode: RepeatMode {
        switch self {
        case .off: return .off
        case .all: return .all
        case .one: return .one
        }
    }
}

// MARK: - Library category entities

// One AppEntity + EntityStringQuery pair per LibraryFilterType category. App
// Intents requires concrete (non-generic) entity and query types, so the shape
// repeats; the actual lookup and normalization logic lives once in
// AutomationLibrary, leaving each query as a one-line delegation.
//
// Identity is the value name itself (e.g. the artist name), which is what
// AMContent feeds back to `getTracksBy(filterType:value:)`.

struct ArtistAppEntity: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Artist")
    static var defaultQuery = ArtistAppEntityQuery()
    var id: String { name }
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct ArtistAppEntityQuery: EntityStringQuery {
    @MainActor
    func entities(for ids: [String]) async throws -> [ArtistAppEntity] {
        ids.map(ArtistAppEntity.init(name:))
    }

    @MainActor
    func suggestedEntities() async throws -> [ArtistAppEntity] {
        try await AutomationLibrary.suggestions(.artists, ArtistAppEntity.init(name:))
    }

    @MainActor
    func entities(matching string: String) async throws -> [ArtistAppEntity] {
        try await AutomationLibrary.matches(.artists, string, ArtistAppEntity.init(name:))
    }
}

// Albums carry `albumId` because album titles are not unique - two different
// "Greatest Hits" must resolve to different track sets. Identity is the albumId
// when known (falling back to the title), and the artist/year subtitle lets the
// picker and Siri tell duplicate titles apart.
struct AlbumAppEntity: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Album")
    static var defaultQuery = AlbumAppEntityQuery()

    let id: String
    let name: String
    let albumId: Int64?
    let subtitle: String?

    var displayRepresentation: DisplayRepresentation {
        guard let subtitle, !subtitle.isEmpty else { return DisplayRepresentation(title: "\(name)") }
        return DisplayRepresentation(title: "\(name)", subtitle: "\(subtitle)")
    }

    init(_ entity: AlbumEntity) {
        self.name = entity.name
        self.albumId = entity.albumId
        self.id = Self.id(for: entity)
        self.subtitle = entity.artistName ?? entity.year
    }

    static func id(for entity: AlbumEntity) -> String {
        entity.albumId.map(String.init) ?? "name:\(entity.name)"
    }
}

struct AlbumAppEntityQuery: EntityStringQuery {
    @MainActor
    func entities(for ids: [String]) async throws -> [AlbumAppEntity] {
        let wanted = Set(ids)
        return try await AutomationLibrary.albumEntities()
            .filter { wanted.contains(AlbumAppEntity.id(for: $0)) }
            .map(AlbumAppEntity.init)
    }

    @MainActor
    func suggestedEntities() async throws -> [AlbumAppEntity] {
        try await AutomationLibrary.albumEntities().map(AlbumAppEntity.init)
    }

    @MainActor
    func entities(matching string: String) async throws -> [AlbumAppEntity] {
        let albums = try await AutomationLibrary.albumEntities()
        return AutomationLibrary.filterByName(albums, matching: string, name: \.name)
            .map(AlbumAppEntity.init)
    }
}

struct AlbumArtistAppEntity: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Album Artist")
    static var defaultQuery = AlbumArtistAppEntityQuery()
    var id: String { name }
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct AlbumArtistAppEntityQuery: EntityStringQuery {
    @MainActor
    func entities(for ids: [String]) async throws -> [AlbumArtistAppEntity] {
        ids.map(AlbumArtistAppEntity.init(name:))
    }

    @MainActor
    func suggestedEntities() async throws -> [AlbumArtistAppEntity] {
        try await AutomationLibrary.suggestions(.albumArtists, AlbumArtistAppEntity.init(name:))
    }

    @MainActor
    func entities(matching string: String) async throws -> [AlbumArtistAppEntity] {
        try await AutomationLibrary.matches(.albumArtists, string, AlbumArtistAppEntity.init(name:))
    }
}

struct ComposerAppEntity: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Composer")
    static var defaultQuery = ComposerAppEntityQuery()
    var id: String { name }
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct ComposerAppEntityQuery: EntityStringQuery {
    @MainActor
    func entities(for ids: [String]) async throws -> [ComposerAppEntity] {
        ids.map(ComposerAppEntity.init(name:))
    }

    @MainActor
    func suggestedEntities() async throws -> [ComposerAppEntity] {
        try await AutomationLibrary.suggestions(.composers, ComposerAppEntity.init(name:))
    }

    @MainActor
    func entities(matching string: String) async throws -> [ComposerAppEntity] {
        try await AutomationLibrary.matches(.composers, string, ComposerAppEntity.init(name:))
    }
}

struct GenreAppEntity: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Genre")
    static var defaultQuery = GenreAppEntityQuery()
    var id: String { name }
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct GenreAppEntityQuery: EntityStringQuery {
    @MainActor
    func entities(for ids: [String]) async throws -> [GenreAppEntity] {
        ids.map(GenreAppEntity.init(name:))
    }

    @MainActor
    func suggestedEntities() async throws -> [GenreAppEntity] {
        try await AutomationLibrary.suggestions(.genres, GenreAppEntity.init(name:))
    }

    @MainActor
    func entities(matching string: String) async throws -> [GenreAppEntity] {
        try await AutomationLibrary.matches(.genres, string, GenreAppEntity.init(name:))
    }
}

struct DecadeAppEntity: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Decade")
    static var defaultQuery = DecadeAppEntityQuery()
    var id: String { name }
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct DecadeAppEntityQuery: EntityStringQuery {
    @MainActor
    func entities(for ids: [String]) async throws -> [DecadeAppEntity] {
        ids.map(DecadeAppEntity.init(name:))
    }

    @MainActor
    func suggestedEntities() async throws -> [DecadeAppEntity] {
        try await AutomationLibrary.suggestions(.decades, DecadeAppEntity.init(name:))
    }

    @MainActor
    func entities(matching string: String) async throws -> [DecadeAppEntity] {
        try await AutomationLibrary.matches(.decades, string, DecadeAppEntity.init(name:))
    }
}

struct YearAppEntity: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Year")
    static var defaultQuery = YearAppEntityQuery()
    var id: String { name }
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct YearAppEntityQuery: EntityStringQuery {
    @MainActor
    func entities(for ids: [String]) async throws -> [YearAppEntity] {
        ids.map(YearAppEntity.init(name:))
    }

    @MainActor
    func suggestedEntities() async throws -> [YearAppEntity] {
        try await AutomationLibrary.suggestions(.years, YearAppEntity.init(name:))
    }

    @MainActor
    func entities(matching string: String) async throws -> [YearAppEntity] {
        try await AutomationLibrary.matches(.years, string, YearAppEntity.init(name:))
    }
}

// MARK: - Playlist entity

struct PlaylistAppEntity: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Playlist")
    static var defaultQuery = PlaylistEntityQuery()

    let id: UUID
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct PlaylistEntityQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [PlaylistAppEntity] {
        try await allPlaylists().filter { identifiers.contains($0.id) }
    }

    @MainActor
    func suggestedEntities() async throws -> [PlaylistAppEntity] {
        try await allPlaylists()
    }

    @MainActor
    func entities(matching string: String) async throws -> [PlaylistAppEntity] {
        AutomationLibrary.filterByName(try await allPlaylists(), matching: string, name: \.name)
    }

    @MainActor
    private func allPlaylists() async throws -> [PlaylistAppEntity] {
        try await AutomationManager.readLibrary { coordinator in
            await coordinator.playlistManager.loadedPlaylists()
                .map { PlaylistAppEntity(id: $0.id, name: $0.name) }
        }
    }
}
