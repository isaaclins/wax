import Foundation

private enum LibraryContinuationPolicy {
    static let cacheMaxAge: TimeInterval = 15 * 60
    static let queueLength = LibraryContinuationRanking.defaultLimit
    static let minimumUsefulLength = 3
    static let followedArtistPageLimit = 2
    /// Playlist files read at once. Decoding keeps a core busy, so one stays free for the app.
    static let playlistReaders = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount - 1))
}

/// What a running library continuation compares itself with.
struct LibraryContinuationGeneration: Equatable {
    /// Goes up when the account changes or signs out: the continuation is dropped.
    var account = 0
    /// Goes up when the library changes or a part of it is read again: the continuation is still
    /// queued, but what it collected is no longer saved.
    var library = 0
}

extension PlaylistBrowserViewModel {
    /// Drops the saved aggregate after the library changed or was read again, and keeps a
    /// continuation already collecting it from saving what it read before. That one is still
    /// queued: the app stays usable while it collects, so opening a page must not cost it.
    func invalidateLibraryContinuationCache() {
        libraryContinuationGeneration.library += 1
        try? cache.invalidateLibraryContinuationIndex()
    }

    /// Collects the user's available library material, ranks a continuation,
    /// and hands the ordered URIs to the playback queue. The queue closure is
    /// injected so this browser model never owns playback state or performs
    /// network work from the pure ranking function.
    func enqueueLibraryContinuation(
        from row: TrackRowViewModel,
        enqueue: @escaping ([String]) async -> QueueEnqueueResult
    ) async {
        guard !Task.isCancelled else { return }
        guard let seed = row.spotifyTrackForPinning() else {
            trackMutationToast = Self.failureToast(
                nil, while: "queueing more like a song that can't seed it", level: .info,
                SpotiglassL10n.string("library.continuation.unavailable"))
            return
        }
        let generation = libraryContinuationGeneration

        let collection: (library: LibraryContinuationLibrary, sourcesFailed: Bool)
        do {
            collection = try await collectLibraryContinuation(seed: seed, generation: generation)
        } catch is CancellationError {
            // Cancellation is intentionally silent: a cancelled menu action must
            // not rank, enqueue, or publish a misleading partial result.
            return
        } catch {
            // Each failed source was logged as it failed; this is what the listener is told.
            SpotiglassLog.info(.browsing, "Library continuation: nothing loaded, nothing queued")
            guard generation.account == libraryContinuationGeneration.account, !Task.isCancelled else { return }
            trackMutationToast = Self.failureToast(
                error, while: "loading the library to continue from",
                SpotiglassL10n.string("library.continuation.loadFailed"))
            return
        }
        guard generation.account == libraryContinuationGeneration.account, !Task.isCancelled else { return }
        let library = collection.library
        let continuation = await offMainThread {
            LibraryContinuationRanking.rank(
                seed: seed,
                library: library,
                limit: LibraryContinuationPolicy.queueLength
            )
        }
        guard generation.account == libraryContinuationGeneration.account, !Task.isCancelled else { return }
        guard !continuation.isEmpty else {
            // With sources that didn't load, "too little music" would be a guess: say what happened.
            trackMutationToast = .done(
                LocalizedText(
                    SpotiglassL10n.string(
                        collection.sourcesFailed ? "library.continuation.loadFailed" : "library.continuation.empty"
                    )))
            return
        }

        let result = await enqueue(continuation.map(\.uri))
        guard generation.account == libraryContinuationGeneration.account, !Task.isCancelled else { return }
        guard result.enqueued > 0 else {
            // QueueViewModel normally publishes its own detailed playback error.
            // Keep a localized browser message as a visible fallback for queue
            // implementations that cannot provide one.
            trackMutationToast = Self.failureToast(
                nil, while: "queueing the library continuation",
                SpotiglassL10n.string("library.continuation.queueFailed"))
            return
        }
        if result.enqueued < result.requested {
            trackMutationToast = .done(
                LocalizedText(
                    SpotiglassL10n.format(
                        "library.continuation.partial",
                        Int64(result.enqueued),
                        Int64(result.requested)
                    )))
        } else if continuation.count < LibraryContinuationPolicy.minimumUsefulLength {
            trackMutationToast = .done(
                LocalizedText(
                    SpotiglassL10n.format(
                        collection.sourcesFailed
                            ? "library.continuation.shortLoadFailed" : "library.continuation.short",
                        Int64(continuation.count)
                    )))
        } else {
            trackMutationToast = .done(
                LocalizedText(
                    SpotiglassL10n.format(
                        collection.sourcesFailed
                            ? "library.continuation.addedLoadFailed" : "library.continuation.added",
                        Int64(result.enqueued)
                    )))
        }
    }

