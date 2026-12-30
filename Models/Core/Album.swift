import Foundation
import GRDB

class Album: Identifiable, ObservableObject, FetchableRecord, PersistableRecord {
    var id: Int64?
    let title: String
    let normalizedTitle: String
    var sortTitle: String?

    // Album metadata
    @Published var releaseDate: String?
    var releaseYear: Int?
    var totalTracks: Int?
    var totalDiscs: Int?

    var label: String?
    // Timestamps
    var createdAt: Date?
    var updatedAt: Date?

    // Transient properties
    @Published var trackCount: Int = 0

    // MARK: - Initialization

    init(title: String) {
        self.title = title
        self.normalizedTitle = Album.normalizeTitle(title)
        self.sortTitle = title
    }

    /// Normalizes an album title for deduplication and matching.
    static func normalizeTitle(_ title: String) -> String {
        title.lowercased()
            .replacingOccurrences(of: " - ", with: " ")
            .replacingOccurrences(of: "  ", with: " ")
            .replacingOccurrences(of: "the ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - GRDB Configuration

    static let databaseTableName = "albums"

    enum Columns {
        static let id = Column("id")
        static let title = Column("title")
        static let normalizedTitle = Column("normalized_title")
        static let sortTitle = Column("sort_title")
        static let releaseDate = Column("release_date")
        static let releaseYear = Column("release_year")
        static let totalTracks = Column("total_tracks")
        static let totalDiscs = Column("total_discs")
        static let label = Column("label")
        static let createdAt = Column("created_at")
        static let updatedAt = Column("updated_at")
    }

    // MARK: - FetchableRecord

    required init(row: Row) throws {
        id = row[Columns.id]
        title = row[Columns.title]
        normalizedTitle = row[Columns.normalizedTitle]
        sortTitle = row[Columns.sortTitle]
        releaseDate = row[Columns.releaseDate]
        releaseYear = row[Columns.releaseYear]
        totalTracks = row[Columns.totalTracks]
        totalDiscs = row[Columns.totalDiscs]
        label = row[Columns.label]
        createdAt = row[Columns.createdAt]
        updatedAt = row[Columns.updatedAt]
    }

    // MARK: - PersistableRecord

    func encode(to container: inout PersistenceContainer) throws {
        container[Columns.id] = id
        container[Columns.title] = title
        container[Columns.normalizedTitle] = normalizedTitle
        container[Columns.sortTitle] = sortTitle
        container[Columns.releaseDate] = releaseDate
        container[Columns.releaseYear] = releaseYear
        container[Columns.totalTracks] = totalTracks
        container[Columns.totalDiscs] = totalDiscs
        container[Columns.label] = label
        container[Columns.createdAt] = createdAt ?? Date()
        container[Columns.updatedAt] = Date()
    }

    func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    // MARK: - Associations

    static let tracks = hasMany(Track.self, using: ForeignKey(["album_id"]))
    static let albumArtists = hasMany(AlbumArtist.self)
    static let artists = hasMany(Artist.self, through: albumArtists, using: AlbumArtist.artist)
}

// MARK: - Equatable

extension Album: Equatable {
    static func == (lhs: Album, rhs: Album) -> Bool {
        lhs.id == rhs.id
    }
}

// MARK: - Hashable

extension Album: Hashable {
    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}
