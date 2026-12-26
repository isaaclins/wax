import XCTest

@testable import Spotiglass

/// "More from your library" reads, decodes and encodes the whole library's cache files. On the main
/// thread that froze the app for seconds with 500 playlists, so none of it may run there, and what
/// changes on the main thread meanwhile still wins.
@MainActor
final class LibraryContinuationOffMainThreadTests: XCTestCase {
    private let likedSongsID = SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID
    private let likedSongsSnapshotID = SpotiglassSidebarLibrary.likedSongsCacheSnapshotID

    private func item(_ id: String) -> MusicPlaylistTrackItem {
        let track = MusicTrack(
            id: id, name: "Track \(id)", artists: ["Artist"],
            artistRefs: [MusicArtistRef(id: "artist", name: "Artist")], albumArtworkURL: nil,
            durationMilliseconds: 180_000, isExplicit: false, isPlayable: true, linkedFromID: nil,
            uri: "spotify:track:\(id)")
        return MusicPlaylistTrackItem(id: id, content: .track(track))
    }

    private var seedRow: TrackRowViewModel { TrackRowViewModel(item("seed"), listPosition: 1) }

    private func playlists(_ count: Int) -> [MusicPlaylistSummary] {
        (0..<count).map { PlaylistBrowsingTestFixtures.playlist(id: "p\($0)", name: "P\($0)") }
    }

    /// A browser over real cache files: `cached` playlists of one song each, and Liked Songs.
    private func makeBrowser(
        listed: [MusicPlaylistSummary],
        cached: [MusicPlaylistSummary],
        likedSongsCached: Bool = true,
        api: MockBrowsingAPI = MockBrowsingAPI(playlistResults: [], trackResults: [:])
    ) throws -> (viewModel: PlaylistBrowserViewModel, cache: WatchedDiskCache, root: URL) {
        let root = spotiglassTestsTemporaryDirectory()
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let disk = try SpotifyLocalCache(rootDirectory: root)
        for playlist in cached {
            try disk.saveTracks(
                [item("song-\(playlist.id)")], playlistID: playlist.id, snapshotID: playlist.snapshotID)
        }
        if likedSongsCached {
            try disk.saveTracks([item("liked")], playlistID: likedSongsID, snapshotID: likedSongsSnapshotID)
        }
        let cache = WatchedDiskCache(disk)
        let viewModel = PlaylistBrowserViewModel(api: api, cache: cache)
        viewModel.playlistsByID = Dictionary(uniqueKeysWithValues: listed.map { ($0.id, $0) })
        viewModel.playlistState = .loaded(listed.map { PlaylistRowViewModel($0) })
        return (viewModel, cache, root)
    }

    private func continueQueue(_ viewModel: PlaylistBrowserViewModel) async -> [String]? {
        var queued: [String]?
        await viewModel.enqueueLibraryContinuation(from: seedRow) { uris in
            queued = uris
            return QueueEnqueueResult(requested: uris.count, enqueued: uris.count)
        }
        return queued
    }

    func testTheCacheIsNeverReadOrEncodedOnTheMainThread() async throws {
        let listed = playlists(30)
        // One playlist and Liked Songs come from the network, so their saves are watched too.
        let api = MockBrowsingAPI(
            playlistResults: [],
            trackResults: ["p7": [.success([item("song-p7")])]],
            savedTracksResult: .success(MusicSavedTracksResult(tracks: [item("liked")], totalAvailable: 1)))
        let (viewModel, cache, _) = try makeBrowser(
            listed: listed, cached: listed.filter { $0.id != "p7" }, likedSongsCached: false, api: api)
        // An outdated index is read as well, as the fallback.
        try cache.disk.saveLibraryContinuationIndex(
            LibraryContinuationLibrary(), cachedAt: Date(timeIntervalSince1970: 0))

        let queued = await continueQueue(viewModel)

        XCTAssertEqual(queued?.count, 20)
        XCTAssertEqual(cache.slowWorkOnMainThread, [])
        XCTAssertEqual(cache.reads("index"), 1, "the index was decoded more than once")
        for playlist in listed where playlist.id != "p7" {
            XCTAssertEqual(cache.reads(playlist.id), 1, "\(playlist.id) was decoded more than once")
        }
        // Read a few at once, kept in the sidebar's order.
        let saved = try XCTUnwrap(cache.disk.loadLibraryContinuationIndex()).library
        XCTAssertEqual(saved.playlists.map(\.id), listed.map(\.id))
        XCTAssertEqual(saved.playlists.map { $0.tracks.map(\.id) }, listed.map { ["song-\($0.id)"] })
        XCTAssertEqual(saved.savedTracks.map(\.id), ["liked"])
        XCTAssertNotNil(try cache.disk.loadTracksIgnoringAge(playlistID: "p7", snapshotID: listed[7].snapshotID))
        XCTAssertNotNil(
            try cache.disk.loadTracksIgnoringAge(playlistID: likedSongsID, snapshotID: likedSongsSnapshotID))
    }

