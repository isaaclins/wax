import SwiftUI
import XCTest

@testable import Spotiglass

/// A playlist without a saved copy shows its first page after one request, while the other pages
/// are read: Spotify hands out 50 songs a request, so 5,000 songs kept the page empty for 100 of
/// them. Until the rest is in, nothing may take those rows for the whole playlist.
@MainActor
final class PlaylistFirstPageTests: XCTestCase {
    private let first = (0..<50).map { PlaylistBrowsingTestFixtures.track(id: "t\($0)") }
    private let all = (0..<796).map { PlaylistBrowsingTestFixtures.track(id: "t\($0)") }

    /// The playlist "big" open with its first page on screen and the rest of the read held.
    private struct OpenPlaylist {
        let viewModel: PlaylistBrowserViewModel
        let api: MockBrowsingAPI
        let cache: MockBrowsingCache
        let restHeld: AsyncSignal
        let opening: Task<Void, Never>
        let shown: PlaylistDetailViewModel

        func finishReading() async {
            restHeld.signal()
            await opening.value
        }
    }

    private func openPlaylist(
        reads: [Result<[MusicPlaylistTrackItem], Error>]? = nil, file: StaticString = #filePath, line: UInt = #line
    ) async throws -> OpenPlaylist {
        let playlist = MusicPlaylistSummary(
            id: "big", name: "Big", ownerID: "u", ownerName: "Me", imageURL: nil, trackCount: 796, snapshotID: "s")
        let other = PlaylistBrowsingTestFixtures.playlist(id: "other", name: "Other")
        let api = MockBrowsingAPI(
            playlistResults: [.success([playlist, other])],
            trackResults: [
                "big": reads ?? [.success(all)], "other": [.success([PlaylistBrowsingTestFixtures.track(id: "o")])],
            ],
            supportedLibraryEdits: [.removeFromPlaylist, .reorderPlaylistTracks])
        api.playlistFirstPages = ["big": first]
        let restHeld = AsyncSignal()
        api.playlistTracksHold = restHeld
        let cache = MockBrowsingCache()
        let viewModel = PlaylistBrowserViewModel(api: api, cache: cache)
        await viewModel.load()
        let opening = Task { await viewModel.selectPlaylist(id: "big") }
        await waitUntil("the first page on screen", changes: viewModel.page.$detailState, file: file, line: line) {
            !PlaylistBrowsingTestFixtures.playlistTracks(viewModel.detailState).isEmpty
        }
        let shown = try XCTUnwrap(viewModel.shownPlaylistDetail, file: file, line: line)
        return OpenPlaylist(
            viewModel: viewModel, api: api, cache: cache, restHeld: restHeld, opening: opening, shown: shown)
    }

    private func waitForPlay(after generation: Int, on viewModel: PlaylistBrowserViewModel) async {
        let deadline = ContinuousClock.now + .seconds(mustHappenTimeout)
        while viewModel.playbackRequestGeneration <= generation {
            guard ContinuousClock.now < deadline else { return XCTFail("the play never started") }
            await Task.yield()
        }
    }

    // MARK: - Showing

    func testTheFirstPageShowsWhileTheRestIsReadAndIsNeverCached() async throws {
        let open = try await openPlaylist()

        XCTAssertEqual(open.shown.tracks.map(\.id), first.map(\.id))
        guard case .refreshing = open.viewModel.detailState else {
            return XCTFail("the page says more is coming, got \(open.viewModel.detailState)")
        }
        XCTAssertNil(open.cache.savedTracks["big"], "a partial list is never saved")

        await open.finishReading()

        guard case .loaded = open.viewModel.detailState else {
            return XCTFail("Expected the whole playlist, got \(open.viewModel.detailState)")
        }
        XCTAssertEqual(open.viewModel.shownPlaylistDetail?.tracks.map(\.id), all.map(\.id))
        XCTAssertEqual(open.cache.savedTracks["big"]?.count, all.count)
        XCTAssertEqual(open.api.playlistTracksInvocationCountByID["big"], 1)
    }