    /// The library to continue from, and whether any source failed to load. A failed source is
    /// never saved as part of a fresh aggregate: offline, every source came back empty and that
    /// was kept for 15 minutes as "your library has too little music" (#595).
    ///
    /// Reading the caches, encoding the result and ranking it take seconds for a big library, so
    /// they run off the main thread. What decides stays here: after each of those steps the
    /// account is checked again before its result is used, and the library before it is saved.
    private func collectLibraryContinuation(
        seed: MusicTrack,
        generation: LibraryContinuationGeneration
    ) async throws -> (library: LibraryContinuationLibrary, sourcesFailed: Bool) {
        try checkLibraryContinuationIsCurrent(generation)
        let cache = cache
        // try?: an index that can't be read is collected again.
        let index = await offMainThread { try? cache.loadLibraryContinuationIndex() }
        try checkLibraryContinuationIsCurrent(generation)
        if let index, index.isValid(now: now(), maxAge: LibraryContinuationPolicy.cacheMaxAge),
            canUseCachedAggregate(index.library, for: seed)
        {
            return (index.library, false)
        }
        let stale = index?.library
        var failures = LibraryContinuationFailures()

        var playlists: [LibraryContinuationPlaylist] = []
        let summaries = try await continuationPlaylistSummaries(failures: &failures)
        try checkLibraryContinuationIsCurrent(generation)
        let cachedTracks = try await cachedPlaylistTracks(for: summaries, generation: generation)
        for summary in summaries {
            var tracks = cachedTracks[summary.id]
            if tracks == nil {
                try checkLibraryContinuationIsCurrent(generation)
                tracks = try await uncachedPlaylistTracks(
                    for: summary, stale: stale, generation: generation, failures: &failures)
                try checkLibraryContinuationIsCurrent(generation)
            }
            if let tracks {
                playlists.append(
                    LibraryContinuationPlaylist(
                        id: summary.id,
                        tracks: tracks
                    )
                )
            }
        }

        try checkLibraryContinuationIsCurrent(generation)
        let savedTracks = try await continuationSavedTracks(
            stale: stale, generation: generation, failures: &failures)
        try checkLibraryContinuationIsCurrent(generation)
        let topTracks = try await continuationTopTracks(stale: stale, failures: &failures)
        try checkLibraryContinuationIsCurrent(generation)
        let topArtists = try await continuationTopArtists(stale: stale, failures: &failures)
        try checkLibraryContinuationIsCurrent(generation)
        let followedArtists = try await continuationFollowedArtists(stale: stale, failures: &failures)
        try checkLibraryContinuationIsCurrent(generation)
        let artistTopTrackCollection = try await continuationArtistTopTracks(
            seed: seed,
            stale: stale,
            generation: generation,
            failures: &failures
        )

        try checkLibraryContinuationIsCurrent(generation)
        let collected = LibraryContinuationLibrary(
            savedTracks: savedTracks,
            playlists: playlists,
            topTracks: topTracks,
            topArtists: topArtists,
            followedArtists: followedArtists,
            artistTopTracks: artistTopTrackCollection.tracks,
            artistTopTrackArtistIDs: artistTopTrackCollection.artistIDs
        )
        try checkLibraryContinuationIsCurrent(generation)
        if hasTracks(collected) {
            // Even a stale aggregate can have been refreshed from per-source
            // caches, so keep the combined result for the next invocation, but
            // only when every source answered: a failed one is asked again.
            if !failures.any {
                try await saveLibraryContinuationIndex(collected, generation: generation)
            }
            return (collected, failures.any)
        }
        // A transient failure across every endpoint should not throw away a
        // previously usable index. It is still honest because the ranker will
        // return only tracks present in that cached index.
        if let stale { return (stale, failures.any) }
        if let error = failures.first {
            // Nothing loaded because the sources failed, not because the library is empty.
            throw error
        }
        // Cache an empty, successfully attempted collection too. This prevents
        // an actually empty library from triggering a full crawl on every menu
        // invocation; mutations and playlist refreshes invalidate this entry.
        try await saveLibraryContinuationIndex(collected, generation: generation)
        return (collected, false)
    }

