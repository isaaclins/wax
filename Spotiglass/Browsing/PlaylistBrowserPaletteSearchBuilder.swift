import Foundation

/// Dependencies for building command-palette search rows from playlist browser state.
@MainActor
struct PlaylistBrowserPaletteSearchEnvironment {
    var isPinnedByID: (String) -> Bool
    var pin: (PinnedItem) -> Void
    var unpin: (String) -> Void
    var playURI: (String) -> Void
    var openPlaylist: (String) -> Void
    var openArtist: (_ id: String, _ name: String) -> Void
    var openAlbum: (String, String, String, URL?) -> Void
    var addToQueue: (String) async -> Void
    /// The other pin IDs known for a pin ID (a saved Apple Music playlist's catalog copy, #523).
    var otherPinIDs: (String) -> Set<String> = { _ in [] }
}

/// Extracted from ``PlaylistBrowserView`` so palette search mapping is unit-testable.
@MainActor
enum PlaylistBrowserPaletteSearchBuilder {
    static func search(
        query: String,
        category: CommandPaletteSearchCategory,
        catalogProvider: any MusicBrowsingProvider,
        environment: PlaylistBrowserPaletteSearchEnvironment,
        index: PaletteSearchIndex? = nil,
        loadedContextTracks: [TrackRowViewModel]?,
        visiblePlaylists: [PlaylistRowViewModel],
        currentUserID: String?
    ) async throws -> CommandPaletteSearchResults {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)

        func pinUnpinClosures(for pinnedItem: PinnedItem) -> (
            pin: (@MainActor () -> Void)?, unpin: (@MainActor () -> Void)?
        ) {
            if environment.isPinnedByID(pinnedItem.id) {
                let id = pinnedItem.id
                return (nil, { environment.unpin(id) })
            }
            let copy = pinnedItem
            return ({ environment.pin(copy) }, nil)
        }

        var mapped = CommandPaletteSearchResults()

        if category == .thisPlaylist {
            if let rows = loadedContextTracks {
                mapped.inPlaylistMatches = inPlaylistMatches(
                    from: rows,
                    trimmedQuery: trimmed,
                    environment: environment,
                    index: index
                )
            }
            return mapped
        }

        mapped.myPlaylists = localLibraryPlaylistMatches(
            visiblePlaylists: visiblePlaylists,
            trimmedQuery: trimmed,
            environment: environment,
            index: index,
            currentUserID: currentUserID
        )
        if category == .myPlaylists {
            return mapped
        }

        // Before the request, while these are still the open page's songs: after it they may be another
        // page's, and the index would take them up again.
        if let rows = loadedContextTracks {
            mapped.inPlaylistMatches = inPlaylistMatches(
                from: rows,
                trimmedQuery: trimmed,
                environment: environment,
                index: index
            )
        }

        // Single round-trip: the primary multi-type search already returns the artist's top
        // tracks and the palette ranks the artist itself to the top, so the old sequential
        // `artist:"…"` augmentation call (which roughly doubled search latency) isn't worth it.
        let paletteSearchLimit = 30
        let results: MusicSearchResults
        var partialFailure: MusicSearchPartialFailure?
        do {
            results = try await catalogProvider.search(query: query, limit: paletteSearchLimit)
        } catch let partial as MusicSearchPartialFailure {
            // Half the search answered: its rows show, with a note for the half that didn't (#595).
            SpotiglassLog.debug(.browsing, "Palette search shows part of its results")
            results = partial.results
            partialFailure = partial
        }

        mapped.catalogPlaylists = results.playlists.map { playlist in
            let pinPayload = PinnedItem.playlist(playlist)
            let pinPair = pinUnpinClosures(for: pinPayload)
            return CommandPaletteItem(
                id: "playlist-\(playlist.id)",
                title: playlist.name,
                subtitle: PlaylistOwnerDisplay.palettePlaylistSubtitle(
                    ownerName: playlist.ownerName,
                    ownerID: playlist.ownerID,
                    currentUserID: currentUserID
                ),
                iconSystemName: "music.note.list",
                section: .playlists,
                keywords: [playlist.ownerName, playlist.id],
                pinAction: pinPair.pin,
                unpinAction: pinPair.unpin,
                action: { environment.openPlaylist(playlist.id) }
            )
        }