    /// Leaving the playlist ends its read, and nothing of it lands on the next page.
    func testLeavingThePlaylistDropsTheRestOfTheRead() async throws {
        let open = try await openPlaylist()
        open.api.playlistTracksHold = nil

        await open.viewModel.selectPlaylist(id: "other")
        // The held read ends by its cancellation; the hold is never let go.
        await open.opening.value

        XCTAssertEqual(open.viewModel.shownPlaylistDetail?.tracks.map(\.id), ["o"])
        XCTAssertNil(open.cache.savedTracks["big"])
    }

    func testSigningOutDropsTheRestOfTheRead() async throws {
        let open = try await openPlaylist()

        open.viewModel.forgetAccount()
        await open.opening.value

        XCTAssertNil(open.viewModel.shownPlaylistDetail)
        XCTAssertNil(open.cache.savedTracks["big"])
        XCTAssertFalse(open.viewModel.showsOnlyFirstPage(of: "big"))
    }

    // MARK: - A read that fails midway

    /// As Liked Songs does: the songs already read stay, under a message with Retry.
    func testAReadThatFailsMidwayKeepsTheFirstPageAndSaysSo() async throws {
        let open = try await openPlaylist(reads: [.failure(URLError(.notConnectedToInternet)), .success(all)])

        await open.finishReading()

        guard case .staleCache(_, let error) = open.viewModel.detailState else {
            return XCTFail("Expected the first page and an error, got \(open.viewModel.detailState)")
        }
        XCTAssertEqual(error?.canRetry, true)
        XCTAssertEqual(open.viewModel.shownPlaylistDetail?.tracks.count, 50)
        XCTAssertNil(open.cache.savedTracks["big"])
        XCTAssertTrue(open.viewModel.holdsEdits(of: "big"), "the rows are still only the start of the playlist")
        let played = await open.viewModel.detailForPlayback(open.shown)
        XCTAssertEqual(played?.tracks.count, 50, "what is there still plays")

        await open.viewModel.retryFailedDetail()

        XCTAssertEqual(open.viewModel.shownPlaylistDetail?.tracks.count, all.count)
        XCTAssertFalse(open.viewModel.holdsEdits(of: "big"))
    }

    // MARK: - Playing

    func testPlayingFromTheFirstPageQueuesTheWholePlaylist() async throws {
        let open = try await openPlaylist()
        let started = open.viewModel.playbackRequestGeneration
        let playing = Task { await open.viewModel.detailForPlayback(open.shown) }
        await waitForPlay(after: started, on: open.viewModel)

        await open.finishReading()

        let played = await playing.value
        XCTAssertEqual(played?.tracks.map(\.id), all.map(\.id))
    }

    /// The playlist changed between the first page and the last: what plays is what the read found.
    func testPlayingFromAFirstPageThatChangedMeanwhileQueuesTheNewList() async throws {
        let changed = Array(all.dropFirst(3))
        let open = try await openPlaylist(reads: [.success(changed)])
        let started = open.viewModel.playbackRequestGeneration
        let playing = Task { await open.viewModel.detailForPlayback(open.shown) }
        await waitForPlay(after: started, on: open.viewModel)

        await open.finishReading()

        let played = await playing.value
        XCTAssertEqual(played?.tracks.map(\.id), changed.map(\.id))
    }

    func testAPlayWaitingForTheRestGivesWayToAnotherPage() async throws {
        let open = try await openPlaylist()
        let started = open.viewModel.playbackRequestGeneration
        let playing = Task { await open.viewModel.detailForPlayback(open.shown) }
        await waitForPlay(after: started, on: open.viewModel)
        open.api.playlistTracksHold = nil

        await open.viewModel.selectPlaylist(id: "other")

        let played = await playing.value
        XCTAssertNil(played)
    }

