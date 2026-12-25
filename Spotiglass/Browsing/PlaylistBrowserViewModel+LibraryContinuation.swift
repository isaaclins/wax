import Foundation

private enum LibraryContinuationPolicy {
    static let cacheMaxAge: TimeInterval = 15 * 60
    static let queueLength = LibraryContinuationRanking.defaultLimit
    static let minimumUsefulLength = 3
    static let followedArtistPageLimit = 2
}

extension PlaylistBrowserViewModel {
    /// Invalidates both the persisted aggregate and any continuation already
    /// collecting it, so a mutation cannot be overwritten by an old result.
    func invalidateLibraryContinuationCache() {
        libraryContinuationGeneration += 1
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
            guard generation == libraryContinuationGeneration, !Task.isCancelled else { return }
            trackMutationToast = Self.failureToast(
                error, while: "loading the library to continue from",
                SpotiglassL10n.string("library.continuation.loadFailed"))
            return
        }
        guard generation == libraryContinuationGeneration, !Task.isCancelled else { return }
        let continuation = LibraryContinuationRanking.rank(
            seed: seed,
            library: collection.library,
            limit: LibraryContinuationPolicy.queueLength
        )
        guard !continuation.isEmpty else {
            // With sources that didn't load, "too little music" would be a guess: say what happened.
            trackMutationToast = .done(
                LocalizedText(
                    SpotiglassL10n.string(
                        collection.sourcesFailed ? "library.continuation.loadFailed" : "library.continuation.empty"
                    )))
            return
        }

        guard generation == libraryContinuationGeneration, !Task.isCancelled else { return }
        let result = await enqueue(continuation.map(\.uri))
        guard generation == libraryContinuationGeneration, !Task.isCancelled else { return }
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
    private func collectLibraryContinuation(
        seed: MusicTrack,
        generation: Int
    ) async throws -> (library: LibraryContinuationLibrary, sourcesFailed: Bool) {
        try checkLibraryContinuationIsCurrent(generation)
        if let cached = try? cache.loadLibraryContinuationIndex(
            now: now(),
            maxAge: LibraryContinuationPolicy.cacheMaxAge
        ), canUseCachedAggregate(cached, for: seed) {
            return (cached, false)
        }
        let stale = try? cache.loadLibraryContinuationIndexIgnoringAge()
        var failures = LibraryContinuationFailures()

        var playlists: [LibraryContinuationPlaylist] = []
        for summary in try await continuationPlaylistSummaries(failures: &failures) {
            try checkLibraryContinuationIsCurrent(generation)
            let tracks = try await continuationTracks(for: summary, stale: stale, failures: &failures)
            try checkLibraryContinuationIsCurrent(generation)
            if !tracks.isEmpty || hasCachedPlaylistTracks(for: summary) {
                playlists.append(
                    LibraryContinuationPlaylist(
                        id: summary.id,
                        tracks: tracks
                    )
                )
            }
        }

        try checkLibraryContinuationIsCurrent(generation)
        let savedTracks = try await continuationSavedTracks(stale: stale, failures: &failures)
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
                try? cache.saveLibraryContinuationIndex(collected, cachedAt: now())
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
        try? cache.saveLibraryContinuationIndex(collected, cachedAt: now())
        return (collected, false)
    }

    private func checkLibraryContinuationIsCurrent(_ generation: Int) throws {
        guard generation == libraryContinuationGeneration else { throw CancellationError() }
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

        if let cached = try? cache.loadPlaylistsBundle(now: now()), !cached.playlists.isEmpty {
            return orderedPlaylistSummaries(visible: cached.playlists, remaining: [])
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

    private func continuationTracks(
        for summary: MusicPlaylistSummary,
        stale: LibraryContinuationLibrary?,
        failures: inout LibraryContinuationFailures
    ) async throws -> [MusicTrack] {
        try Task.checkCancellation()
        if let cached = try? cache.loadTracksIgnoringAge(
            playlistID: summary.id,
            snapshotID: summary.snapshotID
        ) {
            return cached.compactMap(\.continuationTrack)
        }

        if case .playlist(let detail) = detailState.currentValue,
            detail.playlist.id == summary.id, !showsOnlyFirstPage(of: summary.id)
        {
            return detail.tracks.compactMap { $0.spotifyTrackForPinning() }
        }

        do {
            let fetched = try await api.playlistTracks(
                playlistID: summary.id,
                limit: 50,
                maxPages: 200
            )
            try? cache.saveTracks(
                fetched,
                playlistID: summary.id,
                snapshotID: summary.snapshotID,
                cachedAt: now()
            )
            return fetched.compactMap(\.continuationTrack)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            failures.logFailure(error, source: "a playlist's tracks")
            return stale?.playlists.first(where: { $0.id == summary.id })?.tracks ?? []
        }
    }

    private func hasCachedPlaylistTracks(for summary: MusicPlaylistSummary) -> Bool {
        (try? cache.loadTracksIgnoringAge(
            playlistID: summary.id,
            snapshotID: summary.snapshotID
        )) != nil
    }

    private func continuationSavedTracks(
        stale: LibraryContinuationLibrary?,
        failures: inout LibraryContinuationFailures
    ) async throws -> [MusicTrack] {
        try Task.checkCancellation()
        let playlistID = SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID
        let snapshotID = SpotiglassSidebarLibrary.likedSongsCacheSnapshotID
        if let cached = try? cache.loadTracksIgnoringAge(
            playlistID: playlistID,
            snapshotID: snapshotID
        ) {
            return cached.compactMap(\.continuationTrack)
        }

        do {
            let result = try await api.currentUserSavedTracks(limit: 50, maxPages: nil)
            try? cache.saveTracks(
                result.tracks,
                playlistID: playlistID,
                snapshotID: snapshotID,
                cachedAt: now()
            )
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
        generation: Int,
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
