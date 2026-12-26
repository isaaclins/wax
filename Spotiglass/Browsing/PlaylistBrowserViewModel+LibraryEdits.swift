import Foundation

/// A removal from the library that waits for the user's confirmation.
enum PendingLibraryRemoval {
    case album(id: String, name: String)
}

/// What Delete removes the selected songs from (#1066).
enum TrackDeleteKeyRemoval {
    case fromPlaylist([TrackRowViewModel], playlistID: String)
    case fromLikedSongs([TrackRowViewModel])

    /// The songs it takes out: the selected ones that can be removed, which may be fewer than
    /// those selected (a local file, an episode, a song that isn't available).
    var rowIDs: Set<String> {
        switch self {
        case .fromPlaylist(let rows, _), .fromLikedSongs(let rows): Set(rows.map(\.id))
        }
    }
}

/// Library edits only some providers offer (`MusicLibraryEdits`): removing songs from a
/// playlist, deleting a playlist and saving albums. The menus offer them only when
/// `supportedLibraryEdits` says so.
extension PlaylistBrowserViewModel {
    var supportedLibraryEdits: MusicLibraryEdits {
        api.supportedLibraryEdits
    }

    /// Songs come out of the user's own playlists and (Spotify) the ones they collaborate on,
    /// the same playlists whose songs can be dragged to a new spot (#1091).
    func canRemoveRows(fromPlaylist playlistID: String?) -> Bool {
        guard supportedLibraryEdits.contains(.removeFromPlaylist),
            let playlistID, playlistID != SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID,
            let me = currentUserID, !me.isEmpty,
            let summary = playlistsByID[playlistID] ?? knownPlaylistSummariesByID[playlistID]
        else { return false }
        return summary.ownerID == me || summary.isCollaborative
    }

    /// Whether taking `rows` out of `playlistID` would also take out copies of their songs that
    /// aren't among them. Spotify's removal names a song by its URI alone and takes out every
    /// copy of it in the playlist (#1139), so there Remove, Delete and Move skip a selection that
    /// would leave a copy behind. A provider that removes one copy (`removeOneCopy`) never does.
    /// Counted in the playlist's rows on screen; a playlist that isn't shown isn't checked here,
    /// and the Spotify client checks the rows again when the playlist changed since.
    func removalTakesOtherCopies(of rows: [TrackRowViewModel], fromPlaylist playlistID: String) -> Bool {
        !songsWithOtherCopies(in: rows, fromPlaylist: playlistID).isEmpty
    }

    /// The URIs among `rows` that `playlistID` also lists in rows that aren't among them, where
    /// removing them would take those copies too (`removalTakesOtherCopies`).
    func songsWithOtherCopies(in rows: [TrackRowViewModel], fromPlaylist playlistID: String) -> Set<String> {
        guard !supportedLibraryEdits.contains(.removeOneCopy),
            playlistID != SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID,
            let listed = loadedRows(ofList: playlistID)
        else { return [] }
        let removing = Set(playlistTrackRemovals(for: rows).map(\.uri))
        guard !removing.isEmpty else { return [] }
        let picked = Set(rows.map(\.id))
        return Set(
            listed.compactMap { row in
                guard !picked.contains(row.id), let uri = row.playableURI, removing.contains(uri) else { return nil }
                return uri
            })
    }

    /// The note for a Remove, Delete or Move that `removalTakesOtherCopies` stopped.
    var otherCopiesStayToast: ToastMessage {
        .done(LocalizedText(SpotiglassL10n.string("playlist.mutation.otherCopiesStay")))
    }

    /// The user's own playlists can be renamed; Liked Songs and other people's can't. A playlist
    /// the library hasn't loaded yet (made in another app, found through Search) can't either:
    /// renaming goes through the library's copy (`renamePlaylist`).
    func canRenamePlaylist(_ summary: MusicPlaylistSummary) -> Bool {
        guard summary.id != SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID,
            playlistsByID[summary.id] != nil,
            let me = currentUserID, !me.isEmpty
        else { return false }
        return summary.ownerID == me
    }

    /// "Edit playlist name" from a tile or card outside the sidebar (Home, Search): opens the
    /// playlist, and its header starts editing the name once it shows (#478).
    func openPlaylistForNameEditing(_ summary: MusicPlaylistSummary) async {
        guard canRenamePlaylist(summary) else { return }
        playlistNameEditRequestID = summary.id
        await selectPlaylist(summary: summary, origin: .extend)
        // The header takes the request once the playlist shows, and an empty playlist (no
        // header) leaves it to its sidebar row (``sidebarPlaylistNameEditRequestID``). When the
        // playlist didn't open (it failed to load, or the user went elsewhere first) the request
        // goes, or opening that playlist later would start editing its name out of nowhere.
        guard playlistNameEditRequestID == summary.id else { return }
        if sidebarSelection == .playlist(summary.id) {
            if case .playlist(let detail)? = detailState.currentValue, detail.playlist.id == summary.id { return }
            if case .empty = detailState { return }
        }
        playlistNameEditRequestID = nil
    }

    /// The rename request for an empty playlist: its page shows a message instead of its
    /// header, so the sidebar row takes it (#478). The window shows a hidden sidebar for it.
    var pendingSidebarPlaylistNameEditID: String? {
        guard let id = playlistNameEditRequestID,
            sidebarSelection == .playlist(id),
            case .empty = detailState
        else { return nil }
        return id
    }

    /// The same request once the sidebar shows, which is when its row can edit.
    var sidebarPlaylistNameEditRequestID: String? {
        isSidebarShown ? pendingSidebarPlaylistNameEditID : nil
    }

    func canDeletePlaylist(_ summary: MusicPlaylistSummary) -> Bool {
        guard supportedLibraryEdits.contains(.deletePlaylist),
            let me = currentUserID, !me.isEmpty
        else { return false }
        return summary.ownerID == me && summary.id != SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID
    }

    // MARK: - Remove from playlist

    /// What the Delete key does with the selected songs of the page showing `playlistID` (#1066):
    /// what the songs' menu offers as Remove there, so it asks and fails the same way.
    /// `nil` where the menu has no Remove (an album, someone else's playlist, a provider that
    /// can't remove songs): Delete then does nothing.
    func deleteKeyRemoval(of rows: [TrackRowViewModel], onPage playlistID: String?) -> TrackDeleteKeyRemoval? {
        guard let playlistID, !rows.isEmpty else { return nil }
        if playlistID == SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID {
            let liked = likedSongsMutationRows(for: rows)
            guard !liked.isEmpty, likedSongsMenuState(for: liked, sourcePlaylistID: playlistID) == .remove else {
                return nil
            }
            return .fromLikedSongs(liked)
        }
        guard canRemoveRows(fromPlaylist: playlistID) else { return nil }
        let playlistRows = playlistMutationRows(for: rows)
        guard !playlistRows.isEmpty else { return nil }
        return .fromPlaylist(playlistRows, playlistID: playlistID)
    }

    /// Runs a Delete key removal as the songs' menu runs its Remove, started from the key itself:
    /// songs leaving a playlist are off the list before this returns (#1121). The task is the rest
    /// of it.
    @discardableResult
    func start(_ removal: TrackDeleteKeyRemoval) -> Task<Void, Never> {
        switch removal {
        case .fromPlaylist(let rows, let playlistID):
            startRemovingRowsFromPlaylist(
                rows, playlistID: playlistID, playlistName: playlistsByID[playlistID]?.name ?? "")
        case .fromLikedSongs(let rows):
            Task { await self.unfavoriteRows(rows) }
        }
    }