    private func saveLibraryContinuationIndex(
        _ library: LibraryContinuationLibrary, generation: LibraryContinuationGeneration
    ) async throws {
        let cache = cache
        let cachedAt = now()
        try await saveIfStillCurrent(generation) {
            try cache.stageLibraryContinuationIndex(library, cachedAt: cachedAt)
        }
    }

    /// Prepares a save off the main thread and puts it in place here, only when nothing
    /// invalidated the collection meanwhile. A cache that can't be written costs the next
    /// invocation another crawl, not this one.
    private func saveIfStillCurrent(
        _ generation: LibraryContinuationGeneration,
        _ stage: @escaping @Sendable () throws -> StagedCacheWrite
    ) async throws {
        // try?: as above, what can't be written is collected again.
        let staged = await offMainThread { try? stage() }
        do {
            try checkLibraryContinuationIsCurrent(generation)
        } catch {
            staged?.discard()
            throw error
        }
        guard generation == libraryContinuationGeneration else {
            staged?.discard()
            return
        }
        // try?: as above.
        try? staged?.commit()
    }

    private func checkLibraryContinuationIsCurrent(_ generation: LibraryContinuationGeneration) throws {
        guard generation.account == libraryContinuationGeneration.account else { throw CancellationError() }
        try Task.checkCancellation()
    }

    private func canUseCachedAggregate(
        _ library: LibraryContinuationLibrary,
        for seed: MusicTrack
    ) -> Bool {
        let seedArtistIDs = Set(seedArtistIDs(for: seed))
        guard !library.artistTopTracks.isEmpty || !library.artistTopTrackArtistIDs.isEmpty else {
            // No breadth data was collected (for example, a track with no
            // artist IDs), so the core library index is still reusable.
            return true
        }
        return !seedArtistIDs.isEmpty
            && seedArtistIDs == Set(library.artistTopTrackArtistIDs)
    }

    private func seedArtistIDs(for seed: MusicTrack) -> [String] {
        var artistIDs: [String] = []
        var seen: Set<String> = []
        for rawID in seed.artistRefs.map(\.id) {
            let artistID = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !artistID.isEmpty, seen.insert(artistID).inserted else { continue }
            artistIDs.append(artistID)
        }
        return artistIDs
    }

    private func continuationPlaylistSummaries(
        failures: inout LibraryContinuationFailures
    ) async throws -> [MusicPlaylistSummary] {
        let loadedSummaries = orderedPlaylistSummaries(
            visible: visiblePlaylists.compactMap { playlistsByID[$0.id] },
            remaining: playlistsByID.values
        )
        if !loadedSummaries.isEmpty {
            return loadedSummaries
        }

        let cache = cache
        let readAt = now()
        // try?: a list that can't be read is fetched instead.
        let cachedPlaylists = await offMainThread { try? cache.loadPlaylistsBundle(now: readAt)?.playlists }
        try Task.checkCancellation()
        if let cachedPlaylists, !cachedPlaylists.isEmpty {
            return orderedPlaylistSummaries(visible: cachedPlaylists, remaining: [])
        }

        do {
            let fetched = try await api.currentUserPlaylists(limit: 50)
            try? cache.savePlaylists(fetched, cachedAt: now())
            return orderedPlaylistSummaries(visible: fetched, remaining: [])
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            failures.logFailure(error, source: "playlists")
            return []
        }
    }

    private func orderedPlaylistSummaries(
        visible: [MusicPlaylistSummary],
        remaining: some Collection<MusicPlaylistSummary>
    ) -> [MusicPlaylistSummary] {
        var ordered: [MusicPlaylistSummary] = []
        var seen: Set<String> = []
        for summary in visible where seen.insert(summary.id).inserted {
            ordered.append(summary)
        }
        for summary in remaining.sorted(by: { $0.id < $1.id }) where seen.insert(summary.id).inserted {
            ordered.append(summary)
        }
        return ordered
    }

