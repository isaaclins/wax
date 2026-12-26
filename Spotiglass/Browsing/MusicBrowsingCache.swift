import Foundation

/// Where the browser keeps playlist lists, track lists and the library continuation index
/// between reads, whichever service they came from. Spotify keeps them on disk
/// (``SpotifyLocalCache``, its files and their format unchanged); Apple Music in memory
/// (``MemoryBrowsingCache``).
///
/// `Sendable`, so a long read runs off the main thread: the library continuation reads every
/// playlist's songs, a few files at once.
protocol MusicBrowsingCache: Sendable {
    /// On-disk playlist list and its age; used to skip a redundant `me/playlists` round-trip when the cache is still fresh.
    func loadPlaylistsBundle(now: Date) throws -> (playlists: [MusicPlaylistSummary], age: TimeInterval)?
    func savePlaylists(_ playlists: [MusicPlaylistSummary], cachedAt: Date) throws
    func loadTracks(playlistID: String, snapshotID: String, now: Date, maxAge: TimeInterval) throws
        -> [MusicPlaylistTrackItem]?
    func loadTracksIgnoringAge(playlistID: String, snapshotID: String) throws -> [MusicPlaylistTrackItem]?
    func saveTracks(_ tracks: [MusicPlaylistTrackItem], playlistID: String, snapshotID: String, cachedAt: Date) throws
    func invalidateTracks(playlistID: String) throws
    /// The index whatever its age; the caller asks the entry whether it is still fresh.
    func loadLibraryContinuationIndex() throws -> LibraryContinuationCacheEntry?
    func saveLibraryContinuationIndex(_ library: LibraryContinuationLibrary, cachedAt: Date) throws
    func invalidateLibraryContinuationIndex() throws
    /// `saveTracks` in two steps, see ``StagedCacheWrite``.
    func stageTracks(_ tracks: [MusicPlaylistTrackItem], playlistID: String, snapshotID: String, cachedAt: Date) throws
        -> StagedCacheWrite
    /// `saveLibraryContinuationIndex` in two steps, see ``StagedCacheWrite``.
    func stageLibraryContinuationIndex(_ library: LibraryContinuationLibrary, cachedAt: Date) throws
        -> StagedCacheWrite
}

/// A save whose slow part (encoding, writing the bytes) is done, off the main thread, and that
/// nothing can read yet. `commit` puts it in place and is quick: run it on the main thread, right
/// after checking that the data is still current. Invalidating a cache and clearing an account
/// happen there too, so neither can fall between the check and the write and be undone by it.
/// End every staged write with one of the two.
struct StagedCacheWrite: Sendable {
    let commit: @Sendable () throws -> Void
    let discard: @Sendable () -> Void
}

extension MusicBrowsingCache {
    func loadLibraryContinuationIndex() throws -> LibraryContinuationCacheEntry? { nil }
    func saveLibraryContinuationIndex(_: LibraryContinuationLibrary, cachedAt _: Date) throws {}
    func invalidateLibraryContinuationIndex() throws {}

    // A cache in memory has nothing slow to do ahead.
    func stageTracks(_ tracks: [MusicPlaylistTrackItem], playlistID: String, snapshotID: String, cachedAt: Date) throws
        -> StagedCacheWrite
    {
        StagedCacheWrite(
            commit: {
                try saveTracks(tracks, playlistID: playlistID, snapshotID: snapshotID, cachedAt: cachedAt)
            },
            discard: {}
        )
    }

    func stageLibraryContinuationIndex(_ library: LibraryContinuationLibrary, cachedAt: Date) throws
        -> StagedCacheWrite
    {
        StagedCacheWrite(
            commit: { try saveLibraryContinuationIndex(library, cachedAt: cachedAt) },
            discard: {}
        )
    }
}

extension SpotifyLocalCache: MusicBrowsingCache {}

/// Track lists kept in memory for this session only, for a service whose rows can't outlive it.
///
/// Apple Music's library artwork and playable songs are only valid while MusicKit's session
/// lives, so a disk copy would show blank covers and rows that don't play. Without any copy,
/// though, reopening a playlist read it again every time (#442). Bounded to `maxTracks` over all
/// playlists, least recently used first out; the playlist list is not kept. "Recently" is the
/// order of saves and loads, counted, never the clock: two uses on the same clock reading, or a
/// clock that steps back, would otherwise drop the playlist just opened (#565).
final class MemoryBrowsingCache: MusicBrowsingCache, @unchecked Sendable {
    static let maxTracks = 20_000

    private struct Entry {
        let tracks: CachedPlaylistTracks
        /// When this entry was last saved or loaded, in uses since launch.
        var lastUse: UInt64
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    /// Goes up by one on every save and load, under `lock`.
    private var useCount: UInt64 = 0
    private let maxTracks: Int

    init(maxTracks: Int = MemoryBrowsingCache.maxTracks) {
        self.maxTracks = maxTracks
    }

    func loadPlaylistsBundle(now: Date) throws -> (playlists: [MusicPlaylistSummary], age: TimeInterval)? { nil }
    func savePlaylists(_ playlists: [MusicPlaylistSummary], cachedAt: Date) throws {}

    func loadTracks(playlistID: String, snapshotID: String, now: Date, maxAge: TimeInterval) throws
        -> [MusicPlaylistTrackItem]?
    {
        lock.withLock {
            guard var entry = entries[playlistID],
                entry.tracks.isValid(forPlaylist: playlistID, snapshotID: snapshotID, now: now, maxAge: maxAge)
            else { return nil }
            entry.lastUse = nextUse()
            entries[playlistID] = entry
            return entry.tracks.tracks
        }
    }

    func loadTracksIgnoringAge(playlistID: String, snapshotID: String) throws -> [MusicPlaylistTrackItem]? {
        lock.withLock {
            guard var entry = entries[playlistID], entry.tracks.snapshotID == snapshotID else { return nil }
            entry.lastUse = nextUse()
            entries[playlistID] = entry
            return entry.tracks.tracks
        }
    }

    func saveTracks(_ tracks: [MusicPlaylistTrackItem], playlistID: String, snapshotID: String, cachedAt: Date) throws {
        lock.withLock {
            entries[playlistID] = Entry(
                tracks: CachedPlaylistTracks(
                    playlistID: playlistID, snapshotID: snapshotID, tracks: tracks, cachedAt: cachedAt),
                lastUse: nextUse()
            )
            var total = entries.values.reduce(0) { $0 + $1.tracks.tracks.count }
            while total > maxTracks, entries.count > 1,
                let oldest = entries.filter({ $0.key != playlistID }).min(by: { $0.value.lastUse < $1.value.lastUse })
            {
                total -= oldest.value.tracks.tracks.count
                entries[oldest.key] = nil
            }
        }
    }

    func invalidateTracks(playlistID: String) throws {
        lock.withLock { entries[playlistID] = nil }
    }

    /// The next use number. Callers hold `lock`.
    private func nextUse() -> UInt64 {
        useCount += 1
        return useCount
    }
}