    /// Takes `rows` out of `playlistID`. Like a reorder, the open playlist shows it at once: the
    /// rows leave the list before the service is asked (#1121), and a refusal puts them back with
    /// a one-line message. While the service saves, the playlist takes no other removal or drop:
    /// the positions on screen are counted from an order the service doesn't have yet.
    /// The rows are off the list before this returns, without waiting for a task to start; the
    /// task asks the service and shows its answer.
    @discardableResult
    func startRemovingRowsFromPlaylist(_ rows: [TrackRowViewModel], playlistID: String, playlistName: String)
        -> Task<Void, Never>
    {
        let removals = playlistTrackRemovals(for: rows)
        switch removalRefusal(of: rows, removals: removals, playlistID: playlistID) {
        case .noEligibleRows?:
            trackMutationToast = .done(LocalizedText(SpotiglassL10n.string("playlist.mutation.noEligibleTracks")))
            return Task {}
        case .takesOtherCopies?:
            trackMutationToast = otherCopiesStayToast
            return Task {}
        case .editsHeld?:
            return Task {}
        case nil:
            break
        }
        // Positions count in the rows on screen, so the snapshot is the one they were read at, as
        // for a reorder, taken with them before anything changes: a library refresh may put a
        // newer one in the sidebar meanwhile (#1091).
        let rowsSnapshotID =
            shownPlaylistDetail(playlistID)?.playlist.snapshotID ?? playlistsByID[playlistID]?.snapshotID
        let selection = selectedDetailTrackIDs
        let shown = showRemoval(of: rows, playlistID: playlistID)
        // The selection goes with the rows. A page that doesn't show them leaves it to the answer.
        if shown != nil { selectedDetailTrackIDs = [] }
        playlistsSavingRemoval.insert(playlistID)
        return Task {
            await self.saveRemoval(
                removals, playlistID: playlistID, playlistName: playlistName, snapshotID: rowsSnapshotID,
                shown: shown, selection: selection)
        }
    }

    private func saveRemoval(
        _ removals: [MusicPlaylistTrackRemoval], playlistID: String, playlistName: String,
        snapshotID rowsSnapshotID: String?,
        shown: ShownRemoval?, selection: Set<String>
    ) async {
        // Asked after the rows left the list, as for a drop: the question doesn't hold them up.
        guard await ensureEditAllowed(.removeFromPlaylist) else {
            if let shown, stillShows(shown, playlistID: playlistID) {
                putBack(shown, playlistID: playlistID)
                if selectedDetailTrackIDs.isEmpty { selectedDetailTrackIDs = selection }
            }
            playlistsSavingRemoval.remove(playlistID)
            return
        }
        let count = removals.reduce(0) { $0 + $1.positions.count }
        let outcome: Result<String?, Error>
        do {
            outcome = .success(
                try await api.removeTracksFromPlaylist(
                    playlistID: playlistID,
                    items: removals,
                    snapshotID: rowsSnapshotID
                ))
        } catch {
            outcome = .failure(error)
        }
        // A read that started before the service answered lists the songs as they were. The
        // playlist keeps taking no other edit until it has been read again below: after a partial
        // removal the rows on screen are not what the service has.
        reorderGenerationByPlaylistID[playlistID, default: 0] += 1
        playlistsWithReadLeftOut.remove(playlistID)
        switch outcome {
        case .success(let snapshotID):
            rememberSnapshotID(snapshotID, playlistID: playlistID)
            invalidateTracksCache(playlistID: playlistID)
            if shown == nil { selectedDetailTrackIDs = [] }
            adjustSidebarTrackCountAfterEdit(playlistID: playlistID, by: -count)
            await showPlaylistAfterRemoval(playlistID: playlistID, shown: shown)
            let name = shownPlaylistName(playlistID: playlistID, given: playlistName)
            trackMutationToast = .done(
                LocalizedText(
                    SpotiglassL10n.format(
                        "playlist.mutation.removedFromPlaylist",
                        Int64(count),
                        name.string
                    )))
        case .failure(let partial as MusicLibraryPartialEditError):
            // The songs that went stay gone; the playlist shows what it has now (#596). Until a
            // read from the service replaces the rows, they are a guess: no edit counts from them,
            // also when the reads below fail and the page shows the songs read last (#1132).
            playlistsAwaitingServiceRead.insert(playlistID)
            logPartialEdit(partial, playlistID: playlistID)
            rememberSnapshotID(partial.snapshotID, playlistID: playlistID)
            invalidateTracksCache(playlistID: playlistID)
            if shown == nil { selectedDetailTrackIDs = [] }
            adjustSidebarTrackCountAfterEdit(playlistID: playlistID, by: -partial.completed)
            await showPlaylistAfterRemoval(playlistID: playlistID, shown: shown, partly: true)
            let name = shownPlaylistName(playlistID: playlistID, given: playlistName)
            trackMutationToast = Self.failureToast(
                partial, while: "removing songs from a playlist",
                SpotiglassL10n.format(
                    "playlist.mutation.partialRemoveFromPlaylist",
                    Int64(partial.completed),
                    Int64(partial.total),
                    name.string,
                    Self.describeFailure(partial.underlying, operation: .removeFromPlaylist)
                ))
        case .failure(let error):
            if let shown, stillShows(shown, playlistID: playlistID) {
                putBack(shown, playlistID: playlistID)
                if selectedDetailTrackIDs.isEmpty { selectedDetailTrackIDs = selection }
            }
            if let changed = error as? MusicPlaylistChangedElsewhere {
                // The playlist changed elsewhere since its rows were read, and Spotify doesn't list
                // the songs at their positions anymore (#1138): nothing was sent.
                trackMutationToast = Self.failureToast(
                    changed, while: "removing songs from a playlist",
                    SpotiglassL10n.format(
                        "playlist.mutation.removeFailed",
                        SpotiglassL10n.string("playlist.mutation.reorderChangedElsewhere")))
                invalidateTracksCache(playlistID: playlistID)
            } else {
                trackMutationToast = Self.failureToast(error, operation: .removeFromPlaylist)
            }
            // A refusal may still have changed the playlist (a reply lost after the service took
            // it), the playlist may have changed elsewhere, and a read left out during the save may
            // have found changes: the list is read again, in place, as after a failed reorder, so
            // the next try counts in the playlist as it is now. Offline the read fails and the rows
            // stay; a page that didn't show the rows loads again when the playlist changed elsewhere.
            // When Music answered too late to say whether the removal went through, rows put back
            // on screen may list songs it took: nothing counts from them until a read (#1132).
            let read = await showServiceOrder(
                playlistID: playlistID, holdingEditsIfItFails: Self.mayHaveChanged(error))
            if read != .shown, error is MusicPlaylistChangedElsewhere {
                playlistsSavingRemoval.remove(playlistID)
                await refreshCurrentPlaylistMutationDetail(for: [playlistID])
                return
            }
            playlistsSavingRemoval.remove(playlistID)
        }
    }

    /// The rows `shown` took out, back where they were, in whatever state the page is in now: a
    /// refresh that finished during the save must not come back as running.
    private func putBack(_ shown: ShownRemoval, playlistID: String) {
        guard shown.remainingIDs.isEmpty else {
            showReorderedTracks(shown.rows, playlistID: playlistID)
            return
        }
        switch shown.before {
        case .refreshing(let content): detailState = .loaded(content)
        default: detailState = shown.before
        }
        if completeRowsOnScreen?.playlistID == playlistID { completeRowsOnScreen?.tracks = shown.rows }
    }

