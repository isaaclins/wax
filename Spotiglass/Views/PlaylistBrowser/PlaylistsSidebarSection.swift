import SwiftUI

struct PlaylistsSidebarSectionHeader: View {
    let playlistState: BrowsingLoadState<[PlaylistRowViewModel]>

    var body: some View {
        VStack(alignment: .leading, spacing: SpotiglassDesign.spacingXS) {
            // The sidebar's own header style, the same as Library's (#444).
            Text(SpotiglassL10n.string("browser.playlists"))
                .waxFontWhenPicked(.subheadline.weight(.semibold))
            switch playlistState {
            case .staleCache:
                // Why it's from before is the banner's job at the bottom of the list (#608);
                // saying it here too showed the same failure twice.
                Text(SpotiglassL10n.string("browser.cachedData"))
                    .waxFont(.caption)
                    .foregroundStyle(.secondary)
            case .refreshing:
                Text(SpotiglassL10n.string("browser.refreshing"))
                    .waxFont(.caption)
                    .foregroundStyle(.secondary)
            default:
                EmptyView()
            }
        }
    }

}

struct PlaylistsSidebarSectionContent: View {
    let playlistState: BrowsingLoadState<[PlaylistRowViewModel]>
    let likedSongsStubRow: PlaylistRowViewModel
    @ObservedObject var viewModel: PlaylistBrowserViewModel
    /// Which row is selected, which the browser doesn't announce itself (#799).
    @ObservedObject var sidebar: BrowserSidebarState
    /// Not observed: each row reads by itself whether its playlist is the one playing, so
    /// play/pause re-renders that row only, not the whole section and every row (#422).
    let playbackViewModel: PlaybackSessionViewModel
    /// Not observed: each row reads by itself whether its playlist is pinned, so a pin re-renders
    /// that row only, not the whole section and every row (#797).
    @Environment(\.pinnedItemsStoreReference) private var pinnedStore
    /// Play, Shuffle and Add to Queue in a row's menu (#1068); set once by the browser.
    @Environment(\.collectionPlaybackActions) private var playbackActions
    @State private var editingPlaylistID: String?
    @State private var editedPlaylistName = ""
    @FocusState private var isPlaylistNameFocused: Bool
    let playlistSummaryFromRow: (PlaylistRowViewModel) -> MusicPlaylistSummary

    private var visiblePlaylistIDs: [String] {
        playlistState.currentValue?.map(\.id) ?? []
    }

    var body: some View {
        #if DEBUG
            let _ = ViewBodyTally.record("PlaylistsSidebarSectionContent")
        #endif
        Group {
            likedSongsSidebarRow
            switch playlistState {
            case .loading:
                ProgressView(SpotiglassL10n.string("browser.loadingPlaylists"))
            case .loaded(let playlists), .refreshing(let playlists), .staleCache(let playlists, _):
                ForEach(playlists) { playlist in
                    playlistSidebarRow(playlist: playlist)
                }
            case .empty(let text):
                if text == .syncLibraryOff {
                    // Short here: the main area, e.g. Liked Songs, can show the full explanation
                    // right next to it.
                    SidebarEmptyState(
                        title: SpotiglassL10n.string("browser.syncLibraryOff.title"),
                        message: SpotiglassL10n.string("browser.syncLibraryOff.sidebarMessage"))
                } else {
                    SidebarEmptyState(
                        title: SpotiglassL10n.string("browser.noPlaylists.title"), message: text.string)
                }
            case .error(let error):
                ErrorPage(
                    error: error,
                    retry: error.canRetry
                        ? {
                            Task { await viewModel.refreshPlaylists(trigger: .userInitiated) }
                        } : nil)
            }
        }
        .onChange(of: sidebar.selection) { _, newSelection in
            guard let editingPlaylistID,
                newSelection != .playlist(editingPlaylistID)
            else { return }
            cancelPlaylistNameEditing()
        }
        .onChange(of: visiblePlaylistIDs) { _, playlistIDs in
            guard let editingPlaylistID,
                playlistIDs.contains(editingPlaylistID) == false
            else { return }
            cancelPlaylistNameEditing()
        }
        // "Edit playlist name" on a Home or Search tile of an empty playlist: its page has no
        // header to edit in, so the row edits here as if it had been right-clicked (#478).
        .onChange(of: viewModel.sidebarPlaylistNameEditRequestID, initial: true) { _, requestedID in
            guard let requestedID,
                let playlist = playlistState.currentValue?.first(where: { $0.id == requestedID })
            else { return }
            viewModel.playlistNameEditRequestID = nil
            beginPlaylistNameEditing(for: playlist)
        }
        // Cancel on focus loss instead of committing on blur. This avoids
        // saving an unfinished name after focus moves to another surface.
        .onChange(of: isPlaylistNameFocused) { _, isFocused in
            guard !isFocused, editingPlaylistID != nil else { return }
            cancelPlaylistNameEditing()
        }
    }