    /// The songs of every playlist that has them in the cache, by playlist ID. A few files are
    /// read at once, and after each one a cancelled collection, or one for another account, stops.
    private func cachedPlaylistTracks(
        for summaries: [MusicPlaylistSummary],
        generation: LibraryContinuationGeneration
    ) async throws -> [String: [MusicTrack]] {
        let cache = cache
        return try await withThrowingTaskGroup(of: (id: String, tracks: [MusicTrack]?).self) { group in
            var tracksByID: [String: [MusicTrack]] = [:]
            var waiting = summaries.makeIterator()
            func read(
                _ summary: MusicPlaylistSummary,
                in group: inout ThrowingTaskGroup<(id: String, tracks: [MusicTrack]?), Error>
            ) {
                group.addTask {
                    try Task.checkCancellation()
                    return (
                        summary.id,
                        cachedContinuationTracks(in: cache, playlistID: summary.id, snapshotID: summary.snapshotID)
                    )
                }
            }
            for _ in 0..<LibraryContinuationPolicy.playlistReaders {
                if let summary = waiting.next() { read(summary, in: &group) }
            }
            while let (id, tracks) = try await group.next() {
                try checkLibraryContinuationIsCurrent(generation)
                tracksByID[id] = tracks
                if let summary = waiting.next() { read(summary, in: &group) }
            }
            return tracksByID
        }
    }

    /// The songs of a playlist that wasn't in the cache; `nil` when nothing knows them.
    private func uncachedPlaylistTracks(
        for summary: MusicPlaylistSummary,
        stale: LibraryContinuationLibrary?,
        generation: LibraryContinuationGeneration,
        failures: inout LibraryContinuationFailures
    ) async throws -> [MusicTrack]? {
        // Loading the playlists before this one can take minutes, and it may have been opened since.
        let cache = cache
        let savedSince = await offMainThread {
            cachedContinuationTracks(in: cache, playlistID: summary.id, snapshotID: summary.snapshotID)
        }
        try checkLibraryContinuationIsCurrent(generation)
        if let savedSince { return savedSince }

        if case .playlist(let detail) = detailState.currentValue,
            detail.playlist.id == summary.id, !showsOnlyFirstPage(of: summary.id)
        {
            let shown = detail.tracks.compactMap { $0.spotifyTrackForPinning() }
            return shown.isEmpty ? nil : shown
        }

        // Compared with the moment this playlist is asked for: a page opened before that says
        // nothing about these songs, and they are worth keeping.
        let asked = libraryContinuationGeneration
        do {
            let fetched = try await api.playlistTracks(
                playlistID: summary.id,
                limit: 50,
                maxPages: 200
            )
            let cachedAt = now()
            try await saveIfStillCurrent(asked) {
                try cache.stageTracks(
                    fetched,
                    playlistID: summary.id,
                    snapshotID: summary.snapshotID,
                    cachedAt: cachedAt
                )
            }
            return fetched.compactMap(\.continuationTrack)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            failures.logFailure(error, source: "a playlist's tracks")
            let staleTracks = stale?.playlists.first(where: { $0.id == summary.id })?.tracks ?? []
            return staleTracks.isEmpty ? nil : staleTracks
        }
    }

    private func continuationSavedTracks(
        stale: LibraryContinuationLibrary?,
        generation: LibraryContinuationGeneration,
        failures: inout LibraryContinuationFailures
    ) async throws -> [MusicTrack] {
        try Task.checkCancellation()
        let playlistID = SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID
        let snapshotID = SpotiglassSidebarLibrary.likedSongsCacheSnapshotID
        let cache = cache
        let cached = await offMainThread {
            cachedContinuationTracks(in: cache, playlistID: playlistID, snapshotID: snapshotID)
        }
        try checkLibraryContinuationIsCurrent(generation)
        if let cached { return cached }

        let asked = libraryContinuationGeneration  // as for a playlist
        do {
            let result = try await api.currentUserSavedTracks(limit: 50, maxPages: nil)
            let cachedAt = now()
            try await saveIfStillCurrent(asked) {
                try cache.stageTracks(
                    result.tracks,
                    playlistID: playlistID,
                    snapshotID: snapshotID,
                    cachedAt: cachedAt
                )
            }
            return result.tracks.compactMap(\.continuationTrack)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            failures.logFailure(error, source: "saved tracks")
            return stale?.savedTracks ?? []
        }
    }

