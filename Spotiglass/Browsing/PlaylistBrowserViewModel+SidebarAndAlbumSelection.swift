import Foundation

extension PlaylistBrowserViewModel {
    /// `pinRow` is the pin that opens the page, whose row then stays selected (#1391).
    func selectSidebar(
        _ selection: SidebarSelection?, origin: BrowserNavigationOrigin = .reset,
        openedFrom pinRow: SidebarSelection? = nil
    ) async {
        adjacentPlaylistSelectionTask?.cancel()
        adjacentPlaylistSelectionTask = nil
        pendingAdjacentPlaylistOffset = 0
        guard let selection else {
            sidebarSelection = nil
            if ignoreNextNilSidebarSelectionForDetail {
                ignoreNextNilSidebarSelectionForDetail = false
                return
            }
            if origin != .backStackReplay {
                breadcrumbPath = []
            }
            currentNavigationTarget = nil
            syncCanNavigateBack()
            detailSession += 1
            detailState = .empty(LocalizedText(SpotiglassL10n.string("browser.empty.pickSomething")))
            return
        }

        // Pinned-item taps are dispatched in the view layer (it owns the
        // `PinnedItemsStore` and the playback view-model needed for tracks).
        // Just record the selection so list highlight stays in sync.
        if case .pinnedItem = selection {
            sidebarSelection = selection
            return
        }

        // Opening from Home or the palette sets the sidebar selection, and the sidebar then
        // reports that change back here. Loading again would read the whole playlist a second
        // time while the first read still runs (#442). Only while that load is for this
        // selection: an album opened from a playlist keeps the sidebar on the playlist, and
        // opening the playlist again while the album loads must still open it.
        if origin == .reset, selection == sidebarSelection, detailLoadTask != nil,
            currentNavigationTarget == .sidebar(selection)
        {
            // The page can be loading for its pin, and its own row picked meanwhile.
            navigation.sidebar.select(selection, openedFrom: pinRow)
            currentPageRow = pinRow
            return
        }

        registerNavigationTransition(to: .sidebar(selection))
        currentPageRow = pinRow
        applyBreadcrumbForSidebar(selection, origin: origin)
        ignoreNextNilSidebarSelectionForDetail = false
        detailSession += 1
        let session = detailSession
        if origin == .backStackReplay, let pinRow {
            // Back opens the page itself; the pin must not open it a second time (#1395).
            navigation.sidebar.select(rowOfOpenPage: pinRow)
        } else {
            navigation.sidebar.select(selection, openedFrom: pinRow)
        }
        await scheduleDetailLoad(for: selection, refreshCachedData: true, session: session)
    }

    /// Loads an album by ID and renders it through the existing playlist
    /// detail content. Album metadata (title / artist line / artwork) is
    /// supplied by the caller (typically a pinned item snapshot) so the
    /// header is populated even when offline.
    func selectAlbum(
        id: String,
        displayTitle: String,
        displaySubtitle: String,
        artworkURL: URL?,
        origin: BrowserNavigationOrigin = .reset
    ) async {
        clearTrackSelection()
        navigation.sidebar.dropListPick()
        registerNavigationTransition(
            to: .album(id: id, title: displayTitle, subtitle: displaySubtitle, artworkURL: artworkURL))
        applyBreadcrumbForAlbum(
            id: id,
            title: displayTitle,
            subtitle: displaySubtitle,
            artworkURL: artworkURL,
            origin: origin
        )
        ignoreNextNilSidebarSelectionForDetail = false
        detailSession += 1
        let session = detailSession
        detailLoadTask?.cancel()
        detailLoadGeneration += 1
        let generation = detailLoadGeneration
        // Here, not once the load runs: that is a turn of the run loop later, so the title and Back
        // took a frame of their own first and the page left the last one up behind it (#1325).
        detailState = .loading
        let task = Task { [weak self] in
            guard let self else { return }
            await self.loadAlbumDetail(
                id: id,
                displayTitle: displayTitle,
                displaySubtitle: displaySubtitle,
                artworkURL: artworkURL,
                session: session
            )
        }
        detailLoadTask = task
        await task.value
        if generation == detailLoadGeneration {
            detailLoadTask = nil
        }
    }

