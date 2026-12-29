import Combine
import XCTest

@testable import Spotiglass

/// Opening a playlist or Liked Songs reads its saved songs and saves the fresh ones. With 5,000
/// songs each of those held the main thread for tens of milliseconds, and an old copy was read
/// twice (#1487).
@MainActor
final class SavedTracksOffMainThreadTests: XCTestCase {
    private let likedSongsID = SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID
    private let likedSongsSnapshotID = SpotiglassSidebarLibrary.likedSongsCacheSnapshotID
    private let playlist = PlaylistBrowsingTestFixtures.playlist(id: "p", name: "P")
    private let old = PlaylistBrowsingTestFixtures.track(id: "old")
    private let new = PlaylistBrowsingTestFixtures.track(id: "new")

    private struct Offline: Error {}

    /// A browser over real cache files that hold `old` for the playlist and for Liked Songs, saved
    /// `age` ago. The service lists `new` for both, or can't be reached.
    private func makeBrowser(
        age: TimeInterval, isOffline: Bool = false
    ) throws -> (viewModel: PlaylistBrowserViewModel, cache: WatchedDiskCache, root: URL) {
        let root = spotiglassTestsTemporaryDirectory()
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let disk = try SpotifyLocalCache(rootDirectory: root)
        let savedAt = Date().addingTimeInterval(-age)
        try disk.saveTracks([old], playlistID: playlist.id, snapshotID: playlist.snapshotID, cachedAt: savedAt)
        try disk.saveTracks([old], playlistID: likedSongsID, snapshotID: likedSongsSnapshotID, cachedAt: savedAt)
        let cache = WatchedDiskCache(disk)
        let api = MockBrowsingAPI(
            playlistResults: [],
            trackResults: [playlist.id: [isOffline ? .failure(Offline()) : .success([new])]],
            savedTracksResult: isOffline
                ? .failure(Offline()) : .success(MusicSavedTracksResult(tracks: [new], totalAvailable: 1)))
        let viewModel = PlaylistBrowserViewModel(api: api, cache: cache)
        viewModel.playlistsByID = [playlist.id: playlist]
        viewModel.playlistState = .loaded([PlaylistRowViewModel(playlist)])
        return (viewModel, cache, root)
    }

    private func savedSongIDs(_ cache: WatchedDiskCache, _ id: String, _ snapshotID: String) throws -> [String]? {
        try cache.disk.loadTracksIgnoringAge(playlistID: id, snapshotID: snapshotID)?.map(\.id)
    }

    private func shownSongIDs(_ state: BrowsingLoadState<BrowsingDetailContent>) -> [String]? {
        guard case .playlist(let detail)? = state.currentValue else { return nil }
        return detail.tracks.compactMap(\.spotifyTrackID)
    }

    private func songIDs(_ items: [MusicPlaylistTrackItem]) -> [String] {
        TrackRowViewModel.numberedPlaylistRows(items).compactMap(\.spotifyTrackID)
    }

    func testOpeningReadsTheFileOnceAndNeverUsesItOnTheMainThread() async throws {
        let pages: [(SidebarSelection, id: String, snapshotID: String)] = [
            (.playlist(playlist.id), playlist.id, playlist.snapshotID),
            (.likedSongs, likedSongsID, likedSongsSnapshotID),
        ]
        for (selection, id, snapshotID) in pages {
            for age: TimeInterval in [0, 24 * 60 * 60] {
                let (viewModel, cache, _) = try makeBrowser(age: age)
                var shown: [[String]] = []
                var loadingSigns = 0
                let watch = viewModel.page.$detailState.dropFirst().sink { state in
                    if case .loading = state { loadingSigns += 1 }
                    if let ids = self.shownSongIDs(state), shown.last != ids { shown.append(ids) }
                }

                await viewModel.selectSidebar(selection)
                watch.cancel()

                XCTAssertEqual(shown, [songIDs([old]), songIDs([new])], "\(selection), saved \(age) s ago")
                XCTAssertEqual(loadingSigns, 0, "\(selection) showed a loading sign over its saved songs")
                XCTAssertEqual(cache.reads(id), 1, "\(selection), saved \(age) s ago, was read more than once")
                XCTAssertEqual(cache.staged, [id])
                XCTAssertEqual(cache.slowWorkOnMainThread, [])
                XCTAssertEqual(try savedSongIDs(cache, id, snapshotID), [new.id])
            }
        }
    }

