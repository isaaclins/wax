import XCTest

@testable import Spotiglass

/// Sorting a playlist page by its columns (#1052). Before it, a playlist always listed its songs in
/// the saved order: no title, artist, album or length order, no way round, and nothing to go back.
@MainActor
final class PlaylistTrackSortTests: XCTestCase {
    /// A playlist as Spotify and Apple Music send one: mixed case, accents, a number in a title, a
    /// song without an album, an episode and a local file.
    private let playlist: [TrackRowViewModel] = TrackRowViewModel.numberedPlaylistRows([
        song("s1", "beautiful Day", artist: "U2", album: "All That You Can't Leave Behind", ms: 246_000),
        song("s2", "Track 10", artist: "Zed", album: "Numbers", ms: 120_000),
        song("s3", "Ánimo", artist: "álvaro Soler", album: nil, ms: 200_000),
        song("s4", "Track 2", artist: "Zed", album: "Numbers", ms: 300_000),
        song("s5", "Another One", artist: "Queen", album: "The Game", ms: 215_000),
        MusicPlaylistTrackItem(
            id: "local",
            content: .localTrack(
                MusicLocalTrack(
                    name: "Zebra", artists: ["Band"], durationMilliseconds: 0, uri: "spotify:local:Band::Zebra:0"))),
    ])

    private func ids(_ sort: PlaylistTrackSort) -> [String] {
        sort.apply(to: playlist).map(\.id)
    }

    func testSortsByEachColumnTheWayTheMusicAppDoes() {
        // Case and accents don't count, "Track 2" before "Track 10".
        XCTAssertEqual(ids(.init(key: .title)), ["s3", "s5", "s1", "s4", "s2", "local"])
        // Same artist: playlist order. Accents don't push "álvaro" past "Zed".
        XCTAssertEqual(ids(.init(key: .artist)), ["s3", "local", "s5", "s1", "s2", "s4"])
        // A song without an album goes last, the local file too.
        XCTAssertEqual(ids(.init(key: .album)), ["s1", "s2", "s4", "s5", "s3", "local"])
        // A row with no length goes last.
        XCTAssertEqual(ids(.init(key: .duration)), ["s2", "s3", "s5", "s1", "s4", "local"])
    }

    func testDescendingReversesTheOrderButKeepsMissingValuesLastAndTiesInPlaylistOrder() {
        XCTAssertEqual(ids(.init(key: .title, ascending: false)), ["local", "s2", "s4", "s1", "s5", "s3"])
        XCTAssertEqual(ids(.init(key: .album, ascending: false)), ["s5", "s2", "s4", "s1", "s3", "local"])
        XCTAssertEqual(ids(.init(key: .duration, ascending: false)), ["s4", "s1", "s5", "s3", "s2", "local"])
    }

    func testRowsKeepTheirPlaylistNumberWhenSorted() {
        let sorted = PlaylistTrackSort(key: .title).apply(to: playlist)
        XCTAssertEqual(sorted.map(\.listPosition), [3, 5, 1, 4, 2, 6])
    }

    func testPickingPlaylistOrderGivesTheSavedOrderBack() {
        let viewModel = PlaylistBrowserViewModel(
            api: MockBrowsingAPI(playlistResults: [], trackResults: [:]), cache: MockBrowsingCache())
        let detail = PlaylistDetailViewModel(
            playlist: PlaylistRowViewModel(PlaylistBrowsingTestFixtures.playlist(id: "pl", name: "Mix")),
            tracks: playlist)

        viewModel.setTrackSort(.init(key: .duration, ascending: false), forPlaylist: "pl")
        XCTAssertEqual(viewModel.shownOrder(of: detail).tracks.map(\.id), ["s4", "s1", "s5", "s3", "s2", "local"])
        // Another playlist isn't sorted by it.
        XCTAssertTrue(viewModel.trackSort(forPlaylist: "other").isPlaylistOrder)

        viewModel.setTrackSort(.playlistOrder, forPlaylist: "pl")
        XCTAssertEqual(viewModel.shownOrder(of: detail), detail)
        XCTAssertTrue(viewModel.trackSorts.byPlaylist.isEmpty)
    }