    @ViewBuilder
    private var likedSongsSidebarRow: some View {
        playbackViewModel.playlistRow(SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID) { mark in
            PlaylistListRow(
                playlist: likedSongsStubRow,
                currentUserID: viewModel.currentUserID,
                isActive: mark.isActive,
                isPlaying: mark.isPlaying,
                isPinned: false
            )
        }
        .sidebarRowLabelOnLook(tag: SidebarSelection.likedSongs)
        .id(SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID)
        .tag(SidebarSelection.likedSongs)
        .modifier(SidebarPinDropTarget())
    }

    private func playlistSidebarRow(playlist: PlaylistRowViewModel) -> some View {
        PinnedValueReader(
            fallback: false,
            value: { [id = playlist.id] in $0.isPinned(spotifyID: id, kind: .playlist) },
            content: { pinned in pinnablePlaylistRow(playlist: playlist, pinned: pinned) }
        )
        .sidebarRowLabelOnLook(tag: SidebarSelection.playlist(playlist.id))
        .tag(SidebarSelection.playlist(playlist.id))
        .id(playlist.id)
    }

    @ViewBuilder
    private func pinnablePlaylistRow(playlist: PlaylistRowViewModel, pinned: Bool) -> some View {
        let summary = playlistSummaryFromRow(playlist)
        playbackViewModel.playlistRow(playlist.id) { mark in
            PlaylistListRow(
                playlist: playlist,
                currentUserID: viewModel.currentUserID,
                isActive: mark.isActive,
                isPlaying: mark.isPlaying,
                isPinned: pinned,
                titleOverride: editingPlaylistID == playlist.id
                    ? AnyView(playlistRenameEditor(playlist: playlist))
                    : nil
            )
        }
        .draggable(PinnedItemTransfer(item: .playlist(summary))) {
            PinnedItemDragPill(item: .playlist(summary))
        }
        // Songs dropped on a playlist the account can edit go into it, as with Add to Playlist
        // (#1058), and so do the songs of an album dropped there (#1136). Anything else dropped on
        // the row (an artist, a playlist, a song or album on a playlist that doesn't take songs) is
        // pinned, as on every sidebar row (#1081).
        .modifier(
            PlaylistRowSongDrop(
                viewModel: viewModel,
                playlistID: playlist.id,
                add: { [viewModel] songs in
                    Task {
                        await viewModel.addDroppedSongs(songs, playlistID: summary.id, playlistName: summary.name)
                    }
                },
                addAlbums: { [viewModel] albums in
                    Task {
                        await viewModel.addDroppedAlbums(albums, playlistID: summary.id, playlistName: summary.name)
                    }
                }
            )
        )
        .contextMenu {
            let menu = CollectionMenu.menu(
                for: .playlist(summary),
                isPinned: pinned,
                canRename: viewModel.canRenamePlaylist(summary),
                canDelete: viewModel.canDeletePlaylist(summary),
                canPlay: playbackActions != nil,
                link: MusicShareLink.forPin(.playlist(summary))
            )
            CollectionMenuItems(menu: menu, placement: .sidebar) { entry in
                if let collection = CollectionMenuTarget.playlist(summary).playableCollection,
                    playbackActions?.perform(entry, on: collection) == true
                {
                    return
                }
                switch entry {
                case .play, .shuffle, .addToQueue, .goToArtist:
                    return
                case .editPlaylistName:
                    beginPlaylistNameEditing(for: playlist)
                case .deletePlaylist:
                    viewModel.requestPlaylistDeletion(summary)
                case .copyLink:
                    menu.copyLink()
                case .pin:
                    pinnedStore?.pin(.playlist(summary))
                case .unpin:
                    pinnedStore?.unpin(id: PinnedItem.id(forKind: .playlist, spotifyID: playlist.id))
                }
            }
        }
    }

