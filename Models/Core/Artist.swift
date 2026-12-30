import Foundation
import GRDB

class Artist: Identifiable, ObservableObject, FetchableRecord, PersistableRecord {
    var id: Int64?
    let name: String
    let normalizedName: String
    var sortName: String?

    // Stats
    @Published var totalTracks: Int = 0
    @Published var totalAlbums: Int = 0

    // Timestamps
    var createdAt: Date?
    var updatedAt: Date?

    // MARK: - Initialization

    init(name: String) {
        self.name = name
        self.normalizedName = ArtistParser.normalizeArtistName(name)
        self.sortName = name
    }

    // MARK: - GRDB Configuration

    static let databaseTableName = "artists"

    enum Columns {
        static let id = Column("id")
        static let name = Column("name")
        static let normalizedName = Column("normalized_name")
        static let sortName = Column("sort_name")
        static let totalTracks = Column("total_tracks")
        static let totalAlbums = Column("total_albums")
        static let createdAt = Column("created_at")
        static let updatedAt = Column("updated_at")
    }

    // MARK: - FetchableRecord

    required init(row: Row) throws {
        id = row[Columns.id]
        name = row[Columns.name]
        normalizedName = row[Columns.normalizedName]
        sortName = row[Columns.sortName]
        totalTracks = row[Columns.totalTracks]
        totalAlbums = row[Columns.totalAlbums]
        createdAt = row[Columns.createdAt]
        updatedAt = row[Columns.updatedAt]
    }

    // MARK: - PersistableRecord

    func encode(to container: inout PersistenceContainer) throws {
        container[Columns.id] = id
        container[Columns.name] = name
        container[Columns.normalizedName] = normalizedName
        container[Columns.sortName] = sortName
        container[Columns.totalTracks] = totalTracks
        container[Columns.totalAlbums] = totalAlbums
        container[Columns.createdAt] = createdAt ?? Date()
        container[Columns.updatedAt] = Date()
    }

    func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    // MARK: - Associations

    static let tracks = hasMany(TrackArtist.self)
    static let albums = hasMany(Album.self)
}

// MARK: - Equatable

extension Artist: Equatable {
    static func == (lhs: Artist, rhs: Artist) -> Bool {
        lhs.id == rhs.id
    }
}

// MARK: - Hashable

extension Artist: Hashable {
    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}
