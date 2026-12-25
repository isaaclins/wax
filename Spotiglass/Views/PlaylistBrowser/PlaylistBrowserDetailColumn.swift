import SwiftUI

/// The page and, while the queue is open, the queue panel beside it.
///
/// It observes the queue flag itself, so opening or closing the queue re-runs this body and not
/// the browser's (#673). Both columns are built once, when the browser builds this view, and kept
/// as values: a re-run here hands SwiftUI the same page it had, so the page, its rows and the
/// queue panel's inputs compare equal and only the layout changes.
///
/// The queue panel stays built while it is closed, past the window's right edge: building its list
/// was half of the opening frame (#673). It only slides. Nothing about how it is drawn or clicked may
/// follow the flag: with its opacity or `allowsHitTesting` switched, SwiftUI took the list out of the
/// window and put it back in, about 10 ms of each opening and closing.
struct PlaylistBrowserDetailWithQueueSplit<Main: View, Queue: View>: View {
    @Binding var unifiedRefreshFocus: UnifiedRefreshFocus
    @ObservedObject var queuePanel: StoredFlag
    private let buildsQueueAhead: Bool
    private let mainColumn: Main
    private let queueColumn: Queue

    /// Set a moment after the window shows, or when the queue first opens, if sooner.
    @State private var isQueueBuilt = false
    /// Whether Tab and VoiceOver reach the panel. Switching that runs every control in it again, so it
    /// happens outside the frames that open and close it, as Edit Look… does (#1289).
    @State private var isQueueReachable: Bool

    /// - Parameter buildsQueueAhead: Whether the closed queue is built before it first opens.
    init(
        unifiedRefreshFocus: Binding<UnifiedRefreshFocus>,
        queuePanel: StoredFlag,
        buildsQueueAhead: Bool = false,
        @ViewBuilder mainColumn: () -> Main,
        @ViewBuilder queueColumn: () -> Queue
    ) {
        _unifiedRefreshFocus = unifiedRefreshFocus
        _queuePanel = ObservedObject(wrappedValue: queuePanel)
        _isQueueReachable = State(initialValue: queuePanel.isOn)
        self.buildsQueueAhead = buildsQueueAhead
        self.mainColumn = mainColumn()
        self.queueColumn = queueColumn()
    }

    private var isQueueVisible: Bool { queuePanel.isOn }

    /// After the lyrics, which are built a second after the window shows (``LyricsOverlayLayer``).
    private static var buildDelay: Duration { .seconds(2) }
    /// Longer than the panel takes to slide out.
    private static var slideOut: Duration { .seconds(0.5) }

    var body: some View {
        HStack(spacing: 0) {
            mainColumn
                .frame(minWidth: SpotiglassDesign.detailColumnMinWidth)
                .layoutPriority(1)
                .onHover { hovering in
                    if hovering { unifiedRefreshFocus = .mainContent }
                }
            if isQueueBuilt || isQueueVisible {
                queueColumn
                    .frame(width: SpotiglassDesign.queuePanelMinWidth)
                    .disabled(!isQueueReachable)
                    .accessibilityHidden(!isQueueReachable)
                    .onHover { hovering in
                        if hovering { unifiedRefreshFocus = .queuePanel }
                    }
                    // Closed, it takes no room and stands past the window's edge.
                    .frame(width: isQueueVisible ? SpotiglassDesign.queuePanelMinWidth : 0, alignment: .leading)
                    // The opening that builds it, before it was built ahead.
                    .transition(.offset(x: SpotiglassDesign.queuePanelMinWidth))
                    .onAppear { isQueueBuilt = true }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.spring(response: 0.38, dampingFraction: 0.84), value: isQueueVisible)
        .onReceive(queuePanel.didChange) { open in
            if open { MainRunLoop.afterThisFrame { if queuePanel.isOn { isQueueReachable = true } } }
        }
        // Started again by each opening and closing, so a close waits for its own slide and not for
        // the rest of an earlier one's, which hid the list halfway out.
        .task(id: isQueueVisible) {
            guard !isQueueVisible, isQueueReachable else { return }
            // try?: it only throws when cancelled, because the queue opened again.
            try? await Task.sleep(for: Self.slideOut)
            if !Task.isCancelled { isQueueReachable = false }
        }
        .task {
            guard buildsQueueAhead else { return }
            // try?: it only throws when cancelled, because the browser left the window.
            try? await Task.sleep(for: Self.buildDelay)
            if !Task.isCancelled { isQueueBuilt = true }
        }
    }
}

struct QueuePanelColumn: View {
    /// None observed here: the panel follows the queue and the player itself, and the rows' menu
    /// follows the browser while it's open. This column stays built while closed (#673).
    let browserViewModel: PlaylistBrowserViewModel
    let queueViewModel: QueueViewModel
    let playbackViewModel: PlaybackSessionViewModel
    let openFlag: StoredFlag
    let openArtist: (ArtistTapTarget) -> Void
    let onRequestCreatePlaylist: (([TrackRowViewModel]) -> Void)?
    let onRequestLibraryContinuation: ((TrackRowViewModel) -> Void)?