    private func beginPlaylistNameEditing(for playlist: PlaylistRowViewModel) {
        guard viewModel.canRenamePlaylist(playlistSummaryFromRow(playlist)) else { return }
        editingPlaylistID = playlist.id
        editedPlaylistName = playlist.title
    }

    private func playlistRenameEditor(playlist: PlaylistRowViewModel) -> some View {
        TextField("", text: $editedPlaylistName)
            .waxFont(.body)
            .textFieldStyle(.plain)
            .focused($isPlaylistNameFocused)
            .onSubmit { commitPlaylistName(for: playlist.id) }
            .onExitCommand(perform: cancelPlaylistNameEditing)
            .onAppear { isPlaylistNameFocused = true }
    }

    private func commitPlaylistName(for playlistID: String) {
        guard
            let capturedPlaylistID = PlaylistRenameEditingPolicy.commitTarget(
                editingPlaylistID: editingPlaylistID,
                rowID: playlistID,
                visiblePlaylistIDs: visiblePlaylistIDs
            )
        else {
            cancelPlaylistNameEditing()
            return
        }
        let name = editedPlaylistName
        editingPlaylistID = nil
        isPlaylistNameFocused = false
        Task {
            await viewModel.renamePlaylist(id: capturedPlaylistID, name: name)
        }
    }

    private func cancelPlaylistNameEditing() {
        editingPlaylistID = nil
        isPlaylistNameFocused = false
        editedPlaylistName = ""
    }
}

/// Takes songs dropped on a playlist row (#1058), and the songs of an album dropped there (#1136).
/// While songs are over it, the sidebar marks the row with the system's drop highlight, as Music
/// and Finder do; a highlight of our own drew under it and never showed. Off for playlists the
/// account can't edit: a drop there pins, as anywhere else on the sidebar. A drag that carries
/// no songs and no album (an artist, a playlist) pins on these rows too (#1081).
private struct PlaylistRowSongDrop: ViewModifier {
    let viewModel: PlaylistBrowserViewModel
    let playlistID: String
    let add: ([SongDragTransfer]) -> Void
    let addAlbums: ([PinnedItem]) -> Void
    @Environment(\.sidebarPinDrop) private var pin
    /// Whether this playlist's own page is up: it takes no songs then. Kept here, so a page change
    /// runs only the rows of the playlists it closes and opens, not the whole sidebar (#1325).
    @State private var isOpen = false

    func body(content: Content) -> some View {
        row(content)
            .onReceive(viewModel.page.$detailState) { state in
                let open = PlaylistBrowserViewModel.shows(playlistID, state)
                if isOpen != open { isOpen = open }
            }
    }

