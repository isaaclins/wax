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
        var sidebar: SidebarSelection?
        let track = PlaylistBrowsingTestFixtures.fallbackTrack(id: "t1", name: "Track", artistId: "a1")
        await PlaylistBrowserSidebarSelectionHandling.activatePinnedItem(
            PinnedItem.track(track),
            previousSelection: .playlist("prev"),
            lastNonPinnedSelection: .home,
            callbacks: makeCallbacks(
                setSidebarSelection: { sidebar = $0 },
                playURI: { playedURI = $0 }
            )
        )
        XCTAssertEqual(playedURI, track.uri)
        XCTAssertEqual(sidebar, .playlist("prev"))
    }

    func testActivateStalePinnedRevertsSelection() async {
        var item = PinnedItem.playlist(PlaylistBrowsingTestFixtures.playlist(id: "p1", name: "One"))
        item.isStale = true
        var sidebar: SidebarSelection?
        await PlaylistBrowserSidebarSelectionHandling.activatePinnedItem(
            item,
            previousSelection: .pinnedItem(item.id),
            lastNonPinnedSelection: .home,
            callbacks: makeCallbacks(setSidebarSelection: { sidebar = $0 })
        )
        XCTAssertEqual(sidebar, .home)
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

    private func makeCallbacks(
        setSidebarSelection: @escaping (SidebarSelection?) -> Void = { _ in },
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
