import Foundation

extension PlaylistBrowserViewModel {
    func loadTracks(for playlistID: String, refreshCachedData: Bool, session: Int) async {
        guard !Task.isCancelled else { return }
        guard session == detailSession else { return }
        guard let playlist = playlistsByID[playlistID] ?? knownPlaylistSummariesByID[playlistID] else {
            detailState = .error(
                ErrorReporting.report(
                    nil,
                    while: "opening a playlist that is no longer in the library",
                    in: .browsing,
                    context: [.private("playlist", playlistID)],
                    showing: ErrorMessage(
                        title: SpotiglassL10n.string("error.browsing.playlistUnavailable.title"),
                        message: SpotiglassL10n.string("error.browsing.playlistUnavailable.gone"),
                        canRetry: true,
                        isItemGone: true
                    )
                ))
            return
        }

        let playlistRow = PlaylistRowViewModel(playlist)

        if refreshCachedData {
            let reorderGeneration = reorderGenerationByPlaylistID[playlist.id]
            let wasSavingEdit = isSavingEdit(of: playlist.id)
            // The page before stays on screen for the moment this takes.
            let saved = await savedTracks(playlistID: playlist.id, snapshotID: playlist.snapshotID)
            guard session == detailSession, !Task.isCancelled else { return }
            // The playlist was on screen already and was edited there during the read: the saved
            // songs are from before that, so the rows stay until the service is read.
            if reorderGenerationByPlaylistID[playlist.id] != reorderGeneration
                || (isSavingEdit(of: playlist.id) && !wasSavingEdit),
                showsRowsBeingSaved(playlist.id)
            {
                await revalidatePlaylistTracks(playlist: playlist, playlistRow: playlistRow, session: session)
                return
            }
            if let saved {
                let isFresh = saved.age <= maxCacheAge
                if saved.tracks.isEmpty {
                    detailState = .empty(LocalizedText(SpotiglassL10n.string("browser.noTracks.emptyPlaylist")))
                } else {
                    await showPlaylistRows(
                        PlaylistDetailViewModel(
                            playlist: playlistRow, tracks: TrackRowViewModel.numberedPlaylistRows(saved.tracks)),
                        refreshing: !isFresh,
                        session: session
                    )
                    guard session == detailSession else { return }
                }
                if isFresh {
                    if let last = lastTracksRevalidationByID[playlist.id],
                        last.snapshotID == playlist.snapshotID,
                        now().timeIntervalSince(last.at) < tracksRevalidateMinInterval
                    {
                        return
                    }
                } else if let existingDetail = detailState.currentValue {
                    detailState = .refreshing(existingDetail)
                }
                await revalidatePlaylistTracks(playlist: playlist, playlistRow: playlistRow, session: session)
                return
            }
        }

        // Songs the provider read earlier (Apple Music counts every playlist after launch) show
        // at once; the read below replaces them if the playlist changed since (#442).
        if refreshCachedData, let lastRead = await api.lastReadPlaylistTracks(playlistID: playlist.id) {
            guard session == detailSession else { return }
            await showPlaylistRows(
                PlaylistDetailViewModel(
                    playlist: withSidebarTrackCount(playlistRow),
                    tracks: TrackRowViewModel.numberedPlaylistRows(lastRead)),
                session: session
            )
            guard session == detailSession else { return }
            await revalidatePlaylistTracks(playlist: playlist, playlistRow: playlistRow, session: session)
            return
        }

        // No cached tracks to fall back to, so show a plain loading state.
        // Carrying over the previous surface (for example Home) as a refreshing
        // placeholder would make a revalidation failure surface unrelated content
        // wrapped in a stale-cache banner instead of a terminal error.
        // Asking the provider for earlier songs above can wait, and another surface may have
        // taken over meanwhile: setting `.loading` then would cover it for good.
        guard session == detailSession else { return }
        firstPageOnScreen = nil
        detailState = .loading
        // A task of its own, so playing from the first page can wait for it; leaving the page
        // still cancels it.
        let read = Task {
            await revalidatePlaylistTracks(
                playlist: playlist, playlistRow: playlistRow, session: session, showsFirstPage: true)
        }
        playlistFirstPageRead = (session, playlist.id, read)
        await withTaskCancellationHandler {
            await read.value
        } onCancel: {
            read.cancel()
        }
    }

    /// Shows the first page of a playlist read that is still running, while nothing is on screen
    /// yet: Spotify hands out 50 songs a request, so 5,000 songs take 100 requests. The full read
    /// replaces it; rows are only added below, so nothing moves.
    private func showPlaylistFirstPage(
        _ first: [MusicPlaylistTrackItem], playlist: MusicPlaylistSummary, playlistRow: PlaylistRowViewModel,
        session: Int, reorderGeneration: Int?
    ) async {
        // A read that crosses an edit from here may list the playlist from before it (#543).
        guard !first.isEmpty, session == detailSession, case .loading = detailState,
            reorderGenerationByPlaylistID[playlist.id] == reorderGeneration, !isSavingEdit(of: playlist.id)
        else { return }
        await showPlaylistRows(
            PlaylistDetailViewModel(
                playlist: withSidebarTrackCount(playlistRow), tracks: TrackRowViewModel.numberedPlaylistRows(first)),
            refreshing: true,
            isComplete: false,
            session: session
        )
    }