    @ViewBuilder
    private func row(_ content: Content) -> some View {
        let takesSongs = !isOpen && viewModel.acceptsSongDrops(playlistID: playlistID)
        #if DEBUG
            let _ = ViewBodyTally.record("PlaylistRowSongDrop:\(playlistID):\(takesSongs)")
        #endif
        if takesSongs {
            content
                // Read from the drag pasteboard, not the item providers: for a song dragged out
                // of a track list, the providers SwiftUI hands the drop carry no types at all, so
                // `dropDestination(for: SongDragTransfer.self)` always got an empty list and the
                // drop did nothing.
                .onDrop(of: [.spotiglassSong, .spotiglassPinnedItem], isTargeted: nil) { providers in
                    SidebarPinDrop.takeOnPlaylist(
                        providers, pasteboard: NSPasteboard(name: .drag), addSongs: add, addAlbums: addAlbums,
                        pin: pin)
                }
        } else {
            content.modifier(SidebarPinDropTarget())
        }
    }
}

/// The sidebar's empty playlist list. Not ``EmptyStateView``: a sidebar row sized it to one line
/// and cut the message off, and the message is how to get the playlists back (#661).
private struct SidebarEmptyState: View {
    let title: String
    let message: String

    static let textWidth: CGFloat = 220

    var body: some View {
        VStack(spacing: SpotiglassDesign.spacingS) {
            Text(title)
                .waxFont(.headline)
            Text(message)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        // A sidebar list keeps its text to one line; this message needs all of its lines.
        .lineLimit(nil)
        .multilineTextAlignment(.center)
        // A fixed width that fits the sidebar at its narrowest (280 pt), so the row's height is
        // measured with the message wrapped.
        .frame(width: Self.textWidth)
        .frame(maxWidth: .infinity)
        .padding(.vertical, SpotiglassDesign.spacingM)
        .accessibilityElement(children: .combine)
    }
}

/// The rows of the sidebar's Albums section (#1268), laid out like a pinned album. A click opens
/// the album the way its pin would (``SavedAlbumsSidebarSectionContent/pins(_:)``); the
/// right-click menu is an album card's.
struct SavedAlbumsSidebarSectionContent: View {
    let albums: [MusicAlbum]
    let viewModel: PlaylistBrowserViewModel

    /// What the rows open, for the sidebar's selection handling: each album as a pin would be.
    static func pins(_ albums: [MusicAlbum]) -> [PinnedItem] {
        albums.map(PinnedItem.album)
    }

    /// The albums that aren't pinned: a pinned one is listed by its pin alone. `isPinned` is the
    /// pins' own check, which knows an Apple Music album's catalog and library copies are one.
    static func unpinned(_ albums: [MusicAlbum], isPinned: (String) -> Bool) -> [MusicAlbum] {
        albums.filter { !isPinned(PinnedItem.album($0).id) }
    }

    var body: some View {
        ForEach(albums) { album in
            let item = PinnedItem.album(album)
            PinnedRowView(item: item, onUnpin: nil)
                .tag(SidebarSelection.pinnedItem(item.id))
                .collectionContextMenu(.album(item, artists: album.artistRefs), browserViewModel: viewModel)
        }
    }
}

/// Why the Albums section lists nothing from the service (#1296), with the way out under it:
/// Retry, or Reconnect, which opens Settings, when the sign-in expired or lacks the permission.
struct SavedAlbumsFailureLine: View {
    let error: DisplayError
    let isRetrying: Bool
    let retry: () -> Void
    @Environment(\.openWaxSettings) private var openSettings

    var body: some View {
        BannerLine(error.message, actionsBelow: true) {
            switch error.action {
            case .retry:
                // The button keeps its place under the spinner, so the line doesn't change height.
                Button(SpotiglassL10n.string("browser.retry"), action: retry)
                    .opacity(isRetrying ? 0 : 1)
                    .disabled(isRetrying)
                    .overlay(alignment: .leading) {
                        if isRetrying { ProgressView().controlSize(.mini) }
                    }
            case .reauthenticate:
                Button(SpotiglassL10n.string("auth.reconnect.button")) { openSettings() }
            case .reconnect, .retryTransfer, nil:
                EmptyView()
            }
        }
    }
}