        mapped.tracks = results.tracks.map { track in
            trackPaletteItem(track, environment: environment, pinUnpinClosures: pinUnpinClosures)
        }

        mapped.artists = results.artists.map { artist in
            let pinPayload = PinnedItem.artist(artist)
            let pinPair = pinUnpinClosures(for: pinPayload)
            return CommandPaletteItem(
                id: "artist-\(artist.id)",
                title: artist.name,
                subtitle: SpotiglassL10n.string("browser.palette.subtitle.artist"),
                iconSystemName: "person.wave.2",
                artistAvatarURL: artist.imageURL,
                section: .artists,
                keywords: [artist.uri],
                keepsPaletteOpen: false,
                pinAction: pinPair.pin,
                unpinAction: pinPair.unpin,
                action: { environment.openArtist(artist.id, artist.name) }
            )
        }

        mapped.albums = results.albums.map { album in
            let pinPayload = PinnedItem.album(album)
            let pinPair = pinUnpinClosures(for: pinPayload)
            let artistSubtitle = album.artists.joined(separator: ", ")
            return CommandPaletteItem(
                id: "album-\(album.id)",
                title: album.name,
                subtitle: artistSubtitle,
                iconSystemName: "opticaldisc",
                section: .albums,
                keywords: album.artists + [album.uri],
                pinAction: pinPair.pin,
                unpinAction: pinPair.unpin,
                action: { environment.openAlbum(album.id, album.name, artistSubtitle, album.imageURL) }
            )
        }

