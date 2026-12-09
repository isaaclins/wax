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
        XCTAssertTrue(viewModel.playlistTrackSorts.isEmpty)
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
    }

    /// A pick in the menu has to show its new order within 50 ms (#656): sorting a 2,000-song
    /// playlist is a small part of that.
    func testSortingTwoThousandSongsStaysWellInsideTheInteractionBudget() {
        let rows = TrackRowViewModel.numberedPlaylistRows(
            (0..<2_000).map { index in
                song(
                    "x\(index)", "Song \((index * 7919) % 2_000) Ü", artist: "Artist \(index % 97)",
                    album: index % 11 == 0 ? nil : "Album \(index % 151)", ms: 120_000 + (index * 31) % 240_000)
            })
        for key in PlaylistTrackSort.Key.allCases {
            // The best of three: other work on the Mac only ever makes a run slower.
            let elapsed = (0..<3).map { _ in
                let start = ContinuousClock.now
                let sorted = PlaylistTrackSort(key: key, ascending: false).apply(to: rows)
                XCTAssertEqual(sorted.count, rows.count)
                return ContinuousClock.now - start
            }.min()!
            XCTAssertLessThan(elapsed, .milliseconds(25), "sorting by \(key) took \(elapsed)")
            print("sort-timing \(key): \(elapsed)")
        }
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