    func testAnotherPageOpenedDuringTheReadStays() async throws {
        for selection in [SidebarSelection.playlist(playlist.id), .likedSongs] {
            let (viewModel, cache, _) = try makeBrowser(age: 0)
            var opened: Task<Void, Never>?
            cache.onTracksRead = {
                onMainThread { opened = Task { await viewModel.selectSidebar(.search) } }
                // Until the other page is up, so the songs always come back after it.
                let isUp = DispatchSemaphore(value: 0)
                Task { @MainActor in
                    await opened?.value
                    isUp.signal()
                }
                isUp.wait()
            }
            var showedSongs = false
            let watch = viewModel.page.$detailState.sink { if self.shownSongIDs($0) != nil { showedSongs = true } }

            await viewModel.selectSidebar(selection)
            watch.cancel()

            XCTAssertEqual(viewModel.detailState, .loaded(.search))
            XCTAssertFalse(showedSongs, "\(selection) came up over the page opened after it")
        }
    }

    func testSigningOutDuringTheReadShowsNoSongs() async throws {
        let (viewModel, cache, _) = try makeBrowser(age: 0)
        cache.onTracksRead = { onMainThread { viewModel.clearForSignOut() } }

        // As after an edit: not the page's own load, which signing out cancels.
        await viewModel.loadTracks(for: playlist.id, refreshCachedData: true, session: viewModel.detailSession)

        XCTAssertNil(shownSongIDs(viewModel.detailState))
        XCTAssertEqual(try savedSongIDs(cache, playlist.id, playlist.snapshotID), [old.id])
    }

    /// The playlist is on screen and read again; a drag saves while its file is being read.
    func testAnEditDuringTheReadKeepsItsRows() async throws {
        let (viewModel, cache, _) = try makeBrowser(age: 0, isOffline: true)
        let edited = BrowsingDetailContent.playlist(
            PlaylistDetailViewModel(
                playlist: PlaylistRowViewModel(playlist), tracks: TrackRowViewModel.numberedPlaylistRows([new, old])))
        let id = playlist.id
        let isFirst = FirstCall()
        cache.onTracksRead = {
            guard isFirst.take() else { return }
            onMainThread {
                viewModel.detailState = .loaded(edited)
                viewModel.reorderGenerationByPlaylistID[id, default: 0] += 1
                viewModel.invalidateTracksCache(playlistID: id)
            }
        }

        await viewModel.loadTracks(for: id, refreshCachedData: true, session: viewModel.detailSession)

        XCTAssertEqual(shownSongIDs(viewModel.detailState), songIDs([new, old]))
    }

    func testAnEditWhileTheFreshSongsAreEncodedIsNotOverwritten() async throws {
        let pages: [(SidebarSelection, id: String, snapshotID: String)] = [
            (.playlist(playlist.id), playlist.id, playlist.snapshotID),
            (.likedSongs, likedSongsID, likedSongsSnapshotID),
        ]
        for (selection, id, snapshotID) in pages {
            let (viewModel, cache, _) = try makeBrowser(age: 0)
            cache.onStaged = { _ in onMainThread { viewModel.invalidateTracksCache(playlistID: id) } }

            await viewModel.selectSidebar(selection)

            XCTAssertEqual(cache.staged, [id])
            XCTAssertNil(try savedSongIDs(cache, id, snapshotID), "\(selection) saved songs from before the edit")
        }
    }

    func testSigningOutWhileTheFreshSongsAreEncodedDropsThem() async throws {
        let (viewModel, cache, _) = try makeBrowser(age: 0)
        cache.onStaged = { _ in onMainThread { viewModel.clearForSignOut() } }

        await viewModel.selectSidebar(.playlist(playlist.id))

        XCTAssertEqual(cache.staged, [playlist.id])
        XCTAssertEqual(try savedSongIDs(cache, playlist.id, playlist.snapshotID), [old.id])
    }

