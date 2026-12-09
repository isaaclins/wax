import Foundation

/// Add to Queue and Go to Artist for a whole playlist or album from its right-click menu (#1068).
/// Play and Shuffle need no songs here: they start the playlist or album itself, as its page does.
extension PlaylistBrowserViewModel {
    /// The most songs one Add to Queue puts in. Spotify takes one request per song, so a
    /// 2,000-song playlist was thousands of requests over minutes from one click; past this the
    /// line says only the first ones went in.
    static let collectionQueueLimit = 100

    /// Puts every song of the playlist or album after what is queued, in its own order, and says
    /// in one line how it went. The queue is handed in, so the browser never owns playback.
    /// `queueRefusal` is the queue's own words for why it took nothing (no player, nothing
    /// loaded, rate limited); the queue panel shows them, but it is often closed.
    func enqueueCollection(
        _ collection: PlayableCollection,
        enqueue: @escaping ([String]) async -> QueueEnqueueResult,
        queueRefusal: @escaping () -> String? = { nil }
    ) async {
        // The songs may come from the service: say at once that the click arrived.
        trackMutationToast = .done(
            LocalizedText(SpotiglassL10n.format("browser.collection.queue.adding", collection.title)))
        let uris: [String]
        do {
            uris = try await playableURIs(of: collection)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            trackMutationToast = Self.failureToast(
                error, while: "loading \(collection.kind == .album ? "an album" : "a playlist")'s songs to queue them",
                context: [.private("collection", collection.id)],
                SpotiglassL10n.format("browser.collection.queue.loadFailed", collection.title))
            return
        }
        guard !Task.isCancelled else { return }
        guard !uris.isEmpty else {
            trackMutationToast = .done(
                LocalizedText(SpotiglassL10n.format("browser.collection.queue.nothing", collection.title)))
            return
        }
        let queued = Array(uris.prefix(Self.collectionQueueLimit))
        let result = await enqueue(queued)
        guard !Task.isCancelled else { return }
        guard result.enqueued > 0 else {
            // The queue logged why; this only says it where the click was.
            trackMutationToast = Self.failureToast(
                nil, while: "queueing a playlist or album the queue took nothing of", level: .info,
                queueRefusal() ?? SpotiglassL10n.format("browser.collection.queue.failed", collection.title))
            return
        }
        if result.enqueued < result.requested {
            trackMutationToast = .done(
                LocalizedText(
                    SpotiglassL10n.format(
                        "browser.collection.queue.partial",
                        Int64(result.enqueued),
                        Int64(result.requested),
                        collection.title
                    )))
        } else if uris.count > queued.count {
            trackMutationToast = .done(
                LocalizedText(
                    SpotiglassL10n.format(
                        "browser.collection.queue.firstOnly",
                        Int64(result.enqueued),
                        collection.title,
                        Int64(uris.count)
                    )))
        } else if result.enqueued == 1 {
            trackMutationToast = .done(
                LocalizedText(SpotiglassL10n.format("browser.collection.queue.added.one", collection.title)))
        } else {
            trackMutationToast = .done(
                LocalizedText(
                    SpotiglassL10n.format(
                        "browser.collection.queue.added", Int64(result.enqueued), collection.title)))
        }
    }

    /// Opens the album's first credited artist. A card that names its artists by ID opens it at
    /// once; a pin, which keeps only the album, reads the album's songs for the artist first.
    func openArtist(ofAlbum collection: PlayableCollection) async {
        guard collection.kind == .album else { return }
        let artist: MusicArtistRef?
        if let known = collection.artists.first {
            artist = known
        } else {
            do {
                let tracks: [MusicTrack]
                if let shown = openPageTracks(of: collection) {
                    tracks = shown.compactMap { $0.spotifyTrackForPinning() }
                } else {
                    tracks = try await albumTracks(albumID: collection.id)
                }
                artist = tracks.lazy.compactMap(\.artistRefs.first).first
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                trackMutationToast = Self.failureToast(
                    error, while: "looking up an album's artist", context: [.private("album", collection.id)],
                    SpotiglassL10n.string("browser.collection.goToArtist.failed"))
                return
            }
        }
        guard !Task.isCancelled else { return }
        guard let artist, !artist.id.isEmpty else {
            trackMutationToast = Self.failureToast(
                nil, while: "opening an album's artist that has no ID",
                context: [.private("album", collection.id)], level: .info,
                SpotiglassL10n.string("browser.collection.goToArtist.failed"))
            return
        }
        await selectArtist(id: artist.id, origin: .extend, displayName: artist.name)
    }

    /// The songs that can play, in the playlist's or album's own order. An open page's songs are
    /// used as they are; otherwise a fresh copy in the cache, else the service.
    func playableURIs(of collection: PlayableCollection) async throws -> [String] {
        if let shown = openPageTracks(of: collection) {
            return shown.compactMap(\.playableURI)
        }
        switch collection.kind {
        case .album:
            return TrackRowViewModel.numberedTopTracks(try await albumTracks(albumID: collection.id))
                .compactMap(\.playableURI)
        case .playlist:
            let summary = playlistsByID[collection.id] ?? knownPlaylistSummariesByID[collection.id]
            if let summary,
                // try?: an unreadable cache entry is a miss; the songs load from the service below.
                let cached = try? cache.loadTracks(
                    playlistID: summary.id, snapshotID: summary.snapshotID, now: now(), maxAge: maxCacheAge),
                !cached.isEmpty
            {
                return TrackRowViewModel.numberedPlaylistRows(cached).compactMap(\.playableURI)
            }
            // The same page size as the playlist page's loader: 100 was refused by Spotify.
            let items = try await api.playlistTracks(playlistID: collection.id, limit: 50, maxPages: 200)
            if let summary {
                // try?: a cache that can't be written only means the next load asks the service.
                try? cache.saveTracks(items, playlistID: summary.id, snapshotID: summary.snapshotID, cachedAt: now())
            }
            return TrackRowViewModel.numberedPlaylistRows(items).compactMap(\.playableURI)
        }
    }

    /// The rows of the playlist's or album's page when it is the page on screen, in the
    /// service's order (a sorted page's order is the page's own, #1052).
    private func openPageTracks(of collection: PlayableCollection) -> [TrackRowViewModel]? {
        guard case .playlist(let detail) = detailState.currentValue, detail.playlist.id == collection.id,
            detail.playlist.isAlbumDetail == (collection.kind == .album), !detail.tracks.isEmpty
        else { return nil }
        return detail.tracks
    }

    private func albumTracks(albumID: String) async throws -> [MusicTrack] {
        // As the album page asks: in the account's market, so Spotify relinks what it can.
        // try?: without the profile the album loads unrelinked, as on the album page.
        let market = try? await api.currentUserProfile().country
        return try await api.albumTracks(albumID: albumID, market: market, limit: 50)
    }
}
