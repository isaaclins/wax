import Foundation

enum PlaylistMutationOperation: Equatable {
    case generic
    case addToPlaylist
    case moveBetweenPlaylists
    case addToLikedSongs
    case removeFromLikedSongs
    case createPlaylist
    case renamePlaylist
    case removeFromPlaylist
    case deletePlaylist
    case saveAlbum
    case removeAlbum
    case reorderPlaylist
}

/// Track URIs a provider can put into playlists and Liked Songs: Spotify catalog tracks and
/// Apple Music songs. Episodes, local files and unavailable rows have neither.
enum LibraryEditableTrackURI {
    static let prefixes = ["spotify:track:", "applemusic:song:"]

    static func isEditable(_ uri: String?) -> Bool {
        trackID(uri) != nil
    }

    /// The track ID after the prefix, or `nil` for any other URI.
    static func trackID(_ uri: String?) -> String? {
        guard let uri, let prefix = prefixes.first(where: { uri.hasPrefix($0) }) else { return nil }
        let id = String(uri.dropFirst(prefix.count))
        return id.isEmpty ? nil : id
    }
}

extension PlaylistBrowserViewModel {
    /// Rows the menu actions should apply to: the active table selection, or just the row the
    /// menu was opened on when no selection includes it.
    ///
    /// For the rows that carry their own menu: an artist page's "In your library" songs, which
    /// sit under the track table rather than in it (#658). The table's own rows get theirs from
    /// the table (#689). The row the menu is for is used as it is, and a selection of several is
    /// `selectedRows`, worked out once per change of the selection and handed every row (#655).
    func effectiveTrackTargets(for row: TrackRowViewModel, selectedRows: [TrackRowViewModel]) -> [TrackRowViewModel] {
        let selection = selectedDetailTrackIDs
        if selection.count > 1, selection.contains(row.id), !selectedRows.isEmpty {
            return selectedRows
        }
        return [row]
    }

    /// The selected rows in list order when several are selected, which is when a row's menu
    /// needs them; empty otherwise, so a click on one row doesn't walk the list. The songs of an
    /// artist page's "In your library" section count too (#658).
    var selectedRowsForMenus: [TrackRowViewModel] {
        let selection = selectedDetailTrackIDs
        guard selection.count > 1, var tracks = selectableDetailTracks else { return [] }
        if case .artist(let detail)? = detailState.currentValue { tracks += detail.libraryTracks }
        return tracks.filter { selection.contains($0.id) }
    }

    /// Rows for the current table selection, in list order.
    ///
    /// The right-click menu gets its rows from the table, which falls back on the row it was
    /// opened on (#689). A menu bar item has no row, only the selection, so
    /// an empty selection means there is nothing to act on (#132).
    var selectedTrackRows: [TrackRowViewModel] {
        let selection = selectedDetailTrackIDs
        guard !selection.isEmpty,
            let tracks = selectableDetailTracks,
            !tracks.isEmpty
        else { return [] }
        return tracks.filter { selection.contains($0.id) }
    }

    /// ``selectedTrackRows`` in the order the page lists them (#1052): the menu bar's Add to Queue
    /// and Pin take a selection on a sorted playlist page in the order on screen, as the row's own
    /// menu does. Only what acts on the songs one after another needs it; the menu bar's state
    /// doesn't, and is worked out on every click.
    var selectedTrackRowsInShownOrder: [TrackRowViewModel] {
        let rows = selectedTrackRows
        guard rows.count > 1, case .playlist(let detail)? = detailState.currentValue, !detail.playlist.isAlbumDetail
        else { return rows }
        return trackSort(forPlaylist: detail.playlist.id).apply(to: rows)
    }

    /// Track URIs (`spotify:track:...`, `applemusic:song:...`) for playlist-mutation calls. Skips
    /// rows without a playable catalog URI (episodes, local files, unavailable).
    func playableURIs(for rows: [TrackRowViewModel]) -> [String] {
        rows.compactMap(\.playableURI).filter(LibraryEditableTrackURI.isEditable)
    }

    /// Unique catalog IDs (`spotify:track:<id>` → `<id>`) for Liked Songs
    /// save/remove calls. The Spotify endpoint treats IDs as a set.
    func catalogTrackIDs(for rows: [TrackRowViewModel]) -> [String] {
        var seen: Set<String> = []
        return rows.compactMap { row in
            guard let id = LibraryEditableTrackURI.trackID(row.playableURI), seen.insert(id).inserted else {
                return nil
            }
            return id
        }
    }

    /// Rows accepted by playlist Add and Move operations.
    func playlistMutationRows(for rows: [TrackRowViewModel]) -> [TrackRowViewModel] {
        rows.filter { !playableURIs(for: [$0]).isEmpty }
    }

    /// Unique rows accepted by Liked Songs save and remove operations.
    func likedSongsMutationRows(for rows: [TrackRowViewModel]) -> [TrackRowViewModel] {
        var seen: Set<String> = []
        return rows.filter { row in
            guard let id = LibraryEditableTrackURI.trackID(row.playableURI) else { return false }
            return seen.insert(id).inserted
        }
    }

    /// Returns the cached saved state for a catalog track, if the menu has
    /// already resolved it with `/v1/me/library/contains`.
    func savedTrackState(for id: String) -> Bool? {
        // A provider may know it before any request (#395: an Apple Music library song read as
        // unknown until the lookup came back, so the menu showed a disabled "Add").
        savedTrackStates[id] ?? api.knownSavedTrackStatus(id: id)
    }

    /// What a song menu's Liked Songs item does for `rows` (#784): from the answers already in,
    /// without waiting for the ones still on their way (see
    /// ``PlaylistBrowserView/trackSelectionLikedState(for:savedState:)``).
    func likedSongsMenuState(for rows: [TrackRowViewModel], sourcePlaylistID: String?) -> TrackSelectionLikedState {
        let rows = likedSongsMutationRows(for: rows)
        if sourcePlaylistID == SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID {
            // Every catalog track displayed by Liked Songs is saved already;
            // do not turn a locally-known fact into a `/contains` request.
            return PlaylistBrowserView.trackSelectionLikedState(for: rows, savedState: { _ in true })
        }
        return PlaylistBrowserView.trackSelectionLikedState(for: rows, savedState: { savedTrackState(for: $0) })
    }

    /// A provider can know one song under several IDs (Apple Music: a playlist row's persistent
    /// ID, search's catalog ID). After a like or unlike, a cached answer the provider now answers
    /// differently is for another ID of the same song, so it goes and the row reads the
    /// provider's answer. Spotify answers nothing here, so its cache stays as it was.
    private func dropSavedTrackStatesTheProviderNowAnswers() {
        for (id, cached) in savedTrackStates {
            if let known = api.knownSavedTrackStatus(id: id), known != cached {
                savedTrackStates[id] = nil
            }
        }
    }

    static let menuPreparationSettle: Duration = .milliseconds(250)

    /// A list whose rows on screen ``prepareTrackMenus(for:on:)`` looks up. Each waits for its own
    /// rows to settle.
    enum TrackMenuSurface: Hashable {
        /// The page in the middle: a playlist, Home, an artist, the search results.
        case detail
        /// The queue panel beside it.
        case queue
    }

    /// Throws the saved states away, and with them the answers of lookups still on their way.
    func forgetSavedTrackStates() {
        savedTrackStates = [:]
        savedTrackLookupsInFlight = []
        savedTrackStateEdits = [:]
        savedTrackStatesGeneration &+= 1
    }

    /// A like or unlike writes what it did (`nil`: ask again). The menu can offer Add while a
    /// lookup for some of the songs is still on its way (#784), so that lookup's older answer
    /// must not overwrite it when it comes back.
    private func setSavedTrackStateFromEdit(_ id: String, _ isSaved: Bool?) {
        savedTrackStates[id] = isSaved
        savedTrackStateEdits[id, default: 0] &+= 1
    }

    /// Looks up whether `rows`, the rows on screen now, are in Liked Songs, for their menus to
    /// show (#689). Only once the rows on screen stop changing for a moment: a scroll of any
    /// kind (trackpad, mouse wheel, arrow keys) brings new rows nearly every frame, and asking
    /// each time would be a request per frame. Liked Songs knows its songs are liked and passes
    /// `lookUpSavedStates: false`; its songs' own artists and album are still read (#1049).
    func prepareTrackMenus(
        for rows: [TrackRowViewModel], on surface: TrackMenuSurface = .detail, lookUpSavedStates: Bool = true
    ) {
        menuPreparationTasks[surface]?.cancel()
        let linkURIs = songLinkURIs(for: rows)
        let rows = lookUpSavedStates ? likedSongsMutationRows(for: rows) : []
        guard !rows.isEmpty || !linkURIs.isEmpty else { return }
        let clock = menuPreparationClock
        let deadline = clock.now.advanced(by: Self.menuPreparationSettle)
        menuPreparationTasks[surface] = Task { [weak self] in
            // try?: the wait only fails when it's cancelled, because newer rows came on screen and wait instead.
            try? await clock.sleep(until: deadline, tolerance: nil)
            guard let self, !Task.isCancelled else { return }
            // Its own task: rows that come on screen later don't cancel a lookup on its way.
            if !rows.isEmpty { Task { await self.loadSavedTrackStates(for: rows) } }
            if !linkURIs.isEmpty { Task { await self.readSongLinks(linkURIs) } }
        }
    }