    /// What the open playlist showed before a removal took its rows out, and the rows it kept.
    struct ShownRemoval {
        let before: BrowsingLoadState<BrowsingDetailContent>
        let rows: [TrackRowViewModel]
        let remainingIDs: [String]
    }

    /// Whether the open playlist still shows what `shown` left of it: nothing else replaced the rows.
    private func stillShows(_ shown: ShownRemoval, playlistID: String) -> Bool {
        guard sidebarSelection == .playlist(playlistID) else { return false }
        if shown.remainingIDs.isEmpty {
            if case .empty = detailState { return true }
            return false
        }
        return shownPlaylistTracks(playlistID)?.map(\.id) == shown.remainingIDs
    }

    /// The open playlist without `rows`, shown before the service answers. Returns what the page
    /// showed before, or `nil` when `playlistID` isn't on screen (or not all of its rows are yet: a
    /// list counted from its first screen would lose the rest).
    /// The rows after the removed ones are numbered anew in the frame after the one that takes
    /// them out: every row whose number changes costs the list time, about 25 ms for a removal in
    /// the middle of 1000 songs, which put the first frame over 50 ms (#1121).
    private func showRemoval(of rows: [TrackRowViewModel], playlistID: String) -> ShownRemoval? {
        guard let detail = shownPlaylistDetail(playlistID), rowsOnScreenAreComplete(detail, playlistID: playlistID)
        else { return nil }
        let before = detailState
        let gone = Set(rows.map(\.id))
        let remaining = detail.tracks.filter { !gone.contains($0.id) }
        guard remaining.count < detail.tracks.count else { return nil }
        let shown = ShownRemoval(before: before, rows: detail.tracks, remainingIDs: remaining.map(\.id))
        guard !remaining.isEmpty else {
            detailState = .empty(LocalizedText(SpotiglassL10n.string("browser.noTracks.emptyPlaylist")))
            return shown
        }
        showReorderedTracks(remaining, playlistID: playlistID)
        MainRunLoop.afterThisFrame { [weak self] in self?.numberRows(shown, playlistID: playlistID) }
        return shown
    }

    /// Why a removal of `rows` from `playlistID` doesn't start.
    private enum RemovalRefusal {
        /// None of the rows can be removed.
        case noEligibleRows
        /// Spotify would take out every copy of these songs, also ones not selected (#1139).
        case takesOtherCopies
        /// An edit still saving: a removal now would send positions of a playlist the service
        /// doesn't have yet, or the same songs again (#1066). A Move out of this playlist still
        /// waiting for its songs to leave: the rows still list them, so positions counted here
        /// would point at other songs once they're gone (#1123). After an edit the service took
        /// only part of, the rows may be guessed until a read replaces them (#1132). Only the first
        /// page of the songs on screen (``showsOnlyFirstPage(of:)``).
        case editsHeld
    }

    private func removalRefusal(
        of rows: [TrackRowViewModel], removals: [MusicPlaylistTrackRemoval], playlistID: String
    ) -> RemovalRefusal? {
        if removals.isEmpty { return .noEligibleRows }
        if removalTakesOtherCopies(of: rows, fromPlaylist: playlistID) { return .takesOtherCopies }
        if holdsEdits(of: playlistID) || isMovingSongsOut(of: playlistID) { return .editsHeld }
        return nil
    }

    /// Whether ``start(_:)`` takes the songs off the open page before it returns:
    /// a removal from a playlist that isn't refused, of rows the page shows. The list hides them
    /// a frame ahead of the page's change by itself (#1127), and only for a removal that makes it:
    /// Liked Songs asks first or waits for the service, and a refused one shows a message.
    func removalShowsAtOnce(_ removal: TrackDeleteKeyRemoval) -> Bool {
        guard case .fromPlaylist(let rows, let playlistID) = removal,
            removalRefusal(of: rows, removals: playlistTrackRemovals(for: rows), playlistID: playlistID) == nil,
            let detail = shownPlaylistDetail(playlistID), rowsOnScreenAreComplete(detail, playlistID: playlistID)
        else { return false }
        let gone = Set(rows.map(\.id))
        return detail.tracks.contains { gone.contains($0.id) }
    }

    /// False while a long list shows its first rows a moment before the rest: an edit counted in
    /// those would leave the rest out.
    private func rowsOnScreenAreComplete(_ detail: PlaylistDetailViewModel, playlistID: String) -> Bool {
        guard let complete = completeRowsOnScreen, complete.playlistID == playlistID else { return true }
        return complete.tracks.count <= detail.tracks.count
    }

    /// The rows `shown` left, numbered from 1 again, unless something else replaced them.
    private func numberRows(_ shown: ShownRemoval, playlistID: String) {
        guard stillShows(shown, playlistID: playlistID), let now = shownPlaylistTracks(playlistID) else { return }
        let numbered = now.enumerated().map { $0.element.at(listPosition: $0.offset + 1) }
        if numbered != now { showReorderedTracks(numbered, playlistID: playlistID) }
    }

    /// After the service took the removal (or part of it): the open playlist is read again, in
    /// place, so later edits count from the service's positions. A page that was emptied, or
    /// wasn't showing the removal, loads as before. Ends the save: the playlist takes edits again
    /// once its rows are the service's. After a removal the service took only `partly`, the rows
    /// on screen are not what it has: when it can't be read in place, the page loads again as it
    /// did before #1121.
    private func showPlaylistAfterRemoval(playlistID: String, shown: ShownRemoval?, partly: Bool = false) async {
        if let shown, stillShows(shown, playlistID: playlistID), shownPlaylistDetail(playlistID) != nil {
            // Numbered now if the frame after hasn't come yet: numbering during the read below
            // would make it drop what the service has.
            numberRows(shown, playlistID: playlistID)
            let read = await showServiceOrder(playlistID: playlistID)
            if read == .empty, shownPlaylistDetail(playlistID) != nil {
                // The service has no songs left: the rest went elsewhere meanwhile.
                detailState = .empty(LocalizedText(SpotiglassL10n.string("browser.noTracks.emptyPlaylist")))
                playlistsSavingRemoval.remove(playlistID)
                return
            }
            if read == .failed, partly {
                // The guessed rows leave the screen before edits are taken again, so nothing is
                // sent from them while the page loads.
                if shownPlaylistDetail(playlistID) != nil { detailState = .loading }
                playlistsSavingRemoval.remove(playlistID)
                await refreshCurrentPlaylistMutationDetail(for: [playlistID])
                return
            }
            // The header's song count, as the sidebar counts it now, for both services: the page
            // isn't loaded again, which is where the header took the count before (#1121).
            if let detail = shownPlaylistDetail(playlistID), let summary = playlistsByID[playlistID],
                summary.trackCount != detail.playlist.trackCount
            {
                showReorderedTracks(detail.tracks, playlistID: playlistID, playlist: PlaylistRowViewModel(summary))
            }
            playlistsSavingRemoval.remove(playlistID)
        } else if let shown, shown.remainingIDs.isEmpty, !partly, stillShows(shown, playlistID: playlistID) {
            // Every song went and the service took them all: the empty page already shows it. The
            // playlist is still read once, quietly, for songs added elsewhere meanwhile; only then
            // does the page load again, so an empty playlist doesn't flash the loading state.
            // try?: a failed read keeps the empty page the service already confirmed.
            let items = try? await api.playlistTracks(playlistID: playlistID, limit: 50, maxPages: 200)
            playlistsSavingRemoval.remove(playlistID)
            if let items, !items.isEmpty, stillShows(shown, playlistID: playlistID),
                case .playlist(let before)? = shown.before.currentValue
            {
                // Songs added elsewhere meanwhile: they show from this read, in place.
                invalidateTracksCache(playlistID: playlistID)
                let header = playlistsByID[playlistID].map(PlaylistRowViewModel.init) ?? before.playlist
                let rows = TrackRowViewModel.numberedPlaylistRows(items)
                detailState = .loaded(.playlist(PlaylistDetailViewModel(playlist: header, tracks: rows)))
                if completeRowsOnScreen?.playlistID == playlistID { completeRowsOnScreen?.tracks = rows }
            }
        } else {
            // A load while the save is still marked would keep the rows on screen as they are.
            playlistsSavingRemoval.remove(playlistID)
            await refreshCurrentPlaylistMutationDetail(for: [playlistID])
        }
    }