    func testAPlaylistListReadFromDiskIsNotReadOnTheMainThread() async throws {
        let listed = playlists(2)
        let (viewModel, cache, _) = try makeBrowser(listed: [], cached: listed)
        try cache.disk.savePlaylists(listed)

        let queued = await continueQueue(viewModel)

        XCTAssertEqual(queued.map(Set.init), ["spotify:track:song-p0", "spotify:track:song-p1", "spotify:track:liked"])
        XCTAssertEqual(cache.reads("playlists"), 1)
        XCTAssertEqual(cache.slowWorkOnMainThread, [])
    }

    /// The library changes while the collected index is being encoded: the old index must not come
    /// back as a fresh one, which would hide the change for 15 minutes.
    func testAChangeWhileTheIndexIsEncodedIsNotOverwritten() async throws {
        let listed = playlists(3)
        let (viewModel, cache, _) = try makeBrowser(listed: listed, cached: listed)
        cache.onStaged = { _ in
            onMainThread { viewModel.invalidateLibraryContinuationCache() }
        }

        let queued = await continueQueue(viewModel)

        XCTAssertEqual(queued?.count, 4, "the listener asked for it, so it is queued all the same")
        XCTAssertEqual(cache.staged, ["index"])
        XCTAssertNil(try cache.disk.loadLibraryContinuationIndex())
    }

    /// The app answers while the library is collected, so pages get opened meanwhile, and each reads
    /// its songs again. That used to end the request with nothing queued and nothing said.
    func testOpeningAPlaylistMeanwhileStillQueuesTheContinuation() async throws {
        let listed = playlists(12)
        let api = MockBrowsingAPI(playlistResults: [], trackResults: ["p3": [.success([item("song-p3")])]])
        let (viewModel, cache, _) = try makeBrowser(listed: listed, cached: listed, api: api)
        let opened = expectation(description: "the playlist was read again while the library was collected")
        let isFirst = FirstCall()
        cache.onStaged = { _ in
            guard isFirst.take() else { return }
            let read = DispatchSemaphore(value: 0)
            Task { @MainActor in
                await viewModel.loadTracks(for: "p3", refreshCachedData: true, session: viewModel.detailSession)
                opened.fulfill()
                read.signal()
            }
            read.wait()
        }

        let queued = await continueQueue(viewModel)

        await fulfillment(of: [opened])
        XCTAssertGreaterThan(viewModel.libraryContinuationGeneration.library, 0, "the page read nothing")
        XCTAssertEqual(queued?.count, 13)
        XCTAssertNil(try cache.disk.loadLibraryContinuationIndex(), "what was collected before the read was saved")
    }

    /// A page opened early in a long collection says nothing about the playlists loaded after it.
    func testSongsLoadedAfterAPageWasOpenedAreStillKept() async throws {
        let listed = playlists(3)
        let api = MockBrowsingAPI(
            playlistResults: [], trackResults: ["p2": [.success([item("song-p2")])]],
            savedTracksResult: .success(MusicSavedTracksResult(tracks: [item("liked")], totalAvailable: 1)))
        let (viewModel, cache, _) = try makeBrowser(
            listed: listed, cached: Array(listed.prefix(2)), likedSongsCached: false, api: api)
        let isFirst = FirstCall()
        cache.onTracksRead = {
            if isFirst.take() { onMainThread { viewModel.invalidateLibraryContinuationCache() } }
        }

        let queued = await continueQueue(viewModel)

        XCTAssertEqual(queued?.count, 4)
        XCTAssertNotNil(try cache.disk.loadTracksIgnoringAge(playlistID: "p2", snapshotID: listed[2].snapshotID))
        XCTAssertNotNil(
            try cache.disk.loadTracksIgnoringAge(playlistID: likedSongsID, snapshotID: likedSongsSnapshotID))
        XCTAssertNil(try cache.disk.loadLibraryContinuationIndex(), "it lacks what the page read")
    }

    func testAnotherAccountMeanwhileDropsTheContinuation() async throws {
        let listed = playlists(3)
        let (viewModel, cache, _) = try makeBrowser(listed: listed, cached: listed)
        cache.onStaged = { _ in
            onMainThread { viewModel.libraryContinuationGeneration.account += 1 }
        }

        let queued = await continueQueue(viewModel)

        XCTAssertNil(queued)
        XCTAssertNil(try cache.disk.loadLibraryContinuationIndex())
        XCTAssertNil(viewModel.trackMutationToast?.text)
    }

