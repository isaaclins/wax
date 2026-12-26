import AppKit
import SwiftUI

enum PlaylistDetailHeaderPinning {
    static func item(for playlist: PlaylistRowViewModel) -> PinnedItem {
        if playlist.id == SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID {
            return .likedSongs(ownerDisplay: playlist.owner, artworkURL: playlist.artworkURL)
        }
        if playlist.isAlbumDetail {
            // The "Album" marker isn't an artist: the pin keeps the word as its own (#571).
            let yearless = playlist.owner == AlbumLine.yearlessMarker
            var pin = PinnedItem.album(
                MusicAlbum(
                    id: playlist.id,
                    name: playlist.title,
                    artists: playlist.owner.isEmpty || yearless ? [] : [playlist.owner],
                    imageURL: playlist.artworkURL,
                    uri: "spotify:album:\(playlist.id)"
                )
            )
            if yearless { pin.subtitleKey = AlbumLine.yearlessKey }
            return pin
        }
        return .playlist(
            MusicPlaylistSummary(
                id: playlist.id,
                name: playlist.playlistName,
                ownerID: playlist.ownerID,
                ownerName: playlist.owner,
                imageURL: playlist.artworkURL,
                trackCount: playlist.trackCount,
                snapshotID: playlist.snapshotID
            )
        )
    }

    static func supportsPinning(_ playlist: PlaylistRowViewModel) -> Bool {
        playlist.id != SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID
    }
}

struct PlaylistDetailContent: View {
    let detail: PlaylistDetailViewModel
    var currentUserID: String?
    let playTrack: (TrackRowViewModel) -> Void
    /// Each row reads from here whether it is the playing one, so play/pause and a new track
    /// re-render only the rows that change, not this view and every row (#422).
    let playback: TrackRowPlaybackSource
    let togglePlayPause: () -> Void
    let hasPlaybackDevice: Bool
    let addToQueue: (String) async -> Void
    let openArtist: (MusicArtistRef) -> Void
    /// Starts a continuation from the selected row through the browser's queue
    /// orchestration.
    var onRequestLibraryContinuation: ((TrackRowViewModel) -> Void)? = nil
    /// Header playback actions are supplied by the browser host so this view
    /// does not own a second playback session.
    let playHeaderAction: () async -> Void
    let shuffleHeaderAction: () async -> Void
    let areHeaderActionsAvailable: Bool
    /// View-model passed in so the row context-menu can call the high-level
    /// mutation helpers (`addRowsToPlaylist`, `favoriteRows`, etc.) and so the
    /// track table can bind `List` selection to `selectedDetailTrackIDs`.
    @ObservedObject var browserViewModel: PlaylistBrowserViewModel