        if let partialFailure {
            throw CommandPalettePartialSearchFailure(results: mapped, missing: partialFailure)
        }
        return mapped
    }

    /// Synchronous, network-free matches from data already in memory (open-playlist tracks +
    /// library playlists). Drives the palette's local-first instant render before the catalog
    /// search returns. Mirrors the local portions ``search(query:category:…)`` produces.
    static func localSearch(
        query: String,
        environment: PlaylistBrowserPaletteSearchEnvironment,
        index: PaletteSearchIndex? = nil,
        loadedContextTracks: [TrackRowViewModel]?,
        visiblePlaylists: [PlaylistRowViewModel],
        currentUserID: String?
    ) -> CommandPaletteSearchResults {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var mapped = CommandPaletteSearchResults()
        if let rows = loadedContextTracks {
            mapped.inPlaylistMatches = inPlaylistMatches(
                from: rows,
                trimmedQuery: trimmed,
                environment: environment,
                index: index
            )
        }
        mapped.myPlaylists = localLibraryPlaylistMatches(
            visiblePlaylists: visiblePlaylists,
            trimmedQuery: trimmed,
            environment: environment,
            index: index,
            currentUserID: currentUserID
        )
        return mapped
    }

    static func inPlaylistMatches(
        from rows: [TrackRowViewModel],
        trimmedQuery: String,
        environment: PlaylistBrowserPaletteSearchEnvironment,
        index: PaletteSearchIndex? = nil
    ) -> CommandPaletteTrackMatches {
        guard !trimmedQuery.isEmpty else { return [] }
        let text = index?.text(tracks: rows) ?? PaletteSearchText(tracks: rows)
        let shown = bestFirst(text.hits(for: trimmedQuery)) { rows[$0].title }
        return CommandPaletteTrackMatches(count: shown.count) { place in
            inPlaylistItem(rows[shown[place]], environment: environment)
        }
    }

    /// The rows of `hits` by score, then title, then their place in the list.
    private static func bestFirst(_ hits: [PaletteSearchText.Hit], title: (Int) -> String) -> [Int] {
        hits.map { (hit: $0, title: title($0.row)) }
            .sorted { lhs, rhs in
                if lhs.hit.score != rhs.hit.score { return lhs.hit.score < rhs.hit.score }
                if lhs.title != rhs.title { return lhs.title < rhs.title }
                return lhs.hit.row < rhs.hit.row
            }
            .map(\.hit.row)
    }

    private static func inPlaylistItem(
        _ row: TrackRowViewModel, environment: PlaylistBrowserPaletteSearchEnvironment
    ) -> CommandPaletteItem {
        let uri = row.playableURI ?? ""
        let pinAction: (@MainActor () -> Void)?
        let unpinAction: (@MainActor () -> Void)?
        if let pinPayload = row.pinnedTrackItem() {
            if environment.isPinnedByID(pinPayload.id) {
                pinAction = nil
                unpinAction = { environment.unpin(pinPayload.id) }
            } else {
                pinAction = { environment.pin(pinPayload) }
                unpinAction = nil
            }
        } else {
            pinAction = nil
            unpinAction = nil
        }
        return CommandPaletteItem(
            id: "track-\(row.id)",
            title: row.title,
            subtitle: row.subtitle,
            iconSystemName: "music.note",
            trackArtworkURL: row.artworkURL,
            section: .thisPlaylist,
            keywords: row.paletteNames,
            pinAction: pinAction,
            unpinAction: unpinAction,
            queueAction: { await environment.addToQueue(uri) },
            isExplicit: row.isExplicit,
            action: { environment.playURI(uri) }
        )
    }

    static func localLibraryPlaylistMatches(
        visiblePlaylists: [PlaylistRowViewModel],
        trimmedQuery: String,
        environment: PlaylistBrowserPaletteSearchEnvironment,
        index: PaletteSearchIndex? = nil,
        currentUserID: String?
    ) -> [CommandPaletteItem] {
        let shown: [Int]
        if trimmedQuery.isEmpty {
            // Every playlist, by title.
            shown = bestFirst(visiblePlaylists.indices.map { PaletteSearchText.Hit(row: $0, score: 0) }) {
                visiblePlaylists[$0].title
            }
        } else {
            let text =
                index?.text(playlists: visiblePlaylists, currentUserID: currentUserID)
                ?? PaletteSearchText(playlists: visiblePlaylists, currentUserID: currentUserID)
            shown = bestFirst(text.hits(for: trimmedQuery)) { visiblePlaylists[$0].title }
        }
        return shown.map { place in
            let row = visiblePlaylists[place]
            let summary = MusicPlaylistSummary(
                id: row.id,
                name: row.playlistName,
                ownerID: row.ownerID,
                ownerName: row.localizedOwner(),
                imageURL: row.artworkURL,
                trackCount: row.trackCount,
                snapshotID: row.snapshotID
            )
            let pinPayload = PinnedItem.playlist(summary)
            let pinPair: (pin: (@MainActor () -> Void)?, unpin: (@MainActor () -> Void)?)
            if environment.isPinnedByID(pinPayload.id) {
                pinPair = (nil, { environment.unpin(pinPayload.id) })
            } else {
                let copy = pinPayload
                pinPair = ({ environment.pin(copy) }, nil)
            }
            var item = CommandPaletteItem(
                id: "playlist-\(row.id)",
                title: row.title,
                subtitle: row.ownerTracksLine(currentUserID: currentUserID),
                iconSystemName: "music.note.list",
                section: .myPlaylists,
                keywords: row.paletteKeywords,
                pinAction: pinPair.pin,
                unpinAction: pinPair.unpin,
                action: { environment.openPlaylist(row.id) }
            )
            item.sameItemIDs = Set(
                environment.otherPinIDs(pinPayload.id).compactMap(PinnedItem.itemID(ofPinID:)).map { "playlist-\($0)" }
            )
            return item
        }
    }

    private static func trackPaletteItem(
        _ track: MusicTrack,
        environment: PlaylistBrowserPaletteSearchEnvironment,
        pinUnpinClosures: (PinnedItem) -> (pin: (@MainActor () -> Void)?, unpin: (@MainActor () -> Void)?)
    ) -> CommandPaletteItem {
        let pinPayload = PinnedItem.track(track)
        let pinPair = pinUnpinClosures(pinPayload)
        let trackURI = track.uri
        // An Apple Music track the player can't queue (a music video) gets no Add to queue.
        var queueAction: (@MainActor () async -> Void)?
        if track.isPlayable != false || trackURI.hasPrefix("spotify:") {
            queueAction = { await environment.addToQueue(trackURI) }
        }
        return CommandPaletteItem(
            id: "track-\(track.id)",
            title: track.name,
            subtitle: track.artists.joined(separator: ", "),
            iconSystemName: "music.note",
            trackArtworkURL: track.albumArtworkURL,
            section: .tracks,
            keywords: track.artists + [track.uri],
            pinAction: pinPair.pin,
            unpinAction: pinPair.unpin,
            queueAction: queueAction,
            isExplicit: track.isExplicit,
            action: { environment.playURI(track.uri) }
        )
    }
}
