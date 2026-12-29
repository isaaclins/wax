import Foundation

/// A playlist's songs as the cache has them, however old.
typealias SavedTracks = (tracks: [MusicPlaylistTrackItem], age: TimeInterval)

/// Saved songs read before their page opens, so opening it doesn't read the file again.
struct SavedTracksReadAhead {
    let playlistID: String
    let snapshotID: String
    /// ``PlaylistBrowserViewModel/lastSavedTracksChange`` when they were read.
    let change: Int?
    let saved: SavedTracks
}

/// The songs of playlists and Liked Songs in the cache. Decoding or encoding 5,000 of them takes
/// tens of milliseconds, so both happen off the main thread (#1487), and what changes on the main
/// thread meanwhile wins.
extension PlaylistBrowserViewModel {
    /// The songs saved for a playlist or Liked Songs, whatever their age; `nil` when none are, or
    /// when the account left meanwhile. The caller checks that its page is still the one open.
    func savedTracks(playlistID: String, snapshotID: String) async -> SavedTracks? {
        if let ahead = savedTracksReadAhead, ahead.playlistID == playlistID, ahead.snapshotID == snapshotID {
            savedTracksReadAhead = nil
            if ahead.change == lastSavedTracksChange[playlistID] { return ahead.saved }
        }
        let account = libraryContinuationGeneration.account
        let cache = cache
        while true {
            // A page opened again within a save would show the songs from before it, and count as
            // just read from the service.
            let save = trackSaves[playlistID]
            await save?.value
            let change = lastSavedTracksChange[playlistID]
            let readAt = now()
            let saved = await offMainThread {
                // try?: an unreadable cache entry is a miss; the songs load from the service instead.
                try? cache.loadTracksBundle(playlistID: playlistID, snapshotID: snapshotID, now: readAt)
            }
            guard account == libraryContinuationGeneration.account, !Task.isCancelled else { return nil }
            // Saved or deleted during the read, or a save began: what it found may be from before that.
            if change == lastSavedTracksChange[playlistID], save == trackSaves[playlistID] { return saved }
        }
    }

    /// Saves songs the service just listed. The save goes on when the caller is cancelled, and is
    /// dropped when the songs were deleted from the cache (an edit), saved by a later call or the
    /// account left before it was ready.
    @discardableResult
    func startSavingTracks(
        _ tracks: [MusicPlaylistTrackItem], playlistID: String, snapshotID: String
    ) -> Task<Void, Never> {
        savedTracksChangeCount += 1
        let change = savedTracksChangeCount
        let account = libraryContinuationGeneration.account
        let cache = cache
        let cachedAt = now()
        let save = Task {
            let staged = await offMainThread {
                // try?: a cache that can't be written only means the next load asks the service.
                try? cache.stageTracks(tracks, playlistID: playlistID, snapshotID: snapshotID, cachedAt: cachedAt)
            }
            guard account == libraryContinuationGeneration.account,
                change > lastSavedTracksChange[playlistID, default: 0]
            else {
                staged?.discard()
                return
            }
            if let staged {
                // try?: as above.
                try? staged.commit()
                lastSavedTracksChange[playlistID] = change
            }
            // Only now: an index collected before the new songs were in place lacks them.
            invalidateLibraryContinuationCache()
        }
        trackSaves[playlistID] = save
        return save
    }

    /// Deletes a playlist's saved songs, also those a save that began earlier is about to put there.
    func deleteSavedTracks(playlistID: String) {
        savedTracksChangeCount += 1
        lastSavedTracksChange[playlistID] = savedTracksChangeCount
        // try?: songs that can't be deleted are replaced by the next read of the playlist.
        try? cache.invalidateTracks(playlistID: playlistID)
    }
}

/// Runs blocking work (disk, JSON, ranking) on a background thread. The caller waits for it, so
/// nothing is still running once it returned.
@concurrent
func offMainThread<Value: Sendable>(_ work: @Sendable () throws -> Value) async rethrows -> Value {
    try work()
}