    func testPlayFollowsTheOrderOnScreen() {
        let viewModel = PlaylistBrowserViewModel(
            api: MockBrowsingAPI(playlistResults: [], trackResults: [:]), cache: MockBrowsingCache())
        let detail = PlaylistDetailViewModel(
            playlist: PlaylistRowViewModel(PlaylistBrowsingTestFixtures.playlist(id: "pl", name: "Mix")),
            tracks: playlist)
        viewModel.setTrackSort(.init(key: .title), forPlaylist: "pl")

        let shown = viewModel.shownOrder(of: detail)
        XCTAssertEqual(
            DetailHeaderPlayback.target(for: shown, inShownOrder: true, service: .spotify),
            .tracks(
                uris: [
                    "spotify:track:s3", "spotify:track:s5", "spotify:track:s1", "spotify:track:s4", "spotify:track:s2",
                ],
                playlistID: "pl"))
        // In the saved order Play still starts the playlist itself.
        XCTAssertEqual(
            DetailHeaderPlayback.target(for: detail, service: .spotify),
            .context(uri: "spotify:playlist:pl", playlistID: "pl"))
        // Sorted, but with nothing to play by itself (a local file only): the playlist, not nothing.
        let localOnly = PlaylistDetailViewModel(playlist: detail.playlist, tracks: playlist.filter { $0.id == "local" })
        XCTAssertEqual(
            DetailHeaderPlayback.target(for: localOnly, inShownOrder: true, service: .spotify),
            .context(uri: "spotify:playlist:pl", playlistID: "pl"))
    }

    /// The menu bar's Add to Queue and Pin act on a selection one song after another: on a sorted
    /// page in the order on screen, as the row's own menu does. Before, they went in the playlist's
    /// saved order.
    func testTheMenuBarTakesASelectionInTheOrderOnScreen() {
        let viewModel = PlaylistBrowserViewModel(
            api: MockBrowsingAPI(playlistResults: [], trackResults: [:]), cache: MockBrowsingCache())
        viewModel.detailState = .loaded(
            .playlist(
                PlaylistDetailViewModel(
                    playlist: PlaylistRowViewModel(PlaylistBrowsingTestFixtures.playlist(id: "pl", name: "Mix")),
                    tracks: playlist)))
        viewModel.selectedDetailTrackIDs = ["s1", "s2", "s3"]
        XCTAssertEqual(viewModel.selectedTrackRowsInShownOrder.map(\.id), ["s1", "s2", "s3"])

        viewModel.setTrackSort(.init(key: .duration), forPlaylist: "pl")
        XCTAssertEqual(viewModel.selectedTrackRowsInShownOrder.map(\.id), ["s2", "s3", "s1"])
        viewModel.setTrackSort(.init(key: .title, ascending: false), forPlaylist: "pl")
        XCTAssertEqual(viewModel.selectedTrackRowsInShownOrder.map(\.id), ["s2", "s1", "s3"])
    }

    /// A new pick shows a new list, and a list of 1,000 songs took 70 ms to build: the frame of the
    /// pick lists the first screen of songs in the new order, and the rest come right after that
    /// frame. Opening another playlist, or new rows in the same sort, list every song at once.
    func testANewPickListsTheFirstSongsInItsFrameAndTheRestRightAfter() {
        let rows = TrackRowViewModel.numberedPlaylistRows(
            (0..<250).map { song("x\($0)", "Song \($0)", artist: "A", album: "B", ms: 1_000 + $0) })
        let cache = PlaylistTrackSortCache()
        var listedInFull = 0
        let restListed = expectation(description: "the rest of the songs after the frame")
        func list(_ sort: PlaylistTrackSort, in playlistID: String = "pl", _ tracks: [TrackRowViewModel]? = nil) -> Int
        {
            cache.rows(
                tracks ?? rows, sortedBy: sort, inPlaylist: playlistID,
                listInFull: {
                    listedInFull += 1
                    restListed.fulfill()
                }
            ).count
        }

        XCTAssertEqual(list(.playlistOrder), 250, "the page opens with every song")
        let byLength = PlaylistTrackSort(key: .duration, ascending: false)
        XCTAssertEqual(list(byLength), PlaylistTrackSortCache.firstSongCount)
        // The page's body runs again in the same frame: still the first songs, one call to come.
        XCTAssertEqual(list(byLength), PlaylistTrackSortCache.firstSongCount)
        XCTAssertEqual(cache.rows(rows, sortedBy: byLength).first?.id, "x249")

        // After the frame: the run loop has to turn once, which waiting does.
        wait(for: [restListed], timeout: 5)
        XCTAssertEqual(listedInFull, 1)
        XCTAssertEqual(list(byLength), 250)

        XCTAssertEqual(list(byLength, Array(rows.prefix(200))), 200, "new rows in the same sort")
        XCTAssertEqual(list(byLength, in: "other"), 250, "another playlist")
        XCTAssertEqual(listedInFull, 1)
    }

