import Foundation

struct PlaybackUIState: Codable {
    let trackTitle: String
    let trackArtist: String
    let trackAlbum: String
    let playbackPosition: Double
    let trackDuration: Double
    let volume: Float
}

struct PlaybackState: Codable {
    static let currentVersion = 2
    let version: Int

    // Track identification
    let currentTrackPath: String?
    let currentTrackId: Int64?

    // Playback position
    let playbackPosition: Double
    let trackDuration: Double

    // Queue state
    let queueGeneration: UUID?
    private(set) var usesAlternateQueue = false
    private(set) var queueTrackPaths: [String]
    private(set) var queueTrackIds: [Int64]
    let currentQueueIndex: Int
    let queueSource: String // "library", "folder", "playlist"
    let sourceIdentifier: String? // folder path or playlist ID

    // Playback settings
    let volume: Float
    let isMuted: Bool
    let shuffleEnabled: Bool
    let repeatMode: String // "off", "one", "all"

    // Metadata for validation
    let savedDate: Date
    let appVersion: String

    /// Queue paths are relatively expensive to standardize and don't change
    /// when playback advances. Reuse this projection until the queue mutates.
    struct QueueSnapshot: Codable {
        let generation: UUID
        let paths: [String]
        let ids: [Int64]

        init(_ tracks: [Track]) {
            generation = UUID()
            paths = tracks.map { $0.libraryPath }
            ids = tracks.compactMap { $0.trackId }
        }
    }

    /// The timer only writes the small progress record. A UUID (not the
    /// process-local revision) links it to a single on-disk queue.
    func progressOnly(usesAlternateQueue: Bool) -> PlaybackState {
        var state = self
        state.usesAlternateQueue = usesAlternateQueue
        state.queueTrackPaths = []
        state.queueTrackIds = []
        return state
    }

    mutating func attachQueue(_ snapshot: QueueSnapshot) throws {
        guard snapshot.generation == queueGeneration else { throw PlaybackStateError.corruptedData }
        queueTrackPaths = snapshot.paths
        queueTrackIds = snapshot.ids
    }

    init(
        currentTrack: Track?,
        playbackPosition: Double,
        queue: QueueSnapshot,
        currentQueueIndex: Int,
        queueSource: PlaylistManager.QueueSource,
        sourceIdentifier: String? = nil,
        volume: Float,
        isMuted: Bool,
        shuffleEnabled: Bool,
        repeatMode: RepeatMode
    ) {
        self.version = Self.currentVersion
        self.currentTrackPath = currentTrack?.libraryPath
        self.currentTrackId = currentTrack?.trackId
        self.playbackPosition = playbackPosition
        self.trackDuration = currentTrack?.duration ?? 0

        self.queueGeneration = queue.generation
        self.queueTrackPaths = queue.paths
        self.queueTrackIds = queue.ids
        self.currentQueueIndex = currentQueueIndex

        // Convert queue source to string
        switch queueSource {
        case .library:
            self.queueSource = "library"
        case .folder:
            self.queueSource = "folder"
        case .playlist:
            self.queueSource = "playlist"
        }

        self.sourceIdentifier = sourceIdentifier
        self.volume = volume
        self.isMuted = isMuted
        self.shuffleEnabled = shuffleEnabled

        // Convert repeat mode to string
        switch repeatMode {
        case .off:
            self.repeatMode = "off"
        case .one:
            self.repeatMode = "one"
        case .all:
            self.repeatMode = "all"
        }

        self.savedDate = Date()
        self.appVersion = AppInfo.version
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        // Check version first
        let version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 0

        // If version is incompatible, throw an error
        if version > Self.currentVersion {
            throw PlaybackStateError.incompatibleVersion
        }

        self.version = version

        // Decode all other properties
        self.currentTrackPath = try container.decodeIfPresent(String.self, forKey: .currentTrackPath)
        self.currentTrackId = try container.decodeIfPresent(Int64.self, forKey: .currentTrackId)
        self.playbackPosition = try container.decode(Double.self, forKey: .playbackPosition)
        self.trackDuration = try container.decode(Double.self, forKey: .trackDuration)
        self.queueGeneration = try container.decodeIfPresent(UUID.self, forKey: .queueGeneration)
        self.usesAlternateQueue = try container.decodeIfPresent(Bool.self, forKey: .usesAlternateQueue) ?? false
        self.queueTrackPaths = try container.decode([String].self, forKey: .queueTrackPaths)
        self.queueTrackIds = try container.decode([Int64].self, forKey: .queueTrackIds)
        self.currentQueueIndex = try container.decode(Int.self, forKey: .currentQueueIndex)
        self.queueSource = try container.decode(String.self, forKey: .queueSource)
        self.sourceIdentifier = try container.decodeIfPresent(String.self, forKey: .sourceIdentifier)
        self.volume = try container.decode(Float.self, forKey: .volume)
        self.isMuted = try container.decode(Bool.self, forKey: .isMuted)
        self.shuffleEnabled = try container.decode(Bool.self, forKey: .shuffleEnabled)
        self.repeatMode = try container.decode(String.self, forKey: .repeatMode)
        self.savedDate = try container.decode(Date.self, forKey: .savedDate)
        self.appVersion = try container.decode(String.self, forKey: .appVersion)
    }