    /// Whether `playlistID` has a new order or a removal of songs still saving: its rows on screen
    /// count from an order the service doesn't have yet, so it takes no other edit (#1121).
    func isSavingEdit(of playlistID: String) -> Bool {
        reorderingPlaylistID == playlistID || playlistsSavingRemoval.contains(playlistID)
    }

    /// Whether `playlistID` takes no removal, drop or Move now: an edit of it is still saving
    /// (``isSavingEdit(of:)``), or an edit the service took only part of left rows on screen that
    /// no read from the service has replaced yet (#1132), or its page shows only the first page of
    /// its songs: a drop's order would leave out the rest, and a song's other copies may be
    /// further down. Liked Songs has no order to save, and its songs go by their IDs.
    func holdsEdits(of playlistID: String) -> Bool {
        isSavingEdit(of: playlistID) || playlistsAwaitingServiceRead.contains(playlistID)
            || (playlistID != SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID
                && showsOnlyFirstPage(of: playlistID))
    }

    /// Holds edits of `playlistID` until a read replaces its rows (#1132). When its page is open, the
    /// page says the playlist couldn't be read, with Retry: Delete, drag and Move doing nothing
    /// would otherwise go unexplained. `readFailure` is why the read failed; `nil` when a read
    /// answered but may list the playlist as it was before an edit.
    func holdEditsUntilRead(_ playlistID: String, readFailure: Error?) {
        playlistsAwaitingServiceRead.insert(playlistID)
        guard let detail = shownPlaylistDetail(playlistID) else { return }
        let operation = "reading a playlist again after an edit"
        let context: [LogField] = [.private("playlist", playlistID)]
        let shown =
            readFailure.map { Self.reportedError($0, while: operation, context: context) }
            ?? ErrorReporting.report(
                nil, while: operation, in: .browsing, context: context, level: .info,
                showing: ErrorMessage(
                    title: SpotiglassL10n.string("error.browsing.generic.title"),
                    message: SpotiglassL10n.string("error.generic.tryAgain"),
                    canRetry: true))
        detailState = .staleCache(.playlist(detail), shown)
    }

    /// Whether a failed edit may have changed the playlist, so the rows on screen are a guess
    /// (#1132): Music didn't answer in time and may carry out the rest after the error (#411), or
    /// Music quit partway through a drop's moves after it may have moved some songs (#1168).
    static func mayHaveChanged(_ error: Error) -> Bool {
        let error = error as? AppleMusicLibraryEditError
        return error == .musicStillBusy || error == .musicStoppedPartway
    }

    /// Whether a Move out of `playlistID` still waits for its songs to leave it (#1123). Not part
    /// of ``isSavingEdit(of:)``: the Move reads the playlist again itself once they're out, and
    /// that read has to be shown.
    func isMovingSongsOut(of playlistID: String) -> Bool {
        songRemovalsInFlight.contains { $0.hasPrefix("\(playlistID)/") }
    }

    /// Marks songs as being removed, or `nil` when a removal of any of them is still running.
    func startSongRemoval(_ keys: [String]) -> Set<String>? {
        let keys = Set(keys)
        guard songRemovalsInFlight.isDisjoint(with: keys) else { return nil }
        songRemovalsInFlight.formUnion(keys)
        return keys
    }

    // MARK: - Reorder (#543)

    /// True when the rows of `playlistID` can be dragged to a new spot: the provider can save a
    /// new order, and the playlist is the user's own or (Spotify) one they collaborate on.
    /// Liked Songs, albums and other people's playlists keep their order.
    func canReorderTracks(inPlaylist playlistID: String?) -> Bool {
        guard supportedLibraryEdits.contains(.reorderPlaylistTracks),
            let playlistID, playlistID != SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID,
            let me = currentUserID, !me.isEmpty,
            !playlistsRefusingReorder.contains(playlistID),
            let summary = playlistsByID[playlistID] ?? knownPlaylistSummariesByID[playlistID]
        else { return false }
        return summary.ownerID == me || summary.isCollaborative
    }

    /// Drops the rows `rowIDs` of the open playlist before the row at `offset` (a position in
    /// the list as shown; the row count drops them at the end), like the Spotify and Music
    /// apps: the list shows the new order at once, the service saves it, and a failed save puts
    /// the rows back with a one-line message. A drop while an earlier order or a removal of songs
    /// is still saving does nothing: the positions on screen count from an order the service
    /// doesn't have yet (#1121). So does a drop while a Move waits for its songs to leave this
    /// playlist: the rows still list them, and the order would count them (#1123).
    ///
    /// The new order is on screen before this returns, without waiting for a task to start
    /// (#1127). The task saves it; `nil` when the drop does nothing.
    @discardableResult
    func startMovingTracks(rowIDs: [String], toOffset offset: Int, inPlaylist playlistID: String)
        -> Task<Void, Never>?
    {
        guard let plan = plannedReorder(rowIDs: rowIDs, toOffset: offset, inPlaylist: playlistID) else { return nil }
        let reordered = Self.rows(plan.shown, in: plan.order)
        showReorderedTracks(reordered, playlistID: playlistID)
        reorderingPlaylistID = playlistID
        return Task {
            defer { reorderingPlaylistID = nil }
            await saveReorder(plan, reordered: reordered, playlistID: playlistID)
        }
    }

    /// Whether ``startMovingTracks(rowIDs:toOffset:inPlaylist:)`` shows a new order: the list
    /// moves the rows a frame ahead of the page's change by itself, and only for a drop that
    /// makes one (#1127).
    func reorderShowsAtOnce(rowIDs: [String], toOffset offset: Int, inPlaylist playlistID: String) -> Bool {
        plannedReorder(rowIDs: rowIDs, toOffset: offset, inPlaylist: playlistID) != nil
    }

    private struct PlannedReorder {
        let detail: PlaylistDetailViewModel
        let shown: [TrackRowViewModel]
        let order: [Int]
    }

    private func plannedReorder(rowIDs: [String], toOffset offset: Int, inPlaylist playlistID: String)
        -> PlannedReorder?
    {
        guard reorderingPlaylistID == nil, !holdsEdits(of: playlistID),
            !isMovingSongsOut(of: playlistID),
            canReorderTracks(inPlaylist: playlistID),
            let detail = shownPlaylistDetail(playlistID),
            // A long list shows its first rows a moment before the rest; an order counted in those
            // would leave the rest out.
            rowsOnScreenAreComplete(detail, playlistID: playlistID)
        else { return nil }
        let shown = detail.tracks
        let positions = Set(rowIDs.compactMap { id in shown.firstIndex { $0.id == id } })
        guard !positions.isEmpty else { return nil }
        let order = PlaylistTrackReorder.order(count: shown.count, moving: positions, toOffset: offset)
        guard !PlaylistTrackReorder.isUnchanged(order) else { return nil }
        return PlannedReorder(detail: detail, shown: shown, order: order)
    }

