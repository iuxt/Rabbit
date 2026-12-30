import Foundation
import GRDB

extension DatabaseManager {
    /// SQLite wins on retry if the app quit after commit but before defaults cleanup.
    static func loadPlaylistPreferences(
        from pool: DatabasePool, defaults: UserDefaults = .standard
    ) throws -> [UUID: PlaylistSortPreference] {
        var migratedKeys = [String]()
        let locations = defaults.dictionary(forKey: "relocatedPlaylistIDs") as? [String: String]
        if let locations, locations.values.allSatisfy({ UUID(uuidString: $0) != nil }) {
            migratedKeys.append("relocatedPlaylistIDs")
        }
        func decode<Value: Decodable>(_ key: String) -> [UUID: Value] {
            guard let data = defaults.data(forKey: key),
                  let values = try? JSONDecoder().decode([String: Value].self, from: data) else { return [:] }
            var result = [UUID: Value]()
            for (key, value) in values {
                if let id = UUID(uuidString: key) { result[id] = value }
            }
            if result.count == values.count { migratedKeys.append(key) }
            return result
        }
        let fields: [UUID: String] = decode("playlistSortFields").merging(decode("playlistSortCriteria")) { current, _ in current }
        let ascending: [UUID: Bool] = decode("playlistSortAscending")
        let validLocations = locations ?? [:]
        if !validLocations.isEmpty || !fields.isEmpty || !ascending.isEmpty {
            try pool.write { db in
                for (path, value) in validLocations {
                    guard let id = UUID(uuidString: value) else { continue }
                    try db.execute(sql: "INSERT OR IGNORE INTO playlist_locations(path, playlist_id) VALUES (?, ?)",
                                   arguments: [path, id.uuidString])
                }
                for id in Set(fields.keys).union(ascending.keys) {
                    try db.execute(sql: """
                        INSERT OR IGNORE INTO playlist_preferences(playlist_id, sort_field, ascending)
                        VALUES (?, ?, ?)
                        """, arguments: [id.uuidString, fields[id], ascending[id]])
                }
            }
        }
        let result = try pool.read { db in
            var result: [UUID: PlaylistSortPreference] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT * FROM playlist_preferences") {
                guard let id = UUID(uuidString: row["playlist_id"]) else { continue }
                result[id] = PlaylistSortPreference(field: row["sort_field"], ascending: row["ascending"])
            }
            return result
        }
        for key in migratedKeys {
            defaults.removeObject(forKey: key)
        }
        return result
    }

    func savePlaylistPreference(_ id: UUID, preference: PlaylistSortPreference?) {
        dbQueue.asyncWrite { db in
            if let preference {
                try db.execute(sql: """
                    INSERT INTO playlist_preferences(playlist_id, sort_field, ascending) VALUES (?, ?, ?)
                    ON CONFLICT(playlist_id) DO UPDATE SET sort_field = excluded.sort_field, ascending = excluded.ascending
                    """, arguments: [id.uuidString, preference.field, preference.ascending])
            } else {
                try db.execute(sql: "DELETE FROM playlist_preferences WHERE playlist_id = ?", arguments: [id.uuidString])
                try db.execute(sql: "DELETE FROM playlist_locations WHERE playlist_id = ?", arguments: [id.uuidString])
            }
        } completion: { _, result in
            if case .failure(let error) = result { Logger.error("Failed to save playlist preference: \(error)") }
        }
    }

    func playlistLocations() async throws -> [String: UUID] {
        try await dbQueue.read { db in
            var result: [String: UUID] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT path, playlist_id FROM playlist_locations") {
                result[row["path"]] = UUID(uuidString: row["playlist_id"])
            }
            return result
        }
    }

    static func movePlaylistIdentity(from oldPath: String, to newPath: String, fallback: UUID, in db: Database) throws {
        try db.execute(sql: """
            INSERT INTO playlist_locations(path, playlist_id)
            VALUES (?, COALESCE((SELECT playlist_id FROM playlist_locations WHERE path = ?), ?))
            ON CONFLICT(path) DO UPDATE SET playlist_id = excluded.playlist_id
            """, arguments: [newPath, oldPath, fallback.uuidString])
        try db.execute(sql: "DELETE FROM playlist_locations WHERE path = ?", arguments: [oldPath])
    }
}