    /// Reads the songs' own artists and album together, in one read for all those not known yet
    /// (#1084): a page of rows coming on screen used to send a read per row, each its own library
    /// and catalog request.
    func readSongLinks(_ uris: [String]) async {
        let now = menuPreparationClock.now
        var waits: [Task<[String: MusicSongLinks]?, Never>] = []
        var missing: [String] = []
        var seen: Set<String> = []
        for uri in uris where seen.insert(uri).inserted {
            if songLinks.value(forKey: uri) != nil { continue }
            if let reading = songLinkReadsInFlight[uri] {
                if !waits.contains(reading) { waits.append(reading) }
                continue
            }
            if let retry = songLinkRetries.value(forKey: uri), retry.at > now { continue }
            missing.append(uri)
        }
        if !missing.isEmpty { await readSongLinksNow(missing) }
        for reading in waits { _ = await reading.value }
    }

    /// How long a song whose read failed or only partly answered waits before it is read again,
    /// doubled each time it fails again up to ``songLinkRetryLongest`` (#1084).
    static let songLinkRetryDelay: Duration = .seconds(30)
    static let songLinkRetryLongest: Duration = .seconds(600)

    private func readSongLinksNow(_ uris: [String]) async {
        let api = self.api
        let read = Task { @MainActor () -> [String: MusicSongLinks]? in
            do {
                return try await api.songLinks(uris: uris)
            } catch {
                if !(error is CancellationError) {
                    SpotiglassLog.error(.api, "song links read failed: \(SpotiglassLog.describe(error))")
                }
                return nil
            }
        }
        for uri in uris { songLinkReadsInFlight[uri] = read }
        let answers = await read.value
        let now = menuPreparationClock.now
        for uri in uris {
            // A sign-out or a service switch meanwhile forgot the reads on their way: this answer
            // is for what was.
            guard songLinkReadsInFlight[uri] == read else { continue }
            songLinkReadsInFlight[uri] = nil
            let links = answers.map { $0[uri] ?? MusicSongLinks.none }
            if let links, links.isComplete {
                songLinks.setValue(links, forKey: uri)
                // A known answer comes first; if it's dropped from the cache and a later read
                // fails, the waits start over from the shortest.
                if songLinkRetries.value(forKey: uri) != nil {
                    songLinkRetries.setValue(SongLinkRetry(links: links, failures: 0, at: now), forKey: uri)
                }
                continue
            }
            // Failed (offline, say), or only partly answered (#1060): what it has is used, and
            // the song is read again once its wait is over, not each time the pointer rests on it.
            let failures = (songLinkRetries.value(forKey: uri)?.failures ?? 0) + 1
            let wait = min(Self.songLinkRetryDelay * (1 << min(failures - 1, 5)), Self.songLinkRetryLongest)
            songLinkRetries.setValue(
                SongLinkRetry(links: links ?? MusicSongLinks.none, failures: failures, at: now.advanced(by: wait)),
                forKey: uri)
        }
    }

    /// The URIs of the songs in `rows` that were listed without their artists' or album's IDs,
    /// so their Go to Artist and Go to Album need the song's own (#1049).
    func songLinkURIs(for rows: [TrackRowViewModel]) -> [String] {
        rows.compactMap { row in
            guard let uri = MusicPlayableURI.canonical(row.playableURI),
                row.artistRefs.isEmpty || (row.album != nil && row.album?.id == nil)
            else { return nil }
            return uri
        }
    }

    /// The song's own artists and album when they were read, without reading anything: what a
    /// menu that opens now shows (#1049).
    func knownSongLinks(for uri: String?) -> MusicSongLinks? {
        guard let uri = MusicPlayableURI.canonical(uri) else { return nil }
        return songLinks.value(forKey: uri)
    }

    /// The song's own artists and album, read once per song. An answer of none is remembered, so
    /// such a song is asked for once; a read that failed (offline, say) is not, nor one that only
    /// partly answered (#1060): the song is read again the next time its row settles, its menu is
    /// used or the pointer rests on it, once its wait is over (#1084). Until then what the failed
    /// read had is the answer.
    func songLinks(for uri: String) async -> MusicSongLinks {
        if let known = songLinks.value(forKey: uri) { return known }
        await readSongLinks([uri])
        return songLinks.value(forKey: uri) ?? songLinkRetries.value(forKey: uri)?.links ?? MusicSongLinks.none
    }

    /// The song's own artists for the links in its row when they are known, without reading
    /// anything: `nil` until the song was read (#1060). An artist whose page wasn't looked up yet
    /// is a link, which looks it up when clicked.
    func knownCreditArtists(for row: TrackRowViewModel) -> [SongCreditArtist]? {
        guard let links = knownSongLinks(for: row.playableURI) else { return nil }
        let key = SongCreditKey(
            credit: row.subtitle, artistIDs: links.artists.map(\.id), artistNames: links.artists.map(\.name))
        if let known = creditArtistsByCredit.value(forKey: key) { return known }
        let artists = Self.creditTargets(of: row, links: links).map(creditArtist)
        creditArtistsByCredit.setValue(artists, forKey: key)
        return artists
    }

    /// The artists a song row links: the song's own, then each name of its credit the song didn't
    /// list (Apple Music lists "La Santa" by Bad Bunny alone, credited "Bad Bunny & Daddy Yankee"),
    /// which opens only an artist of exactly that name. None for a song whose artists can't be read.
    static func creditTargets(of row: TrackRowViewModel, links: MusicSongLinks) -> [ArtistTapTarget] {
        guard !links.artists.isEmpty else { return [] }
        // "Tyler" and "The Creator" are pieces of the listed "Tyler, The Creator"; an artist "Ye"
        // isn't in "Kanye". Whole words, ignoring case and accents.
        let names = { (name: String, other: String) in
            PlaylistBrowserTapTargetNavigation.wordRange(of: name, in: other, avoiding: []) != nil
        }
        // A credit that names none of them is spelled its own way ("ビートルズ" for The Beatles):
        // its pieces aren't other artists, and the row shows the listed ones by their names.
        guard links.artists.contains(where: { names($0.name, row.subtitle) }) else { return links.artists }
        let unlisted = PlaylistBrowserTapTargetResolver.creditPieceNames(row.subtitle).filter { piece in
            !links.artists.contains { names(piece, $0.name) || names($0.name, piece) }
        }
        return links.artists + unlisted.map { ArtistTapTarget(id: nil, name: $0) }
    }

    /// The song's own artists for the links in its row, each one's artist page looked up once
    /// (#1060). An artist with no page stays plain text instead of a link that opens nothing.
    func creditArtists(
        for row: TrackRowViewModel, resolveArtistID: @escaping @MainActor (String) async throws -> String?
    ) async -> [SongCreditArtist] {
        guard let uri = MusicPlayableURI.canonical(row.playableURI) else { return [] }
        let artists = Self.creditTargets(of: row, links: await songLinks(for: uri))
        for artist in artists where artist.id == nil {
            await lookUpArtistPage(named: artist.name, resolveArtistID: resolveArtistID)
        }
        return artists.map(creditArtist)
    }

    private func creditArtist(_ artist: ArtistTapTarget) -> SongCreditArtist {
        guard artist.id == nil else { return SongCreditArtist(target: artist, isLinked: true) }
        guard let page = artistPages.value(forKey: artist.stableID) else {
            return SongCreditArtist(target: artist, isLinked: true)
        }
        return SongCreditArtist(target: ArtistTapTarget(id: page.id, name: artist.name), isLinked: page.id != nil)
    }

    /// Looks up the artist page `name` opens, once. A lookup that failed (offline, say) isn't
    /// remembered, so the name is looked up again later; one that found nothing is.
    private func lookUpArtistPage(
        named name: String, resolveArtistID: @escaping @MainActor (String) async throws -> String?
    ) async {
        let key = ArtistTapTarget(id: nil, name: name).stableID
        if artistPages.value(forKey: key) != nil { return }
        if let lookup = artistPageLookupsInFlight[key] {
            _ = await lookup.value
            return
        }
        let lookup = Task { @MainActor () -> ArtistPageLookup? in
            do {
                return ArtistPageLookup(id: try await resolveArtistID(name))
            } catch {
                if !(error is CancellationError) {
                    SpotiglassLog.error(.api, "artist page lookup failed: \(SpotiglassLog.describe(error))")
                }
                return nil
            }
        }
        artistPageLookupsInFlight[key] = lookup
        let found = await lookup.value
        // A sign-out or a service switch meanwhile forgot the lookups on their way.
        guard artistPageLookupsInFlight[key] == lookup else { return }
        artistPageLookupsInFlight[key] = nil
        if let found {
            artistPages.setValue(found, forKey: key)
            creditArtistsByCredit = LRUDictionary(capacity: creditArtistsByCredit.capacity)
        }
    }