    /// Saves the order a drop showed: puts the rows back when it fails.
    private func saveReorder(_ plan: PlannedReorder, reordered: [TrackRowViewModel], playlistID: String) async {
        let (detail, shown, order) = (plan.detail, plan.shown, plan.order)
        guard await ensureEditAllowed(.reorderPlaylist) else {
            await putBack(shown, replacing: reordered, playlistID: playlistID)
            return
        }
        do {
            // Positions count in the rows on screen, so the snapshot is the one they were read
            // at, not the sidebar's: a library refresh may have learned a newer one meanwhile.
            let newSnapshotID = try await api.reorderPlaylistTracks(
                playlistID: playlistID,
                reorder: MusicPlaylistReorder(order: order, currentTrackIDs: shown.map(\.spotifyTrackID)),
                snapshotID: detail.playlist.snapshotID
            )
            // A read that started before this point lists the old order: it must not replace the
            // new one now that the service has it.
            reorderGenerationByPlaylistID[playlistID, default: 0] += 1
            invalidateTracksCache(playlistID: playlistID)
            if let newSnapshotID { recordSnapshotID(newSnapshotID, playlistID: playlistID) }
            playlistsWithReadLeftOut.remove(playlistID)
            // Something else replaced the rows meanwhile: they are read again, in place.
            if let now = shownPlaylistTracks(playlistID), now != reordered {
                await showServiceOrder(playlistID: playlistID)
            }
        } catch let partial as MusicPlaylistReorderPartialFailure {
            reorderGenerationByPlaylistID[playlistID, default: 0] += 1
            // Spotify took the first requests of the order and not the rest: the screen shows
            // the order the playlist has now, under the snapshot those requests returned, so
            // the next edit counts from it.
            invalidateTracksCache(playlistID: playlistID)
            if let snapshotID = partial.snapshotID { recordSnapshotID(snapshotID, playlistID: playlistID) }
            playlistsWithReadLeftOut.remove(playlistID)
            if shownPlaylistTracks(playlistID) == reordered {
                showReorderedTracks(Self.rows(shown, in: partial.orderSoFar), playlistID: playlistID)
            } else {
                // Something else replaced the rows meanwhile. If they can't be read, they may not
                // be the playlist's order now, so nothing counts from them (#1132).
                await showServiceOrder(playlistID: playlistID, holdingEditsIfItFails: true)
            }
            let service = MusicServiceSelection.current
            trackMutationToast = Self.failureToast(
                partial, while: "reordering a playlist",
                SpotiglassL10n.format(
                    "playlist.mutation.reorderPartlySaved",
                    Self.describeFailure(partial.underlying, operation: .reorderPlaylist, service: service)
                ))
        } catch {
            await putBack(shown, replacing: reordered, playlistID: playlistID)
            let service = MusicServiceSelection.current
            trackMutationToast = Self.failureToast(
                error, while: "reordering a playlist",
                SpotiglassL10n.format(
                    "playlist.mutation.reorderFailed",
                    (error as? MusicPlaylistChangedElsewhere)?.localizedDescription
                        ?? Self.describeFailure(error, operation: .reorderPlaylist, service: service)
                ))
            // Apple Music's smart playlists can't be reordered, and nothing says so before
            // Music refuses: the playlist stops offering dragging after the first try.
            if error as? AppleMusicLibraryEditError == .notEditable {
                playlistsRefusingReorder.insert(playlistID)
            }
            // A failed save may still have changed the playlist (a reply lost after Spotify applied
            // it, Music stopping partway through its moves), both services refuse a playlist that
            // changed elsewhere since it was opened, and a read left out while this save ran may
            // have found changes: the list is read again, in place, so the screen and every later
            // drag count from the service's order. Offline the read fails and the rows stay back.
            playlistsWithReadLeftOut.remove(playlistID)
            // When Music answered too late to say how far the moves got, or quit partway through
            // them, the order on screen may not be the playlist's: nothing counts from it until a
            // read (#1132, #1168). A read that started before the drop lists the order from before
            // it, so it doesn't count as that read.
            if Self.mayHaveChanged(error) { reorderGenerationByPlaylistID[playlistID, default: 0] += 1 }
            await showServiceOrder(playlistID: playlistID, holdingEditsIfItFails: Self.mayHaveChanged(error))
        }
    }

    /// Spotify's new snapshot after an edit, so the next edit names the playlist as it is now
    /// (#893). The open playlist's rows are left to the read that follows the edit, and keep the
    /// snapshot they were read at until it lands: their positions only hold there.
    func rememberSnapshotID(_ snapshotID: String?, playlistID: String) {
        guard let snapshotID, !snapshotID.isEmpty else { return }
        if let summary = playlistsByID[playlistID] {
            playlistsByID[playlistID] = summary.with(snapshotID: snapshotID)
            try? cache.savePlaylists(playlistsInSidebarOrder(), cachedAt: now())
        }
        if let summary = knownPlaylistSummariesByID[playlistID] {
            knownPlaylistSummariesByID[playlistID] = summary.with(snapshotID: snapshotID)
        }
    }

    /// `rows` put in `order` (`order[i]` = the current position of the row that goes to `i`),
    /// numbered anew with the same row IDs.
    private static func rows(_ rows: [TrackRowViewModel], in order: [Int]) -> [TrackRowViewModel] {
        order.enumerated().map { rows[$0.element].at(listPosition: $0.offset + 1) }
    }

    /// The open playlist, when `playlistID` is the playlist on screen.
    func shownPlaylistDetail(_ playlistID: String) -> PlaylistDetailViewModel? {
        guard case .playlist(let detail)? = detailState.currentValue, detail.playlist.id == playlistID else {
            return nil
        }
        return detail
    }

    /// The open playlist's rows, when `playlistID` is the playlist on screen.
    private func shownPlaylistTracks(_ playlistID: String) -> [TrackRowViewModel]? {
        shownPlaylistDetail(playlistID)?.tracks
    }

    /// All rows of the open playlist or album, in its own order. A long list shows its first rows
    /// a moment before the rest: these are the complete ones.
    func loadedRows(ofList id: String) -> [TrackRowViewModel]? {
        guard let shown = shownPlaylistTracks(id) else { return nil }
        guard let complete = completeRowsOnScreen, complete.playlistID == id, complete.tracks.count > shown.count
        else { return shown }
        return complete.tracks
    }

    private func showReorderedTracks(
        _ tracks: [TrackRowViewModel], playlistID: String, snapshotID: String? = nil,
        playlist header: PlaylistRowViewModel? = nil
    ) {
        guard let detail = shownPlaylistDetail(playlistID) else { return }
        let playlist = snapshotID.map { detail.playlist.at(snapshotID: $0) } ?? header ?? detail.playlist
        let content = BrowsingDetailContent.playlist(PlaylistDetailViewModel(playlist: playlist, tracks: tracks))
        switch detailState {
        case .loaded: detailState = .loaded(content)
        case .refreshing: detailState = .refreshing(content)
        case .staleCache(_, let error): detailState = .staleCache(content, error)
        case .loading, .empty, .error: return
        }
        if completeRowsOnScreen?.playlistID == playlistID {
            completeRowsOnScreen?.tracks = tracks
        }
    }

    /// After a failed save: the old order goes back when the screen still shows the new one;
    /// rows something else put there meanwhile are read once more, in place.
    private func putBack(_ previous: [TrackRowViewModel], replacing reordered: [TrackRowViewModel], playlistID: String)
        async
    {
        guard let now = shownPlaylistTracks(playlistID) else { return }
        if now == reordered {
            showReorderedTracks(previous, playlistID: playlistID)
        } else {
            await showServiceOrder(playlistID: playlistID)
        }
    }