    /// Whether `playlistID`'s page shows only the first page of its songs (``firstPageOnScreen``).
    func showsOnlyFirstPage(of playlistID: String) -> Bool {
        firstPageOnScreen == playlistID
    }

    /// `showsFirstPage`: nothing is on screen yet, so the read's first page is shown as soon as
    /// it arrives.
    private func revalidatePlaylistTracks(
        playlist: MusicPlaylistSummary, playlistRow: PlaylistRowViewModel, session: Int, showsFirstPage: Bool = false
    ) async {
        do {
            var reorderGeneration = reorderGenerationByPlaylistID[playlist.id]
            // Spotify's `/v1/playlists/{id}/items` endpoint accepts a maximum
            // limit of 50 (the February 2026 rename also tightened the cap from
            // the legacy `/tracks` endpoint's 100). Passing 100 yields HTTP 400
            // invalid_request and breaks any playlist with more than 50 tracks.
            var tracks: [MusicPlaylistTrackItem]
            if showsFirstPage {
                tracks = try await api.playlistTracks(playlistID: playlist.id, limit: 50, maxPages: 200) {
                    [weak self, reorderGeneration] first in
                    // Not awaited: the read goes on while the rows draw.
                    Task { @MainActor in
                        await self?.showPlaylistFirstPage(
                            first, playlist: playlist, playlistRow: playlistRow, session: session,
                            reorderGeneration: reorderGeneration)
                    }
                }
            } else {
                tracks = try await api.playlistTracks(playlistID: playlist.id, limit: 50, maxPages: 200)
            }
            // A new order was saved from here while this read ran, or is saving now: the read may
            // list the old order (#543). It is never cached. With this playlist's rows on screen,
            // they have the new order and stay; without (opened again meanwhile, or only the first
            // page of this read showing), it is read once more, and shown even if a save crosses
            // that read too, so the page never keeps loading.
            var crossed =
                reorderGenerationByPlaylistID[playlist.id] != reorderGeneration || isSavingEdit(of: playlist.id)
            if crossed {
                if session == detailSession, showsRowsBeingSaved(playlist.id), !showsOnlyFirstPage(of: playlist.id) {
                    if case .refreshing(let content) = detailState { detailState = .loaded(content) }
                    if isSavingEdit(of: playlist.id) { playlistsWithReadLeftOut.insert(playlist.id) }
                    return
                }
                guard session == detailSession else { return }
                reorderGeneration = reorderGenerationByPlaylistID[playlist.id]
                tracks = try await api.playlistTracks(playlistID: playlist.id, limit: 50, maxPages: 200)
                crossed =
                    reorderGenerationByPlaylistID[playlist.id] != reorderGeneration
                    || isSavingEdit(of: playlist.id)
            }
            if crossed {
                invalidateLibraryContinuationCache()
                await showPlaylistRead(
                    tracks, crossed: true, playlist: playlist, playlistRow: playlistRow, session: session)
            } else {
                // The rows don't wait for the save.
                let save = startSavingTracks(tracks, playlistID: playlist.id, snapshotID: playlist.snapshotID)
                lastTracksRevalidationByID[playlist.id] = (playlist.snapshotID, now())
                await showPlaylistRead(
                    tracks, crossed: false, playlist: playlist, playlistRow: playlistRow, session: session)
                await save.value
            }
        } catch is CancellationError {
            return
        } catch let urlError as URLError where urlError.code == .cancelled {
            return
        } catch {
            guard session == detailSession else { return }
            if case SpotifyAPIError.forbidden = error, !playlistIsOwnedByCurrentUser(playlist) {
                // Spotify no longer lists the songs of playlists the user only follows: expected.
                let locked = ErrorReporting.report(
                    error,
                    while: "loading a followed playlist's songs",
                    in: .browsing,
                    context: [.private("playlist", playlist.id)],
                    level: .info,
                    showing: ErrorMessage(
                        title: SpotiglassL10n.string("error.browsing.followedPlaylistLocked.title"),
                        message: SpotiglassL10n.string("error.browsing.followedPlaylistLocked.message"),
                        canRetry: false,
                        lockedPlaylist: LockedPlaylistInfo(playlistID: playlist.id, name: playlist.name)
                    )
                )
                if let existingDetail = detailState.currentValue {
                    detailState = .staleCache(existingDetail, locked)
                } else {
                    detailState = .error(locked)
                }
                return
            }
            let displayError = Self.reportedError(
                error,
                while: "loading playlist songs",
                context: [.private("playlist", playlist.id)]
            )
            if let existingDetail = detailState.currentValue {
                detailState = .staleCache(existingDetail, displayError)
            } else {
                detailState = .error(displayError)
            }
        }
    }