    /// Resolves the missing saved states for a menu's catalog rows. The Liked
    /// Songs surface skips this entirely because membership is known locally.
    /// IDs a lookup is already on its way for aren't asked for again.
    func loadSavedTrackStates(for rows: [TrackRowViewModel]) async {
        let ids = catalogTrackIDs(for: rows)
        // A cached answer the provider now answers differently is out of date (an album saved
        // meanwhile, a row read again): this menu asks again.
        for id in ids {
            if let cached = savedTrackStates[id], let known = api.knownSavedTrackStatus(id: id), known != cached {
                savedTrackStates[id] = nil
            }
        }
        let missing = ids.filter { savedTrackStates[$0] == nil && !savedTrackLookupsInFlight.contains($0) }
        guard !missing.isEmpty else { return }
        savedTrackLookupsInFlight.formUnion(missing)
        let generation = savedTrackStatesGeneration
        let editsBefore = missing.map { savedTrackStateEdits[$0, default: 0] }
        defer { if generation == savedTrackStatesGeneration { savedTrackLookupsInFlight.subtract(missing) } }
        do {
            let statuses = try await api.savedTrackStatuses(ids: missing)
            // Thrown away meanwhile (a sign-out, an album saved): the answer is for what was.
            guard !Task.isCancelled, statuses.count == missing.count, generation == savedTrackStatesGeneration else {
                return
            }
            // A like or unlike since the lookup left knows better than its answer.
            for ((id, status), edits) in zip(zip(missing, statuses), editsBefore)
            where savedTrackStateEdits[id, default: 0] == edits {
                savedTrackStates[id] = status
            }
        } catch is CancellationError {
            return
        } catch {
            // Leave an unresolved row unavailable rather than guessing and
            // offering the wrong mutation.
        }
    }

    /// Exact source playlist positions for a row-level Move operation. Duplicate
    /// catalog tracks stay grouped by URI while retaining every selected slot.
    func playlistTrackRemovals(for rows: [TrackRowViewModel]) -> [MusicPlaylistTrackRemoval] {
        var order: [String] = []
        var positionsByURI: [String: [Int]] = [:]
        for row in rows {
            guard let uri = row.playableURI,
                LibraryEditableTrackURI.isEditable(uri),
                row.listPosition > 0
            else { continue }
            if positionsByURI[uri] == nil {
                order.append(uri)
            }
            positionsByURI[uri, default: []].append(row.listPosition - 1)
        }
        return order.compactMap { uri in
            guard let positions = positionsByURI[uri], !positions.isEmpty else { return nil }
            return MusicPlaylistTrackRemoval(uri: uri, positions: positions)
        }
    }

    // MARK: - Selection

    /// The rows `selectedDetailTrackIDs` picks from: the playlist or artist tracks, or Home's top
    /// tracks. Home kept its own selection beside a hand-built stack of rows, so the menu bar's
    /// Add to Queue and Pin never saw a top track that was selected (#173).
    var selectableDetailTracks: [TrackRowViewModel]? {
        if case .home = detailState.currentValue { return homeTopTracks.value }
        return loadedContextTracksForPalette
    }

    /// Called when the detail surface changes. The `List` binding owns every
    /// other write to the selection.
    func clearTrackSelection() {
        selectedDetailTrackIDs = []
    }

    // MARK: - Spotify Web API round-trips

    /// `selectLeftOut` selects the rows whose songs didn't go in after an add stopped part way, on a
    /// surface with its own selection (search); it returns whether it did. Without it they are
    /// selected in the open page's list.
    func addRowsToPlaylist(
        _ rows: [TrackRowViewModel], playlistID: String, playlistName: String,
        selectLeftOut: (@MainActor ([TrackRowViewModel]) -> Bool)? = nil
    ) async {
        let session = detailSession
        let mutationRows = playlistMutationRows(for: rows)
        await addToPlaylist(uris: playableURIs(for: rows), playlistID: playlistID, playlistName: playlistName) {
            notAdded in
            let leftOut = notAdded.map { mutationRows[$0] }
            return selectLeftOut.map { $0(leftOut) }
                ?? selectRowsLeftOut(leftOut, removedPositions: [], session: session)
        }
    }

    /// Songs dropped on a playlist row in the sidebar (#1058): the same add as Add to Playlist,
    /// with its notes. The songs aren't rows of a list here, so after an add that stopped part
    /// way nothing is selected; the note says how many went in.
    func addDroppedSongs(_ songs: [SongDragTransfer], playlistID: String, playlistName: String) async {
        await addToPlaylist(uris: droppedSongURIs(songs), playlistID: playlistID, playlistName: playlistName) { _ in
            false
        }
    }

    /// Albums dropped on a playlist row in the sidebar (#1136): all their songs go in, in album
    /// order, as if the album's songs had been dragged there. The songs may have to come from the
    /// service, so a line says at once that the drop arrived.
    func addDroppedAlbums(_ albums: [PinnedItem], playlistID: String, playlistName: String) async {
        let collections = albums.compactMap { PlayableCollection(pin: $0, artists: []) }.filter { $0.kind == .album }
        guard let first = collections.first else { return }
        // Asked before a box set's pages are read, not after.
        guard await ensureEditAllowed(.addToPlaylist) else { return }
        let name = shownPlaylistName(playlistID: playlistID, given: playlistName)
        let title = { (album: PlayableCollection) in UnnamedMusicItem.displayName(album.title, kind: .album) }
        trackMutationToast = .done(
            LocalizedText(SpotiglassL10n.format("playlist.mutation.addingAlbum", title(first), name.string)))
        var uris: [String] = []
        for album in collections {
            do {
                uris += try await wholeAlbumSongURIs(of: album)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                trackMutationToast = Self.failureToast(
                    error, while: "loading an album's songs to add them to a playlist",
                    context: [.private("album", album.id)],
                    SpotiglassL10n.format("playlist.mutation.albumLoadFailed", title(album), name.string))
                return
            }
        }
        guard !Task.isCancelled else { return }
        await addToPlaylist(
            uris: uris.filter(LibraryEditableTrackURI.isEditable), playlistID: playlistID, playlistName: playlistName
        ) { _ in false }
    }

    /// What a drop adds. A drag that holds one of several selected songs stands for all of them,
    /// in list order and each once, as the row's Add to Playlist does
    /// (``effectiveTrackTargets(for:selectedRows:)``). The track table's drag carries every
    /// selected row (#1134); a drag that carries only the row it started on adds the same.
    func droppedSongURIs(_ songs: [SongDragTransfer]) -> [String] {
        let dropped = Set(songs.map(\.uri))
        let selected = selectedRowsForMenus
        if selected.contains(where: { $0.playableURI.map(dropped.contains) == true }) {
            return playableURIs(for: selected)
        }
        return songs.map(\.uri).filter(LibraryEditableTrackURI.isEditable)
    }

    /// Whether songs can go into this playlist: the playlists Add to Playlist lists (#1058). Like
    /// that menu it leaves out the playlist that is open: the songs being dragged are its own, so
    /// a drop on its row would only add them a second time.
    func acceptsSongDrops(playlistID: String) -> Bool {
        guard let summary = playlistsByID[playlistID], summary.ownerID == (currentUserID ?? "") else { return false }
        if case .playlist(let detail)? = detailState.currentValue, detail.playlist.id == playlistID { return false }
        return true
    }

