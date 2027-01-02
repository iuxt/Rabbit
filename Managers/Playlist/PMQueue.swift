//
// PlaylistManager class extension
//
// This extension contains methods managing playback queue.
//

import Foundation

extension PlaylistManager {
    private func isSameTrack(_ lhs: Track, _ rhs: Track) -> Bool {
        if let lhsId = lhs.trackId, let rhsId = rhs.trackId {
            return lhsId == rhsId
        }

        return lhs.libraryPath == rhs.libraryPath
    }

    func createLibraryQueue() {
        // A navigation command during startup has no queue to navigate yet.
        // Even publishing [] would advance queueRevision and cancel restoration.
        guard audioPlayer?.restoredUITrack == nil,
              let library = libraryManager, !library.tracks.isEmpty else { return }
        currentQueue = library.tracks
        currentPlaylist = nil
        currentQueueSource = .library
        Logger.info("Created playback queue from library")
        if isShuffleEnabled {
            shuffleCurrentQueue()
            Logger.info("Shuffled the playback queue")
        }
    }

    func clearQueue() {
        currentQueue.removeAll()
        currentQueueIndex = -1
        currentPlaylist = nil
        audioPlayer?.stop()
        audioPlayer?.restoredUITrack = nil
        audioPlayer?.currentTrack = nil
        Logger.info("Cleared playback queue")
    }

    func playNext(_ track: Track) {
        enqueue([track], playNext: true)
    }

    func addToQueue(_ track: Track) {
        enqueue([track], playNext: false)
    }

    /// Batch the entire edit so Combine sees one queue change and the engine
    /// never primes an intermediate successor. Preserve the order of selection.
    func enqueue(_ tracks: [Track], playNext: Bool) {
        guard let first = tracks.first else { return }
        let queue = currentQueue
        guard !queue.isEmpty, !playNext || queue.indices.contains(currentQueueIndex) else {
            playTrack(first, fromTracks: tracks)
            return
        }

        // Track IDs are available for library rows. When the selection includes
        // an unindexed file, use the virtual library path for both collections.
        if tracks.contains(where: { $0.trackId == nil }) || queue.contains(where: { $0.trackId == nil }) {
            enqueue(tracks, in: queue, playNext: playNext, key: { $0.libraryPath })
        } else {
            enqueue(tracks, in: queue, playNext: playNext, key: { $0.trackId })
        }
    }

    private func enqueue<Key: Hashable>(
        _ tracks: [Track], in queue: [Track], playNext: Bool, key: (Track) -> Key
    ) {
        guard playNext else {
            var seen = Set(queue.map(key))
            let additions = tracks.filter { seen.insert(key($0)).inserted }
            if !additions.isEmpty { currentQueue = queue + additions }
            return
        }

        let playing = key(queue[currentQueueIndex])
        var destinations: [Key: Int] = [:]
        var upcoming: [Track] = []
        for track in tracks {
            let identity = key(track)
            guard identity != playing, destinations[identity] == nil else { continue }
            destinations[identity] = upcoming.count
            upcoming.append(track)
        }
        guard !upcoming.isEmpty else { return }

        var remaining: [Track] = []
        remaining.reserveCapacity(queue.count + upcoming.count)
        var anchor = currentQueueIndex
        for (index, track) in queue.enumerated() {
            if let destination = destinations.removeValue(forKey: key(track)) {
                // Move one occurrence with its own row ID. Other occurrences
                // of this track in an imported playlist keep their positions.
                upcoming[destination] = track
                if index < currentQueueIndex { anchor -= 1 }
            } else {
                remaining.append(track)
            }
        }
        remaining.insert(contentsOf: upcoming, at: anchor + 1)
        currentQueueIndex = anchor
        currentQueue = remaining
    }