    func testTheCacheSortsAgainOnlyWhenTheRowsOrTheSortChange() {
        let cache = PlaylistTrackSortCache()
        let byTitle = PlaylistTrackSort(key: .title)
        XCTAssertEqual(cache.rows(playlist, sortedBy: .playlistOrder), playlist)
        XCTAssertEqual(cache.rows(playlist, sortedBy: byTitle).map(\.id), ids(byTitle))
        let fewer = Array(playlist.prefix(2))
        XCTAssertEqual(cache.rows(fewer, sortedBy: byTitle).map(\.id), ["s1", "s2"])
        XCTAssertEqual(cache.rows(fewer, sortedBy: .init(key: .title, ascending: false)).map(\.id), ["s2", "s1"])
    }

    /// A plain title's key is worked out on its bytes, part of what made a 1,000-song pick sort in
    /// 1-4 ms instead of 10 (#1077): it has to be the key the folding gives, or the order would
    /// change with it.
    func testPlainTitlesGetTheKeysTheFoldingGives() {
        let titles = [
            "Track 2", "TRACK 007", "track 10", "A1b22c333", "0", "000", "Song 12345678901234567",
            "Don't Stop Me Now", "  spaced  ", "!?#$%&()*+,-./:;<=>@[]^_`{|}~", "Zebra-10x", "",
        ]
        for title in titles {
            XCTAssertEqual(PlaylistTrackSort.sortKey(title), PlaylistTrackSort.foldedSortKey(title), title)
        }
        XCTAssertEqual(PlaylistTrackSort.sortKey("Ánimo 2"), "animo 000000000002")
    }

    /// The cache keeps each column's keys for the rows it has, and works them out again when the
    /// rows change: a renamed song moves to its new place.
    func testTheCacheWorksTheKeysOutAgainForNewRows() {
        let cache = PlaylistTrackSortCache()
        let byTitle = PlaylistTrackSort(key: .title)
        let before = TrackRowViewModel.numberedPlaylistRows([
            song("s1", "Aaa", artist: "U2", album: nil, ms: 1),
            song("s2", "Bbb", artist: "Zed", album: nil, ms: 1),
        ])
        XCTAssertEqual(cache.rows(before, sortedBy: byTitle).map(\.id), ["s1", "s2"])
        XCTAssertEqual(cache.rows(before, sortedBy: .init(key: .title, ascending: false)).map(\.id), ["s2", "s1"])

        // The same songs, the first one renamed: its old key would keep it first.
        let renamed = TrackRowViewModel.numberedPlaylistRows([
            song("s1", "Zzz", artist: "U2", album: nil, ms: 1),
            song("s2", "Bbb", artist: "Zed", album: nil, ms: 1),
        ])
        XCTAssertEqual(cache.rows(renamed, sortedBy: byTitle).map(\.id), ["s2", "s1"])
    }
}

private func song(_ id: String, _ name: String, artist: String, album: String?, ms: Int) -> MusicPlaylistTrackItem {
    MusicPlaylistTrackItem(
        id: id,
        content: .track(
            MusicTrack(
                id: id,
                name: name,
                artists: [artist],
                artistRefs: [MusicArtistRef(id: "a-\(artist)", name: artist)],
                albumArtworkURL: nil,
                albumName: album,
                durationMilliseconds: ms,
                isExplicit: false,
                isPlayable: true,
                linkedFromID: nil,
                uri: "spotify:track:\(id)"
            )))
}