    /// Liked Songs keep one snapshot ID for good, so an old list written after a change would be
    /// taken for the current one.
    func testAChangeWhileFetchedLikedSongsAreEncodedIsNotOverwritten() async throws {
        let api = MockBrowsingAPI(
            playlistResults: [], trackResults: [:],
            savedTracksResult: .success(MusicSavedTracksResult(tracks: [item("old")], totalAvailable: 1)))
        let (viewModel, cache, _) = try makeBrowser(
            listed: playlists(1), cached: playlists(1), likedSongsCached: false, api: api)
        let likedSongsID = likedSongsID
        cache.onStaged = { name in
            guard name == likedSongsID else { return }
            onMainThread {
                try? cache.invalidateTracks(playlistID: likedSongsID)
                viewModel.invalidateLibraryContinuationCache()
            }
        }

        _ = await continueQueue(viewModel)

        XCTAssertNil(try cache.disk.loadTracksIgnoringAge(playlistID: likedSongsID, snapshotID: likedSongsSnapshotID))
    }

    /// The account is cleared while its library is being encoded (#629).
    func testAnAccountClearedWhileTheIndexIsEncodedIsNotWrittenBack() async throws {
        let listed = playlists(3)
        let (viewModel, cache, root) = try makeBrowser(listed: listed, cached: listed)
        cache.onStaged = { _ in
            onMainThread { try? SpotifyLocalCache(rootDirectory: root).clearPrivateAccountData() }
        }

        _ = await continueQueue(viewModel)

        XCTAssertEqual(cache.staged, ["index"])
        XCTAssertNil(try SpotifyLocalCache(rootDirectory: root).loadLibraryContinuationIndex())
    }

    func testCancellingWhilePlaylistsAreReadStopsReadingAndStaysSilent() async throws {
        let listed = playlists(40)
        let (viewModel, cache, _) = try makeBrowser(listed: listed, cached: listed)
        let running = RunningTask()
        cache.onTracksRead = { onMainThread { running.task?.cancel() } }

        var queued = false
        let task = Task { @MainActor in
            await viewModel.enqueueLibraryContinuation(from: seedRow) { uris in
                queued = true
                return QueueEnqueueResult(requested: uris.count, enqueued: uris.count)
            }
        }
        running.task = task
        await task.value

        XCTAssertFalse(queued)
        XCTAssertNil(viewModel.trackMutationToast?.text)
        XCTAssertNil(try cache.disk.loadLibraryContinuationIndex())
        // Only the files already being read when the first one came back.
        XCTAssertLessThanOrEqual(cache.trackReads, 4)
    }

    /// Offline with an outdated index: its songs are the fallback, and it isn't saved as fresh.
    func testAnOutdatedIndexIsTheFallbackAndIsNotRenewed() async throws {
        struct Offline: Error {}
        let listed = playlists(1)
        let api = MockBrowsingAPI(
            playlistResults: [], trackResults: ["p0": [.failure(Offline())]],
            savedTracksResult: .failure(Offline()))
        api.topTracksHandler = { _, _ in throw Offline() }
        api.topArtistsHandler = { _, _ in throw Offline() }
        api.followedArtistsHandler = { _, _ in throw Offline() }
        api.artistTopTracksHandler = { _, _ in throw Offline() }
        let (viewModel, cache, _) = try makeBrowser(listed: listed, cached: [], likedSongsCached: false, api: api)
        let old = Date(timeIntervalSince1970: 0)
        try cache.disk.saveLibraryContinuationIndex(
            LibraryContinuationLibrary(
                playlists: [
                    LibraryContinuationPlaylist(id: "p0", tracks: [item("kept")].compactMap(\.continuationTrack))
                ]), cachedAt: old)

        let queued = await continueQueue(viewModel)

        XCTAssertEqual(queued, ["spotify:track:kept"])
        XCTAssertEqual(try cache.disk.loadLibraryContinuationIndex()?.cachedAt, old)
        XCTAssertEqual(cache.staged, [])
    }
}

/// Runs `body` on the main thread and waits for it. Safe from the cache's calls: the view model
/// awaits them, so the main thread is free. A read back on the main thread fails the test first.
private func onMainThread(_ body: @MainActor () -> Void) {
    guard !Thread.isMainThread else { return XCTFail("the cache was used on the main thread") }
    DispatchQueue.main.sync { MainActor.assumeIsolated(body) }
}