    func selectPlaylist(
        summary: MusicPlaylistSummary, origin: BrowserNavigationOrigin = .reset,
        openedFrom pinRow: SidebarSelection? = nil
    ) async {
        knownPlaylistSummariesByID[summary.id] = summary
        await selectSidebar(.playlist(summary.id), origin: origin, openedFrom: pinRow)
    }

    func selectPlaylist(id: String?, origin: BrowserNavigationOrigin = .reset) async {
        if let id {
            await selectSidebar(.playlist(id), origin: origin)
        } else {
            await selectSidebar(nil, origin: origin)
        }
    }

    private func loadAlbumDetail(
        id: String,
        displayTitle: String,
        displaySubtitle: String,
        artworkURL: URL?,
        session: Int
    ) async {
        guard !Task.isCancelled else { return }
        do {
            let profile = try? await api.currentUserProfile()
            let market = profile?.country
            let (shownID, albumTracks) = try await albumTracksOrNamesake(
                id: id, title: displayTitle, artists: displaySubtitle, market: market)
            let tracks = albumTracks.map { track in
                guard track.albumArtworkURL == nil, let artworkURL else {
                    return track
                }
                var withArtwork = MusicTrack(
                    id: track.id,
                    name: track.name,
                    artists: track.artists,
                    artistRefs: track.artistRefs,
                    albumArtworkURL: artworkURL,
                    albumName: track.albumName,
                    albumID: track.albumID,
                    durationMilliseconds: track.durationMilliseconds,
                    isExplicit: track.isExplicit,
                    isPlayable: track.isPlayable,
                    linkedFromID: track.linkedFromID,
                    uri: track.uri
                )
                withArtwork.isInLibrary = track.isInLibrary
                return withArtwork
            }
            guard session == detailSession else { return }
            let header = PlaylistRowViewModel(
                albumDisplayName: displayTitle,
                artistsDisplay: displaySubtitle,
                totalTrackCount: tracks.count,
                artworkURL: artworkURL,
                albumID: shownID,
                artistCredits: AlbumLine.artistCredits(for: displaySubtitle, tracks: tracks)
            )
            let trackRows = TrackRowViewModel.numberedTopTracks(tracks)
            if trackRows.isEmpty {
                detailState = .empty(LocalizedText(SpotiglassL10n.string("browser.empty.albumNoTracks")))
            } else {
                detailState = .loaded(.playlist(PlaylistDetailViewModel(playlist: header, tracks: trackRows)))
            }
        } catch is CancellationError {
            return
        } catch {
            guard session == detailSession else { return }
            detailState = .error(Self.reportedError(error, while: "loading an album", context: [.private("album", id)]))
        }
    }

    /// The album's songs, and the ID they were read by. A song in an Apple Music playlist names its
    /// album by the Music app's own number, which only opens an album saved in the library: for any
    /// other album that read finds nothing, and the page said "Not found" (#1089). Then the album is
    /// looked up by its title and artist, as a row that names its album by title alone is. An album
    /// that opens by its ID is read once, as before.
    private func albumTracksOrNamesake(
        id: String, title: String, artists: String, market: String?
    ) async throws -> (id: String, tracks: [MusicTrack]) {
        do {
            return (id, try await api.albumTracks(albumID: id, market: market, limit: 50))
        } catch  where Self.isNotFound(error) && !title.isEmpty {
            let api = self.api
            // try?: a lookup that fails leaves the page with the album's own answer, Not found.
            let namesake = try? await PlaylistBrowserTapTargetResolver.resolveAlbumID(
                name: title, artistHint: artists
            ) { query, limit in
                try await api.search(query: query, limit: limit)
            }
            guard let namesake, namesake != id else { throw error }
            return (namesake, try await api.albumTracks(albumID: namesake, market: market, limit: 50))
        }
    }

    /// Whether the service answered that the item isn't there, as opposed to a failed read.
    static func isNotFound(_ error: Error) -> Bool {
        if case .notFound? = error as? AppleMusicBrowsingError { return true }
        if case .notFound? = error as? SpotifyAPIError { return true }
        return false
    }
}
