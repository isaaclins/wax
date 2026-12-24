import XCTest

@testable import Spotiglass

@MainActor
final class PlaylistBrowserSidebarSelectionHandlingTests: XCTestCase {
    func testSelectionChangeActionRoutesPinnedItem() {
        let item = PinnedItem.playlist(PlaylistBrowsingTestFixtures.playlist(id: "p1", name: "One"))
        let action = PlaylistBrowserSidebarSelectionHandling.selectionChangeAction(
            oldValue: .home,
            newValue: .pinnedItem(item.id),
            pinnedItems: [item],
            sidebar: .on(.pinnedItem(item.id))
        )
        guard case .activatePinned(let activated) = action else {
            return XCTFail("expected activatePinned, got \(action)")
        }
        XCTAssertEqual(activated.id, item.id)
    }

    func testSelectionChangeActionSelectsSidebarForPlaylist() {
        let action = PlaylistBrowserSidebarSelectionHandling.selectionChangeAction(
            oldValue: .home,
            newValue: .playlist("p1"),
            pinnedItems: [],
            sidebar: .on(.playlist("p1"))
        )
        XCTAssertEqual(action, .selectSidebar(.playlist("p1")))
    }

    func testSelectionChangeActionNoOpWhenUnchanged() {
        XCTAssertEqual(
            PlaylistBrowserSidebarSelectionHandling.selectionChangeAction(
                oldValue: .home,
                newValue: .home,
                pinnedItems: [],
                sidebar: .on(.home)
            ),
            .none
        )
    }

    // MARK: Clicking the highlighted row (#1056)

    func testClickOnHighlightedRowGoesBackToItsPageFromAnyDrillIn() {
        let album = BrowserNavigationTarget.album(id: "a1", title: "A", subtitle: "B", artworkURL: nil)
        for row: SidebarSelection in [.home, .search, .likedSongs, .playlist("p1")] {
            XCTAssertEqual(
                PlaylistBrowserSidebarSelectionHandling.clickAction(
                    clicked: row, currentSelection: row, currentTarget: album, pinnedItems: []),
                .selectSidebar(row), "\(row) from an album")
            XCTAssertEqual(
                PlaylistBrowserSidebarSelectionHandling.clickAction(
                    clicked: row, currentSelection: row, currentTarget: .artist("x"), pinnedItems: []),
                .selectSidebar(row), "\(row) from an artist")
            XCTAssertEqual(
                PlaylistBrowserSidebarSelectionHandling.clickAction(
                    clicked: row, currentSelection: row, currentTarget: .sidebar(row), pinnedItems: []),
                .none, "\(row) already showing")
        }
    }

    func testClickThatMovesTheHighlightIsLeftToTheSelectionChange() {
        XCTAssertEqual(
            PlaylistBrowserSidebarSelectionHandling.clickAction(
                clicked: .home, currentSelection: .playlist("p1"), currentTarget: .artist("x"), pinnedItems: []),
            .none)
    }

    func testClickOnHighlightedPinnedAlbumReopensItFromItsArtist() {
        let item = PinnedItem(
            id: PinnedItem.id(forKind: .album, spotifyID: "a1"), kind: .album, title: "Album", subtitle: "Artist",
            artworkURL: nil, spotifyURI: "spotify:album:a1", isStale: false)
        let pinned = SidebarSelection.pinnedItem(item.id)
        XCTAssertEqual(
            PlaylistBrowserSidebarSelectionHandling.clickAction(
                clicked: pinned, currentSelection: pinned, currentTarget: .artist("artist"), pinnedItems: [item]),
            .activatePinned(item))
        XCTAssertEqual(
            PlaylistBrowserSidebarSelectionHandling.clickAction(
                clicked: pinned, currentSelection: pinned,
                currentTarget: .album(id: "a1", title: "Album", subtitle: "Artist", artworkURL: nil),
                pinnedItems: [item]),
            .none)
    }

    func testClickOnHighlightedPinnedSongDoesNotPlayItAgain() {
        let item = PinnedItem(
            id: PinnedItem.id(forKind: .track, spotifyID: "t1"), kind: .track, title: "Song", subtitle: "Artist",
            artworkURL: nil, spotifyURI: "spotify:track:t1", isStale: false)
        let pinned = SidebarSelection.pinnedItem(item.id)
        XCTAssertEqual(
            PlaylistBrowserSidebarSelectionHandling.clickAction(
                clicked: pinned, currentSelection: pinned, currentTarget: .artist("x"), pinnedItems: [item]),
            .none)
    }

