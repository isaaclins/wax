import Combine
import Foundation

/// Go to Current Song (#1062): the list the song in the player bar plays from, with its row
/// selected and scrolled to, or the song's album when Wax has no such list.
@MainActor
extension PlaylistBrowserViewModel {
    /// Where the song plays from, as far as Wax knows it.
    enum CurrentSongList: Equatable {
        case likedSongs
        case playlist(String)
        /// A pinned album, or one opened from a page, played from its header or its rows.
        case album(String)
    }

    /// The list `listID` (``PlaybackSessionViewModel/activePlaylistID``) names, or `nil` when no
    /// list in Wax started the song or the list is gone from the library.
    func currentSongList(playingFrom listID: String?, song: PlaybackNowPlaying) -> CurrentSongList? {
        guard let listID, !listID.isEmpty else { return nil }
        if listID == SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID { return .likedSongs }
        if playlistsByID[listID] != nil || knownPlaylistSummariesByID[listID] != nil { return .playlist(listID) }
        // An album keys its page by its own id, so the album playing is the one shown or the song's.
        if listID == song.albumID || shownPlaylistDetail?.playlist.id == listID { return .album(listID) }
        return nil
    }

    /// Opens the list the song plays from, selects its row and scrolls to it. Without such a list,
    /// or when the list doesn't hold the song any more, `openAlbum` opens the song's album and the
    /// song is selected there.
    func goToCurrentSong(
        _ song: PlaybackNowPlaying,
        playingFrom listID: String?,
        openAlbum: @MainActor (PlaybackNowPlaying) async -> Void
    ) async {
        guard let list = currentSongList(playingFrom: listID, song: song), let listID else {
            await goToAlbum(of: song, openAlbum: openAlbum)
            return
        }
        // On screen already: no load, the row is selected in this frame.
        if shownPlaylistDetail?.playlist.id == listID {
            guard !revealRow(of: song, inListWithID: listID) else { return }
            if case .album = list { return }
            // Only its first page is read: the song can be further down.
            if showsOnlyFirstPage(of: listID) {
                guard await readRest(ofListWithID: listID), !revealRow(of: song, inListWithID: listID) else { return }
            }
            await goToAlbum(of: song, openAlbum: openAlbum)
            return
        }

        // Another app or device may have changed the song since Wax started this list: when the
        // list's saved songs don't hold it, the album opens at once, with no detour through the
        // list and no stop there for Back.
        let session = detailSession
        let saved = await savedSongs(of: list)
        // Somewhere else was picked during the read.
        guard session == detailSession else { return }
        if let saved, Self.row(of: song, in: TrackRowViewModel.numberedPlaylistRows(saved.saved.tracks)) == nil {
            await goToAlbum(of: song, openAlbum: openAlbum)
            return
        }
        // The page opened below shows these songs, so it doesn't read them once more.
        savedTracksReadAhead = saved
        defer { savedTracksReadAhead = nil }

        // A playlist shows its saved songs first and reads the service after: the row is selected
        // as soon as it shows, not once the read is back.
        var revealedRowID: String?
        let watch = page.$detailState.sink { [weak self] state in
            guard let self, case .playlist(let detail)? = state.currentValue, detail.playlist.id == listID,
                let row = Self.row(of: song, in: detail.tracks), row.id != revealedRowID
            else { return }
            revealedRowID = row.id
            self.select(row)
        }
        defer { watch.cancel() }
        switch list {
        case .likedSongs:
            await selectSidebar(.likedSongs)
        case .playlist(let id):
            await selectSidebar(.playlist(id))
        case .album(let id):
            await selectAlbum(
                id: id,
                displayTitle: song.albumName ?? "",
                displaySubtitle: song.artists.joined(separator: ", "),
                artworkURL: song.albumArtURL
            )
        }
        guard revealedRowID == nil, !revealRow(of: song, inListWithID: listID) else { return }
        // Somewhere else was picked meanwhile, or the list failed to load and says so.
        guard shownPlaylistDetail?.playlist.id == listID, !showsOnlyFirstPage(of: listID) else { return }
        if case .album = list { return }
        await goToAlbum(of: song, openAlbum: openAlbum)
    }

    /// Waits for the read of the page on screen, which shows only its first page, and reads it again
    /// when that one failed midway. `false` when another page opened meanwhile, or the list still
    /// didn't load and says so.
    private func readRest(ofListWithID listID: String) async -> Bool {
        let session = detailSession
        await detailLoadTask?.value
        guard session == detailSession else { return false }
        if showsOnlyFirstPage(of: listID) { await retryFailedDetail() }
        return shownPlaylistDetail?.playlist.id == listID && !showsOnlyFirstPage(of: listID)
    }

    private func goToAlbum(of song: PlaybackNowPlaying, openAlbum: @MainActor (PlaybackNowPlaying) async -> Void) async
    {
        await openAlbum(song)
        guard let detail = shownPlaylistDetail, detail.playlist.isAlbumDetail else { return }
        _ = revealRow(of: song, inListWithID: detail.playlist.id)
    }

    /// The songs saved on disk for a playlist or Liked Songs, however old; `nil` when none are.
    private func savedSongs(of list: CurrentSongList) async -> SavedTracksReadAhead? {
        let key: (id: String, snapshotID: String)
        switch list {
        case .likedSongs:
            key = (
                SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID, SpotiglassSidebarLibrary.likedSongsCacheSnapshotID
            )
        case .playlist(let id):
            guard let playlist = playlistsByID[id] ?? knownPlaylistSummariesByID[id] else { return nil }
            key = (id, playlist.snapshotID)
        case .album:
            return nil
        }
        guard let saved = await savedTracks(playlistID: key.id, snapshotID: key.snapshotID) else { return nil }
        return SavedTracksReadAhead(
            playlistID: key.id, snapshotID: key.snapshotID, change: lastSavedTracksChange[key.id], saved: saved)
    }

    /// The playlist, album or Liked Songs page on screen.
    var shownPlaylistDetail: PlaylistDetailViewModel? {
        guard case .playlist(let detail)? = detailState.currentValue else { return nil }
        return detail
    }

    /// Selects the song's row in the list on screen when it is the one with `listID`.
    private func revealRow(of song: PlaybackNowPlaying, inListWithID listID: String) -> Bool {
        guard let detail = shownPlaylistDetail, detail.playlist.id == listID,
            let row = Self.row(of: song, in: detail.tracks)
        else { return false }
        select(row)
        return true
    }

    private func select(_ row: TrackRowViewModel) {
        selectedDetailTrackIDs = [row.id]
        detailTrackSelection.reveal.request(row.id)
    }

    /// The row of `song`: the one with its URI, else (an Apple Music song started from another
    /// list, a relinked Spotify song) the one with its title, artists and length.
    static func row(of song: PlaybackNowPlaying, in rows: [TrackRowViewModel]) -> TrackRowViewModel? {
        if let uri = song.uri, let row = rows.first(where: { $0.playableURI == uri }) { return row }
        return rows.first { PlaylistBrowserPlaybackHelpers.isSameSong($0, as: song) }
    }
}