    /// Reads the playlist again and shows the service's order in place of the rows on screen,
    /// without a loading state in between (the list doesn't blank or lose its scroll spot): rows
    /// the service still lists the same way keep their identity. Rows that changed on screen while
    /// it read are left as they are. Says whether the service's songs are shown (or something
    /// else replaced the rows meanwhile), the service has no songs left, or the read failed.
    /// `holdingEditsIfItFails`: the rows on screen may not be what the service has, so when they
    /// can't be read the playlist holds edits until a read replaces them (#1132).
    @discardableResult
    private func showServiceOrder(playlistID: String, holdingEditsIfItFails hold: Bool = false) async
        -> ServiceOrderRead
    {
        guard let shown = shownPlaylistTracks(playlistID) else {
            if hold { playlistsAwaitingServiceRead.insert(playlistID) }
            return .failed
        }
        let items: [MusicPlaylistTrackItem]
        do {
            items = try await api.playlistTracks(playlistID: playlistID, limit: 50, maxPages: 200)
        } catch {
            // A failed read is the `.failed` answer; the caller decides what the rows do.
            if hold {
                holdEditsUntilRead(playlistID, readFailure: error)
            } else {
                SpotiglassLog.info(
                    .browsing, "Reading a playlist again after an edit failed: \(SpotiglassLog.describe(error))")
            }
            return .failed
        }
        // Rows something else put there while this read ran are newer than its answer, empty or not.
        guard shownPlaylistTracks(playlistID) == shown else { return .shown }
        // The service's songs replace the rows on screen (or its empty playlist does, below).
        playlistsAwaitingServiceRead.remove(playlistID)
        if showsOnlyFirstPage(of: playlistID) { firstPageOnScreen = nil }
        guard !items.isEmpty else { return .empty }
        invalidateTracksCache(playlistID: playlistID)
        let rows = TrackRowViewModel.numberedPlaylistRows(items)
        if rows != shown { showReorderedTracks(rows, playlistID: playlistID) }
        return .shown
    }

    /// What reading the open playlist again in place came to (`showServiceOrder`).
    enum ServiceOrderRead {
        case shown
        case empty
        case failed
    }

    /// Spotify's new snapshot after a reorder, so the next edit and the track cache name the
    /// playlist as it is now.
    private func recordSnapshotID(_ snapshotID: String, playlistID: String) {
        rememberSnapshotID(snapshotID, playlistID: playlistID)
        // The open playlist's rows are in the new order now; the next drop counts from them.
        if let detail = shownPlaylistDetail(playlistID) {
            showReorderedTracks(detail.tracks, playlistID: playlistID, snapshotID: snapshotID)
        }
    }

    // MARK: - Delete playlist

    /// Shows the confirmation; `deletePlaylist(_:)` does the work once the user confirms.
    func requestPlaylistDeletion(_ summary: MusicPlaylistSummary) {
        guard canDeletePlaylist(summary) else { return }
        playlistPendingDeletion = summary
    }

    func deletePlaylist(_ summary: MusicPlaylistSummary) async {
        playlistPendingDeletion = nil
        guard canDeletePlaylist(summary) else { return }
        do {
            try await api.deletePlaylist(playlistID: summary.id)
        } catch {
            trackMutationToast = Self.failureToast(error, operation: .deletePlaylist)
            return
        }
        removeSidebarPlaylist(id: summary.id)
        if sidebarSelection == .playlist(summary.id) {
            await selectSidebar(.home)
        }
        forgetDeletedPlaylist(id: summary.id)
        trackMutationToast = .done(
            LocalizedText(SpotiglassL10n.format("playlist.mutation.deletedPlaylist", summary.name)))
    }

    /// Keeps the sidebar's "N tracks" in step with an edit, instead of the count the playlist
    /// had when the list was loaded (#395), for every service: Spotify's add and move change the
    /// playlist too, and its next playlist load replaces this count with the server's (#1082).
    func adjustSidebarTrackCountAfterEdit(playlistID: String, by delta: Int) {
        guard delta != 0 else { return }
        // A count run that was already reading the library may have the count from before the
        // edit, or one that already has it: either way the playlist is counted again with the
        // edit, and that count replaces this quick one.
        playlistTrackCountEdits[playlistID, default: 0] += 1
        countPlaylistTracks(of: playlistID)
        guard let summary = playlistsByID[playlistID], let count = summary.trackCount else { return }
        let adjusted = summary.with(trackCount: max(0, count + delta))
        playlistsByID[playlistID] = adjusted
        guard let rows = playlistState.currentValue else { return }
        let updated = rows.map { $0.id == playlistID ? PlaylistRowViewModel(adjusted) : $0 }
        switch playlistState {
        case .loading, .empty, .error:
            break
        case .loaded:
            playlistState = .loaded(updated)
        case .refreshing:
            playlistState = .refreshing(updated)
        case .staleCache(_, let displayError):
            playlistState = .staleCache(updated, displayError)
        }
        try? cache.savePlaylists(playlistsInSidebarOrder(), cachedAt: now())
    }

    private func removeSidebarPlaylist(id: String) {
        playlistsByID[id] = nil
        knownPlaylistSummariesByID[id] = nil
        invalidateTracksCache(playlistID: id)
        guard let rows = playlistState.currentValue else { return }
        let remaining = rows.filter { $0.id != id }
        switch playlistState {
        case .loading, .empty, .error:
            break
        case .loaded:
            playlistState =
                remaining.isEmpty
                ? .empty(LocalizedText.noPlaylists(on: MusicServiceSelection.current))
                : .loaded(remaining)
        case .refreshing:
            playlistState = .refreshing(remaining)
        case .staleCache(_, let displayError):
            playlistState = .staleCache(remaining, displayError)
        }
        try? cache.savePlaylists(playlistsInSidebarOrder(), cachedAt: now())
    }

    // MARK: - Albums

    /// What the album page offers, in its header button and its header menu alike (#1069): both
    /// read this, so a save or removal from one shows in the other. `nil` when the provider can't
    /// save albums; `.unavailable` while the album's state is not known yet.
    func albumLibraryState(for albumID: String) -> TrackSelectionLikedState? {
        guard supportedLibraryEdits.contains(.saveAlbums) else { return nil }
        switch savedAlbumStates[albumID] {
        case .some(true): return .remove
        case .some(false): return .add
        case .none: return .unavailable
        }
    }

    /// After a song was liked or unliked: where saving an album saves its songs (Apple Music), an
    /// album's saved state may have changed with it, so each is asked again, the album on screen
    /// at once, so its header button doesn't stay off (#1069). An album with a save or removal
    /// still going out keeps its state: that edit sets it when it's answered. On Spotify albums
    /// and Liked Songs are apart, and a like changes no album.
    func forgetSavedAlbumStates() {
        guard supportedLibraryEdits.contains(.markSavedSongs) else { return }
        savedAlbumStates = savedAlbumStates.filter { albumLibraryEdits[$0.key] != nil }
        albumStateCheckFailures = []
        guard let album = shownPlaylistDetail?.playlist, album.isAlbumDetail, savedAlbumStates[album.id] == nil
        else { return }
        Task { await loadSavedAlbumState(for: album.id) }
    }

    /// How long a failed check whether an album is saved waits before each try again (#1115).
    static let albumStateRetryDelays: [Duration] = [.seconds(2), .seconds(6)]

    /// Whether the album's saved state couldn't be found out, after trying again too (#1115).
    func albumStateCheckFailed(for albumID: String) -> Bool {
        albumStateCheckFailures.contains(albumID)
    }