    /// Another account signed in over the same folder (#629).
    func testAnotherAccountWhileTheFreshSongsAreEncodedGetsNone() async throws {
        let (viewModel, cache, root) = try makeBrowser(age: 0)
        cache.onStaged = { _ in
            onMainThread { try? SpotifyLocalCache(rootDirectory: root).clearPrivateAccountData() }
        }

        await viewModel.selectSidebar(.playlist(playlist.id))

        XCTAssertEqual(cache.staged, [playlist.id])
        let newAccount = try SpotifyLocalCache(rootDirectory: root)
        XCTAssertNil(try newAccount.loadTracksIgnoringAge(playlistID: playlist.id, snapshotID: playlist.snapshotID))
    }

    /// Two reads of a playlist end one after the other, and the first one's encoding takes longer.
    func testAnEarlierSaveThatIsReadyLaterDoesNotReplaceALaterOne() async throws {
        let (viewModel, cache, _) = try makeBrowser(age: 0)
        let playlist = playlist
        let new = new
        let isFirst = FirstCall()
        cache.onStaged = { _ in
            guard isFirst.take() else { return }
            let isSaved = DispatchSemaphore(value: 0)
            Task { @MainActor in
                await viewModel.startSavingTracks([new], playlistID: playlist.id, snapshotID: playlist.snapshotID)
                    .value
                isSaved.signal()
            }
            isSaved.wait()
        }

        await viewModel.startSavingTracks([old], playlistID: playlist.id, snapshotID: playlist.snapshotID).value

        XCTAssertEqual(cache.staged.count, 2)
        XCTAssertEqual(try savedSongIDs(cache, playlist.id, playlist.snapshotID), [new.id])
    }

    /// Liked Songs is opened again while the songs just read are still being encoded.
    func testAReadDuringASaveWaitsForTheNewSongs() async throws {
        let (viewModel, cache, _) = try makeBrowser(age: 0)
        let id = likedSongsID
        let snapshotID = likedSongsSnapshotID
        let didRead = DispatchSemaphore(value: 0)
        cache.onTracksRead = { didRead.signal() }
        var reading: Task<[String]?, Never>?
        cache.onStaged = { _ in
            onMainThread {
                reading = Task { await viewModel.savedTracks(playlistID: id, snapshotID: snapshotID)?.tracks.map(\.id) }
            }
            // The save isn't in place until this returns, so a read ending in here found the old songs.
            XCTAssertEqual(didRead.wait(timeout: .now() + 0.2), .timedOut, "the songs from before the save were read")
        }

        await viewModel.startSavingTracks([new], playlistID: id, snapshotID: snapshotID).value

        let read = await reading?.value
        XCTAssertEqual(read, [new.id])
        XCTAssertEqual(cache.reads(id), 1)
    }

    /// It looks for the song in the saved list before it opens the list.
    func testGoToCurrentSongReadsTheFileOnce() async throws {
        let (viewModel, cache, _) = try makeBrowser(age: 0)
        let row = try XCTUnwrap(TrackRowViewModel.numberedPlaylistRows([old]).first)
        let song = PlaybackNowPlaying(
            name: row.title, artists: [], albumName: nil, albumID: nil, albumArtURL: nil, durationMilliseconds: 1,
            positionMilliseconds: 0, uri: row.playableURI)

        await viewModel.goToCurrentSong(song, playingFrom: playlist.id) { _ in }

        XCTAssertEqual(viewModel.sidebarSelection, .playlist(playlist.id))
        XCTAssertEqual(cache.reads(playlist.id), 1)
        XCTAssertEqual(cache.slowWorkOnMainThread, [])
        XCTAssertNil(viewModel.savedTracksReadAhead)
    }

    /// Play and Add to Queue on a playlist that isn't open use its saved songs too.
    func testPlayingAPlaylistFromTheSidebarStaysOffTheMainThread() async throws {
        for age: TimeInterval in [0, 24 * 60 * 60] {
            let (viewModel, cache, _) = try makeBrowser(age: age)

            _ = try await viewModel.playableSongs(
                of: PlayableCollection(kind: .playlist, id: playlist.id, title: playlist.name, artists: []))

            XCTAssertEqual(cache.reads(playlist.id), 1)
            XCTAssertEqual(cache.slowWorkOnMainThread, [])
        }
    }
}