private final class FirstCall: @unchecked Sendable {
    private let lock = NSLock()
    private var isTaken = false

    func take() -> Bool {
        lock.withLock {
            defer { isTaken = true }
            return !isTaken
        }
    }
}

@MainActor
private final class RunningTask {
    var task: Task<Void, Never>?
}

/// The cache on disk, noting which slow calls came on the main thread.
private final class WatchedDiskCache: MusicBrowsingCache, @unchecked Sendable {
    let disk: SpotifyLocalCache
    /// Called off the main thread, after the bytes are written and before they are put in place.
    /// Both closures are set before the cache is used.
    var onStaged: (@Sendable (String) -> Void)?
    var onTracksRead: (@Sendable () -> Void)?

    private let lock = NSLock()
    private var readCounts: [String: Int] = [:]
    private var onMain: [String] = []
    private var stagedNames: [String] = []
    private var trackReadCount = 0

    init(_ disk: SpotifyLocalCache) {
        self.disk = disk
    }

    var slowWorkOnMainThread: [String] { lock.withLock { onMain } }
    var staged: [String] { lock.withLock { stagedNames } }
    var trackReads: Int { lock.withLock { trackReadCount } }
    func reads(_ name: String) -> Int { lock.withLock { readCounts[name, default: 0] } }

    private func note(read name: String) {
        let isMain = Thread.isMainThread
        lock.withLock {
            readCounts[name, default: 0] += 1
            if isMain { onMain.append("read \(name)") }
        }
    }

    private func note(encoded name: String) {
        let isMain = Thread.isMainThread
        lock.withLock { if isMain { onMain.append("encoded \(name)") } }
    }

    func loadPlaylistsBundle(now: Date) throws -> (playlists: [MusicPlaylistSummary], age: TimeInterval)? {
        note(read: "playlists")
        return try disk.loadPlaylistsBundle(now: now)
    }

    func savePlaylists(_ playlists: [MusicPlaylistSummary], cachedAt: Date) throws {
        try disk.savePlaylists(playlists, cachedAt: cachedAt)
    }

    func loadTracks(playlistID: String, snapshotID: String, now: Date, maxAge: TimeInterval) throws
        -> [MusicPlaylistTrackItem]?
    {
        note(read: playlistID)
        return try disk.loadTracks(playlistID: playlistID, snapshotID: snapshotID, now: now, maxAge: maxAge)
    }

    func loadTracksIgnoringAge(playlistID: String, snapshotID: String) throws -> [MusicPlaylistTrackItem]? {
        note(read: playlistID)
        lock.withLock { trackReadCount += 1 }
        onTracksRead?()
        return try disk.loadTracksIgnoringAge(playlistID: playlistID, snapshotID: snapshotID)
    }

    func saveTracks(_ tracks: [MusicPlaylistTrackItem], playlistID: String, snapshotID: String, cachedAt: Date) throws {
        note(encoded: playlistID)
        try disk.saveTracks(tracks, playlistID: playlistID, snapshotID: snapshotID, cachedAt: cachedAt)
    }

    func invalidateTracks(playlistID: String) throws {
        try disk.invalidateTracks(playlistID: playlistID)
    }

    func loadLibraryContinuationIndex() throws -> LibraryContinuationCacheEntry? {
        note(read: "index")
        return try disk.loadLibraryContinuationIndex()
    }

    func saveLibraryContinuationIndex(_ library: LibraryContinuationLibrary, cachedAt: Date) throws {
        note(encoded: "index")
        try disk.saveLibraryContinuationIndex(library, cachedAt: cachedAt)
    }

    func invalidateLibraryContinuationIndex() throws {
        try disk.invalidateLibraryContinuationIndex()
    }

    func stageTracks(_ tracks: [MusicPlaylistTrackItem], playlistID: String, snapshotID: String, cachedAt: Date) throws
        -> StagedCacheWrite
    {
        note(encoded: playlistID)
        return didStage(
            playlistID,
            try disk.stageTracks(tracks, playlistID: playlistID, snapshotID: snapshotID, cachedAt: cachedAt))
    }

    func stageLibraryContinuationIndex(_ library: LibraryContinuationLibrary, cachedAt: Date) throws
        -> StagedCacheWrite
    {
        note(encoded: "index")
        return didStage("index", try disk.stageLibraryContinuationIndex(library, cachedAt: cachedAt))
    }

    private func didStage(_ name: String, _ write: StagedCacheWrite) -> StagedCacheWrite {
        lock.withLock { stagedNames.append(name) }
        onStaged?(name)
        return write
    }
}