    /// `selectLeftOut` gets the positions in `uris` of the songs that didn't go in after an add
    /// stopped part way, and returns whether they are selected now.
    ///
    /// Songs the playlist already has are asked about first, once for all of them: Add Anyway
    /// sends them too, Skip leaves them out, and the note counts both (#1137). Before, a drop or
    /// Add to Playlist put a second copy in without a word.
    private func addToPlaylist(
        uris requested: [String], playlistID: String, playlistName: String,
        selectLeftOut: ([Int]) -> Bool
    ) async {
        guard !requested.isEmpty else {
            trackMutationToast = .done(LocalizedText(SpotiglassL10n.string("playlist.mutation.noEligibleTracks")))
            return
        }
        guard !playlistID.isEmpty else { return }
        guard await ensureEditAllowed(.addToPlaylist) else { return }
        let account = libraryArrivalGeneration
        // The playlist is read before anything goes in, which takes a while for a long one: a line
        // says at once that the add arrived, until the question or the result replaces it.
        let target = shownPlaylistName(playlistID: playlistID, given: playlistName)
        let adding = ToastMessage.done(
            LocalizedText(
                SpotiglassL10n.format("playlist.mutation.addingToPlaylist", Int64(requested.count), target.string)))
        let (duplicates, checkedSnapshotID) = await positionsAlreadyIn(playlistID: playlistID, of: requested) {
            self.trackMutationToast = adding
        }
        // Signed out or switched services during the read: this add belongs to the old account.
        guard account == libraryArrivalGeneration else { return }
        // Stopped during the read: it can't tell what the playlist has, so nothing goes in.
        guard !Task.isCancelled else {
            if trackMutationToast == adding { trackMutationToast = nil }
            return
        }
        var sending = Array(requested.indices)
        var skipped = 0
        if !duplicates.isEmpty {
            // The question takes over from "Adding…" (an album drop's too): nothing is being added
            // while it waits. An error from something else stays until it goes by itself.
            if trackMutationToast?.isFailure != true { trackMutationToast = nil }
            let name = shownPlaylistName(playlistID: playlistID, given: playlistName)
            switch await askAboutDuplicates(count: duplicates.count, of: requested.count, playlistName: name) {
            case .cancel:
                return
            case .addAnyway:
                break
            case .skip:
                sending.removeAll(where: duplicates.contains)
                skipped = duplicates.count
            }
            // The playlist may have changed elsewhere while the question waited: what the check
            // read still holds only if its snapshot is still the one the service names (#1175).
            if let checkedSnapshotID,
                // try?: without the snapshot the songs read can't be trusted; the next add reads again.
                (try? await api.currentSnapshotID(playlistID: playlistID)) != checkedSnapshotID
            {
                playlistSongsForAddCheck.removeValue(forKey: playlistID)
            }
            // Signed out, switched services or stopped while the snapshot was asked: the answer
            // was for the old account, so nothing goes in.
            guard account == libraryArrivalGeneration, !Task.isCancelled else { return }
        }
        guard !sending.isEmpty else {
            let name = shownPlaylistName(playlistID: playlistID, given: playlistName)
            trackMutationToast = .done(
                LocalizedText(
                    SpotiglassL10n.format("playlist.mutation.allDuplicatesSkipped", Int64(skipped), name.string)))
            return
        }
        let uris = sending.map { requested[$0] }
        let addedAgain = skipped == 0 ? duplicates.count : 0
        do {
            let snapshotAfterAdd = try await api.addTracksToPlaylist(playlistID: playlistID, uris: uris)
            rememberSnapshotID(snapshotAfterAdd, playlistID: playlistID)
            rememberSongsAdded(uris, to: playlistID, checkedAt: checkedSnapshotID, snapshotAfterAdd: snapshotAfterAdd)
            invalidateTracksCache(playlistID: playlistID)
            adjustSidebarTrackCountAfterEdit(playlistID: playlistID, by: uris.count)
            let name = shownPlaylistName(playlistID: playlistID, given: playlistName)
            let count = uris.count
            trackMutationToast = .done(
                LocalizedText(
                    Self.addedNote(count: count, playlistName: name.string, skipped: skipped, addedAgain: addedAgain)))
        } catch let partial as MusicLibraryPartialEditError {
            // The songs that went in stay in; the playlist shows them now (#596).
            logPartialEdit(partial, playlistID: playlistID)
            rememberSnapshotID(partial.snapshotID, playlistID: playlistID)
            playlistSongsForAddCheck.removeValue(forKey: playlistID)
            invalidateTracksCache(playlistID: playlistID)
            adjustSidebarTrackCountAfterEdit(playlistID: playlistID, by: partial.completed)
            await refreshCurrentPlaylistMutationDetail(for: [playlistID])
            let name = shownPlaylistName(playlistID: playlistID, given: playlistName)
            // No "try again": sending the same songs again would add the first ones twice. The
            // ones that didn't go in stay selected instead, so adding again finishes it (#711).
            let selected = selectLeftOut(Array(sending.dropFirst(partial.completed)))
            trackMutationToast = Self.failureToast(
                partial, while: "adding songs to a playlist",
                SpotiglassL10n.format(
                    selected
                        ? "playlist.mutation.partialAddToPlaylist.selected" : "playlist.mutation.partialAddToPlaylist",
                    Int64(partial.completed),
                    Int64(partial.total),
                    name.string
                ))
        } catch {
            trackMutationToast = Self.failureToast(error, operation: .addToPlaylist)
        }
    }

    /// The note after an add: how many went in, and how many of them the playlist had already
    /// or how many it had that were left out (#1137).
    static func addedNote(count: Int, playlistName: String, skipped: Int, addedAgain: Int) -> String {
        let added = SpotiglassL10n.format("playlist.mutation.addedToPlaylist", Int64(count), playlistName)
        let detail: String
        if skipped > 0 {
            detail = SpotiglassL10n.format("playlist.mutation.skippedDuplicates", Int64(skipped))
        } else if addedAgain > 0 {
            detail = SpotiglassL10n.format("playlist.mutation.addedAgain", Int64(addedAgain))
        } else {
            return added
        }
        return SpotiglassL10n.format("playlist.mutation.noteWithDetail", added, detail)
    }

    /// The positions in `uris` of songs `playlistID` already lists, under the same ID or another
    /// one the service knows the song by (Apple Music: its catalog and its library ID), and the
    /// snapshot they were checked at. What is known of the playlist counts only when it was known
    /// at the snapshot the service names now (one small request), as the playlist may have changed
    /// in another app or on another device since: the songs the last check read, moved on by this
    /// app's own adds (#1175), or the saved rows. Otherwise the whole playlist is read, and its
    /// songs are kept for the next add. A read that fails finds none: the add goes ahead as before
    /// rather than not at all. `beforeRead` runs before anything goes to the service.
    private func positionsAlreadyIn(
        playlistID: String, of uris: [String], beforeRead: () -> Void
    ) async -> (positions: Set<Int>, snapshotID: String?) {
        guard playlistID != SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID else { return ([], nil) }
        let account = libraryArrivalGeneration
        let ids = uris.map(LibraryEditableTrackURI.trackID)
        // The songs' other IDs as known before the read, and again after it: the read can push
        // some out of what the service remembers, and it can teach it others (a row naming the
        // catalog ID of the song it lists).
        var others = api.otherSavedTrackIDs(ids: ids.compactMap { $0 })
        beforeRead()
        // try?: without the current snapshot nothing known can be trusted; the whole read follows.
        let current = try? await api.currentSnapshotID(playlistID: playlistID)
        if let current {
            if let known = playlistSongsForAddCheck[playlistID], known.snapshotID == current {
                return (Self.positions(of: ids, others: others, among: known.songs), current)
            }
            // try?: an unreadable cache entry is a miss; the rows are read from the service below.
            if let saved = try? cache.loadTracksIgnoringAge(playlistID: playlistID, snapshotID: current) {
                let listed = Self.listedSongs(saved, otherIDs: [])
                // Signed out or switched services while the snapshot was asked: not this account's.
                if account == libraryArrivalGeneration { playlistSongsForAddCheck[playlistID] = (current, listed) }
                return (Self.positions(of: ids, others: others, among: listed), current)
            }
        }
        // To the end of the playlist: a song past a cut-off would go in again without a question.
        guard
            // try?: a failed read only means the add can't tell what the playlist has: it goes ahead.
            let read = try? await api.playlistRowsForAdd(
                playlistID: playlistID, limit: Self.duplicateCheckPageSize, maxPages: Self.duplicateCheckMaxPages,
                adding: uris)
        else { return ([], nil) }
        others.merge(api.otherSavedTrackIDs(ids: ids.compactMap { $0 })) { $0.union($1) }
        let listed = Self.listedSongs(read.rows, otherIDs: read.otherIDs)
        let positions = Self.positions(of: ids, others: others, among: listed)
        // A long playlist takes seconds to read: its songs are kept only if the playlist is still
        // at the snapshot named before the read (one more small request). A change during the
        // read names another one, and the next add reads again rather than trusting these.
        guard let current,
            // try?: without the snapshot the songs read can't be trusted; the next add reads again.
            (try? await api.currentSnapshotID(playlistID: playlistID)) == current,
            // Signed out or switched services during the read: the songs belong to the old account.
            account == libraryArrivalGeneration
        else { return (positions, nil) }
        playlistSongsForAddCheck[playlistID] = (current, listed)
        return (positions, current)
    }

    /// After this app's own add, the songs the check knew plus the ones that went in, at the
    /// snapshot the add returned (#1175). Only when the check knew the playlist at the snapshot the
    /// add went in on: otherwise the next add reads it again. A change elsewhere in the moment
    /// between the last snapshot request and the add is the one this can't see, as the snapshot
    /// the add returns includes it; at worst a later drop of that song doesn't ask.
    private func rememberSongsAdded(
        _ uris: [String], to playlistID: String, checkedAt checkedSnapshotID: String?, snapshotAfterAdd: String?
    ) {
        guard let known = playlistSongsForAddCheck.removeValue(forKey: playlistID),
            let checkedSnapshotID, known.snapshotID == checkedSnapshotID,
            let snapshotAfterAdd, !snapshotAfterAdd.isEmpty
        else { return }
        playlistSongsForAddCheck[playlistID] = (
            snapshotAfterAdd, known.songs.union(uris.compactMap(LibraryEditableTrackURI.trackID))
        )
    }

    /// Every ID the songs of `rows` go by: their own, and `otherIDs` the service knows them by.
    private static func listedSongs(_ rows: [MusicPlaylistTrackItem], otherIDs: Set<String>) -> Set<String> {
        Set(
            TrackRowViewModel.numberedPlaylistRows(rows).compactMap { LibraryEditableTrackURI.trackID($0.playableURI) }
        ).union(otherIDs)
    }

    /// The positions of `ids` among the songs `listed`, by their own ID or one of `others` (a
    /// song's other IDs).
    private static func positions(of ids: [String?], others: [String: Set<String>], among listed: Set<String>)
        -> Set<Int>
    {
        guard !listed.isEmpty else { return [] }
        return Set(
            ids.indices.filter { index in
                guard let id = ids[index] else { return false }
                return listed.contains(id) || !(others[id] ?? []).isDisjoint(with: listed)
            })
    }