    /// Whether the album shows removed while its removal has waited long for the service on this
    /// Mac, which still doesn't have the album (#1284): the page says so in one line.
    func albumRemovalIsStuck(for albumID: String) -> Bool {
        savedAlbumStates[albumID] == false && api.albumRemovalIsStuck(id: albumID)
    }

    /// Asks whether the album is saved, unless that's known. A failed check is tried again after
    /// 2 s and 6 s while the page is open (#1115); after that the button says it couldn't find out.
    func loadSavedAlbumState(for albumID: String) async {
        guard supportedLibraryEdits.contains(.saveAlbums), !albumID.isEmpty, savedAlbumStates[albumID] == nil else {
            return
        }
        let clock = albumStateRetryClock
        for attempt in 0...Self.albumStateRetryDelays.count {
            if attempt > 0 {
                // try?: the wait only fails when cancelled (the page closed), checked right below.
                try? await clock.sleep(
                    until: clock.now.advanced(by: Self.albumStateRetryDelays[attempt - 1]), tolerance: nil)
                guard !Task.isCancelled, savedAlbumStates[albumID] == nil else { return }
            }
            do {
                let statuses = try await api.savedAlbumStatuses(ids: [albumID])
                // Known meanwhile (an edit's answer, another check): that one stays.
                guard !Task.isCancelled, let status = statuses.first, savedAlbumStates[albumID] == nil else { return }
                albumStateCheckFailures.remove(albumID)
                savedAlbumStates[albumID] = status
                return
            } catch {
                guard !Task.isCancelled else { return }
                SpotiglassLog.info(
                    .browsing,
                    "Checking whether an album is saved failed (try \(attempt + 1) of \(Self.albumStateRetryDelays.count + 1)): \(SpotiglassLog.describe(error))"
                )
            }
        }
        albumStateCheckFailures.insert(albumID)
    }

    /// Saves the album when it is not in the library, removes it when it is. The menu shows the
    /// new state at once and goes back if the edit fails.
    /// Removing asks first when the provider's removal also empties playlists
    /// (`MusicLibraryEdits.confirmLibraryRemoval`); the confirmation calls back with `confirmed`.
    func toggleAlbumInLibrary(albumID: String, albumName: String, confirmed: Bool = false) async {
        guard let isSaved = savedAlbumStates[albumID] else { return }
        if isSaved, !confirmed, supportedLibraryEdits.contains(.confirmLibraryRemoval) {
            pendingLibraryRemoval = .album(id: albumID, name: albumName)
            return
        }
        savedAlbumStates[albumID] = !isSaved
        let marks = markOpenAlbumRows(nil, inLibrary: !isSaved, albumID: albumID)
        // The Albums section shows the press in the same update as the button, and goes back
        // with it when the edit fails (#1268).
        let sidebarBefore = savedAlbumEdits[albumID]
        noteSavedAlbumEdit(albumID: albumID, albumName: albumName, isSaved: !isSaved)
        // Presses go out one after another (#1069): a quick second press on the header button
        // would otherwise send its removal while the save is still on its way, and the two could
        // arrive the other way round. The button shows each press at once all the same.
        var queue = albumLibraryEdits[albumID] ?? AlbumLibraryEditQueue(confirmed: isSaved)
        queue.presses += 1
        let press = queue.presses
        let previous = queue.last
        let edit = Task { @MainActor [weak self] in
            await previous?.value
            await self?.sendAlbumLibraryEdit(
                albumID: albumID, albumName: albumName, isSaved: isSaved, press: press, marks: marks,
                sidebarBefore: sidebarBefore)
        }
        queue.last = edit
        albumLibraryEdits[albumID] = queue
        await edit.value
        if albumLibraryEdits[albumID]?.presses == press { albumLibraryEdits[albumID] = nil }
    }

    /// Sends one press's save or removal, once the ones before it have answered. A press that
    /// asks for what the service already has (a save that failed, then its undo) sends nothing.
    /// A failure puts the button and the album's song marks back to what the service last
    /// confirmed, unless a later press is still to go out: that one decides.
    private func sendAlbumLibraryEdit(
        albumID: String, albumName: String, isSaved: Bool, press: Int, marks: OpenAlbumMarks?,
        sidebarBefore: SavedAlbumEdit?
    ) async {
        guard let confirmed = albumLibraryEdits[albumID]?.confirmed, confirmed == isSaved else {
            // Nothing goes out: the service already has what this press shows.
            if albumLibraryEdits[albumID]?.presses == press {
                savedAlbumEdits[albumID]?.answered = true
                showSavedAlbums()
            }
            return
        }
        do {
            if isSaved {
                try await api.removeSavedAlbums(ids: [albumID])
            } else {
                try await api.saveAlbums(ids: [albumID])
            }
            albumLibraryEdits[albumID]?.confirmed = !isSaved
            // A check that answered while this was on its way may have put the old state back.
            if albumLibraryEdits[albumID]?.presses == press {
                savedAlbumStates[albumID] = !isSaved
                // From here a read of the service's list can show the edit arrived.
                savedAlbumEdits[albumID]?.answered = true
            }
            // The Albums section showed it at the press; the service's list is read again.
            refreshSavedAlbums()
            // Removing an album takes its songs out of the library (Apple Music), so playlists and
            // Liked Songs load again. Adding one likes none of its songs (#1268).
            if isSaved, supportedLibraryEdits.contains(.markSavedSongs) {
                forgetSavedTrackStates()
                // Which songs, the hearts and the other windows don't know: they ask again (#982).
                shareLikedSongsEdit(ids: [], isSaved: nil)
                invalidateLikedSongsCache()
                recountPlaylistTracksAfterLibraryRemoval()
                await refreshLikedSongsDetailAfterMutation()
            }
            // A nameless album's stand-in is said in the language the note is read in (#571). A
            // removal Music on this Mac can't carry out yet says so: it finishes once Music has
            // the album (#1269).
            let note =
                !isSaved
                ? "playlist.mutation.addedAlbum"
                : api.albumRemovalIsWaiting(id: albumID)
                    ? "playlist.mutation.removedAlbumWaitingForMusic" : "playlist.mutation.removedAlbum"
            trackMutationToast = .done(
                LocalizedText(SpotiglassL10n.format(note, UnnamedMusicItem.displayName(albumName, kind: .album))))
        } catch {
            // A later press already set the button and the songs' marks to what it wants; it
            // goes out next and decides.
            if albumLibraryEdits[albumID]?.presses == press {
                savedAlbumStates[albumID] = isSaved
                undoOpenAlbumMarks(marks)
                // The press before this one, if any, was answered before this one went out.
                savedAlbumEdits[albumID] = sidebarBefore.map { edit in
                    var answered = edit
                    answered.answered = true
                    return answered
                }
                showSavedAlbums()
            }
            trackMutationToast = Self.failureToast(error, operation: isSaved ? .removeAlbum : .saveAlbum)
        }
    }

    // MARK: - Saved albums in the sidebar (#1268)

    /// How long an album added or removed from here is laid over the service's list: the library
    /// on this Mac can take minutes to show an album added through Apple Music.
    static let savedAlbumEditLifetime: TimeInterval = 12 * 60 * 60