    /// Prefer the saved occurrence. When it disappeared, use the next
    /// surviving row in the original queue, or its final row at end of queue.
    func restoredQueueIndex(in tracks: [Track], originalIndices: [Int]? = nil) -> Int {
        guard !tracks.isEmpty else { return -1 }
        let preferred = originalIndices.map { $0.firstIndex(of: currentQueueIndex) } ?? currentQueueIndex
        if let preferred, tracks.indices.contains(preferred),
           (currentTrackId != nil && tracks[preferred].trackId == currentTrackId
            || tracks[preferred].libraryPath == currentTrackPath) {
            return preferred
        }
        if let id = currentTrackId, let index = tracks.firstIndex(where: { $0.trackId == id }) {
            return index
        }
        if let path = currentTrackPath, let index = tracks.firstIndex(where: { $0.libraryPath == path }) {
            return index
        }
        if let originalIndices {
            return originalIndices.firstIndex { $0 >= currentQueueIndex } ?? tracks.count - 1
        }
        return min(max(0, currentQueueIndex), tracks.count - 1)
    }

    /// Rebuild occurrences, including duplicates, before publishing any UI state.
    /// The saved position is meaningful only for the song it came from.
    func restoredQueue(
        from available: [Track],
        isReadable: (URL) -> Bool
    ) -> (tracks: [Track], index: Int, position: Double)? {
        let byID = Dictionary(available.compactMap { track in
            track.trackId.map { ($0, track) }
        }, uniquingKeysWith: { first, _ in first })
        var byPath: [String: Track]?
        var tracks: [Track] = []
        var originalIndices: [Int] = []
        tracks.reserveCapacity(queueTrackIds.count)
        originalIndices.reserveCapacity(queueTrackIds.count)
        for (index, id) in queueTrackIds.enumerated() {
            var match = byID[id]
            if match == nil, queueTrackPaths.indices.contains(index) {
                if byPath == nil {
                    byPath = Dictionary(available.map { ($0.libraryPath, $0) }, uniquingKeysWith: { first, _ in first })
                }
                match = byPath?[queueTrackPaths[index]]
            }
            guard let match else { continue }
            tracks.append(match.withRowID(UUID()))
            originalIndices.append(index)
        }

        guard !tracks.isEmpty, tracks.count * 2 >= queueTrackPaths.count else { return nil }
        let preferred = restoredQueueIndex(in: tracks, originalIndices: originalIndices)
        for offset in tracks.indices {
            let index = (preferred + offset) % tracks.count
            let track = tracks[index]
            guard isReadable(track.url) else { continue }
            let sameTrack = (currentTrackId != nil && track.trackId == currentTrackId)
                || track.libraryPath == currentTrackPath
            return (tracks, index, sameTrack ? playbackPosition : 0)
        }
        return nil
    }

    var repeatModeEnum: RepeatMode {
        switch repeatMode {
        case "one": return .one
        case "all": return .all
        default: return .off
        }
    }

    // Helper to convert back to QueueSource enum
    var queueSourceEnum: PlaylistManager.QueueSource {
        switch queueSource {
        case "folder": return .folder
        case "playlist": return .playlist
        default: return .library
        }
    }

    func createUIState(from track: Track?) -> PlaybackUIState? {
        guard let track = track else { return nil }

        return PlaybackUIState(
            trackTitle: track.title,
            trackArtist: track.artist,
            trackAlbum: track.album,
            playbackPosition: playbackPosition,
            trackDuration: trackDuration,
            volume: volume
        )
    }
}

enum PlaybackStateError: Error {
    case incompatibleVersion
    case corruptedData
}