    /// The duplicate check reads up to 100,000 songs, past any playlist Spotify (10,000) or the
    /// Music app keeps in practice; a longer one is checked over its first 100,000 (#1137).
    static let duplicateCheckPageSize = 50
    static let duplicateCheckMaxPages = 2_000

    /// Shows the question and waits for its answer. A question still showing is answered Cancel:
    /// only one shows at a time.
    private func askAboutDuplicates(count: Int, of total: Int, playlistName: LocalizedText) async
        -> PendingDuplicateAdd.Choice
    {
        pendingDuplicateAdd?.answer(.cancel)
        return await withCheckedContinuation { continuation in
            pendingDuplicateAdd = PendingDuplicateAdd(
                duplicateCount: count, totalCount: total, playlistName: playlistName, continuation: continuation)
        }
    }

    /// The alert's answer. `pending` is the question it showed: SwiftUI clears
    /// ``pendingDuplicateAdd`` itself when it dismisses the alert.
    func answerDuplicateAdd(_ pending: PendingDuplicateAdd, _ choice: PendingDuplicateAdd.Choice) {
        if pendingDuplicateAdd === pending { pendingDuplicateAdd = nil }
        pending.answer(choice)
    }

    func moveRowsBetweenPlaylists(
        _ rows: [TrackRowViewModel],
        from sourcePlaylistID: String,
        to destinationPlaylistID: String,
        destinationName: String
    ) async {
        let uris = playableURIs(for: rows)
        let removals = playlistTrackRemovals(for: rows)
        let sourceIsLikedSongs = sourcePlaylistID == SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID
        guard !uris.isEmpty,
            sourceIsLikedSongs || !removals.isEmpty
        else {
            trackMutationToast = .done(LocalizedText(SpotiglassL10n.string("playlist.mutation.noEligibleTracks")))
            return
        }
        guard !destinationPlaylistID.isEmpty else { return }
        // Spotify would take every copy of these songs out of the source, also ones not selected
        // (#1139): nothing moves.
        guard sourceIsLikedSongs || !removalTakesOtherCopies(of: rows, fromPlaylist: sourcePlaylistID) else {
            trackMutationToast = otherCopiesStayToast
            return
        }
        // The source's order or a removal from it is still saving: the positions on screen count
        // from an order the service doesn't have yet (#1121), so the move waits like a drop does.
        // So does a second Move while an earlier one still waits for its songs to leave (#1123).
        // So does a source whose rows may be guessed after a partial edit (#1132).
        guard !holdsEdits(of: sourcePlaylistID), !isMovingSongsOut(of: sourcePlaylistID) else { return }
        // Positions count in the rows on screen, so the removal names the snapshot those were
        // read at, taken with them before anything waits: a library refresh may put a newer one
        // in the sidebar meanwhile (#1123).
        let sourceSnapshotID =
            shownPlaylistDetail(sourcePlaylistID)?.playlist.snapshotID
            ?? playlistsByID[sourcePlaylistID]?.snapshotID
            ?? knownPlaylistSummariesByID[sourcePlaylistID]?.snapshotID
        // Until the songs are out of the source, the source takes no drop, no Remove and no other
        // Move (#1066, #1123).
        guard
            let inFlight = startSongRemoval(
                sourceIsLikedSongs ? [] : rows.map { "\(sourcePlaylistID)/\($0.id)" })
        else { return }
        defer { songRemovalsInFlight.subtract(inFlight) }
        guard await ensureEditAllowed(.moveBetweenPlaylists) else { return }
        let session = detailSession

        do {
            rememberSnapshotID(
                try await api.addTracksToPlaylist(playlistID: destinationPlaylistID, uris: uris),
                playlistID: destinationPlaylistID)
            // The songs are in the destination now, even if taking them out of the source fails.
            adjustSidebarTrackCountAfterEdit(playlistID: destinationPlaylistID, by: uris.count)
            guard
                await removeMovedRows(
                    removals, from: sourcePlaylistID, snapshotID: sourceSnapshotID, to: destinationPlaylistID,
                    destinationName: destinationName)
            else { return }
            invalidateTracksCache(playlistID: destinationPlaylistID)
            await refreshCurrentPlaylistMutationDetail(
                for: [sourcePlaylistID, destinationPlaylistID]
            )
            let name = shownPlaylistName(playlistID: destinationPlaylistID, given: destinationName)
            trackMutationToast = .done(
                LocalizedText(
                    SpotiglassL10n.format(
                        "playlist.mutation.movedToPlaylist",
                        Int64(uris.count),
                        name.string
                    )))
        } catch let partial as MusicLibraryPartialEditError {
            // Some songs reached the destination (#596). Batches go in the order of the rows, so
            // those are the first `completed`: they leave the source now, and the rest stay
            // selected, so moving again finishes the move without adding any twice (#711). A song
            // kept in both (below) isn't selected again.
            logPartialEdit(partial, playlistID: destinationPlaylistID)
            rememberSnapshotID(partial.snapshotID, playlistID: destinationPlaylistID)
            adjustSidebarTrackCountAfterEdit(playlistID: destinationPlaylistID, by: partial.completed)
            let movable = playlistMutationRows(for: rows)
            let moved = Array(movable.prefix(partial.completed))
            let notAdded = Array(movable.dropFirst(partial.completed))
            // On Spotify, taking out a song that reached the destination would take its copies
            // that didn't too (#1139): such a song stays in both, counted in the move's own rows
            // whatever page is open now, and its copies left behind aren't offered for a retry,
            // which would add the song again.
            let keptInSource: Set<String> =
                sourceIsLikedSongs || supportedLibraryEdits.contains(.removeOneCopy)
                ? [] : Set(moved.compactMap(\.playableURI)).intersection(notAdded.compactMap(\.playableURI))
            let isKept = { (row: TrackRowViewModel) in row.playableURI.map(keptInSource.contains) ?? false }
            let leaving = moved.filter { !isKept($0) }
            guard
                await removeMovedRows(
                    playlistTrackRemovals(for: leaving), from: sourcePlaylistID, snapshotID: sourceSnapshotID,
                    to: destinationPlaylistID,
                    destinationName: destinationName)
            else { return }
            invalidateTracksCache(playlistID: destinationPlaylistID)
            await refreshCurrentPlaylistMutationDetail(for: [sourcePlaylistID, destinationPlaylistID])
            let name = shownPlaylistName(playlistID: destinationPlaylistID, given: destinationName)
            let retry = notAdded.filter { !isKept($0) }
            let selected = selectRowsLeftOut(
                retry,
                removedPositions: sourceIsLikedSongs ? [] : leaving.map(\.listPosition),
                session: session
            )
            // A move out of Liked Songs never removes anything, so it reads like an add.
            let key =
                switch (sourceIsLikedSongs, selected) {
                case _ where !keptInSource.isEmpty && selected: "playlist.mutation.partialMoveKeptCopies.selected"
                case _ where !keptInSource.isEmpty: "playlist.mutation.partialMoveKeptCopies"
                case (true, true): "playlist.mutation.partialAddToPlaylist.selected"
                case (true, false): "playlist.mutation.partialAddToPlaylist"
                case (false, true): "playlist.mutation.partialMoveAdd.selected"
                case (false, false): "playlist.mutation.partialMoveAdd"
                }
            trackMutationToast = Self.failureToast(
                partial, while: "moving songs between playlists (adding to the destination)",
                SpotiglassL10n.format(key, Int64(partial.completed), Int64(partial.total), name.string))
        } catch {
            trackMutationToast = Self.failureToast(error, operation: .moveBetweenPlaylists)
        }
    }

    /// Takes the songs a move put in the destination out of its source. When that fails, both
    /// playlists read again, the note says the songs may be in both, and this returns false.
    /// Liked Songs keeps its songs: a move out of it is an add. `snapshotID` is the one the
    /// source's rows were read at, where the removals' positions hold.
    private func removeMovedRows(
        _ removals: [MusicPlaylistTrackRemoval],
        from sourcePlaylistID: String,
        snapshotID: String?,
        to destinationPlaylistID: String,
        destinationName: String
    ) async -> Bool {
        guard !sourcePlaylistID.isEmpty, sourcePlaylistID != SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID,
            !removals.isEmpty
        else { return true }
        // A read of the source that started before the service answered lists the songs as they
        // were: it must not replace the rows or lift a hold afterwards (#1132), as after a removal.
        let outcome: Result<String?, Error>
        do {
            outcome = .success(
                try await api.removeTracksFromPlaylist(
                    playlistID: sourcePlaylistID,
                    items: removals,
                    snapshotID: snapshotID
                ))
        } catch {
            outcome = .failure(error)
        }
        reorderGenerationByPlaylistID[sourcePlaylistID, default: 0] += 1
        switch outcome {
        case .success(let newSnapshotID):
            rememberSnapshotID(newSnapshotID, playlistID: sourcePlaylistID)
        case .failure(let error):
            // Songs a removal that stopped part way took out made a new snapshot too.
            rememberSnapshotID(
                (error as? MusicLibraryPartialEditError)?.snapshotID, playlistID: sourcePlaylistID)
            // Some of the songs may have left the source: until a read replaces its rows, nothing
            // counts positions from them, also when the reload below fails (#1132).
            if error is MusicLibraryPartialEditError || Self.mayHaveChanged(error) {
                playlistsAwaitingServiceRead.insert(sourcePlaylistID)
            }
            invalidateTracksCache(playlistID: sourcePlaylistID)
            invalidateTracksCache(playlistID: destinationPlaylistID)
            await refreshCurrentPlaylistMutationDetail(
                for: [sourcePlaylistID, destinationPlaylistID]
            )
            let service = MusicServiceSelection.current
            let name = shownPlaylistName(playlistID: destinationPlaylistID, given: destinationName)
            trackMutationToast = Self.failureToast(
                error, while: "moving songs between playlists (removing from the source)",
                Self.isScopeFailure(error)
                    ? Self.describeFailure(error, operation: .moveBetweenPlaylists, service: service)
                    : SpotiglassL10n.format(
                        "playlist.mutation.partialMove",
                        name.string
                    ))
            return false
        }
        invalidateTracksCache(playlistID: sourcePlaylistID)
        adjustSidebarTrackCountAfterEdit(
            playlistID: sourcePlaylistID,
            by: -removals.reduce(0) { $0 + $1.positions.count }
        )
        return true
    }