    /// Add to Queue on the open playlist takes its songs from the service, not the first page.
    func testAddToQueueDoesNotTakeTheFirstPageForThePlaylist() async throws {
        let open = try await openPlaylist()
        open.api.playlistTracksHold = nil

        let songs = try await open.viewModel.playableSongs(
            of: PlayableCollection(kind: .playlist, id: "big", title: "Big", artists: []))

        XCTAssertGreaterThan(songs.uris.count, 50)
        await open.finishReading()
    }

    // MARK: - What reads the rows on screen

    /// ⌘K's "Here" would say a song further down isn't in the playlist.
    func testThePaletteSearchesThePlaylistOnlyOnceEverySongIsRead() async throws {
        let open = try await openPlaylist()

        XCTAssertFalse(open.viewModel.isCommandPaletteContextSearchEligible)
        XCTAssertNil(open.viewModel.loadedContextTracksForPalette)

        await open.finishReading()

        XCTAssertTrue(open.viewModel.isCommandPaletteContextSearchEligible)
        XCTAssertEqual(open.viewModel.loadedContextTracksForPalette?.count, all.count)
    }

    /// Songs picked on the first page are those songs, before and after the rest is there: the
    /// menus, Copy, Add to Queue, Add to Playlist and dragging out all act on them.
    func testSongsPickedOnTheFirstPageStayPicked() async throws {
        let open = try await openPlaylist()
        open.viewModel.selectedDetailTrackIDs = ["t3", "t7"]
        XCTAssertEqual(open.viewModel.selectedTrackRows.map(\.id), ["t3", "t7"])
        XCTAssertEqual(open.viewModel.selectedRowsForMenus.map(\.id), ["t3", "t7"])

        await open.finishReading()

        XCTAssertEqual(open.viewModel.selectedDetailTrackIDs, ["t3", "t7"])
        XCTAssertEqual(open.viewModel.selectedTrackRowsInShownOrder.map(\.id), ["t3", "t7"])
    }

    func testTheHeaderCountsTheWholePlaylist() async throws {
        let open = try await openPlaylist()
        XCTAssertEqual(open.shown.playlist.trackCount, 796)
        await open.finishReading()
        XCTAssertEqual(open.viewModel.shownPlaylistDetail?.playlist.trackCount, 796)
    }

    /// The page as the window builds it.
    private struct Page: View {
        @ObservedObject var state: BrowserPageState
        let browser: PlaylistBrowserViewModel

        var body: some View {
            if case .playlist(let detail)? = state.detailState.currentValue {
                PlaylistDetailContent(
                    detail: detail, playTrack: { _ in }, playback: .nothingPlaying, togglePlayPause: {},
                    hasPlaybackDevice: true, addToQueue: { _ in }, openArtist: { _ in }, browserViewModel: browser)
            }
        }
    }

    func testSelectAllOnThePageTakesEverySongOrNone() async throws {
        let open = try await openPlaylist()
        defer { ViewTestHost.tearDownAll() }
        let pins = PinnedItemsStore(cache: InMemoryPinnedItemsCache())
        pins.bind(userID: "first-page-tests")
        let size = CGSize(width: 720, height: 520)
        let window = try XCTUnwrap(
            ViewTestHost.host(
                Page(state: open.viewModel.page, browser: open.viewModel).pinnedItemsStore(pins), size: size
            ).view.window)
        window.orderFrontRegardless()
        window.setContentSize(size)
        func table(rows: Int) async throws -> NSTableView {
            var found: NSTableView?
            _ = await AppKitTestSupport.settle(until: {
                found = AppKitTestSupport.tables(in: window.contentView).first { $0.numberOfRows >= rows }
                return found != nil
            })
            return try XCTUnwrap(found, "the page never listed \(rows) songs")
        }
        /// `false` when the page never took ⌘A: right after the rows are there, the list may not be
        /// laid out yet.
        func selectAll(in table: NSTableView) async -> Bool {
            await AppKitTestSupport.settle(until: {
                TrackListSelectAllCommand.lists.allObjects.contains { $0.selectAll(in: table) }
            })
        }

        let firstTable = try await table(rows: 50)
        let took = await selectAll(in: firstTable)
        XCTAssertTrue(took)
        await AppKitTestSupport.settle()
        XCTAssertEqual(open.viewModel.selectedDetailTrackIDs, [], "⌘A took the first page for the playlist")

        await open.finishReading()
        let wholeTable = try await table(rows: all.count)
        let tookAll = await selectAll(in: wholeTable)
        XCTAssertTrue(tookAll)
        _ = await AppKitTestSupport.settle(until: { !open.viewModel.selectedDetailTrackIDs.isEmpty })
        XCTAssertEqual(open.viewModel.selectedDetailTrackIDs.count, all.count)
    }