    // Not observing the pins: the header's badge and menu read them themselves, so a pin from
    // the palette doesn't render the page and its song list again (#797).
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.spotiglassLocale) private var spotiglassLocale
    /// One marks per list for the rows the table keeps (#683).
    @State private var marksCache = TrackListPlaybackMarksCache()
    /// The rows in the page's sort, kept while the rows and the sort stay the same (#1052).
    @State private var sortCache = PlaylistTrackSortCache()
    /// Counts up once the songs past the first screen of a new sort are listed (#1052).
    @State private var sortListedInFull = 0
    @State private var isPromptingNewPlaylist = false
    @State private var newPlaylistName = ""
    @State private var newPlaylistInitialRows: [TrackRowViewModel] = []
    @State private var isEditingPlaylistName = false
    @State private var editingPlaylistID: String?
    @State private var editedPlaylistName = ""
    @FocusState private var isPlaylistNameFocused: Bool

    init(
        detail: PlaylistDetailViewModel,
        currentUserID: String? = nil,
        playTrack: @escaping (TrackRowViewModel) -> Void,
        playback: TrackRowPlaybackSource,
        togglePlayPause: @escaping () -> Void,
        hasPlaybackDevice: Bool,
        addToQueue: @escaping (String) async -> Void,
        openArtist: @escaping (MusicArtistRef) -> Void,
        onRequestLibraryContinuation: ((TrackRowViewModel) -> Void)? = nil,
        playHeaderAction: @escaping () async -> Void = {},
        shuffleHeaderAction: @escaping () async -> Void = {},
        areHeaderActionsAvailable: Bool = true,
        browserViewModel: PlaylistBrowserViewModel
    ) {
        self.detail = detail
        self.currentUserID = currentUserID
        self.playTrack = playTrack
        self.playback = playback
        self.togglePlayPause = togglePlayPause
        self.hasPlaybackDevice = hasPlaybackDevice
        self.addToQueue = addToQueue
        self.openArtist = openArtist
        self.onRequestLibraryContinuation = onRequestLibraryContinuation
        self.playHeaderAction = playHeaderAction
        self.shuffleHeaderAction = shuffleHeaderAction
        self.areHeaderActionsAvailable = areHeaderActionsAvailable
        _browserViewModel = ObservedObject(wrappedValue: browserViewModel)
    }

    private var tracksSurfaceKey: String { "pl:\(detail.playlist.id)" }

    private var headerPinnedItem: PinnedItem {
        PlaylistDetailHeaderPinning.item(for: detail.playlist)
    }

    private var supportsHeaderPinning: Bool {
        PlaylistDetailHeaderPinning.supportsPinning(detail.playlist)
    }

    private var canRenamePlaylist: Bool {
        guard detail.playlist.id != SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID,
            let currentUserID = currentUserID,
            !currentUserID.isEmpty
        else { return false }
        return detail.playlist.ownerID == currentUserID
    }

    /// How the page lists its songs (#1052). An album lists them as the album does.
    private var trackSort: PlaylistTrackSort {
        detail.playlist.isAlbumDetail ? .playlistOrder : browserViewModel.trackSort(forPlaylist: detail.playlist.id)
    }

    /// Drag-to-reorder for a playlist the user may edit (#543); `nil` (no dragging) for the rest,
    /// while an earlier order or a removal from it is still saving (#1121), its rows may be guessed
    /// after a partial edit (#1132) or only its first page is read, and while the page is
    /// sorted by a column (#1052):
    /// a drop there has no spot in the playlist's own order, like in the Music app.
    private var moveRows: ((IndexSet, Int) -> TrackListRowsEdit?)? {
        let playlistID = detail.playlist.id
        guard !detail.playlist.isAlbumDetail,
            trackSort.isPlaylistOrder,
            browserViewModel.reorderingPlaylistID == nil,
            !browserViewModel.holdsEdits(of: playlistID),
            browserViewModel.canReorderTracks(inPlaylist: playlistID)
        else { return nil }
        let tracks = detail.tracks
        return { [browserViewModel] source, destination in
            let rowIDs = source.filter { tracks.indices.contains($0) }.map { tracks[$0].id }
            return TrackListRowsEdit(
                showsAtOnce: browserViewModel.reorderShowsAtOnce(
                    rowIDs: rowIDs, toOffset: destination, inPlaylist: playlistID),
                apply: {
                    browserViewModel.startMovingTracks(rowIDs: rowIDs, toOffset: destination, inPlaylist: playlistID)
                })
        }
    }

    /// Delete on the selected songs (#1066): the songs' menu's Remove, for the songs in list
    /// order as the menu gets them. Albums have no Remove, so no Delete either. ⌘Delete does the
    /// same: neither asks (#1092, #1268).
    private func deleteSelection(in shownTracks: [TrackRowViewModel]) -> ((Set<String>, Bool) -> TrackListRowsEdit?)? {
        guard !detail.playlist.isAlbumDetail else { return nil }
        let browserViewModel = browserViewModel
        let playlistID = detail.playlist.id
        return { ids, _ in
            let rows = shownTracks.filter { ids.contains($0.id) }
            guard let removal = browserViewModel.deleteKeyRemoval(of: rows, onPage: playlistID) else { return nil }
            return TrackListRowsEdit(
                showsAtOnce: browserViewModel.removalShowsAtOnce(removal),
                leavingIDs: removal.rowIDs,
                apply: { browserViewModel.start(removal) })
        }
    }

    /// What a row shows or offers besides its own track and selection (#655): the list, whether
    /// it's an album, and whether there is a device to queue on. The rest needs no key: a row
    /// looks its text up while its body runs, which ties it to the app language (#548), and
    /// playing looks the playlist up again when it starts.
    private var rowContentKey: AnyHashable {
        AnyHashable([
            detail.playlist.id,
            detail.playlist.title,
            detail.playlist.isAlbumDetail ? "album" : "playlist",
            hasPlaybackDevice ? "device" : "no-device",
        ])
    }

    /// Looks up whether the songs on screen are liked, for their menus (#689), and reads the
    /// artists and album of those listed without them (#1049). Liked Songs knows they are liked
    /// without asking, but its Apple Music songs are the ones listed without IDs.
    private var prepareTrackMenus: @MainActor ([TrackRowViewModel]) -> Void {
        let lookUpSavedStates = detail.playlist.id != SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID
        let browserViewModel = browserViewModel
        return { browserViewModel.prepareTrackMenus(for: $0, lookUpSavedStates: lookUpSavedStates) }
    }

    private var isEditingDisplayedPlaylistName: Bool {
        guard isEditingPlaylistName,
            let editingPlaylistID
        else { return false }
        return editingPlaylistID == detail.playlist.id
    }

    var body: some View {
        // The sorts in their own object, read only here (#1052): as the browser's, a pick ran
        // everything that watches the browser again, the window and the sidebar with it.
        PlaylistTrackSortReader(sorts: browserViewModel.trackSorts) { _ in page }
    }

    private var page: some View {
        #if DEBUG
            let _ = ViewBodyTally.record("PlaylistDetailContent")
        #endif
        return VStack(spacing: 0) {
            headerBlock

            Divider()

            if detail.tracks.isEmpty {
                EmptyStateView(
                    title: SpotiglassL10n.string("browser.noTracks.title"),
                    message: SpotiglassL10n.string("browser.noTracks.emptyPlaylist"))
            } else {
                let _ = sortListedInFull
                let shownTracks = sortCache.rows(
                    detail.tracks, sortedBy: trackSort, inPlaylist: detail.playlist.id,
                    listInFull: { [listed = $sortListedInFull] in listed.wrappedValue &+= 1 })
                let marks = marksCache.marks(in: shownTracks, from: playback)
                DetailTrackSelectionReader(selection: browserViewModel.detailTrackSelection) { selection in
                    TrackListView(
                        tracks: shownTracks,
                        selection: selection,
                        rowBuilder: { track in
                            marks.row(for: track) { mark in
                                TrackListRow(
                                    trackNumber: track.listPosition,
                                    track: track,
                                    playURI: { _ in playTrack(track) },
                                    togglePlayPause: togglePlayPause,
                                    isCurrent: mark.isCurrent,
                                    isPlaying: mark.isPlaying,
                                    openArtist: openArtist,
                                    drawsRowHighlights: false,
                                    handlesClicks: false
                                )
                            }
                        },
                        playSelection: { selectedIDs in
                            // Play the first selected row in list order, so a
                            // multi-row selection has a defined result.
                            guard let track = shownTracks.first(where: { selectedIDs.contains($0.id) }),
                                track.playableURI != nil
                            else { return }
                            playTrack(track)
                        },
                        moveRows: moveRows,
                        deleteSelection: deleteSelection(in: shownTracks),
                        rowActions: TrackListRowActions(
                            invocation: { TrackListRow.playbackInvocation(of: $0, mark: marks.mark(of: $0)) },
                            playTrack: playTrack,
                            togglePlayPause: togglePlayPause,
                            menuItems: { targets in
                                AnyView(
                                    TrackOpsMenuItems(
                                        targets: targets,
                                        browserViewModel: browserViewModel,
                                        sourcePlaylistID: detail.playlist.isAlbumDetail ? nil : detail.playlist.id,
                                        onRequestCreatePlaylist: { rows in
                                            newPlaylistInitialRows = rows
                                            newPlaylistName = ""
                                            isPromptingNewPlaylist = true
                                        },
                                        onRequestLibraryContinuation: onRequestLibraryContinuation,
                                        isOnAlbumPage: detail.playlist.isAlbumDetail,
                                        addToQueue: addToQueue,
                                        hasPlaybackDevice: hasPlaybackDevice,
                                        copyableURI: targets.count == 1 ? targets.first?.playableURI : nil
                                    ))
                            },
                            prepareMenus: prepareTrackMenus
                        ),
                        rowContentKey: rowContentKey,
                        reveal: browserViewModel.detailTrackSelection.reveal,
                        draggableRows: true,
                        tracksAreComplete: !browserViewModel.showsOnlyFirstPage(of: detail.playlist.id)
                    )
                    // Each song's album beside it (#1065), except on the album's own page.
                    .environment(\.trackRowShowsAlbum, !detail.playlist.isAlbumDetail)
                }
                // A new sort lists the songs in a new list: the list worked out a move for each of
                // a 1,000-song playlist's rows and took 700 ms to show the new order (#1052).
                .id(trackSort)
            }
        }
        .alert(SpotiglassL10n.string("playlist.detail.newPlaylist.title"), isPresented: $isPromptingNewPlaylist) {
            TextField(SpotiglassL10n.string("playlist.detail.newPlaylist.field"), text: $newPlaylistName)
            Button(SpotiglassL10n.string("playlist.detail.newPlaylist.cancel"), role: .cancel) {
                newPlaylistInitialRows = []
                newPlaylistName = ""
            }
            Button(SpotiglassL10n.string("playlist.detail.newPlaylist.create")) {
                let rows = newPlaylistInitialRows
                let name = newPlaylistName
                newPlaylistInitialRows = []
                newPlaylistName = ""
                Task { await browserViewModel.createPlaylistWithRows(name: name, rows: rows) }
            }
            .disabled(newPlaylistName.trimmingCharacters(in: .whitespaces).isEmpty)
        } message: {
            // Two catalog keys with a real plural rule. The old literal passed
            // an English "s" as a format argument, which Spanish rendered as
            // the non-word "canciónes" (#151).
            Text(
                newPlaylistInitialRows.isEmpty
                    ? SpotiglassL10n.format(
                        "playlist.detail.newPlaylist.empty", MusicServiceSelection.current.displayName)
                    : SpotiglassL10n.format(
                        "playlist.detail.newPlaylist.withTracks",
                        Int64(newPlaylistInitialRows.count)
                    ))
        }
        .onChange(of: detail.playlist.id) { _, _ in
            cancelPlaylistNameEditing()
        }
        // Cancel on focus loss instead of committing on blur. This avoids
        // saving an unfinished name after focus moves to another surface.
        .onChange(of: isPlaylistNameFocused) { _, isFocused in
            guard !isFocused, isEditingPlaylistName else { return }
            cancelPlaylistNameEditing()
        }
    }

    private var headerBlock: some View {
        HStack(alignment: .center, spacing: SpotiglassDesign.spacingL) {
            Group {
                if detail.playlist.id == SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID {
                    LikedSongsArtwork(size: SpotiglassDesign.detailHeaderArtworkSize)
                        .overlay(alignment: .topTrailing) {
                            HeaderPinnedBadge(itemID: headerPinnedItem.id)
                        }
                } else {
                    ArtworkView(url: detail.playlist.artworkURL, size: SpotiglassDesign.detailHeaderArtworkSize)
                        .overlay(alignment: .topTrailing) {
                            HeaderPinnedBadge(itemID: headerPinnedItem.id)
                        }
                }
            }

            VStack(alignment: .leading, spacing: SpotiglassDesign.spacingS) {
                playlistTitle

                if detail.playlist.albumArtistCredits.isEmpty {
                    Text(
                        detail.playlist.ownerTracksLine(
                            currentUserID: currentUserID,
                            locale: spotiglassLocale
                        ).nonEmptyLine
                    )
                    .foregroundStyle(.secondary)
                } else {
                    AlbumHeaderArtistLine(
                        credits: detail.playlist.albumArtistCredits,
                        trackCountText: detail.playlist.localizedTrackCountText(locale: spotiglassLocale),
                        locale: spotiglassLocale,
                        openArtist: openArtist
                    )
                }

                // The playlist's description or the album's notes, when it has any (#1178).
                DetailHeaderDescription(descriptions: browserViewModel.collectionDescriptions, id: detail.playlist.id)

                HStack(spacing: SpotiglassDesign.spacingS) {
                    DetailHeaderActions(
                        play: playHeaderAction,
                        shuffle: shuffleHeaderAction,
                        hasPlaybackDevice: hasPlaybackDevice,
                        isAvailable: areHeaderActionsAvailable
                    )
                    if let albumLibraryState {
                        AlbumLibraryHeaderButton(
                            state: albumLibraryState,
                            checkFailed: browserViewModel.albumStateCheckFailed(for: detail.playlist.id),
                            toggle: toggleAlbumLibrary
                        )
                    }
                    if !detail.playlist.isAlbumDetail, !detail.tracks.isEmpty {
                        PlaylistTrackSortMenu(
                            // The pick itself: the songs follow it once they are all read.
                            sort: browserViewModel.trackSorts.sort(forPlaylist: detail.playlist.id),
                            setSort: { [browserViewModel, playlistID = detail.playlist.id] sort in
                                browserViewModel.setTrackSort(sort, forPlaylist: playlistID)
                            }
                        )
                    }
                }

                // A removal Music on this Mac still can't carry out an hour later says what stops
                // it and what helps, under the button that shows it removed (#1284).
                if detail.playlist.isAlbumDetail, browserViewModel.albumRemovalIsStuck(for: detail.playlist.id) {
                    Text(SpotiglassL10n.string("browser.album.removalStuck"))
                        .waxFont(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer()
        }
        .padding(SpotiglassDesign.Layout.contentMargin)
        .modifier(
            LibraryHeaderPinningModifier(
                supportsHeaderPinning: supportsHeaderPinning,
                headerPinnedItem: headerPinnedItem,
                tracksSurfaceKey: tracksSurfaceKey,
                canRenamePlaylist: canRenamePlaylist,
                onEditPlaylistName: beginPlaylistNameEditing,
                deletablePlaylist: deletablePlaylist,
                onDeletePlaylist: { browserViewModel.requestPlaylistDeletion($0) },
                albumLibraryState: albumLibraryState,
                onToggleAlbumLibrary: toggleAlbumLibrary
            )
        )
        .task(id: detail.playlist.id) {
            guard detail.playlist.isAlbumDetail else { return }
            await browserViewModel.loadSavedAlbumState(for: detail.playlist.id)
        }
        .task(id: detail.playlist.id) {
            await browserViewModel.loadDescription(for: detail.playlist)
        }
        // "Edit playlist name" on a Home or Search tile opens the playlist and asks for this.
        .onChange(of: browserViewModel.playlistNameEditRequestID, initial: true) { _, _ in
            beginRequestedPlaylistNameEditing()
        }
        .onChange(of: detail.playlist.id) { _, _ in
            beginRequestedPlaylistNameEditing()
        }
    }

    private func beginRequestedPlaylistNameEditing() {
        guard browserViewModel.playlistNameEditRequestID == detail.playlist.id else { return }
        browserViewModel.playlistNameEditRequestID = nil
        beginPlaylistNameEditing()
    }

    /// The displayed playlist, when the provider can delete it and the user owns it.
    private var deletablePlaylist: MusicPlaylistSummary? {
        guard !detail.playlist.isAlbumDetail,
            let summary = browserViewModel.playlistsByID[detail.playlist.id],
            browserViewModel.canDeletePlaylist(summary)
        else { return nil }
        return summary
    }

    /// Add or remove the displayed album, for providers that save albums; `nil` hides the item.
    private var albumLibraryState: TrackSelectionLikedState? {
        guard detail.playlist.isAlbumDetail else { return nil }
        return browserViewModel.albumLibraryState(for: detail.playlist.id)
    }

    private func toggleAlbumLibrary() {
        Task {
            await browserViewModel.toggleAlbumInLibrary(
                albumID: detail.playlist.id,
                albumName: detail.playlist.title
            )
        }
    }

    @ViewBuilder
    private var playlistTitle: some View {
        if isEditingDisplayedPlaylistName {
            TextField("", text: $editedPlaylistName)
                .waxFont(.largeTitle.weight(.semibold))
                .textFieldStyle(.plain)
                .lineLimit(2)
                .focused($isPlaylistNameFocused)
                .onSubmit(commitPlaylistName)
                .onExitCommand(perform: cancelPlaylistNameEditing)
                .onAppear { isPlaylistNameFocused = true }
        } else {
            Text(detail.playlist.localizedTitle(locale: spotiglassLocale))
                .waxFont(.largeTitle.weight(.semibold))
                .lineLimit(2)
                .onTapGesture(count: 2, perform: beginPlaylistNameEditing)
        }
    }

    private func beginPlaylistNameEditing() {
        guard canRenamePlaylist else { return }
        editingPlaylistID = detail.playlist.id
        editedPlaylistName = detail.playlist.title
        isEditingPlaylistName = true
    }

    private func commitPlaylistName() {
        guard isEditingPlaylistName,
            let capturedPlaylistID = PlaylistRenameEditingPolicy.commitTarget(
                editingPlaylistID: editingPlaylistID,
                displayedPlaylistID: detail.playlist.id
            )
        else {
            cancelPlaylistNameEditing()
            return
        }
        let name = editedPlaylistName
        isEditingPlaylistName = false
        editingPlaylistID = nil
        isPlaylistNameFocused = false
        Task {
            await browserViewModel.renamePlaylist(id: capturedPlaylistID, name: name)
        }
    }

    private func cancelPlaylistNameEditing() {
        isEditingPlaylistName = false
        editingPlaylistID = nil
        isPlaylistNameFocused = false
        editedPlaylistName = ""
    }
}

/// Validates that a rename still targets the playlist whose editor was opened.
/// SwiftUI can retain the editor state while the displayed playlist changes.
enum PlaylistRenameEditingPolicy {
    static func commitTarget(editingPlaylistID: String?, displayedPlaylistID: String) -> String? {
        guard let editingPlaylistID,
            editingPlaylistID == displayedPlaylistID
        else { return nil }
        return editingPlaylistID
    }

    static func commitTarget(
        editingPlaylistID: String?,
        rowID: String,
        visiblePlaylistIDs: [String]
    ) -> String? {
        guard
            let target = commitTarget(
                editingPlaylistID: editingPlaylistID,
                displayedPlaylistID: rowID
            ), visiblePlaylistIDs.contains(target)
        else { return nil }
        return target
    }
}

/// Actions owned by the shared track context menu. Play remains on each
/// surface because its label and playback orchestration are surface-specific.
enum TrackOpsMenuAction: Hashable {
    case openArtist
    case addToQueue
    case pin
    case unpin
    case copyURI
    /// Only for providers that support it (`MusicLibraryEdits.removeFromPlaylist`), on the
    /// user's own playlists and the ones they collaborate on.
    case removeFromPlaylist
}

/// Where a song menu's Go to Artist and Go to Album lead (#1049): the browser's own pages, after
/// looking up what the song names without an ID. Set once by the browser, so every list's song
/// menu (Liked Songs, playlists, albums, artist pages, Home, search, the queue) has both.
///
/// Equal by the browser it belongs to, not by its closures (#1094). The browser builds it anew on
/// every redraw, and closures can't be compared: unequal, each redraw changed it for every song row
/// on screen that reads it, and ran them all again. Its closures only reach the browser's model
/// and its look-ups, which stay the same for the browser's whole life (another account or service
/// is a new browser, with a new model), so the one a row kept leads where a new one would.
struct SongNavigation: Equatable {
    /// The browser it belongs to, by its model: what tells two navigations apart.
    let owner: ObjectIdentifier
    /// Opens the artist; the song is the one it was listed on, for an artist named without an ID.
    let openArtist: @MainActor (ArtistTapTarget, TrackRowViewModel) -> Void
    /// Opens the song's album.
    let openAlbum: @MainActor (AlbumTapTarget, TrackRowViewModel) -> Void
    /// The song's own artists for the links in its row, for a song listed without their IDs
    /// (#1060), when they are known: `nil` until the song was read.
    var knownCreditArtists: @MainActor (TrackRowViewModel) -> [SongCreditArtist]? = { _ in nil }
    /// Reads the song's own artists and looks up each one's artist page, for the links in its row.
    var readCreditArtists: @MainActor (TrackRowViewModel) async -> [SongCreditArtist] = { _ in [] }

    static func == (lhs: SongNavigation, rhs: SongNavigation) -> Bool {
        lhs.owner == rhs.owner
    }
}

/// An artist of a song listed without its artists' IDs, as its row links it (#1060).
struct SongCreditArtist: Equatable {
    let target: ArtistTapTarget
    /// `false` once a lookup found no artist page for it: its name stays plain text.
    let isLinked: Bool
}

extension EnvironmentValues {
    @Entry var songNavigation: SongNavigation? = nil
}

/// Spotify track-ops menu rendered inside a track-row context menu.
/// The caller supplies the targets so playlist selection, catalog results, and
/// queue occurrences can all share this one action list. It stays outside the
/// cell so the row body type-checks fast and playlist enumeration runs only
/// when the menu is actually opened.
struct TrackOpsMenuItems: View {
    /// Rows supplied by the surface that opened the menu. Playlist detail may
    /// provide its active selection; other surfaces pass the row directly.
    let targets: [TrackRowViewModel]
    @ObservedObject var browserViewModel: PlaylistBrowserViewModel
    /// The playlist the targets came from, when there is one. Without a source
    /// there is no meaningful removal operation, so the Move menu is omitted.
    let sourcePlaylistID: String?
    /// The playlist detail supplies its inline creation prompt. Other surfaces
    /// can provide the same callback from their shared browser host.
    let onRequestCreatePlaylist: (([TrackRowViewModel]) -> Void)?
    /// Starts a library continuation using the row as its seed. The browser
    /// host injects queue orchestration so this menu stays reusable.
    let onRequestLibraryContinuation: ((TrackRowViewModel) -> Void)?
    /// Opens an artist from Go to Artist, with the song it was named on; without it the
    /// browser's ``SongNavigation`` from the environment does. Handed in, the menu takes it as
    /// a plain value a test can see, where an offline inspection can lose an environment value.
    let openArtist: (@MainActor (ArtistTapTarget, TrackRowViewModel) -> Void)?
    /// Opens the album from Go to Album, with the song it was clicked on; without it the
    /// browser's ``SongNavigation`` does.
    let openAlbum: (@MainActor (AlbumTapTarget, TrackRowViewModel) -> Void)?
    /// On an album's own page Go to Album would lead to the page already open (#1049).
    let isOnAlbumPage: Bool
    /// Adds all playable target rows to the queue. Queue rows leave this nil
    /// because they are already in the queue.
    let addToQueue: ((String) async -> Void)?
    let hasPlaybackDevice: Bool
    /// A non-nil URI enables Copy Spotify URI on surfaces that have one.
    let copyableURI: String?
    /// A surface with its own selection (search) selects the rows an add left out with it (#711).
    let selectLeftOut: (@MainActor ([TrackRowViewModel]) -> Bool)?

    @EnvironmentObject private var pinnedStore: PinnedItemsStore
    @Environment(\.songNavigation) private var songNavigation

    init(
        targets: [TrackRowViewModel],
        browserViewModel: PlaylistBrowserViewModel,
        sourcePlaylistID: String? = nil,
        onRequestCreatePlaylist: (([TrackRowViewModel]) -> Void)? = nil,
        onRequestLibraryContinuation: ((TrackRowViewModel) -> Void)? = nil,
        openArtist: (@MainActor (ArtistTapTarget, TrackRowViewModel) -> Void)? = nil,
        openAlbum: (@MainActor (AlbumTapTarget, TrackRowViewModel) -> Void)? = nil,
        isOnAlbumPage: Bool = false,
        addToQueue: ((String) async -> Void)? = nil,
        hasPlaybackDevice: Bool = false,
        copyableURI: String? = nil,
        selectLeftOut: (@MainActor ([TrackRowViewModel]) -> Bool)? = nil
    ) {
        self.targets = targets
        self.browserViewModel = browserViewModel
        self.sourcePlaylistID = sourcePlaylistID
        self.onRequestCreatePlaylist = onRequestCreatePlaylist
        self.onRequestLibraryContinuation = onRequestLibraryContinuation
        self.openArtist = openArtist
        self.openAlbum = openAlbum
        self.isOnAlbumPage = isOnAlbumPage
        self.addToQueue = addToQueue
        self.hasPlaybackDevice = hasPlaybackDevice
        self.copyableURI = copyableURI
        self.selectLeftOut = selectLeftOut
    }

    /// The most artists "Open artist" lists. Since a menu acts on the whole selection (#902), a
    /// selection of a long playlist can name hundreds of artists: a submenu that long isn't one
    /// anyone picks from, and building it took a right-click on 1,000 songs by 400 artists to
    /// 148 ms (#656). Listing only some of them would leave the rest out without a word, so the
    /// item is left out instead, the way Copy Spotify URI is on a menu for several songs.
    static let mostArtistsToOpen = 30

    /// The menu's actions. The pin state and the artists each walk every target, and a menu
    /// for a selection of thousands is built again for each selected row on screen whenever
    /// the selection changes (#694), so the menu works them out once and hands them in.
    private func menuActionKinds(pinState: TrackSelectionPinState, artistTargets: [SongArtist]) -> Set<
        TrackOpsMenuAction
    > {
        var actions: Set<TrackOpsMenuAction> = []
        if goToArtist != nil, !artistTargets.isEmpty, artistTargets.count <= Self.mostArtistsToOpen {
            actions.insert(.openArtist)
        }
        if addToQueue != nil {
            actions.insert(.addToQueue)
        }
        switch pinState {
        case .pin:
            actions.insert(.pin)
        case .unpin:
            actions.insert(.unpin)
        case .unavailable:
            break
        }
        // One URI to copy only when the menu is for one track: on a selection of several it
        // would copy the clicked row alone (#628).
        if targets.count <= 1, Self.copyableSpotifyURI(copyableURI) != nil {
            actions.insert(.copyURI)
        }
        if browserViewModel.canRemoveRows(fromPlaylist: sourcePlaylistForMove) {
            actions.insert(.removeFromPlaylist)
        }
        return actions
    }

    /// The line at the top of the menu for a selection of several tracks; `nil` for one.
    static func selectionLabel(count: Int) -> String? {
        count > 1 ? SpotiglassL10n.format("playlist.mutation.trackLabel", Int64(count)) : nil
    }

    /// The URI behind "Copy Spotify URI", only when it really is one. Other services' items
    /// (`applemusic:song:…`) have no Spotify URI, so the item is hidden for them.
    static func copyableSpotifyURI(_ uri: String?) -> String? {
        guard let canonical = MusicPlayableURI.canonical(uri), canonical.hasPrefix("spotify:") else {
            return nil
        }
        return canonical
    }

    private var sourcePlaylistForMove: String? {
        guard let sourcePlaylistID, !sourcePlaylistID.isEmpty else { return nil }
        return sourcePlaylistID
    }

    /// An artist Go to Artist lists, with the song it was named on.
    struct SongArtist: Identifiable {
        let target: ArtistTapTarget
        let song: TrackRowViewModel
        var id: String { target.stableID }
    }

    private var goToArtist: (@MainActor (ArtistTapTarget, TrackRowViewModel) -> Void)? {
        openArtist ?? songNavigation?.openArtist
    }

    private var goToAlbum: (@MainActor (AlbumTapTarget, TrackRowViewModel) -> Void)? {
        openAlbum ?? songNavigation?.openAlbum
    }

    /// The artists of the targets, each once. A song listed without its artists' IDs lists the
    /// ones its row links once the song was read (#1049, #1165): the song's own and each other
    /// name of its credit, the way its row does; until then the names it came with. Stops once
    /// there are more than the menu lists, so a selection of thousands of songs isn't walked for
    /// an item that is left out anyway. A song with the same credit as the one before it adds
    /// nothing new, so an album's or an artist's songs selected together are looked at once.
    private var artistTargets: [SongArtist] {
        var seen: Set<String> = []
        var found: [SongArtist] = []
        func add(_ artist: SongArtist) -> Bool {
            if seen.insert(artist.id).inserted { found.append(artist) }
            return found.count <= Self.mostArtistsToOpen
        }
        var lastCredit: [SongCreditArtist]?
        rows: for row in targets {
            let credit = row.artistRefs.isEmpty ? browserViewModel.knownCreditArtists(for: row) : nil
            if let credit, !credit.isEmpty {
                if credit == lastCredit { continue }
                lastCredit = credit
            }
            for target in Self.artists(of: row, credit: credit) where !add(SongArtist(target: target, song: row)) {
                break rows
            }
        }
        return found
    }

    /// The song's artists: with their IDs as listed, else those its row links once the song was
    /// read (an artist found to have no page left out, as the row shows it as plain text: none
    /// when no artist of the credit has a page), else its names.
    static func artists(of row: TrackRowViewModel, credit: [SongCreditArtist]?) -> [ArtistTapTarget] {
        if row.artistRefs.isEmpty, let credit, !credit.isEmpty {
            return credit.filter(\.isLinked).map(\.target)
        }
        return row.artistTargets
    }

    /// The song's album: with its ID as listed, else as read from the song, else its title.
    static func album(of row: TrackRowViewModel, links: MusicSongLinks?) -> AlbumTapTarget? {
        guard let listed = row.album else { return links?.album }
        guard listed.id == nil, let read = links?.album, read.id != nil else { return listed }
        return AlbumTapTarget(id: read.id, name: listed.name.isEmpty ? read.name : listed.name)
    }

    /// The album Go to Album opens: the one all the targets are on, and none on the album's own
    /// page or when a target is on no album or another one (#1049).
    private var albumTarget: (album: AlbumTapTarget, song: TrackRowViewModel)? {
        guard !isOnAlbumPage, goToAlbum != nil else { return nil }
        var found: (album: AlbumTapTarget, song: TrackRowViewModel)?
        for row in targets {
            let links = row.album?.id == nil ? browserViewModel.knownSongLinks(for: row.playableURI) : nil
            guard let album = Self.album(of: row, links: links) else { return nil }
            if let found {
                guard Self.isSameAlbum(found.album, album) else { return nil }
            } else {
                found = (album, row)
            }
        }
        return found
    }

    static func isSameAlbum(_ lhs: AlbumTapTarget, _ rhs: AlbumTapTarget) -> Bool {
        if let left = lhs.id, let right = rhs.id { return left == right }
        let fold = { (name: String) in
            name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        }
        return !lhs.name.isEmpty && fold(lhs.name) == fold(rhs.name)
    }

    private var pinnableItems: [PinnedItem] {
        var seen: Set<String> = []
        return targets.compactMap { $0.pinnedTrackItem() }
            .filter { seen.insert($0.id).inserted }
    }

    private var pinState: TrackSelectionPinState {
        PlaylistBrowserView.trackSelectionPinState(
            for: pinnableItems,
            isPinned: { pinnedStore.isPinned(id: $0) }
        )
    }

    private var likedSongsTargets: [TrackRowViewModel] {
        browserViewModel.likedSongsMutationRows(for: targets)
    }

    private func likedSongsState(for likedSongsTargets: [TrackRowViewModel]) -> TrackSelectionLikedState {
        browserViewModel.likedSongsMenuState(for: likedSongsTargets, sourcePlaylistID: sourcePlaylistID)
    }

    private var savedTrackLookupIDs: [String] {
        guard sourcePlaylistID != SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID else { return [] }
        return browserViewModel.catalogTrackIDs(for: likedSongsTargets)
    }

    var body: some View {
        #if DEBUG
            let _ = ViewBodyTally.record("TrackOpsMenuItems:\(targets.first?.id ?? "")")
        #endif
        menuContent
            .task(id: savedTrackLookupIDs) {
                guard sourcePlaylistID != SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID else { return }
                await browserViewModel.loadSavedTrackStates(for: likedSongsTargets)
            }
    }

    @ViewBuilder
    private var menuContent: some View {
        let playlistTargets = browserViewModel.playlistMutationRows(for: targets)
        // Spotify takes out every copy of a song: Remove and Move wait for all of them (#1139).
        let takesOtherCopies =
            sourcePlaylistForMove.map {
                browserViewModel.removalTakesOtherCopies(of: playlistTargets, fromPlaylist: $0)
            } ?? false
        let likedSongsTargets = self.likedSongsTargets
        let likedSongsLabel = SpotiglassL10n.format(
            "playlist.mutation.trackLabel",
            Int64(likedSongsTargets.count)
        )
        let artistTargets = self.artistTargets
        let pinState = self.pinState
        let actions = menuActionKinds(pinState: pinState, artistTargets: artistTargets)
        let destinations = browserViewModel.userOwnedPlaylistsForMenu(
            excludingPlaylistID: sourcePlaylistID
        )

        // A right-click on a selected row acts on the whole selection: the menu says how many
        // tracks that is, so it's clear the items below aren't for the clicked row alone (#628).
        if let selectionLabel = Self.selectionLabel(count: targets.count) {
            Text(selectionLabel)
            Divider()
        }

        let albumTarget = self.albumTarget
        if actions.contains(.openArtist), let goToArtist {
            if artistTargets.count == 1, let only = artistTargets.first {
                Button(SpotiglassL10n.string("browser.track.openArtist")) {
                    goToArtist(only.target, only.song)
                }
            } else {
                Menu(SpotiglassL10n.string("browser.track.openArtist")) {
                    ForEach(artistTargets) { artist in
                        Button(artist.target.nameInAppLanguage) {
                            goToArtist(artist.target, artist.song)
                        }
                    }
                }
            }
        }
        if let albumTarget, let goToAlbum {
            Button(SpotiglassL10n.string("browser.track.goToAlbum")) {
                goToAlbum(albumTarget.album, albumTarget.song)
            }
        }
        if actions.contains(.openArtist) || albumTarget != nil {
            Divider()
        }

        if actions.contains(.addToQueue), let addToQueue {
            let playableURIs = targets.compactMap { MusicPlayableURI.canonical($0.playableURI) }
            Button(SpotiglassL10n.string("browser.addToQueue")) {
                Task {
                    for uri in playableURIs {
                        await addToQueue(uri)
                    }
                }
            }
            .disabled(!hasPlaybackDevice || playableURIs.isEmpty)
        }

        switch pinState {
        case .pin:
            Button(SpotiglassL10n.string("browser.pin")) {
                for item in pinnableItems {
                    pinnedStore.pin(item)
                }
            }
        case .unpin:
            Button(SpotiglassL10n.string("browser.unpin")) {
                for item in pinnableItems {
                    pinnedStore.unpin(id: item.id)
                }
            }
        case .unavailable:
            EmptyView()
        }

        SongsCopyLinkMenuItem(uris: targets.map(\.playableURI))

        if actions.contains(.copyURI),
            let uri = Self.copyableSpotifyURI(copyableURI)
        {
            Button(SpotiglassL10n.string("queue.copyURI")) {
                copySpotifyURI(uri)
            }
        }

        Menu(SpotiglassL10n.string("browser.addToPlaylist")) {
            if let onRequestCreatePlaylist {
                Button(SpotiglassL10n.string("playlist.detail.newPlaylist.menuItem")) {
                    onRequestCreatePlaylist(playlistTargets)
                }
                if !destinations.isEmpty { Divider() }
            }
            ForEach(destinations, id: \.id) { dest in
                Button(dest.name) {
                    Task {
                        await browserViewModel.addRowsToPlaylist(
                            playlistTargets,
                            playlistID: dest.id,
                            playlistName: dest.name,
                            selectLeftOut: selectLeftOut
                        )
                    }
                }
            }
        }
        .disabled(playlistTargets.isEmpty)

        if let sourcePlaylistID = sourcePlaylistForMove {
            Menu(SpotiglassL10n.string("browser.moveToPlaylist")) {
                ForEach(destinations, id: \.id) { dest in
                    Button(dest.name) {
                        Task {
                            await browserViewModel.moveRowsBetweenPlaylists(
                                playlistTargets,
                                from: sourcePlaylistID,
                                to: dest.id,
                                destinationName: dest.name
                            )
                        }
                    }
                }
            }
            .disabled(playlistTargets.isEmpty || destinations.isEmpty || takesOtherCopies)
        }

        if actions.contains(.removeFromPlaylist), let sourcePlaylistID = sourcePlaylistForMove {
            let playlistName = browserViewModel.playlistsByID[sourcePlaylistID]?.name ?? ""
            Button(SpotiglassL10n.string("browser.removeFromPlaylist")) {
                browserViewModel.startRemovingRowsFromPlaylist(
                    playlistTargets,
                    playlistID: sourcePlaylistID,
                    playlistName: playlistName
                )
            }
            .disabled(playlistTargets.isEmpty || takesOtherCopies)
        }

        let likedSongsState = likedSongsState(for: likedSongsTargets)
        Button(
            SpotiglassL10n.format(
                likedSongsState == .remove
                    ? "playlist.detail.likedSongs.remove"
                    : "playlist.detail.likedSongs.add",
                likedSongsLabel
            )
        ) {
            Task {
                switch likedSongsState {
                case .add:
                    await browserViewModel.favoriteRows(likedSongsTargets)
                case .remove:
                    await browserViewModel.unfavoriteRows(likedSongsTargets)
                case .unavailable:
                    break
                }
            }
        }
        .disabled(likedSongsTargets.isEmpty || likedSongsState == .unavailable)

        if let seed = targets.first(where: { $0.spotifyTrackForPinning() != nil }),
            let onRequestLibraryContinuation
        {
            Divider()
            Button(SpotiglassL10n.string("library.continuation.menu")) {
                onRequestLibraryContinuation(seed)
            }
        }
    }

    private func copySpotifyURI(_ uri: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(uri, forType: .string)
    }
}

/// A playlist's description or an album's notes under the page's title (#1178), reading the texts
/// itself so an answer doesn't draw the page and its songs again (#797). Nothing at all, not even
/// spacing, when there is none. A long text keeps to a few lines so the songs stay where they are,
/// with More to read the whole of it, as in the Music app.
struct DetailHeaderDescription: View {
    @ObservedObject var descriptions: CollectionDescriptions
    let id: String
    /// Centered under the message of a page that shows no songs: a followed Spotify playlist it
    /// can't list, or an empty one.
    var centered = false

    var body: some View {
        if let text = descriptions.text(for: id) {
            // A new page starts short again.
            DetailHeaderDescriptionText(text: text, centered: centered).id(id)
        }
    }
}

private struct DetailHeaderDescriptionText: View {
    static let lineLimit = 2

    let text: String
    let centered: Bool
    @State private var shownHeight: CGFloat = 0
    @State private var wholeHeight: CGFloat = 0
    @State private var isShowingAll = false

    /// More only when the lines shown leave some of the text out.
    private var isCut: Bool { wholeHeight > shownHeight + 1 }

    var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: SpotiglassDesign.spacingXS) {
            Text(text)
                .lineLimit(Self.lineLimit)
                .truncationMode(.tail)
                .multilineTextAlignment(centered ? .center : .leading)
                // Its lines, up to the limit, even where the page is short: the songs scroll instead.
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { shownHeight = $0 }
                // The same text with no limit, at the same width, tells whether lines were left out.
                .background(alignment: .topLeading) {
                    Text(text)
                        .multilineTextAlignment(centered ? .center : .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .onGeometryChange(for: CGFloat.self, of: \.size.height) { wholeHeight = $0 }
                        .accessibilityHidden(true)
                }
            if isCut {
                Button(SpotiglassL10n.string("playlist.detail.description.more")) { isShowingAll = true }
                    .buttonStyle(.link)
                    .help(SpotiglassL10n.string("playlist.detail.description.moreHelp"))
                    .accessibilityHint(SpotiglassL10n.string("playlist.detail.description.moreHelp"))
                    .popover(isPresented: $isShowingAll, arrowEdge: .bottom) {
                        ScrollView {
                            Text(text)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(SpotiglassDesign.spacingM)
                        }
                        .frame(width: SpotiglassDesign.Layout.paragraphMaxWidth)
                        .frame(maxHeight: SpotiglassDesign.Layout.textPopoverMaxHeight)
                        .fixedSize(horizontal: false, vertical: true)
                        .lookPopoverBackground()
                    }
            }
        }
        .waxFont(.callout)
        .foregroundStyle(.secondary)
        // Wide enough for a sentence, narrow enough to read in one sweep beside the cover.
        .frame(maxWidth: SpotiglassDesign.Layout.paragraphMaxWidth, alignment: centered ? .center : .leading)
    }
}

/// The header artwork's pin badge, reading the pins itself so the page doesn't have to (#797).
/// The playlist and album pages and the artist page (#852) show it.
struct HeaderPinnedBadge: View {
    let itemID: String

    var body: some View {
        PinnedValueReader(
            fallback: false,
            value: { [itemID] in $0.isPinned(id: itemID) },
            content: { isPinned in
                #if DEBUG
                    let _ = ViewBodyTally.record("HeaderPinnedBadge:\(itemID):\(isPinned ? "pinned" : "not pinned")")
                #endif
                if isPinned {
                    PinnedBadge(scale: .prominent)
                }
            }
        )
    }
}

struct LibraryHeaderPinningModifier: ViewModifier {
    let supportsHeaderPinning: Bool
    let headerPinnedItem: PinnedItem
    let tracksSurfaceKey: String
    /// Read here rather than by the page, and only whether this header is pinned, so a pin
    /// elsewhere renders neither this nor the page (#797).
    @Environment(\.pinnedItemsStoreReference) private var pinnedStore
    let canRenamePlaylist: Bool
    let onEditPlaylistName: () -> Void
    /// Set when the provider can delete this playlist (Apple Music); Spotify leaves it `nil`.
    var deletablePlaylist: MusicPlaylistSummary? = nil
    var onDeletePlaylist: (MusicPlaylistSummary) -> Void = { _ in }
    /// Add/Remove Album from Library for providers that save albums; `nil` hides the item,
    /// `.unavailable` shows it disabled while the album's state loads.
    var albumLibraryState: TrackSelectionLikedState? = nil
    var onToggleAlbumLibrary: () -> Void = {}

    @ViewBuilder
    func body(content: Content) -> some View {
        if supportsHeaderPinning {
            PinnedValueReader(
                fallback: false,
                value: { [id = headerPinnedItem.id] in $0.isPinned(id: id) },
                content: { isHeaderPinned in pinnableHeader(content, isHeaderPinned: isHeaderPinned) }
            )
        } else {
            content
        }
    }

    private func pinnableHeader(_ content: Content, isHeaderPinned: Bool) -> some View {
        content
            .draggable(PinnedItemTransfer(item: headerPinnedItem)) {
                PinnedItemDragPill(item: headerPinnedItem)
            }
            .contextMenu {
                if canRenamePlaylist {
                    Button(SpotiglassL10n.string("browser.editPlaylistName")) {
                        onEditPlaylistName()
                    }
                    if let deletablePlaylist {
                        Button(SpotiglassL10n.string("browser.deletePlaylist"), role: .destructive) {
                            onDeletePlaylist(deletablePlaylist)
                        }
                    }
                    Divider()
                }
                if let albumLibraryState {
                    Button(
                        SpotiglassL10n.string(
                            albumLibraryState == .remove
                                ? "browser.album.removeFromLibrary" : "browser.album.addToLibrary"
                        )
                    ) {
                        onToggleAlbumLibrary()
                    }
                    .disabled(albumLibraryState == .unavailable)
                    Divider()
                }
                if let link = MusicShareLink.forPin(headerPinnedItem) {
                    CopyLinkMenuItem(link: link)
                    Divider()
                }
                if isHeaderPinned {
                    Button(SpotiglassL10n.string("browser.unpin")) {
                        pinnedStore?.unpin(id: headerPinnedItem.id)
                    }
                } else {
                    Button(SpotiglassL10n.string("browser.pin")) {
                        pinnedStore?.pin(headerPinnedItem)
                    }
                }
            }
    }
}

/// The line under an album page's title with each of its artists a link to the artist's page,
/// like the names in a song row, and the track count after them as text (#1061).
struct AlbumHeaderArtistLine: View {
    let credits: [HomeArtistCredit]
    let trackCountText: String
    let locale: Locale
    let openArtist: (MusicArtistRef) -> Void

    /// The text around the artists in the line's own format ("%@ • %@"), so the line reads the
    /// same as before in every language.
    var countSuffix: String {
        guard !trackCountText.isEmpty else { return "" }
        let marker = "\u{E001}"
        let line = String(
            format: SpotiglassL10n.string("browser.playlistOwnerTracks", locale: locale), marker, trackCountText)
        return line.components(separatedBy: marker).last ?? ""
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(credits.enumerated()), id: \.offset) { index, credit in
                if index > 0 {
                    Text(SpotiglassL10n.string("common.comma", locale: locale))
                        .fixedSize()
                        .accessibilityHidden(true)
                }
                creditView(credit)
                    .lineLimit(1)
                    .layoutPriority(Double(credits.count - index))
            }
            if !countSuffix.isEmpty {
                Text(countSuffix)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func creditView(_ credit: HomeArtistCredit) -> some View {
        switch credit {
        case .link(let artist):
            Button {
                openArtist(artist)
            } label: {
                Text(artist.name)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.spotiglassTextLink)
            .accessibilityLabel(SpotiglassL10n.format("playback.controls.openArtist", locale: locale, artist.name))
        case .name(let name):
            Text(UnnamedMusicItem.displayName(name, kind: .artist, locale: locale))
        }
    }
}