    /// Selects `rows` again in the list they were picked from, once an add or move stopped part
    /// way and they are the ones whose songs didn't go in (#711): the same menu item then
    /// finishes the edit. `removedPositions` are the list positions (1-based) the edit took out
    /// of that list, which moved the rows after them up. Only while the same page is open and
    /// every row is where it was counted to be, with the same song; returns whether it selected.
    /// When it can't on that page (nothing left to retry, or the rows changed meanwhile), the
    /// selection is cleared instead: it still holds songs that went in, and the same menu item
    /// would add those a second time (#1157).
    func selectRowsLeftOut(_ rows: [TrackRowViewModel], removedPositions: [Int], session: Int) -> Bool {
        guard detailSession == session else { return false }
        guard let ids = rowsLeftOut(rows, removedPositions: removedPositions) else {
            selectedDetailTrackIDs = []
            return false
        }
        selectedDetailTrackIDs = ids
        return true
    }

    /// The ids `selectRowsLeftOut` selects, or nil when a row isn't where it was counted to be.
    private func rowsLeftOut(_ rows: [TrackRowViewModel], removedPositions: [Int]) -> Set<String>? {
        guard !rows.isEmpty, let shown = selectableDetailTracks else { return nil }
        var ids: Set<String> = []
        for row in rows {
            let index = row.listPosition - 1 - removedPositions.count { $0 < row.listPosition }
            guard row.listPosition > 0, shown.indices.contains(index),
                shown[index].playableURI == row.playableURI
            else { return nil }
            ids.insert(shown[index].id)
        }
        return ids
    }

    func favoriteRows(_ rows: [TrackRowViewModel]) async {
        let ids = catalogTrackIDs(for: rows)
        guard !ids.isEmpty else {
            trackMutationToast = .done(LocalizedText(SpotiglassL10n.string("playlist.mutation.noEligibleTracks")))
            return
        }
        guard await ensureEditAllowed(.addToLikedSongs) else { return }
        let marks = markOpenAlbumRows(Set(ids), inLibrary: true)
        let shown = rows.compactMap(\.shownTrack)
        do {
            try await editLikedSongsInOrder(ids, isSaved: true, marks: marks) { [api] in
                try await api.saveTracks(ids: ids, shown: shown)
            }
            // Albums whose songs these are may have changed too (Apple Music); they load again.
            forgetSavedAlbumStates()
            invalidateLikedSongsCache()
            await refreshLikedSongsDetailAfterMutation()
            trackMutationToast = .done(
                LocalizedText(
                    SpotiglassL10n.format(
                        "playlist.mutation.addedToLikedSongs",
                        Int64(ids.count)
                    )))
        } catch let partial as MusicLibraryPartialEditError {
            logPartialEdit(partial, playlistID: SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID)
            await showPartialLikedSongsEdit(partial, isSaved: true)
        } catch {
            trackMutationToast = Self.failureToast(error, operation: .addToLikedSongs)
        }
    }

    /// `confirmed` is false from the menu; a provider whose removal also empties playlists
    /// (`MusicLibraryEdits.confirmLibraryRemoval`) then asks first and calls back with true.
    func unfavoriteRows(_ rows: [TrackRowViewModel], confirmed: Bool = false) async {
        let ids = catalogTrackIDs(for: rows)
        guard !ids.isEmpty else {
            trackMutationToast = .done(LocalizedText(SpotiglassL10n.string("playlist.mutation.noEligibleTracks")))
            return
        }
        if !confirmed, supportedLibraryEdits.contains(.confirmLibraryRemoval) {
            pendingLibraryRemoval = .songs(rows)
            return
        }
        // Still selected while the last removal of these songs waits for the service: Delete or
        // Remove again would send them twice (#1066).
        guard let inFlight = startSongRemoval(ids.map { "liked/\($0)" }) else { return }
        defer { songRemovalsInFlight.subtract(inFlight) }
        guard await ensureEditAllowed(.removeFromLikedSongs) else { return }
        let marks = markOpenAlbumRows(Set(ids), inLibrary: false)
        do {
            try await editLikedSongsInOrder(ids, isSaved: false, marks: marks) { [api] in
                try await api.removeSavedTracks(ids: ids)
            }
            // Albums whose songs these are may have changed too (Apple Music); they load again.
            forgetSavedAlbumStates()
            invalidateLikedSongsCache()
            recountPlaylistTracksAfterLibraryRemoval()
            await refreshLikedSongsDetailAfterMutation()
            trackMutationToast = .done(
                LocalizedText(
                    SpotiglassL10n.format(
                        "playlist.mutation.removedFromLikedSongs",
                        Int64(ids.count)
                    )))
        } catch let partial as MusicLibraryPartialEditError {
            logPartialEdit(partial, playlistID: SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID)
            recountPlaylistTracksAfterLibraryRemoval()
            await showPartialLikedSongsEdit(partial, isSaved: false)
        } catch {
            trackMutationToast = Self.failureToast(error, operation: .removeFromLikedSongs)
        }
    }

    /// The "In your library" marks one edit moved on an album page, so a failed edit can put
    /// them back.
    struct OpenAlbumMarks {
        let albumID: String
        let ids: Set<String>
        let inLibrary: Bool
    }

    /// Moves the "In your library" mark on the open album page's rows whose songs are being saved
    /// or removed, before the request goes out; the marks came with the page's load and would
    /// otherwise stay as they were until the album opens again (#668). `ids` are catalog IDs
    /// (`catalogTrackIDs`); `nil` marks every row, for the album itself saved or removed.
    /// Returns what it moved, for `undoOpenAlbumMarks` when the edit fails.
    @discardableResult
    func markOpenAlbumRows(_ ids: Set<String>?, inLibrary: Bool, albumID: String? = nil) -> OpenAlbumMarks? {
        guard supportedLibraryEdits.contains(.markSavedSongs),
            case .playlist(let detail)? = detailState.currentValue,
            detail.playlist.isAlbumDetail,
            albumID == nil || detail.playlist.id == albumID
        else { return nil }
        var changed: Set<String> = []
        let tracks = detail.tracks.map { row in
            guard row.isInLibrary != inLibrary, let id = LibraryEditableTrackURI.trackID(row.playableURI),
                ids?.contains(id) ?? true
            else { return row }
            changed.insert(id)
            return row.marked(inLibrary: inLibrary)
        }
        guard !changed.isEmpty else { return nil }
        let marked = BrowsingDetailContent.playlist(PlaylistDetailViewModel(playlist: detail.playlist, tracks: tracks))
        switch detailState {
        case .loaded: detailState = .loaded(marked)
        case .refreshing: detailState = .refreshing(marked)
        case .staleCache(_, let error): detailState = .staleCache(marked, error)
        case .loading, .empty, .error: break
        }
        return OpenAlbumMarks(albumID: detail.playlist.id, ids: changed, inLibrary: inLibrary)
    }

    /// Puts back the marks an edit moved, except on the songs in `kept`, which went through.
    /// Only on the same album page, still open.
    func undoOpenAlbumMarks(_ marks: OpenAlbumMarks?, kept: Set<String> = []) {
        guard let marks else { return }
        let undone = marks.ids.subtracting(kept)
        guard !undone.isEmpty else { return }
        markOpenAlbumRows(undone, inLibrary: !marks.inLibrary, albumID: marks.albumID)
    }

    func logPartialEdit(_ partial: MusicLibraryPartialEditError, playlistID: String) {
        SpotiglassLog.info(
            .browsing,
            "Reloading \(playlistID) after \(partial.step) stopped at \(partial.completed) of \(partial.total)"
        )
    }