    private func continuationTopTracks(
        stale: LibraryContinuationLibrary?,
        failures: inout LibraryContinuationFailures
    ) async throws -> [MusicTrack] {
        try Task.checkCancellation()
        if !homeTopTrackData.isEmpty {
            return homeTopTrackData
        }
        if let staleTracks = stale?.topTracks, !staleTracks.isEmpty {
            return staleTracks
        }
        do {
            return try await api.topTracks(
                limit: 50,
                timeRange: .shortTerm,
                cacheMode: .freshOnly
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            failures.logFailure(error, source: "top tracks")
            return []
        }
    }

    private func continuationTopArtists(
        stale: LibraryContinuationLibrary?,
        failures: inout LibraryContinuationFailures
    ) async throws -> [MusicArtist] {
        try Task.checkCancellation()
        if let staleArtists = stale?.topArtists, !staleArtists.isEmpty {
            return staleArtists
        }
        do {
            return try await api.topArtists(
                limit: 50,
                timeRange: .shortTerm,
                cacheMode: .freshOnly
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            failures.logFailure(error, source: "top artists")
            return []
        }
    }

    private func continuationFollowedArtists(
        stale: LibraryContinuationLibrary?,
        failures: inout LibraryContinuationFailures
    ) async throws -> [MusicArtist] {
        try Task.checkCancellation()
        if let staleArtists = stale?.followedArtists, !staleArtists.isEmpty {
            return staleArtists
        }
        do {
            return try await api.followedArtists(
                limit: 50,
                maxPages: LibraryContinuationPolicy.followedArtistPageLimit
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            failures.logFailure(error, source: "followed artists")
            return []
        }
    }

    private func continuationArtistTopTracks(
        seed: MusicTrack,
        stale: LibraryContinuationLibrary?,
        generation: LibraryContinuationGeneration,
        failures: inout LibraryContinuationFailures
    ) async throws -> (tracks: [MusicTrack], artistIDs: [String]) {
        try checkLibraryContinuationIsCurrent(generation)
        let artistIDs = seedArtistIDs(for: seed)
        guard !artistIDs.isEmpty else { return ([], []) }

        if let stale,
            Set(stale.artistTopTrackArtistIDs) == Set(artistIDs)
        {
            return (stale.artistTopTracks, stale.artistTopTrackArtistIDs)
        }

        var tracks: [MusicTrack] = []
        var loadedArtistIDs: [String] = []
        var seenKeys: Set<String> = []
        for artistID in artistIDs {
            try checkLibraryContinuationIsCurrent(generation)
            do {
                let fetched = try await api.artistTopTracks(
                    id: artistID,
                    market: nil,
                    cacheMode: .freshOnly
                )
                try checkLibraryContinuationIsCurrent(generation)
                loadedArtistIDs.append(artistID)
                for track in fetched {
                    let key: String
                    if let linkedFromID = track.linkedFromID?.trimmingCharacters(in: .whitespacesAndNewlines),
                        !linkedFromID.isEmpty
                    {
                        key = linkedFromID
                    } else {
                        key = MusicPlayableURI.canonical(track.uri) ?? track.id
                    }
                    guard seenKeys.insert(key).inserted else { continue }
                    tracks.append(track)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // One artist's optional breadth data should not prevent the
                // other credited artists from contributing a signal. The
                // failed ID is left out of the cache scope so it is retried, and the
                // collection isn't saved as fresh: with every artist failing, both
                // lists came out empty and the cache took that as complete (#595).
                failures.logFailure(error, source: "an artist's top tracks")
                continue
            }
        }
        return (tracks, loadedArtistIDs)
    }

    private func hasTracks(_ library: LibraryContinuationLibrary) -> Bool {
        !library.savedTracks.isEmpty
            || library.playlists.contains { !$0.tracks.isEmpty }
            || !library.topTracks.isEmpty
    }
}

/// Runs blocking work (disk, JSON, ranking) on a background thread. The caller waits for it, so
/// nothing is still running once the continuation returned.
@concurrent
private func offMainThread<Value: Sendable>(_ work: @Sendable () throws -> Value) async rethrows -> Value {
    try work()
}

/// A playlist's playable songs from the cache whatever its age, or `nil` without a readable entry
/// for this snapshot. Blocks on the disk: call it off the main thread.
private func cachedContinuationTracks(
    in cache: any MusicBrowsingCache,
    playlistID: String,
    snapshotID: String
) -> [MusicTrack]? {
    // try?: a file that can't be read counts as missing, and the playlist is loaded from elsewhere.
    let cached = try? cache.loadTracksIgnoringAge(playlistID: playlistID, snapshotID: snapshotID)
    return cached?.compactMap(\.continuationTrack)
}

/// The sources of a library continuation that failed to load, so a failure is never taken for
/// an empty library (#595).
private struct LibraryContinuationFailures {
    private(set) var first: Error?

    var any: Bool { first != nil }

    mutating func logFailure(_ error: Error, source: String) {
        if first == nil { first = error }
        SpotiglassLog.error(.browsing, "Library continuation: \(source) didn't load: \(SpotiglassLog.describe(error))")
    }
}