    // MARK: - Liked Songs

    /// Liked Songs answer the same way as a playlist, from the same mark.
    func testTheFirstPageOfLikedSongsIsNotTakenForAllOfThem() async throws {
        let liked = SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID
        let restHeld = AsyncSignal()
        let all = all
        let api = MockBrowsingAPI(
            playlistResults: [.success([])], trackResults: [:],
            savedTracksHandler: {
                await restHeld.wait()
                return MusicSavedTracksResult(tracks: all, totalAvailable: all.count)
            })
        api.savedTracksFirstPage = MusicSavedTracksResult(tracks: first, totalAvailable: all.count)
        let cache = MockBrowsingCache()
        let viewModel = PlaylistBrowserViewModel(api: api, cache: cache)
        await viewModel.load()
        let opening = Task { await viewModel.selectSidebar(.likedSongs) }
        await waitUntil("the first page on screen", changes: viewModel.page.$detailState) {
            !PlaylistBrowsingTestFixtures.playlistTracks(viewModel.detailState).isEmpty
        }
        let byTitle = PlaylistTrackSort(key: .title, ascending: false)
        viewModel.setTrackSort(byTitle, forPlaylist: liked)

        XCTAssertTrue(viewModel.showsOnlyFirstPage(of: liked))
        XCTAssertEqual(viewModel.shownPlaylistDetail?.playlist.trackCount, all.count)
        XCTAssertTrue(viewModel.trackSort(forPlaylist: liked).isPlaylistOrder)
        XCTAssertFalse(viewModel.isCommandPaletteContextSearchEligible)
        XCTAssertNil(viewModel.loadedContextTracksForPalette)
        XCTAssertNil(cache.savedTracks[liked])
        let going = Task {
            await viewModel.goToCurrentSong(farSong, playingFrom: liked) { _ in
                XCTFail("Liked Songs holds the song")
            }
        }
        for _ in 0..<100 { await Task.yield() }

        restHeld.signal()
        await opening.value
        await going.value

        XCTAssertFalse(viewModel.showsOnlyFirstPage(of: liked))
        XCTAssertEqual(viewModel.selectedDetailTrackIDs, ["t700"])
        XCTAssertEqual(viewModel.trackSort(forPlaylist: liked), byTitle)
        XCTAssertEqual(viewModel.loadedContextTracksForPalette?.count, all.count)
        XCTAssertEqual(cache.savedTracks[liked]?.count, all.count)
    }

    // MARK: - Edits