    func testActivatePinnedPlaylistSelectsSidebar() async {
        var selectedPlaylist: String?
        var selectedSummary: MusicPlaylistSummary?
        var markedStale: (String, Bool)?
        await PlaylistBrowserSidebarSelectionHandling.activatePinnedItem(
            PinnedItem.playlist(PlaylistBrowsingTestFixtures.playlist(id: "p1", name: "One")),
            previousSelection: .home,
            lastNonPinnedSelection: .home,
            callbacks: makeCallbacks(
                selectSidebarPlaylist: { summary in
                    selectedPlaylist = summary.id
                    selectedSummary = summary
                },
                markStale: { id, stale in markedStale = (id, stale) },
                detailState: .loaded(
                    .playlist(
                        PlaylistDetailViewModel(
                            playlist: PlaylistRowViewModel(
                                PlaylistBrowsingTestFixtures.playlist(id: "p1", name: "One")),
                            tracks: []
                        )))
            )
        )
        XCTAssertEqual(selectedPlaylist, "p1")
        XCTAssertEqual(selectedSummary?.name, "One")
        XCTAssertEqual(markedStale?.1, false)
    }

    func testActivatePinnedTrackPlaysAndRevertsSelection() async {
        var playedURI: String?
        var wentBack = 0
        let track = PlaylistBrowsingTestFixtures.fallbackTrack(id: "t1", name: "Track", artistId: "a1")
        await PlaylistBrowserSidebarSelectionHandling.activatePinnedItem(
            PinnedItem.track(track),
            previousSelection: .playlist("prev"),
            lastNonPinnedSelection: .home,
            callbacks: makeCallbacks(
                setSidebarSelection: { XCTFail("selected \(String(describing: $0))") },
                goBackToPageRow: { wentBack += 1 },
                playURI: { playedURI = $0 }
            )
        )
        XCTAssertEqual(playedURI, track.uri)
        XCTAssertEqual(wentBack, 1)
    }

    func testActivateStalePinnedRevertsSelection() async {
        var item = PinnedItem.playlist(PlaylistBrowsingTestFixtures.playlist(id: "p1", name: "One"))
        item.isStale = true
        var wentBack = 0
        await PlaylistBrowserSidebarSelectionHandling.activatePinnedItem(
            item,
            previousSelection: .home,
            lastNonPinnedSelection: .home,
            callbacks: makeCallbacks(goBackToPageRow: { wentBack += 1 })
        )
        XCTAssertEqual(wentBack, 1)
    }

    /// #1056: a repeat click on a highlighted pinned album passes no previous selection, so an
    /// album found gone moves the highlight to the last regular row, not back onto the dead pin.
    func testRepeatClickOnPinnedAlbumFoundGoneFallsBackToLastRegularRow() async {
        let item = PinnedItem(
            id: PinnedItem.id(forKind: .album, spotifyID: "a1"), kind: .album, title: "Album", subtitle: "Artist",
            artworkURL: nil, spotifyURI: "spotify:album:a1", isStale: false)
        var selections: [SidebarSelection?] = []
        var markedStale: (String, Bool)?
        await PlaylistBrowserSidebarSelectionHandling.activatePinnedItem(
            item,
            previousSelection: nil,
            lastNonPinnedSelection: .home,
            callbacks: makeCallbacks(
                setSidebarSelection: { selections.append($0) },
                markStale: { id, stale in markedStale = (id, stale) },
                detailState: .error(
                    DisplayError.reported(
                        PlaylistBrowserViewModel.displayError(for: SpotifyAPIError.notFound(message: nil))))
            )
        )
        XCTAssertEqual(markedStale?.0, item.id)
        XCTAssertEqual(markedStale?.1, true)
        XCTAssertEqual(selections, [.home])
    }

    private static let album = PinnedItem(
        id: PinnedItem.id(forKind: .album, spotifyID: "a1"), kind: .album, title: "Album", subtitle: "Artist",
        artworkURL: nil, spotifyURI: "spotify:album:a1", isStale: false)
    private static let playlist = PinnedItem.playlist(PlaylistBrowsingTestFixtures.playlist(id: "p1", name: "One"))
    private static let song = PinnedItem.track(
        PlaylistBrowsingTestFixtures.fallbackTrack(id: "t1", name: "Track", artistId: "a1"))