    init(
        browserViewModel: PlaylistBrowserViewModel,
        queueViewModel: QueueViewModel,
        playbackViewModel: PlaybackSessionViewModel,
        openFlag: StoredFlag,
        openArtist: @escaping (ArtistTapTarget) -> Void,
        onRequestCreatePlaylist: (([TrackRowViewModel]) -> Void)? = nil,
        onRequestLibraryContinuation: ((TrackRowViewModel) -> Void)? = nil
    ) {
        self.browserViewModel = browserViewModel
        self.queueViewModel = queueViewModel
        self.playbackViewModel = playbackViewModel
        self.openFlag = openFlag
        self.openArtist = openArtist
        self.onRequestCreatePlaylist = onRequestCreatePlaylist
        self.onRequestLibraryContinuation = onRequestLibraryContinuation
    }

    var body: some View {
        QueuePanelView(
            queueViewModel: queueViewModel,
            playbackViewModel: playbackViewModel,
            openFlag: openFlag,
            openArtist: openArtist,
            trackOpsMenuItems: { items in
                AnyView(
                    TrackOpsMenuItems(
                        targets: items.map { TrackRowViewModel(queueItem: $0) },
                        browserViewModel: browserViewModel,
                        sourcePlaylistID: nil,
                        onRequestCreatePlaylist: onRequestCreatePlaylist,
                        onRequestLibraryContinuation: onRequestLibraryContinuation,
                        // Remove from Queue is the queue panel's own item (#628); Add to Queue is
                        // meaningless for a row already in it.
                        copyableURI: items.first?.uri
                    ))
            },
            prepareMenus: { browserViewModel.prepareTrackMenus(for: $0, on: .queue) }
        )
    }
}

struct PlaylistBrowserMainDetailColumn: View {
    @ObservedObject var viewModel: PlaylistBrowserViewModel
    /// What the page shows, which `viewModel` doesn't announce (#1325).
    @ObservedObject private var drawn: BrowserDrawnPage
    /// Not observed: the actions use them, and each track row reads by itself whether it is the
    /// playing one. Observing them re-rendered the whole detail column, every visible row
    /// included, on each play/pause and each new track (#422).
    let playbackViewModel: PlaybackSessionViewModel
    let queueViewModel: QueueViewModel
    /// Shared creation prompt owned by the browser shell for non-playlist
    /// surfaces. Playlist detail retains its inline prompt for now.
    let onRequestCreatePlaylist: (([TrackRowViewModel]) -> Void)?
    /// Queue orchestration owned by the browser shell and shared by every track
    /// surface's context menu.
    let onRequestLibraryContinuation: ((TrackRowViewModel) -> Void)?

    let hasPlaybackDevice: Bool
    /// True while the Spotify sign-in is paused: Home waits calmly instead of showing failures (#846).
    let signInPaused: Bool

    init(
        viewModel: PlaylistBrowserViewModel,
        playbackViewModel: PlaybackSessionViewModel,
        queueViewModel: QueueViewModel,
        hasPlaybackDevice: Bool,
        signInPaused: Bool = false,
        onRequestCreatePlaylist: (([TrackRowViewModel]) -> Void)? = nil,
        onRequestLibraryContinuation: ((TrackRowViewModel) -> Void)? = nil
    ) {
        _viewModel = ObservedObject(wrappedValue: viewModel)
        _drawn = ObservedObject(wrappedValue: viewModel.page.drawn)
        self.playbackViewModel = playbackViewModel
        self.queueViewModel = queueViewModel
        self.onRequestCreatePlaylist = onRequestCreatePlaylist
        self.onRequestLibraryContinuation = onRequestLibraryContinuation
        self.hasPlaybackDevice = hasPlaybackDevice
        self.signInPaused = signInPaused
    }