    /// Reads the albums in the library for the sidebar, in the background. A failed read keeps the
    /// list the sidebar has; without one the section says that it failed (#1296).
    func refreshSavedAlbums() {
        savedAlbumsTask?.cancel()
        savedAlbumsTask = Task { @MainActor [weak self, api] in
            do {
                let albums = try await api.currentUserSavedAlbums()
                guard !Task.isCancelled, let self else { return }
                self.savedAlbumsReadEnded(error: nil)
                self.listedSavedAlbums = albums
                self.hasReadSavedAlbums = true
                self.showSavedAlbums()
            } catch {
                // A newer read took over, or the account left: that one decides.
                guard !Task.isCancelled, let self else { return }
                if error is CancellationError {
                    self.isRetryingSavedAlbums = false
                    return
                }
                let shown = ErrorReporting.report(
                    error, while: "loading the saved albums", in: .browsing,
                    context: [.public("listedAlbums", self.listedSavedAlbums.count)],
                    showing: Self.savedAlbumsErrorMessage(for: error))
                self.savedAlbumsReadEnded(error: self.hasReadSavedAlbums ? nil : shown)
            }
        }
    }

    /// Retry in the Albums section. The line stays, with a spinner in place of the button, until
    /// the answer is here.
    func retrySavedAlbums() {
        isRetryingSavedAlbums = true
        refreshSavedAlbums()
    }

    /// The sign-in is back after a pause or a reconnect: a list that couldn't be read is read
    /// again (#1296).
    func reloadSavedAlbumsIfFailed() async {
        guard savedAlbumsError != nil else { return }
        refreshSavedAlbums()
        await savedAlbumsTask?.value
    }

    /// Publishes only what changed: the sidebar draws again for each.
    private func savedAlbumsReadEnded(error: DisplayError?) {
        if isRetryingSavedAlbums { isRetryingSavedAlbums = false }
        if savedAlbumsError != error { savedAlbumsError = error }
    }

    /// The Albums section's one line: a sign-in that expired or lacks the permission asks to
    /// reconnect, as its button does (#1383), anything else says the albums didn't load. Each has a
    /// way out, also a refusal that other pages show without Retry.
    static func savedAlbumsErrorMessage(for error: Error) -> ErrorMessage {
        var message = displayError(for: error)
        switch error as? SpotifyAPIError {
        case .insufficientScope, .unauthorized:
            message.messageText = LocalizedText(SpotiglassL10n.string("browser.albums.reconnect"))
            message.action = .reauthenticate
        default:
            message.messageText = LocalizedText(SpotiglassL10n.string("browser.albums.loadFailed"))
            message.action = .retry
        }
        return message
    }

    /// An album added or removed from here shows in the Albums section at once, before the
    /// service answers.
    func noteSavedAlbumEdit(albumID: String, albumName: String, isSaved: Bool) {
        let known = shownAlbum(albumID) ?? listedSavedAlbums.first { $0.id == albumID }
        // Added again while the list still has the copy the removal is taking out.
        let followsRemoval = isSaved && savedAlbumEdits[albumID].map { $0.album == nil } == true
        let album = isSaved ? known : nil
        savedAlbumEdits[albumID] = SavedAlbumEdit(
            album: isSaved
                ? (album
                    ?? MusicAlbum(
                        id: albumID, name: albumName, artists: [], imageURL: nil,
                        uri: "\(likedSongsService == .appleMusic ? "applemusic" : "spotify"):album:\(albumID)"))
                : nil,
            name: albumName,
            artist: known?.artists.first,
            at: now(),
            awaitsRemovalInList: followsRemoval
        )
        showSavedAlbums()
    }

    /// The open album page's album, as the Albums section lists it.
    private func shownAlbum(_ albumID: String) -> MusicAlbum? {
        guard let detail = shownPlaylistDetail, detail.playlist.isAlbumDetail, detail.playlist.id == albumID else {
            return nil
        }
        let scheme = detail.tracks.first?.playableURI?.split(separator: ":").first.map(String.init)
        return MusicAlbum(
            id: albumID,
            name: detail.playlist.playlistName,
            artists: detail.playlist.owner.isEmpty ? [] : [detail.playlist.owner],
            imageURL: detail.playlist.artworkURL,
            uri: "\(scheme ?? (likedSongsService == .appleMusic ? "applemusic" : "spotify")):album:\(albumID)"
        )
    }

    /// The service's list with the edits from here on top. An added album shows first until the
    /// list has it (by ID, or by title and artist: Apple Music lists the library copy under
    /// another ID); a removed one stays out while the list still has it. Only a list read after
    /// the service answered the press can end its edit: one from before (an album removed moments
    /// ago, still listed) says nothing about it. An album added again right after its removal
    /// was answered is still listed from before the removal: its add ends only once the list has
    /// shown the album gone, then back.
    func showSavedAlbums() {
        let cutoff = now().addingTimeInterval(-Self.savedAlbumEditLifetime)
        let listed = listedSavedAlbums
        let isListed: (String, SavedAlbumEdit) -> Bool = { id, edit in
            listed.contains { $0.id == id || Self.isSameAlbum($0, as: edit) }
        }
        var kept: [String: SavedAlbumEdit] = [:]
        for (id, var edit) in savedAlbumEdits where edit.at >= cutoff {
            let listedNow = isListed(id, edit)
            if edit.awaitsRemovalInList, !listedNow { edit.awaitsRemovalInList = false }
            guard edit.answered, !edit.awaitsRemovalInList else {
                kept[id] = edit
                continue
            }
            if edit.album == nil ? listedNow : !listedNow { kept[id] = edit }
        }
        savedAlbumEdits = kept
        // An add shows on top, so the list's own copy of it (from before a removal that is going
        // out) doesn't show twice.
        let laidOver = savedAlbumEdits
        let added = savedAlbumEdits.values.filter { $0.album != nil }.sorted { $0.at > $1.at }.compactMap(\.album)
        savedAlbums =
            added
            + listed.filter { album in
                !laidOver.contains { id, edit in album.id == id || Self.isSameAlbum(album, as: edit) }
            }
    }

    /// The same album under another ID: same title and, where both say, same first artist.
    private static func isSameAlbum(_ album: MusicAlbum, as edit: SavedAlbumEdit) -> Bool {
        guard album.name.caseInsensitiveCompare(edit.album?.name ?? edit.name) == .orderedSame else { return false }
        guard let artist = edit.album?.artists.first ?? edit.artist, let listedArtist = album.artists.first else {
            return true
        }
        return artist.caseInsensitiveCompare(listedArtist) == .orderedSame
    }

    // MARK: - Library removal confirmation

    /// Runs the removal the user just confirmed. The alert hands it over itself: dismissing the
    /// alert clears `pendingLibraryRemoval` before this task runs.
    func confirmLibraryRemoval(_ removal: PendingLibraryRemoval) async {
        pendingLibraryRemoval = nil
        switch removal {
        case .album(let id, let name):
            await toggleAlbumInLibrary(albumID: id, albumName: name, confirmed: true)
        }
    }
}

/// An album added (`album` set) or removed from here, laid over the service's list of saved
/// albums until the list shows it (#1268).
struct SavedAlbumEdit {
    let album: MusicAlbum?
    let name: String
    /// The first artist, when known: a removal matches the library's copy by title and artist,
    /// so another artist's album of the same title stays.
    var artist: String? = nil
    let at: Date
    /// Whether the service answered the press: only then can its list show the edit arrived.
    var answered = false
    /// An add right after a removal of the album: the list shows the copy the removal takes out
    /// until the removal reaches it, which says nothing about the add.
    var awaitsRemovalInList = false
}

/// One album's saves and removals still going out (#1069): the last one sent, which the next
/// waits for, how many presses there were, and whether the service last confirmed it saved.
struct AlbumLibraryEditQueue {
    var confirmed: Bool
    var presses = 0
    var last: Task<Void, Never>?
}
