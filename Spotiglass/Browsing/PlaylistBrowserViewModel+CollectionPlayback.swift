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
        let songs: CollectionSongs
        do {
            songs = try await playableSongs(of: collection)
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
        let uris = songs.uris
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
        } else if let total = songs.total, total > queued.count {
            trackMutationToast = .done(
                LocalizedText(
                    SpotiglassL10n.format(
                        "browser.collection.queue.firstOnly",
                        Int64(result.enqueued),
                        collection.title,
                        Int64(total)
                    )))
        } else if songs.total == nil {
            // Only its first pages were read and nothing knows its size: no number is better
            // than the number that was read (#1095).
            trackMutationToast = .done(
                LocalizedText(
                    SpotiglassL10n.format(
                        "browser.collection.queue.firstOnly.sizeUnknown",
                        Int64(result.enqueued),
                        collection.title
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

    /// The songs that can play, in the playlist's or album's own order, and how many it has. An
    /// open page's songs are used as they are; otherwise a fresh copy in the cache, else the
    /// service, which is asked only for the pages Add to Queue can use: a 2,000-song playlist
    /// read all of its 40 pages to queue its first 100 songs.
    func playableSongs(of collection: PlayableCollection) async throws -> CollectionSongs {
        if let shown = openPageTracks(of: collection) {
            let uris = shown.compactMap(\.playableURI)
            return CollectionSongs(uris: uris, total: uris.count)
        }
        switch collection.kind {
        case .album:
            let uris = TrackRowViewModel.numberedTopTracks(try await albumTracks(albumID: collection.id))
                .compactMap(\.playableURI)
            return CollectionSongs(uris: uris, total: uris.count)
        case .playlist:
            let summary = playlistsByID[collection.id] ?? knownPlaylistSummariesByID[collection.id]
            if let summary,
                // try?: an unreadable cache entry is a miss; the songs load from the service below.
                let cached = try? cache.loadTracks(
                    playlistID: summary.id, snapshotID: summary.snapshotID, now: now(), maxAge: maxCacheAge),
                !cached.isEmpty
            {
                let uris = TrackRowViewModel.numberedPlaylistRows(cached).compactMap(\.playableURI)
                return CollectionSongs(uris: uris, total: uris.count)
            }
            // The same page size and most pages as the playlist page's loader: 100 was refused
            // by Spotify. Pages are read until the limit's worth can play, so songs that can't
            // (local files, ones gone from the service) don't cut the queue short (#1097). A
            // service that reads its pages in one go first asks for one page more than the limit
            // needs, so a usual playlist still takes a single read.
            let pageSize = 50
            let read = try await api.playlistTracks(
                playlistID: collection.id, limit: pageSize, maxPages: 200,
                firstPages: Self.collectionQueueLimit / pageSize + 1
            ) { Self.playableCount(of: $0) >= Self.collectionQueueLimit }
            let items = read.items
            let uris = TrackRowViewModel.numberedPlaylistRows(items).compactMap(\.playableURI)
            guard !read.reachedEnd else {
                // The whole playlist came back: keep it for its page.
                if let summary {
                    // try?: a cache that can't be written only means the next load asks the service.
                    try? cache.saveTracks(
                        items, playlistID: summary.id, snapshotID: summary.snapshotID, cachedAt: now())
                }
                return CollectionSongs(uris: uris, total: uris.count)
            }
            // Only its first pages: never cached as the playlist. Its size is the library's, else
            // the card's or pin's (a pin keeps the size it had when it was pinned); a size below
            // what was read is stale and is skipped, and with none left no size is named (#1095).
            let total = [summary?.trackCount, collection.trackCount].lazy.compactMap { $0 }
                .first { $0 >= items.count }
            return CollectionSongs(uris: uris, total: total)
        }
    }

    private static func playableCount(of items: [MusicPlaylistTrackItem]) -> Int {
        TrackRowViewModel.numberedPlaylistRows(items).lazy.compactMap(\.playableURI).count
    }

    /// The rows of the playlist's or album's page when it is the page on screen, in the
    /// service's order (a sorted page's order is the page's own, #1052). Not while it shows only
    /// the first page of its songs.
    private func openPageTracks(of collection: PlayableCollection) -> [TrackRowViewModel]? {
        guard case .playlist(let detail) = detailState.currentValue, detail.playlist.id == collection.id,
            detail.playlist.isAlbumDetail == (collection.kind == .album), !detail.tracks.isEmpty,
            !showsOnlyFirstPage(of: collection.id)
        else { return nil }
        return detail.tracks
    }

    /// Every song of the album that can go into a playlist, in its order, read page after page
    /// until the service has no more (#1136). Never the open album page's rows: a page reads only
    /// the album's first six pages, and its rows can't tell whether there were more (a song the
    /// service can't read is left out of them), so a box set's songs past 300 were left out
    /// without a word. Add to Queue doesn't need this: it takes at most 100 songs.
    func wholeAlbumSongURIs(of album: PlayableCollection) async throws -> [String] {
        // try?: without the profile the album loads unrelinked, as on the album page.
        let market = try? await api.currentUserProfile().country
        return TrackRowViewModel.numberedTopTracks(try await api.wholeAlbumTracks(albumID: album.id, market: market))
            .compactMap(\.playableURI)
    }

    private func albumTracks(albumID: String) async throws -> [MusicTrack] {
        // As the album page asks: in the account's market, so Spotify relinks what it can.
        // try?: without the profile the album loads unrelinked, as on the album page.
        let market = try? await api.currentUserProfile().country
        return try await api.albumTracks(albumID: albumID, market: market, limit: MusicBrowsingWholeAlbum.pageSize)
    }
}

/// A playlist's or album's songs for Add to Queue: those that can play, in order, and how many
/// it has, which is more than were read when only its first pages were (#1068). `total` is `nil`
/// when only the first pages were read and nothing knows the playlist's size (#1095).
struct CollectionSongs: Equatable {
    let uris: [String]
    let total: Int?
}