    /// Sends a song menu's like or unlike of `ids` in turn with the hearts' clicks for the same
    /// songs, which show it at once (#989), and writes what it did, here and for the rest of the
    /// app, before the next of them goes out: a heart click made while this one is on its way is the last word, in the
    /// library, at the heart and in every window's song menus. A failure puts back the album
    /// page's `marks` before then too, on the songs that didn't go through.
    private func editLikedSongsInOrder(
        _ ids: [String], isSaved: Bool, marks: OpenAlbumMarks?,
        _ request: @escaping @MainActor () async throws -> Void
    ) async throws {
        let edit: @MainActor () async -> Result<Void, any Error> = { [weak self] in
            do {
                // The account switched while this waited for a heart click before it: the edit
                // was the old account's, so it doesn't go out to the new one.
                if let self, let likedSongsHub = self.likedSongsHub, let service = self.likedSongsService,
                    likedSongsHub.account(service) != self.likedSongsAccount
                {
                    throw CancellationError()
                }
                try await request()
                self?.recordLikedSongsEdit(ids, isSaved: isSaved)
                return .success(())
            } catch let partial as MusicLibraryPartialEditError {
                self?.recordPartialLikedSongsEdit(partial, ids: ids, isSaved: isSaved, marks: marks)
                return .failure(partial)
            } catch {
                self?.undoOpenAlbumMarks(marks)
                return .failure(error)
            }
        }
        if let likedSongsHub, let likedSongsService, let likedSongsAccount {
            let keys = ids.map { LikedSongsHub.Key(service: likedSongsService, id: $0) }
            try await likedSongsHub.edit(keys, isSaved: isSaved, account: likedSongsAccount, edit).get()
        } else {
            try await edit().get()
        }
    }

    private func recordLikedSongsEdit(_ ids: [String], isSaved: Bool) {
        dropSavedTrackStatesTheProviderNowAnswers()
        for id in ids {
            setSavedTrackStateFromEdit(id, isSaved)
        }
        // A heart click or an earlier menu edit of these songs that came back while this one
        // waited may have moved the album page's checks since this edit moved them.
        markOpenAlbumRows(Set(ids), inLibrary: isSaved)
        shareLikedSongsEdit(ids: ids, isSaved: isSaved)
    }

    /// The songs that changed keep their new state, the rest are asked again. Unless the error
    /// names the ones that didn't change (`unchangedIDs`), batches went in the order of `ids` with
    /// repeats left out, so the first `completed` of those are the ones that changed. The album
    /// page's marks, moved before the request, go back on the rest.
    private func recordPartialLikedSongsEdit(
        _ partial: MusicLibraryPartialEditError, ids: [String], isSaved: Bool, marks: OpenAlbumMarks?
    ) {
        var seen: Set<String> = []
        let unique = ids.filter { seen.insert($0).inserted }
        let changed =
            partial.unchangedIDs.map { unchanged in unique.filter { !unchanged.contains($0) } }
            ?? Array(unique.prefix(partial.completed))
        let changedSet = Set(changed)
        let unchanged = unique.filter { !changedSet.contains($0) }
        dropSavedTrackStatesTheProviderNowAnswers()
        for id in changed {
            setSavedTrackStateFromEdit(id, isSaved)
        }
        undoOpenAlbumMarks(marks, kept: changedSet)
        if !changed.isEmpty {
            markOpenAlbumRows(changedSet, inLibrary: isSaved)
        }
        for id in unchanged {
            setSavedTrackStateFromEdit(id, nil)
        }
        if !changed.isEmpty {
            shareLikedSongsEdit(ids: changed, isSaved: isSaved)
        }
        if !unchanged.isEmpty {
            shareLikedSongsEdit(ids: unchanged, isSaved: nil)
        }
    }

    /// Songs removed from Liked Songs moments after they were saved, which Music on this Mac never
    /// got, stayed in the library (`AppleMusicWaitingRemovals`, #1270). `LikedSongsHub` brings
    /// their rows and hearts back in every window; the window in use says how many.
    /// Called when the count goes up, when the window becomes the one in use, and when it opens:
    /// only the window in use takes the count (#1280), so the message shows once.
    func tellRemovalsStayed(isActiveWindow: Bool) {
        guard isActiveWindow, likedSongsService == .appleMusic, let hub = likedSongsHub, hub.removalsStayed > 0
        else { return }
        removalsStayedInLibrary(count: hub.takeRemovalsStayed())
    }

    private func removalsStayedInLibrary(count: Int) {
        guard count > 0 else { return }
        trackMutationToast = Self.failureToast(
            nil, while: "removing songs Music on this Mac never got",
            SpotiglassL10n.format("appleMusic.edit.error.removalsStayedInLibrary", Int64(count)))
    }

    /// A like or unlike that stopped part way (``recordPartialLikedSongsEdit(_:ids:isSaved:marks:)``
    /// wrote which songs changed): Liked Songs reloads (#596) and says how far it got.
    private func showPartialLikedSongsEdit(_ partial: MusicLibraryPartialEditError, isSaved: Bool) async {
        forgetSavedAlbumStates()
        invalidateLikedSongsCache()
        await refreshLikedSongsDetailAfterMutation()
        let operation: PlaylistMutationOperation = isSaved ? .addToLikedSongs : .removeFromLikedSongs
        trackMutationToast = Self.failureToast(
            partial, while: "changing Liked Songs",
            SpotiglassL10n.format(
                isSaved ? "playlist.mutation.partialAddToLikedSongs" : "playlist.mutation.partialRemoveFromLikedSongs",
                Int64(partial.completed),
                Int64(partial.total),
                Self.describeFailure(partial.underlying, operation: operation)
            ))
    }

    /// Creates a new playlist under the signed-in user's account and adds
    /// `rows` to it. The created summary is inserted at the top of the
    /// sidebar so the user immediately sees it.
    func createPlaylistWithRows(name: String, rows: [TrackRowViewModel]) async {
        guard let userID = currentUserID, !userID.isEmpty else {
            let service = MusicServiceSelection.current
            trackMutationToast = Self.failureToast(
                nil, while: "creating a playlist while signed out", level: .info,
                SpotiglassL10n.format("playlist.mutation.signInToCreate", service.displayName))
            return
        }
        guard await ensureEditAllowed(.createPlaylist) else { return }
        do {
            let uris = playableURIs(for: rows)
            let created = try await api.createPlaylist(userID: userID, name: name, isPublic: false, trackURIs: uris)
            insertSidebarPlaylist(created, refreshedTrackCount: uris.count)
            trackMutationToast = .done(
                LocalizedText(
                    uris.isEmpty
                        ? SpotiglassL10n.format("playlist.mutation.createdPlaylist", created.name)
                        : SpotiglassL10n.format(
                            "playlist.mutation.createdPlaylistWithTracks",
                            created.name,
                            Int64(uris.count)
                        )))
        } catch let created as MusicPlaylistCreatedWithMissingTracksError {
            // The playlist exists, so it shows like any new one, with the songs it got (#596).
            insertSidebarPlaylist(created.playlist, refreshedTrackCount: created.added)
            // No "try again": creating it again would make a second playlist.
            trackMutationToast = Self.failureToast(
                created.underlying,
                while: "adding songs to a new playlist (\(created.added) of \(created.total) added)",
                context: [.private("playlist", created.playlist.id)],
                created.added == 0
                    ? SpotiglassL10n.format("playlist.mutation.createdPlaylistWithoutTracks", created.playlist.name)
                    : SpotiglassL10n.format(
                        "playlist.mutation.createdPlaylistWithMissingTracks",
                        created.playlist.name,
                        Int64(created.added),
                        Int64(created.total)
                    ))
        } catch {
            trackMutationToast = Self.failureToast(error, operation: .createPlaylist)
        }
    }

    /// Renames an owned playlist and updates the sidebar and detail surfaces before
    /// the Spotify request completes. A failed request restores the previous name.
    func renamePlaylist(id: String, name: String) async {
        guard let previous = playlistsByID[id] else { return }
        guard let currentUserID = currentUserID,
            !currentUserID.isEmpty,
            previous.ownerID == currentUserID
        else { return }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // Compared with what the editor showed: confirming a nameless playlist's stand-in unchanged
        // must not save the stand-in as its name (#547).
        guard !trimmedName.isEmpty, trimmedName != previous.name else { return }

        let renamed = MusicPlaylistSummary(
            id: previous.id,
            name: trimmedName,
            ownerID: previous.ownerID,
            ownerName: previous.ownerName,
            imageURL: previous.imageURL,
            trackCount: previous.trackCount,
            snapshotID: previous.snapshotID,
            isCollaborative: previous.isCollaborative,
            description: previous.description
        )
        applyPlaylistName(renamed)

        guard await ensureEditAllowed(.renamePlaylist) else {
            applyPlaylistName((playlistsByID[id] ?? previous).renamed(previous.nameAsSent))
            return
        }

        do {
            try await api.updatePlaylist(playlistID: id, name: trimmedName)
        } catch {
            // Only the name goes back: a track count that arrived meanwhile stays.
            applyPlaylistName((playlistsByID[id] ?? previous).renamed(previous.nameAsSent))
            trackMutationToast = Self.failureToast(error, operation: .renamePlaylist)
        }
    }

    /// User-owned playlists (excluding the virtual liked-songs row) for menu listing.
    func userOwnedPlaylistsForMenu(excludingPlaylistID excluding: String?) -> [MusicPlaylistSummary] {
        let me = currentUserID ?? ""
        return playlistState.currentValue?.compactMap { row -> MusicPlaylistSummary? in
            guard let summary = playlistsByID[row.id], summary.ownerID == me else { return nil }
            if let excluding, summary.id == excluding { return nil }
            return summary
        } ?? []
    }