    func testTheFirstPageTakesNoRemovalAndNoDrop() async throws {
        let open = try await openPlaylist()
        let rows = [open.shown.tracks[1]]

        await open.viewModel.startRemovingRowsFromPlaylist(rows, playlistID: "big", playlistName: "Big").value
        await open.viewModel.moveRowsBetweenPlaylists(rows, from: "big", to: "other", destinationName: "Other")
        let drop = open.viewModel.startMovingTracks(rowIDs: [rows[0].id], toOffset: 0, inPlaylist: "big")

        XCTAssertNil(drop)
        XCTAssertFalse(open.viewModel.reorderShowsAtOnce(rowIDs: [rows[0].id], toOffset: 0, inPlaylist: "big"))
        XCTAssertTrue(open.api.removeTracksCalls.isEmpty)
        XCTAssertTrue(open.api.addTracksCalls.isEmpty)
        XCTAssertEqual(open.viewModel.shownPlaylistDetail?.tracks.map(\.id), first.map(\.id))

        await open.finishReading()

        XCTAssertFalse(open.viewModel.holdsEdits(of: "big"))
        XCTAssertTrue(open.viewModel.reorderShowsAtOnce(rowIDs: [rows[0].id], toOffset: 0, inPlaylist: "big"))
    }

    /// Sorted, the first page would show songs that aren't the first ones by that column.
    func testASortPickedOnTheFirstPageAppliesOnceEverySongIsRead() async throws {
        let open = try await openPlaylist()
        let byTitle = PlaylistTrackSort(key: .title, ascending: false)

        open.viewModel.setTrackSort(byTitle, forPlaylist: "big")

        XCTAssertTrue(open.viewModel.trackSort(forPlaylist: "big").isPlaylistOrder)
        XCTAssertEqual(open.viewModel.shownOrder(of: open.shown), open.shown)

        await open.finishReading()

        XCTAssertEqual(open.viewModel.trackSort(forPlaylist: "big"), byTitle)
    }

    /// The sort was picked while the first page showed, then Play: once every song is in, the queue
    /// has the order the page takes on.
    func testPlayWithASortPickedOnTheFirstPageQueuesTheSortedList() async throws {
        let open = try await openPlaylist()
        let byTitle = PlaylistTrackSort(key: .title, ascending: false)
        open.viewModel.setTrackSort(byTitle, forPlaylist: "big")
        let started = open.viewModel.playbackRequestGeneration
        let playing = Task { () -> PlaylistDetailViewModel? in
            guard let detail = await open.viewModel.detailForPlayback(open.shown) else { return nil }
            return open.viewModel.shownOrder(of: detail)
        }
        await waitForPlay(after: started, on: open.viewModel)

        await open.finishReading()

        let queued = await playing.value
        XCTAssertEqual(queued?.tracks.count, all.count)
        XCTAssertNotEqual(queued?.tracks.map(\.id), all.map(\.id))
        let whole = try XCTUnwrap(open.viewModel.shownPlaylistDetail)
        XCTAssertEqual(queued, open.viewModel.shownOrder(of: whole), "the order on screen")
    }

    /// The same for a list that is read while its page still shows the first rows, as Liked Songs
    /// is until its owner is looked up.
    func testTheWholeListTakesThePickedSortWhileThePageStillShowsItsFirstRows() async throws {
        let open = try await openPlaylist()
        open.viewModel.setTrackSort(PlaylistTrackSort(key: .title, ascending: false), forPlaylist: "big")
        let rows = all.enumerated().map { TrackRowViewModel($0.element, listPosition: $0.offset + 1) }
        let whole = PlaylistDetailViewModel(playlist: open.shown.playlist, tracks: rows)

        XCTAssertTrue(open.viewModel.showsOnlyFirstPage(of: "big"))
        XCTAssertNotEqual(open.viewModel.shownOrder(of: whole).tracks.map(\.id), all.map(\.id))
        XCTAssertEqual(open.viewModel.shownOrder(of: open.shown), open.shown)

        await open.finishReading()
    }

    // MARK: - Go to Current Song

    private let farSong = PlaybackNowPlaying(
        name: "Track t700", artists: ["Artist"], albumName: "Album", albumID: "album-1", albumArtURL: nil,
        durationMilliseconds: 180_000, positionMilliseconds: 0, uri: "spotify:track:t700")