    var body: some View {
        #if DEBUG
            let _ = ViewBodyTally.record("PlaylistBrowserMainDetailColumn")
        #endif
        VStack(spacing: 0) {
            // The stack keeps the page's identity to the page: on the stack itself it reached the
            // lyrics and the look editor laid over this column, and each load built them again.
            Group {
                switch drawn.page.state {
                case .loading:
                    // ``PageLoadingCover`` shows the loading sign.
                    Color.clear
                case .loaded(let content), .refreshing(let content), .staleCache(let content, _):
                    // The page stays built under the lyrics, hidden by the browser (`HiddenUnderLyrics`):
                    // swapping it out for an empty view built the page and every song row on screen
                    // again each time the lyrics closed (#674).
                    Group {
                        switch content {
                        case .home:
                            HomeView(
                                viewModel: viewModel,
                                playbackViewModel: playbackViewModel,
                                queueViewModel: queueViewModel,
                                hasPlaybackDevice: hasPlaybackDevice,
                                signInPaused: signInPaused,
                                onRequestCreatePlaylist: onRequestCreatePlaylist,
                                onRequestLibraryContinuation: onRequestLibraryContinuation
                            )
                        case .search:
                            CatalogSearchView(
                                viewModel: viewModel,
                                searchViewModel: viewModel.catalogSearch,
                                playbackViewModel: playbackViewModel,
                                queueViewModel: queueViewModel,
                                hasPlaybackDevice: hasPlaybackDevice,
                                onRequestCreatePlaylist: onRequestCreatePlaylist,
                                onRequestLibraryContinuation: onRequestLibraryContinuation
                            )
                        case .playlist(let detail):
                            playlistDetailView(detail)
                        case .artist(let detail):
                            artistDetailView(detail)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if case .staleCache(_, let error) = drawn.page.state {
                            ErrorBanner(
                                error: error, style: .floating,
                                retry: error?.canRetry == false
                                    ? nil
                                    : {
                                        Task { await viewModel.retryFailedDetail() }
                                    })
                        } else if case .refreshing = drawn.page.state {
                            ProgressView(SpotiglassL10n.string("browser.refreshingDetail"))
                                .controlSize(.small)
                                .padding(.horizontal, SpotiglassDesign.spacingM)
                                .spotiglassGlassCapsule()
                                .padding(SpotiglassDesign.spacingM)
                        }
                    }
                case .empty(let text):
                    let message = text.string
                    let emptyPlaylist = viewModel.playlistShownEmpty(text)
                    EmptyStateView(
                        title: SpotiglassL10n.string(
                            text == .syncLibraryOff ? "browser.syncLibraryOff.title" : "browser.noTracks.title"),
                        message: message
                    ) {
                        if let emptyPlaylist {
                            DetailHeaderDescription(
                                descriptions: viewModel.collectionDescriptions, id: emptyPlaylist.id, centered: true)
                        }
                    }
                    .task(id: emptyPlaylist?.id) {
                        guard let emptyPlaylist else { return }
                        await viewModel.loadDescription(for: emptyPlaylist)
                    }
                case .error(let error):
                    if let locked = error.lockedPlaylist {
                        FollowedPlaylistLockedView(
                            error: error, info: locked, playbackViewModel: playbackViewModel,
                            descriptions: viewModel.collectionDescriptions
                        )
                        .task(id: locked.playlistID) {
                            guard let playlist = playlistRow(id: locked.playlistID) else { return }
                            await viewModel.loadDescription(for: playlist)
                        }
                    } else {
                        // The page that failed is asked again from here (#465), when asking
                        // again can help: not for "Sign in again" or "Access denied".
                        ErrorPage(
                            error: error,
                            retry: error.canRetry
                                ? {
                                    Task { await viewModel.retryFailedDetail() }
                                } : nil)
                    }
                }
            }
            .id(drawn.page.visit)
        }
        .modifier(PageLoadingCover(page: viewModel.page))
        // Over every state, loading and errors included: a toast set while the page loads
        // used to wait for the rows and show up late (#608).
        .toast($viewModel.trackMutationToast)
    }

    private func playlistRow(id: String) -> PlaylistRowViewModel? {
        (viewModel.playlistsByID[id] ?? viewModel.knownPlaylistSummariesByID[id]).map(PlaylistRowViewModel.init)
    }

    private func playlistDetailView(_ detail: PlaylistDetailViewModel) -> some View {
        let headerPlaybackTarget = DetailHeaderPlayback.target(for: detail)
        return PlaylistDetailContent(
            detail: detail,
            currentUserID: viewModel.currentUserID,
            playURI: { uri in
                Task {
                    guard
                        let playing = await viewModel.detailForPlayback(
                            detail,
                            playbackCommands: { playbackViewModel.playbackCommandCount }
                        )
                    else { return }
                    // On through the songs in the order the page shows them (#1052).
                    await playbackViewModel.playFromPlaylist(
                        clickedURI: uri,
                        playableURIs: viewModel.shownOrder(of: playing).tracks.compactMap(\.playableURI),
                        playlistID: playing.playlist.id
                    )
                }
            },
            playback: TrackRowPlaybackSource(session: playbackViewModel),
            togglePlayPause: {
                playbackViewModel.requestTogglePlayPause()
            },
            hasPlaybackDevice: hasPlaybackDevice,
            addToQueue: { uri in
                await queueViewModel.addToQueue(uri: uri)
            },
            openArtist: { artist in
                Task { await viewModel.selectArtist(id: artist.id, origin: .extend, displayName: artist.name) }
            },
            onRequestLibraryContinuation: onRequestLibraryContinuation,
            playHeaderAction: {
                guard
                    let playing = await viewModel.detailForPlayback(
                        detail,
                        playbackCommands: { playbackViewModel.playbackCommandCount }
                    )
                else { return }
                // A sorted page plays in the order it shows (#1052). Shuffle doesn't need it.
                await DetailHeaderPlayback.play(
                    target: DetailHeaderPlayback.target(
                        for: viewModel.shownOrder(of: playing),
                        inShownOrder: !viewModel.trackSort(forPlaylist: playing.playlist.id).isPlaylistOrder
                    ),
                    using: playbackViewModel
                )
            },
            shuffleHeaderAction: {
                guard
                    let playing = await viewModel.detailForPlayback(
                        detail,
                        playbackCommands: { playbackViewModel.playbackCommandCount }
                    )
                else { return }
                await DetailHeaderPlayback.shuffleAndPlay(
                    target: DetailHeaderPlayback.target(for: playing),
                    using: playbackViewModel
                )
            },
            areHeaderActionsAvailable: headerPlaybackTarget.isPlayable,
            browserViewModel: viewModel
        )
    }

    private func artistDetailView(_ detail: ArtistDetailViewModel) -> some View {
        let headerPlaybackTarget = DetailHeaderPlayback.target(for: detail)
        return ArtistDetailContent(
            detail: detail,
            browserViewModel: viewModel,
            playTrack: { uri in
                // A song from "In your library" plays on through the saved songs (#658).
                let list = detail.tracks.contains { $0.playableURI == uri } ? detail.tracks : detail.libraryTracks
                let playableURIs = list.compactMap(\.playableURI)
                Task {
                    await playbackViewModel.playFromPlaylist(
                        clickedURI: uri,
                        playableURIs: playableURIs,
                        playlistID: nil
                    )
                }
            },
            openAlbum: { album in
                Task {
                    await viewModel.selectAlbum(
                        id: album.id,
                        displayTitle: album.title,
                        displaySubtitle: detail.artist.name,
                        artworkURL: album.artworkURL,
                        origin: .extend
                    )
                }
            },
            playAlbumContext: { albumURI in
                Task { await playbackViewModel.play(contextURI: albumURI) }
            },
            playback: TrackRowPlaybackSource(session: playbackViewModel),
            togglePlayPause: {
                playbackViewModel.requestTogglePlayPause()
            },
            hasPlaybackDevice: hasPlaybackDevice,
            addToQueue: { uri in
                await queueViewModel.addToQueue(uri: uri)
            },
            openArtist: { artist in
                Task { await viewModel.selectArtist(id: artist.id, origin: .extend, displayName: artist.name) }
            },
            loadMoreAlbums: {
                Task { await viewModel.loadMoreArtistAlbums() }
            },
            onRequestCreatePlaylist: onRequestCreatePlaylist,
            onRequestLibraryContinuation: onRequestLibraryContinuation,
            playHeaderAction: {
                await DetailHeaderPlayback.play(
                    target: headerPlaybackTarget,
                    using: playbackViewModel
                )
            },
            shuffleHeaderAction: {
                await DetailHeaderPlayback.shuffleAndPlay(
                    target: headerPlaybackTarget,
                    using: playbackViewModel
                )
            },
            areHeaderActionsAvailable: headerPlaybackTarget.isPlayable
        )
    }
}

/// The loading sign over the page's column. It observes the page itself, so it shows, and hides the
/// page being left, without that page or the column running again (#1325).
private struct PageLoadingCover: ViewModifier {
    @ObservedObject var page: BrowserPageState

    private var isLoading: Bool {
        if case .loading = page.detailState { return true }
        return false
    }

    func body(content: Content) -> some View {
        content
            .opacity(isLoading ? 0 : 1)
            .overlay {
                if isLoading {
                    ProgressView(SpotiglassL10n.string("browser.loadingDetail"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
    }
}

/// The toolbar's queue button. Its own view so that only its tooltip follows the queue flag,
/// not the browser that holds the toolbar (#673).
struct QueuePanelToolbarButton: View {
    @ObservedObject var queuePanel: StoredFlag

    var body: some View {
        Button {
            queuePanel.isOn.toggle()
        } label: {
            Label(SpotiglassL10n.string("browser.queue"), systemImage: "list.bullet.indent")
        }
        .help(
            queuePanel.isOn
                ? SpotiglassL10n.string("tooltip.toolbar.queue.hide")
                : SpotiglassL10n.string("tooltip.toolbar.queue.show")
        )
        .accessibilityHint(SpotiglassL10n.string("browser.queue.hint"))
    }
}