    /// A pin that ends its load after the user went elsewhere changes neither the row nor
    /// whether it counts as gone: the page on screen, here one not found, isn't its own (#1360).
    func testAPinTheUserMovedOnFromChangesNothing() async {
        let artist = PinnedItem.artist(
            MusicArtist(id: "artist", name: "Artist", imageURL: nil, uri: "spotify:artist:artist"))
        for pin in [Self.album, Self.playlist, Self.song, artist] {
            var callbacks = makeCallbacks(
                setSidebarSelection: { XCTFail("\(pin.kind) selected \(String(describing: $0))") },
                goBackToPageRow: { XCTFail("\(pin.kind) went back to the row before") },
                markStale: { _, stale in XCTFail("\(pin.kind) marked stale: \(stale)") },
                detailState: .error(
                    DisplayError.reported(
                        PlaylistBrowserViewModel.displayError(for: SpotifyAPIError.notFound(message: nil)))))
            callbacks.hasMovedOn = { true }
            await PlaylistBrowserSidebarSelectionHandling.activatePinnedItem(
                pin, previousSelection: .home, lastNonPinnedSelection: .home, callbacks: callbacks)
        }
    }

    /// Another album opened from the page or the palette leaves the sidebar on the pin's row.
    func testAnAlbumOpenedOverAPinsPageMovesOnFromIt() async throws {
        for pin in [Self.album, Self.playlist] {
            let browser = PlaylistBrowserViewModel(
                api: MockBrowsingAPI(playlistResults: [.success([])], trackResults: [:]), cache: MockBrowsingCache())
            browser.sidebarSelection = .pinnedItem(pin.id)
            if pin.kind == .album {
                await browser.selectAlbum(id: "a1", displayTitle: "Album", displaySubtitle: "Artist", artworkURL: nil)
            } else {
                await browser.selectPlaylist(
                    summary: try XCTUnwrap(pin.playlistSummary), openedFrom: .pinnedItem(pin.id))
            }
            XCTAssertFalse(PlaylistBrowserSidebarSelectionHandling.hasMovedOn(from: pin, in: browser), "\(pin.kind)")

            let row = browser.sidebarSelection
            await browser.selectAlbum(id: "other", displayTitle: "Other", displaySubtitle: "Artist", artworkURL: nil)
            XCTAssertEqual(browser.sidebarSelection, row)
            XCTAssertTrue(PlaylistBrowserSidebarSelectionHandling.hasMovedOn(from: pin, in: browser), "\(pin.kind)")
        }
    }

    func testARowPickedWhileAPinnedSongStartsMovesOnFromIt() {
        let browser = PlaylistBrowserViewModel(
            api: MockBrowsingAPI(playlistResults: [], trackResults: [:]), cache: MockBrowsingCache())
        browser.sidebarSelection = .pinnedItem(Self.song.id)
        XCTAssertFalse(PlaylistBrowserSidebarSelectionHandling.hasMovedOn(from: Self.song, in: browser))
        browser.navigation.sidebar.listSelection = .search
        XCTAssertTrue(PlaylistBrowserSidebarSelectionHandling.hasMovedOn(from: Self.song, in: browser))
    }

    private func makeCallbacks(
        setSidebarSelection: @escaping (SidebarSelection?) -> Void = { _ in },
        goBackToPageRow: @escaping () -> Void = {},
        selectSidebarPlaylist: @escaping (MusicPlaylistSummary) async -> Void = { _ in },
        selectArtist: @escaping (String, BrowserNavigationOrigin, String?) async -> Void = { _, _, _ in },
        selectAlbum: @escaping (String, String, String, URL?, BrowserNavigationOrigin) async -> Void = {
            _, _, _, _, _ in
        },
        playURI: @escaping (String) async -> Void = { _ in },
        markStale: @escaping (String, Bool) -> Void = { _, _ in },
        detailState: BrowsingLoadState<BrowsingDetailContent> = .loading
    ) -> PlaylistBrowserSidebarSelectionHandling.ActivationCallbacks {
        .init(
            setSidebarSelection: setSidebarSelection,
            goBackToPageRow: goBackToPageRow,
            selectSidebarPlaylist: selectSidebarPlaylist,
            selectArtist: selectArtist,
            selectAlbum: selectAlbum,
            playURI: playURI,
            markStale: markStale,
            detailState: { detailState }
        )
    }
}

extension BrowserSidebarState {
    /// The sidebar with `row` selected.
    static func on(_ row: SidebarSelection) -> BrowserSidebarState {
        let sidebar = BrowserSidebarState()
        sidebar.selection = row
        return sidebar
    }
}
