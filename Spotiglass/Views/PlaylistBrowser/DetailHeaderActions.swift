import SwiftUI

/// The collection a detail header starts when its playback action is pressed.
/// Most detail surfaces have a Spotify context URI; Liked Songs is a local
/// collection, so it starts the loaded playable URI list instead.
enum DetailHeaderPlaybackTarget: Equatable {
    /// `playlistID` is the sidebar row that shows the playing badge, like a double-clicked row
    /// of the same list (#396); `nil` for an artist.
    case context(uri: String, playlistID: String? = nil)
    case tracks(uris: [String], playlistID: String?)

    var isPlayable: Bool {
        switch self {
        case .context(let uri, _):
            !uri.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .tracks(let uris, _):
            !uris.isEmpty
        }
    }
}

/// Keeps the playback semantics of the shared detail-header controls in one
/// place. Shuffle is an action, not a toggle here: it turns shuffle on when
/// needed and then starts the requested collection.
@MainActor
enum DetailHeaderPlayback {
    /// `inShownOrder` plays the rows as listed instead of the playlist itself: a page sorted by a
    /// column plays in that order (#1052), which the service's playlist doesn't know. A page whose
    /// rows have nothing to play by themselves (local files only) starts the playlist as before.
    static func target(
        for detail: PlaylistDetailViewModel,
        inShownOrder: Bool = false,
        service: MusicService = MusicServiceSelection.current
    ) -> DetailHeaderPlaybackTarget {
        let playlist = detail.playlist
        let playsRows = inShownOrder && detail.tracks.contains { $0.playableURI != nil }
        if playsRows || playlist.id == SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID {
            return .tracks(
                uris: detail.tracks.compactMap(\.playableURI),
                playlistID: playlist.id
            )
        }
        let kind = playlist.isAlbumDetail ? "album" : "playlist"
        // The context URI names the service that owns the id: an Apple Music album id is
        // meaningless to Spotify and the other way round.
        let scheme = service == .appleMusic ? AppleMusicItemMapping.uriScheme : "spotify"
        return .context(uri: "\(scheme):\(kind):\(playlist.id)", playlistID: playlist.id)
    }

    static func target(for detail: ArtistDetailViewModel) -> DetailHeaderPlaybackTarget {
        .context(uri: detail.artist.uri)
    }

    /// `rows`: the rows `target` plays, in that order, when they are loaded: a song they hold
    /// twice is then marked only where it plays (#1454).
    static func play(
        target: DetailHeaderPlaybackTarget,
        rows: [TrackRowViewModel]? = nil,
        using playbackViewModel: PlaybackSessionViewModel
    ) async {
        switch target {
        case .context(let uri, let playlistID):
            await playbackViewModel.play(contextURI: uri, playlistID: playlistID, rows: rows)
        case .tracks(let uris, let playlistID):
            guard let firstURI = uris.first else { return }
            await playbackViewModel.playFromPlaylist(
                clickedURI: firstURI,
                playableURIs: uris,
                rowIDs: rows?.compactMap { $0.playableURI == nil ? nil : $0.id },
                playlistID: playlistID
            )
        }
    }

    static func shuffleAndPlay(
        target: DetailHeaderPlaybackTarget,
        using playbackViewModel: PlaybackSessionViewModel
    ) async {
        // Another service on screen: don't flip shuffle on an account whose play would be refused.
        guard !playbackViewModel.refusesNewPlayback else { return }
        if !playbackViewModel.shuffleEnabled {
            await playbackViewModel.toggleShuffle()
        }
        await play(target: target, using: playbackViewModel)
    }
}

/// Shared Play / Shuffle actions shown beside detail metadata.
struct DetailHeaderActions: View {
    let play: () async -> Void
    let shuffle: () async -> Void
    let hasPlaybackDevice: Bool
    let isAvailable: Bool

    init(
        play: @escaping () async -> Void,
        shuffle: @escaping () async -> Void,
        hasPlaybackDevice: Bool,
        isAvailable: Bool = true
    ) {
        self.play = play
        self.shuffle = shuffle
        self.hasPlaybackDevice = hasPlaybackDevice
        self.isAvailable = isAvailable
    }

    var body: some View {
        HStack(spacing: SpotiglassDesign.spacingS) {
            Button {
                Task { @MainActor in await play() }
            } label: {
                Label(SpotiglassL10n.string("playback.play"), systemImage: "play.fill")
            }
            .buttonStyle(.spotiglassGlass)
            .disabled(!isEnabled)

            Button {
                Task { @MainActor in await shuffle() }
            } label: {
                Label(SpotiglassL10n.string("menu.playback.shuffle"), systemImage: "shuffle")
            }
            .buttonStyle(.spotiglassGlass)
            .disabled(!isEnabled)
        }
        .accessibilityElement(children: .contain)
    }

    private var isEnabled: Bool {
        hasPlaybackDevice && isAvailable
    }
}

/// An album page's Add / In Library button beside Play and Shuffle (#1069), like the Music app's
/// "+ Add" and Spotify's save button. It reads and changes the same state as the header's
/// right-click menu, so each follows the other. Pressing it when saved removes the album.
struct AlbumLibraryHeaderButton: View {
    let state: TrackSelectionLikedState
    /// The album's saved state couldn't be found out (#1115): the button stays off and says so.
    var checkFailed = false
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Label(
                SpotiglassL10n.string(isSaved ? "browser.album.inLibrary" : "browser.album.add"),
                systemImage: isSaved ? "checkmark" : "plus"
            )
        }
        .buttonStyle(.spotiglassGlass)
        .disabled(state == .unavailable)
        .help(checkFailed ? SpotiglassL10n.string("browser.album.libraryCheckFailed") : actionTitle)
        .accessibilityLabel(actionTitle)
    }

    private var isSaved: Bool { state == .remove }

    private var actionTitle: String {
        SpotiglassL10n.string(isSaved ? "browser.album.removeFromLibrary" : "browser.album.addToLibrary")
    }
}