    // MARK: - Internal helpers

    /// Stops an edit the account may not make before the provider can issue the request. This
    /// is intentionally a redirecting toast rather than a silent no-op, so the service's own fix
    /// (Spotify: Settings ▸ Account ▸ Reconnect) is discoverable.
    func ensureEditAllowed(_ operation: PlaylistMutationOperation) async -> Bool {
        guard let editPermissions, let failure = await editPermissions.missingPermission(for: operation) else {
            return true
        }
        trackMutationToast = Self.failureToast(failure, operation: operation)
        return false
    }

    /// Converts a mutation failure into user copy without leaking Spotify's
    /// generic 403 reason phrase. The operation-specific variants name the
    /// capability and point at the existing reconnect control.
    /// A playlist's name for a note: a playlist without one says so in the language the note is
    /// read in, like its row; `given` is what the menu showed, for a playlist not in the sidebar (#571).
    func shownPlaylistName(playlistID: String, given: String) -> LocalizedText {
        guard let summary = playlistsByID[playlistID] ?? knownPlaylistSummariesByID[playlistID] else {
            return LocalizedText(verbatim: given)
        }
        return LocalizedText(summary.name)
    }

    /// The toast for a failed edit, reported once (#608) and looked up when shown so it follows
    /// a language switch (#571). The service is the one the edit failed on, even if another is
    /// picked while the toast shows.
    static func failureToast(_ error: Error, operation: PlaylistMutationOperation = .generic) -> ToastMessage {
        let service = MusicServiceSelection.current
        return failureToast(
            error,
            while: "editing the library (\(operation))",
            context: [.public("service", service.rawValue)],
            describeFailure(error, operation: operation, service: service)
        )
    }

    /// A toast for a failed library action with its own words, reported once (#608).
    static func failureToast(
        _ error: Error?,
        while operation: String,
        context: [LogField] = [],
        level: ErrorReporting.Level = .error,
        _ text: @autoclosure @escaping () -> String
    ) -> ToastMessage {
        .failed(
            ErrorReporting.report(
                error,
                while: operation,
                in: .browsing,
                context: context,
                level: level,
                showing: ErrorMessage(message: text())
            ))
    }

    static func describeFailure(
        _ error: Error,
        operation: PlaylistMutationOperation = .generic,
        service: MusicService = MusicServiceSelection.current
    ) -> String {
        if let partial = error as? MusicLibraryPartialEditError {
            return describeFailure(partial.underlying, operation: operation, service: service)
        }
        if let apiError = error as? SpotifyAPIError {
            switch apiError {
            case .insufficientScope, .forbidden:
                switch operation {
                case .addToLikedSongs, .removeFromLikedSongs:
                    return SpotiglassL10n.string("playlist.mutation.likedSongsRequiresReconnect")
                case .addToPlaylist, .moveBetweenPlaylists, .createPlaylist, .renamePlaylist,
                    .removeFromPlaylist, .deletePlaylist, .saveAlbum, .removeAlbum, .reorderPlaylist:
                    return SpotiglassL10n.string("playlist.mutation.playlistRequiresReconnect")
                case .generic:
                    break
                }
            default:
                break
            }
            return apiError.localizedDescription
        }
        // An Apple Music edit's failure reads as Apple Music's, never as Spotify's (#470).
        return ErrorMessage.appleMusic(for: error, service: service)?.message
            ?? MusicServiceErrorText.userMessage(for: error, service: service)
    }

    private static func isScopeFailure(_ error: Error) -> Bool {
        guard let apiError = error as? SpotifyAPIError else { return false }
        return switch apiError {
        case .insufficientScope, .forbidden:
            true
        default:
            false
        }
    }

    private func applyPlaylistName(_ playlist: MusicPlaylistSummary) {
        playlistsByID[playlist.id] = playlist
        // The window title is the breadcrumb trail; it kept the old name (#395).
        breadcrumbPath = breadcrumbPath.map { crumb in
            guard crumb.kind == .playlist(id: playlist.id), crumb.label != playlist.name else { return crumb }
            return BrowserBreadcrumb(
                id: crumb.id,
                label: playlist.name,
                systemImage: crumb.systemImage,
                kind: crumb.kind,
                fallbackKey: Self.playlistCrumbFallbackKey(for: playlist)
            )
        }

        if let rows = playlistState.currentValue {
            let renamedRows = rows.map { row in
                row.id == playlist.id ? PlaylistRowViewModel(playlist) : row
            }
            switch playlistState {
            case .loading, .empty, .error:
                break
            case .loaded:
                playlistState = .loaded(renamedRows)
            case .refreshing:
                playlistState = .refreshing(renamedRows)
            case .staleCache(_, let displayError):
                playlistState = .staleCache(renamedRows, displayError)
            }
        }

        if let content = detailState.currentValue,
            case .playlist(let detail) = content,
            detail.playlist.id == playlist.id
        {
            let renamedDetail = PlaylistDetailViewModel(
                playlist: PlaylistRowViewModel(playlist),
                tracks: detail.tracks
            )
            switch detailState {
            case .loading, .empty, .error:
                break
            case .loaded:
                detailState = .loaded(.playlist(renamedDetail))
            case .refreshing:
                detailState = .refreshing(.playlist(renamedDetail))
            case .staleCache(_, let displayError):
                detailState = .staleCache(.playlist(renamedDetail), displayError)
            }
        }

        try? cache.savePlaylists(playlistsInSidebarOrder(), cachedAt: now())
    }

    func invalidateTracksCache(playlistID: String) {
        guard !playlistID.isEmpty else { return }
        try? cache.invalidateTracks(playlistID: playlistID)
        invalidateLibraryContinuationCache()
        lastTracksRevalidationByID.removeValue(forKey: playlistID)
        if playlistID == SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID {
            likedSongsMutationGeneration += 1
            likedSongsRevalidationTask?.cancel()
            likedSongsRevalidationTask = nil
            likedSongsRevalidationTaskGeneration = nil
            lastLikedSongsRevalidationAt = nil
        }
    }

    func invalidateLikedSongsCache() {
        invalidateTracksCache(playlistID: SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID)
    }

    func refreshLikedSongsDetailAfterMutation() async {
        guard sidebarSelection == .likedSongs else { return }
        await revalidateLikedSongs(session: detailSession)
    }

    func refreshCurrentPlaylistMutationDetail(for playlistIDs: [String]) async {
        guard case .playlist(let currentPlaylistID) = sidebarSelection,
            playlistIDs.contains(currentPlaylistID),
            currentPlaylistID != SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID,
            playlistsByID[currentPlaylistID] != nil || knownPlaylistSummariesByID[currentPlaylistID] != nil
        else { return }
        await loadTracks(for: currentPlaylistID, refreshCachedData: true, session: detailSession)
    }

    private func insertSidebarPlaylist(_ summary: MusicPlaylistSummary, refreshedTrackCount: Int) {
        let normalised = summary.with(trackCount: refreshedTrackCount)
        playlistsByID[summary.id] = normalised
        var rows = playlistState.currentValue ?? []
        if !rows.contains(where: { $0.id == summary.id }) {
            rows.insert(PlaylistRowViewModel(normalised), at: 0)
            switch playlistState {
            case .loading, .empty, .error:
                playlistState = .loaded(rows)
            case .loaded:
                playlistState = .loaded(rows)
            case .refreshing:
                playlistState = .refreshing(rows)
            case .staleCache(_, let displayError):
                playlistState = .staleCache(rows, displayError)
            }
        }
        try? cache.savePlaylists(playlistsInSidebarOrder(), cachedAt: now())
        invalidateLibraryContinuationCache()
    }
}

/// A song's credit and the artists its read named: what the artists its row links follow from.
/// Only compared and hashed, as a key, never read.
struct SongCreditKey: Hashable {
    // periphery:ignore
    let credit: String
    // periphery:ignore
    let artistIDs: [String?]
    // periphery:ignore
    let artistNames: [String]
}

/// An add to a playlist that already has some of its songs, waiting for the user's answer
/// (#1137). Whatever happens to the question, the add hears back once: a question nobody
/// answered, dropped with a switch of service or replaced by a newer one, cancels the add.
final class PendingDuplicateAdd: Identifiable {
    enum Choice {
        /// Add every song, a second copy of the ones the playlist has.
        case addAnyway
        /// Add only the songs the playlist doesn't have yet.
        case skip
        /// Add nothing.
        case cancel
    }

    let duplicateCount: Int
    let totalCount: Int
    let playlistName: LocalizedText
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Choice, Never>?

    init(
        duplicateCount: Int, totalCount: Int, playlistName: LocalizedText,
        continuation: CheckedContinuation<Choice, Never>
    ) {
        self.duplicateCount = duplicateCount
        self.totalCount = totalCount
        self.playlistName = playlistName
        self.continuation = continuation
    }

    deinit {
        continuation?.resume(returning: .cancel)
    }

    func answer(_ choice: Choice) {
        let waiting = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(returning: choice)
    }
}