    /// The song can be in the part that isn't read yet: the page waits for it instead of leaving
    /// for the song's album.
    func testGoToCurrentSongWaitsForTheRestOfTheListOnScreen() async throws {
        let open = try await openPlaylist()
        var openedAlbum = false
        let going = Task {
            await open.viewModel.goToCurrentSong(farSong, playingFrom: "big") { _ in openedAlbum = true }
        }
        for _ in 0..<100 { await Task.yield() }
        XCTAssertFalse(openedAlbum)

        await open.finishReading()
        await going.value

        XCTAssertFalse(openedAlbum)
        XCTAssertEqual(open.viewModel.selectedDetailTrackIDs, ["t700"])
    }

    func testGoToCurrentSongReadsAFailedListAgain() async throws {
        let open = try await openPlaylist(reads: [.failure(URLError(.notConnectedToInternet)), .success(all)])
        await open.finishReading()
        XCTAssertTrue(open.viewModel.showsOnlyFirstPage(of: "big"))

        await open.viewModel.goToCurrentSong(farSong, playingFrom: "big") { _ in
            XCTFail("the playlist holds the song")
        }

        XCTAssertEqual(open.viewModel.selectedDetailTrackIDs, ["t700"])
    }

    /// Still offline: the page keeps its songs and its message, and no album opens.
    func testGoToCurrentSongStaysOnAListThatFailsAgain() async throws {
        let offline = Result<[MusicPlaylistTrackItem], Error>.failure(URLError(.notConnectedToInternet))
        let open = try await openPlaylist(reads: [offline, offline])
        await open.finishReading()

        await open.viewModel.goToCurrentSong(farSong, playingFrom: "big") { _ in
            XCTFail("the page says the rest didn't load")
        }

        XCTAssertEqual(open.viewModel.shownPlaylistDetail?.tracks.count, 50)
        XCTAssertTrue(open.viewModel.selectedDetailTrackIDs.isEmpty)
    }

    /// Another page opened while the rest was awaited: that page stays.
    func testGoToCurrentSongGivesWayToAPageOpenedMeanwhile() async throws {
        let open = try await openPlaylist()
        let going = Task {
            await open.viewModel.goToCurrentSong(farSong, playingFrom: "big") { _ in
                XCTFail("another page is open")
            }
        }
        for _ in 0..<100 { await Task.yield() }
        open.api.playlistTracksHold = nil

        await open.viewModel.selectPlaylist(id: "other")
        await going.value

        XCTAssertEqual(open.viewModel.shownPlaylistDetail?.tracks.map(\.id), ["o"])
    }

    /// An edit the service took while the pages were read: the read may list the playlist from
    /// before it. The first page can't stay as the playlist, so it is read once more, as it is
    /// when nothing shows yet.
    func testAnEditThatCrossesTheReadReadsThePlaylistOnceMore() async throws {
        let edited = Array(all.dropLast())
        let open = try await openPlaylist(reads: [.success(all), .success(edited)])

        open.viewModel.reorderGenerationByPlaylistID["big", default: 0] += 1
        await open.finishReading()

        XCTAssertEqual(open.viewModel.shownPlaylistDetail?.tracks.map(\.id), edited.map(\.id))
        XCTAssertEqual(open.cache.savedTracks["big"]?.count, edited.count)
        XCTAssertFalse(open.viewModel.showsOnlyFirstPage(of: "big"))
    }

    /// While an edit of the playlist is still saving, its first page may be from before the edit.
    func testNoFirstPageShowsWhileAnEditIsSaving() async throws {
        let open = try await openPlaylist(reads: [.success(all), .success(all), .success(all)])
        await open.finishReading()
        open.viewModel.playlistsSavingRemoval.insert("big")
        var shown: [Int] = []
        let observation = open.viewModel.page.$detailState.dropFirst().sink {
            shown.append(PlaylistBrowsingTestFixtures.playlistTracks($0).count)
        }

        await open.viewModel.refreshSelectedPlaylist()
        observation.cancel()

        XCTAssertFalse(shown.contains(50), "got \(shown)")
        XCTAssertEqual(shown.last, all.count)
    }
}