    /// 追加单曲到现有播放队列并立即播放：若曲目已在队列中，则直接跳到它
    /// 播放，不重复添加。保留 `currentPlaylist` / `currentQueueSource`，原队列
    /// 剩余曲目继续按既有顺序播放。用于「搜索结果中点播不打断当前队列」。
    func playTrackByAppendingToQueue(_ track: Track) {
        if let existingIndex = currentQueue.firstIndex(where: { isSameTrack($0, track) }) {
            currentQueueIndex = existingIndex
        } else if currentQueue.isEmpty {
            currentQueue = [track]
            currentQueueIndex = 0
        } else {
            currentQueue.append(track)
            currentQueueIndex = currentQueue.count - 1
        }

        audioPlayer?.playTrack(track)
        audioPlayer?.updateNowPlayingInfo()
        Logger.info("Played track by appending to existing queue: \(track.url)")
    }

    func removeFromQueue(at index: Int) {
        guard index >= 0 && index < currentQueue.count else { return }

        if index == currentQueueIndex {
            return
        }

        currentQueue.remove(at: index)
        Logger.info("Remove track from playback queue")

        if index < currentQueueIndex {
            currentQueueIndex -= 1
        }
    }

    /// Called only after a file move succeeds. Keep the playing entry anchored
    /// while removing every queued copy of a different, now-unavailable track.
    func removeTrashedTrackFromQueue(_ track: Track) {
        for index in currentQueue.indices.reversed()
        where isSameTrack(currentQueue[index], track) {
            if index == currentQueueIndex { currentQueueIndex = -1 }
            removeFromQueue(at: index)
        }
    }

    /// A scan may have replaced a whole-file track with CUE segments. Only
    /// discard the original snapshot, never a relocated row with the same ID.
    func discardStaleTrack(_ track: Track) {
        func stale(_ item: Track) -> Bool {
            item.trackId == track.trackId && item.libraryPath == track.libraryPath
        }
        if let current = audioPlayer?.currentTrack, stale(current) { audioPlayer?.stop() }
        for index in currentQueue.indices.reversed() where stale(currentQueue[index]) {
            if index == currentQueueIndex { currentQueueIndex = -1 }
            removeFromQueue(at: index)
        }
    }

    func moveInQueue(from sourceIndex: Int, to destinationIndex: Int) {
        guard sourceIndex >= 0, sourceIndex < currentQueue.count,
              destinationIndex >= 0, destinationIndex < currentQueue.count,
              sourceIndex != destinationIndex else { return }

        let track = currentQueue.remove(at: sourceIndex)
        currentQueue.insert(track, at: destinationIndex)

        if sourceIndex == currentQueueIndex {
            currentQueueIndex = destinationIndex
        } else if sourceIndex < currentQueueIndex && destinationIndex >= currentQueueIndex {
            currentQueueIndex -= 1
        } else if sourceIndex > currentQueueIndex && destinationIndex <= currentQueueIndex {
            currentQueueIndex += 1
        }
        Logger.info("Moved track in playback queue")
    }

    func playFromQueue(at index: Int) {
        guard index >= 0 && index < currentQueue.count else { return }

        currentQueueIndex = index
        let track = currentQueue[index]
        audioPlayer?.playTrack(track)
    }

    internal func shuffleCurrentQueue() {
        guard !currentQueue.isEmpty else { return }

        var queue = currentQueue
        // The same song can occur more than once. Anchor the occurrence under
        // the cursor and keep every queue row, including its original ID.
        let currentIndex = audioPlayer?.currentTrack.flatMap { track in
            if queue.indices.contains(currentQueueIndex), isSameTrack(queue[currentQueueIndex], track) {
                return currentQueueIndex
            }
            return queue.firstIndex { isSameTrack($0, track) }
        }
        if let currentIndex {
            queue.swapAt(0, currentIndex)
            queue[1...].shuffle()
        } else {
            queue.shuffle()
        }
        currentQueue = queue
        currentQueueIndex = 0
        Logger.info("Shuffled the playback queue")
    }
}