    /// Shows what a finished read of the service listed. `crossed`: an edit from here crossed the
    /// read, which may list the order from before it.
    private func showPlaylistRead(
        _ tracks: [MusicPlaylistTrackItem], crossed: Bool, playlist: MusicPlaylistSummary,
        playlistRow: PlaylistRowViewModel, session: Int
    ) async {
        guard session == detailSession else { return }
        // The service's songs replace whatever the page showed before (#1132), unless the read
        // crossed an edit and may list the order from before it.
        if !crossed { playlistsAwaitingServiceRead.remove(playlist.id) }
        if tracks.isEmpty {
            detailState = .empty(LocalizedText(SpotiglassL10n.string("browser.noTracks.emptyPlaylist")))
        } else {
            await showPlaylistRows(
                PlaylistDetailViewModel(
                    playlist: withSidebarTrackCount(playlistRow),
                    tracks: TrackRowViewModel.numberedPlaylistRows(tracks)
                ),
                session: session
            )
            // Rows from a read that crossed an edit, on a playlist waiting for a read: the page
            // says so, with Retry, as Delete and drag take nothing from them (#1132).
            if crossed, session == detailSession, playlistsAwaitingServiceRead.contains(playlist.id) {
                holdEditsUntilRead(playlist.id, readFailure: nil)
            }
        }
    }

    /// Rows a long list shows before the rest: a screen and a bit of a tall window.
    static let firstScreenRowCount = 60
    /// How long the first screen of rows gets to draw before the rest is added.
    static let firstScreenDrawTime: Duration = .milliseconds(16)

    /// Shows a playlist's rows. The list lays out every row it is given before it draws again,
    /// so 800 songs at once kept it blank for most of a second (#442). A long list that isn't
    /// on screen yet shows one screen of rows first, then all of them below it. Every change
    /// lays out the whole list again, so the rest goes in one step: adding it in smaller ones
    /// cost more in total, and more for each step than the one before. A list already showing
    /// the start of these rows gets the rest the same way; any other list on screen is replaced
    /// at once, as cutting it back would make it jump.
    /// `isComplete`: `detail` holds every row of the list, not the first page of a read still
    /// running (``firstPageOnScreen``).
    func showPlaylistRows(
        _ detail: PlaylistDetailViewModel, refreshing: Bool = false, isComplete: Bool = true, session: Int
    ) async {
        if isComplete {
            completeRowsOnScreen = (session, detail.playlist.id, detail.tracks)
            if showsOnlyFirstPage(of: detail.playlist.id) { firstPageOnScreen = nil }
        } else {
            firstPageOnScreen = detail.playlist.id
        }
        let state: (PlaylistDetailViewModel) -> BrowsingLoadState<BrowsingDetailContent> = { shown in
            refreshing ? .refreshing(.playlist(shown)) : .loaded(.playlist(shown))
        }
        if case .playlist(let shown)? = detailState.currentValue, shown.playlist.id == detail.playlist.id {
            // A fresh read that found what is on screen changes nothing: setting it anyway lays
            // the whole list out again.
            let next = state(detail)
            if detailState != next { detailState = next }
            return
        }
        guard detail.tracks.count > Self.firstScreenRowCount else {
            detailState = state(detail)
            return
        }
        let firstScreenRows = Array(detail.tracks.prefix(Self.firstScreenRowCount))
        detailState = state(PlaylistDetailViewModel(playlist: detail.playlist, tracks: firstScreenRows))
        try? await Task.sleep(for: Self.firstScreenDrawTime)
        // Another surface, or a newer read of this one, took over meanwhile. A new header for
        // the same rows (a count or a name that arrived) is kept, with the rest added below.
        guard session == detailSession,
            case .playlist(let shown)? = detailState.currentValue,
            shown.playlist.id == detail.playlist.id,
            shown.tracks == firstScreenRows
        else { return }
        let full = BrowsingDetailContent.playlist(
            PlaylistDetailViewModel(playlist: shown.playlist, tracks: detail.tracks))
        switch detailState {
        case .loaded: detailState = .loaded(full)
        case .refreshing: detailState = .refreshing(full)
        case .staleCache(_, let error): detailState = .staleCache(full, error)
        default: return
        }
    }

    /// Whether the page shows `playlistID` as an edit from here left it: its rows, or the empty
    /// page a removal of every song showed while that removal saves (#1121).
    private func showsRowsBeingSaved(_ playlistID: String) -> Bool {
        if case .playlist(let shown)? = detailState.currentValue { return shown.playlist.id == playlistID }
        if case .empty = detailState {
            return playlistsSavingRemoval.contains(playlistID) && sidebarSelection == .playlist(playlistID)
        }
        return false
    }

    /// The header row with the sidebar's count when a newer one arrived while the tracks
    /// loaded (Apple Music counts arrive after the listing, #407).
    func withSidebarTrackCount(_ row: PlaylistRowViewModel) -> PlaylistRowViewModel {
        guard api.listsPlaylistsWithoutTrackCounts,
            let summary = playlistsByID[row.id], summary.trackCount != row.trackCount
        else { return row }
        return PlaylistRowViewModel(summary)
    }

    private func playlistIsOwnedByCurrentUser(_ playlist: MusicPlaylistSummary) -> Bool {
        guard let currentUserID, !currentUserID.isEmpty else { return false }
        return currentUserID == playlist.ownerID
    }
}