/// What the Spotify client hands over, and when.
final class SpotifyFirstPageTests: XCTestCase {
    private func page(_ ids: [String], next: String?, total: Int) -> QueueHTTPClient.Response {
        let items = ids.map {
            """
            {"is_local": false, "track": {"type": "track", "id": "\($0)", "name": "\($0)", "artists": [],
             "album": {"name": "Album", "images": []}, "duration_ms": 1000, "explicit": false,
             "uri": "spotify:track:\($0)"}}
            """
        }
        return .json(
            """
            {"limit": 2, "offset": 0, "total": \(total), "next": \(next.map { "\"\($0)\"" } ?? "null"),
             "items": [\(items.joined(separator: ","))]}
            """)
    }

    private func client(_ http: QueueHTTPClient) -> SpotifyAPIClient {
        SpotifyAPIClient(tokenProvider: StaticSpotifyAccessTokenProvider(token: "token"), httpClient: http)
    }

    /// Each hand-over: the IDs in it and how many requests had gone out by then.
    private final class HandOvers: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [(ids: [String], requests: Int, total: Int?)] = []
        var all: [(ids: [String], requests: Int, total: Int?)] { lock.withLock { stored } }
        func add(_ items: [MusicPlaylistTrackItem], requests: Int, total: Int? = nil) {
            let ids = items.compactMap { item -> String? in
                if case .track(let track) = item.content { return track.id }
                return nil
            }
            lock.withLock { stored.append((ids, requests, total)) }
        }
    }

    func testAPlaylistHandsOverItsFirstPageAfterOneRequest() async throws {
        let base = "https://api.spotify.com/v1/playlists/p/items?limit=2&offset="
        let http = QueueHTTPClient([
            page(["a", "b"], next: base + "2", total: 5), page(["c", "d"], next: base + "4", total: 5),
            page(["e"], next: nil, total: 5),
        ])
        let handOvers = HandOvers()

        let read = try await client(http).playlistTracks(playlistID: "p", limit: 2, maxPages: 200) {
            handOvers.add($0, requests: http.requests.count)
        }

        XCTAssertEqual(read.count, 5)
        XCTAssertEqual(handOvers.all.map(\.ids), [["a", "b"]])
        XCTAssertEqual(handOvers.all.map(\.requests), [1])
    }

    func testLikedSongsHandOverTheirFirstPageAndTotalAfterOneRequest() async throws {
        let http = QueueHTTPClient([
            page(["a", "b"], next: "https://api.spotify.com/v1/me/tracks?limit=2&offset=2", total: 3),
            page(["c"], next: nil, total: 3),
        ])
        let handOvers = HandOvers()

        let read = try await client(http).currentUserSavedTracks(limit: 2, maxPages: nil) {
            handOvers.add($0.tracks, requests: http.requests.count, total: $0.totalAvailable)
        }

        XCTAssertEqual(read.tracks.count, 3)
        XCTAssertEqual(handOvers.all.map(\.ids), [["a", "b"]])
        XCTAssertEqual(handOvers.all.map(\.requests), [1])
        XCTAssertEqual(handOvers.all.map(\.total), [3])
    }

    /// One page is the whole list: it comes as the read's result, not as a part of it.
    func testAListOfOnePageHandsNothingOver() async throws {
        let http = QueueHTTPClient([page(["a"], next: nil, total: 1), page(["a"], next: nil, total: 1)])
        let handOvers = HandOvers()

        _ = try await client(http).playlistTracks(playlistID: "p", limit: 2, maxPages: 200) {
            handOvers.add($0, requests: http.requests.count)
        }
        _ = try await client(http).currentUserSavedTracks(limit: 2, maxPages: nil) {
            handOvers.add($0.tracks, requests: http.requests.count)
        }

        XCTAssertTrue(handOvers.all.isEmpty)
    }
}
