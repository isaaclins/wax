import Foundation
import XCTest

@testable import Spotiglass

/// Runs `body` on the main thread and waits for it. Safe from the cache's calls: the view model
/// awaits them, so the main thread is free. A read back on the main thread fails the test first.
func onMainThread(_ body: @MainActor () -> Void) {
    guard !Thread.isMainThread else { return XCTFail("the cache was used on the main thread") }
    DispatchQueue.main.sync { MainActor.assumeIsolated(body) }
}

final class FirstCall: @unchecked Sendable {
    private let lock = NSLock()
    private var isTaken = false

    func take() -> Bool {
        lock.withLock {
            defer { isTaken = true }
            return !isTaken
        }
    }
}

/// The cache on disk, noting which slow calls came on the main thread.
final class WatchedDiskCache: MusicBrowsingCache, @unchecked Sendable {
    let disk: SpotifyLocalCache
    /// Called off the main thread, after the bytes are written and before they are put in place.
    /// Both closures are set before the cache is used.
    var onStaged: (@Sendable (String) -> Void)?
    /// Called where the read ran, after the songs were decoded and before they are handed back.
    var onTracksRead: (@Sendable () -> Void)?

    private let lock = NSLock()
    private var readCounts: [String: Int] = [:]
    private var onMain: [String] = []
    private var stagedNames: [String] = []
    private var trackReadCount = 0

    init(_ disk: SpotifyLocalCache) {
        self.disk = disk
    }

    var slowWorkOnMainThread: [String] { lock.withLock { onMain } }
    var staged: [String] { lock.withLock { stagedNames } }
    var trackReads: Int { lock.withLock { trackReadCount } }
    func reads(_ name: String) -> Int { lock.withLock { readCounts[name, default: 0] } }

    private func note(read name: String) {
        let isMain = Thread.isMainThread
        lock.withLock {
            readCounts[name, default: 0] += 1
            if isMain { onMain.append("read \(name)") }
        }
    }

    private func note(encoded name: String) {
        let isMain = Thread.isMainThread
        lock.withLock { if isMain { onMain.append("encoded \(name)") } }
    }

    func loadPlaylistsBundle(now: Date) throws -> (playlists: [MusicPlaylistSummary], age: TimeInterval)? {
        note(read: "playlists")
        return try disk.loadPlaylistsBundle(now: now)
    }

    func savePlaylists(_ playlists: [MusicPlaylistSummary], cachedAt: Date) throws {
        try disk.savePlaylists(playlists, cachedAt: cachedAt)
    }

    func loadTracksBundle(playlistID: String, snapshotID: String, now: Date) throws
        -> (tracks: [MusicPlaylistTrackItem], age: TimeInterval)?
    {
        note(read: playlistID)
        lock.withLock { trackReadCount += 1 }
        let saved = try disk.loadTracksBundle(playlistID: playlistID, snapshotID: snapshotID, now: now)
        onTracksRead?()
        return saved
    }

    func saveTracks(_ tracks: [MusicPlaylistTrackItem], playlistID: String, snapshotID: String, cachedAt: Date) throws {
        note(encoded: playlistID)
        try disk.saveTracks(tracks, playlistID: playlistID, snapshotID: snapshotID, cachedAt: cachedAt)
    }

    func invalidateTracks(playlistID: String) throws {
        try disk.invalidateTracks(playlistID: playlistID)
    }

    func loadLibraryContinuationIndex() throws -> LibraryContinuationCacheEntry? {
        note(read: "index")
        return try disk.loadLibraryContinuationIndex()
    }

    func saveLibraryContinuationIndex(_ library: LibraryContinuationLibrary, cachedAt: Date) throws {
        note(encoded: "index")
        try disk.saveLibraryContinuationIndex(library, cachedAt: cachedAt)
    }

    func invalidateLibraryContinuationIndex() throws {
        try disk.invalidateLibraryContinuationIndex()
    }

    func stageTracks(_ tracks: [MusicPlaylistTrackItem], playlistID: String, snapshotID: String, cachedAt: Date) throws
        -> StagedCacheWrite
    {
        note(encoded: playlistID)
        return didStage(
            playlistID,
            try disk.stageTracks(tracks, playlistID: playlistID, snapshotID: snapshotID, cachedAt: cachedAt))
    }

    func stageLibraryContinuationIndex(_ library: LibraryContinuationLibrary, cachedAt: Date) throws
        -> StagedCacheWrite
    {
        note(encoded: "index")
        return didStage("index", try disk.stageLibraryContinuationIndex(library, cachedAt: cachedAt))
    }

    private func didStage(_ name: String, _ write: StagedCacheWrite) -> StagedCacheWrite {
        lock.withLock { stagedNames.append(name) }
        onStaged?(name)
        return write
    }
}
