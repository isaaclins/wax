import XCTest

@testable import Spotiglass

/// Move to playlist takes the songs out of the open playlist by their positions in the rows on
/// screen (#1123). Those positions only hold at the snapshot the rows were read at, and only
/// while nothing else is changing the rows: a new order that is still saving, or a removal that
/// is still waiting for the service.
@MainActor
final class PlaylistMoveSnapshotTests: XCTestCase {
    private func makeViewModel(_ api: MoveMockAPI) async -> PlaylistBrowserViewModel {
        let viewModel = PlaylistBrowserViewModel(api: api, cache: DisabledBrowsingCache())
        await viewModel.load()
        await viewModel.selectPlaylist(id: "pl1")
        return viewModel
    }

    private func shownRows(_ viewModel: PlaylistBrowserViewModel) -> [TrackRowViewModel] {
        guard case .playlist(let detail)? = viewModel.detailState.currentValue else { return [] }
        return detail.tracks
    }

    /// The rows were read at snap-1, then a library refresh put a newer snapshot in the sidebar
    /// (a collaborator added a song at the top). The move counts positions in the rows on
    /// screen, so its removal names snap-1, not the sidebar's.
    func testAMoveNamesTheSnapshotOfTheRowsOnScreen() async throws {
        let api = MoveMockAPI()
        let viewModel = await makeViewModel(api)
        let rows = shownRows(viewModel)
        let sidebar = try XCTUnwrap(viewModel.playlistsByID["pl1"])
        viewModel.playlistsByID["pl1"] = sidebar.with(snapshotID: "snap-newer")

        await viewModel.moveRowsBetweenPlaylists([rows[1]], from: "pl1", to: "pl2", destinationName: "Other")

        XCTAssertEqual(api.adds, [["spotify:track:t2"]])
        XCTAssertEqual(api.removals, [[MusicPlaylistTrackRemoval(uri: "spotify:track:t2", positions: [1])]])
        XCTAssertEqual(api.removalSnapshots, ["snap-1"])
    }

    /// A song dragged to the top and, before the service has the new order, moved to another
    /// playlist: the rows show the new order, the playlist's snapshot still has the old one,
    /// where position 0 is another song. The move sends nothing, as Remove does.
    func testAMoveWhileANewOrderIsSavingSendsNothing() async {
        let api = MoveMockAPI()
        let gate = LibraryEditsGate()
        api.reorderGate = gate
        let viewModel = await makeViewModel(api)
        let before = shownRows(viewModel)

        let drop = Task {
            await viewModel.startMovingTracks(rowIDs: [before[3].id], toOffset: 0, inPlaylist: "pl1")?.value
        }
        while viewModel.reorderingPlaylistID == nil { await Task.yield() }
        XCTAssertEqual(shownRows(viewModel).first?.title, "Four")
        await viewModel.moveRowsBetweenPlaylists(
            [shownRows(viewModel)[0]], from: "pl1", to: "pl2", destinationName: "Other")
        gate.open()
        await drop.value

        XCTAssertTrue(api.adds.isEmpty)
        XCTAssertTrue(api.removals.isEmpty)
        XCTAssertEqual(api.reorders.count, 1)
    }

    /// Remove on one song and, while the service hasn't answered, Move to playlist on another:
    /// the rows on screen no longer list the song going out, but the service still has it, so the
    /// move's positions would be off by one. The move sends nothing.
    func testAMoveWhileARemovalFromThePlaylistWaitsSendsNothing() async {
        let api = MoveMockAPI()
        api.edits = [.reorderPlaylistTracks, .removeFromPlaylist]
        let gate = LibraryEditsGate()
        api.removalGate = gate
        let viewModel = await makeViewModel(api)
        let rows = shownRows(viewModel)

        let removal = viewModel.startRemovingRowsFromPlaylist([rows[0]], playlistID: "pl1", playlistName: "Mine")
        XCTAssertTrue(viewModel.playlistsSavingRemoval.contains("pl1"))
        await viewModel.moveRowsBetweenPlaylists([rows[2]], from: "pl1", to: "pl2", destinationName: "Other")
        gate.open()
        await removal.value

        XCTAssertTrue(api.adds.isEmpty)
        XCTAssertEqual(api.removals, [[MusicPlaylistTrackRemoval(uri: "spotify:track:t1", positions: [0])]])
    }

    /// While a move waits for the songs to leave the playlist, a drag in it: the rows still list
    /// those songs, so an order counted in them would be off. The drop does nothing; once the
    /// move is done, dragging works again.
    func testADropWhileAMoveTakesSongsOutDoesNothing() async {
        let api = MoveMockAPI()
        let gate = LibraryEditsGate()
        api.removalGate = gate
        let viewModel = await makeViewModel(api)
        let rows = shownRows(viewModel)

        let move = Task {
            await viewModel.moveRowsBetweenPlaylists([rows[0]], from: "pl1", to: "pl2", destinationName: "Other")
        }
        while api.adds.isEmpty { await Task.yield() }
        await viewModel.startMovingTracks(rowIDs: [rows[3].id], toOffset: 1, inPlaylist: "pl1")?.value
        XCTAssertTrue(api.reorders.isEmpty)
        XCTAssertEqual(shownRows(viewModel).map(\.title), ["One", "Two", "Three", "Four"])
        gate.open()
        await move.value

        XCTAssertEqual(api.removalSnapshots, ["snap-1"])
        XCTAssertEqual(shownRows(viewModel).map(\.title), ["Two", "Three", "Four"])
        await viewModel.startMovingTracks(rowIDs: [shownRows(viewModel)[2].id], toOffset: 0, inPlaylist: "pl1")?.value
        XCTAssertEqual(api.reorders.count, 1)
    }

    /// While a move waits for its song to leave the playlist, Remove on another song: the rows
    /// still list the song going out, so the removal's positions would be off by one once it's
    /// gone. The removal sends nothing and leaves the rows as they are.
    func testARemoveWhileAMoveTakesSongsOutSendsNothing() async {
        let api = MoveMockAPI()
        api.edits = [.reorderPlaylistTracks, .removeFromPlaylist]
        let gate = LibraryEditsGate()
        api.removalGate = gate
        let viewModel = await makeViewModel(api)
        let rows = shownRows(viewModel)

        let move = Task {
            await viewModel.moveRowsBetweenPlaylists([rows[0]], from: "pl1", to: "pl2", destinationName: "Other")
        }
        while api.adds.isEmpty { await Task.yield() }
        let removal = viewModel.startRemovingRowsFromPlaylist([rows[2]], playlistID: "pl1", playlistName: "Mine")
        XCTAssertFalse(viewModel.playlistsSavingRemoval.contains("pl1"))
        XCTAssertEqual(shownRows(viewModel).map(\.title), ["One", "Two", "Three", "Four"])
        gate.open()
        await move.value
        await removal.value

        XCTAssertEqual(api.removals, [[MusicPlaylistTrackRemoval(uri: "spotify:track:t1", positions: [0])]])
        XCTAssertEqual(shownRows(viewModel).map(\.title), ["Two", "Three", "Four"])
    }

    // MARK: - A song that is in the playlist twice (#1139)

    /// The report: a song in my Spotify playlist twice, one copy removed. Spotify's removal names
    /// the song by URI and takes out every copy, so Wax doesn't offer it: Remove, Delete and
    /// Move skip the selection, say why, and leave both copies on screen and on the service.
    func testRemovingOneCopyOfASongThatIsThereTwiceSendsNothing() async throws {
        let api = MoveMockAPI()
        api.edits = [.reorderPlaylistTracks, .removeFromPlaylist]
        api.names = ["One", "Two", "One", "Four"]
        let viewModel = await makeViewModel(api)
        let rows = shownRows(viewModel)
        XCTAssertEqual(rows.map(\.title), ["One", "Two", "One", "Four"])

        XCTAssertTrue(viewModel.removalTakesOtherCopies(of: [rows[0]], fromPlaylist: "pl1"))
        await viewModel.startRemovingRowsFromPlaylist([rows[0]], playlistID: "pl1", playlistName: "Mine").value
        let delete = try XCTUnwrap(viewModel.deleteKeyRemoval(of: [rows[2]], onPage: "pl1"))
        await viewModel.start(delete).value
        await viewModel.moveRowsBetweenPlaylists([rows[2]], from: "pl1", to: "pl2", destinationName: "Other")

        XCTAssertTrue(api.removals.isEmpty)
        XCTAssertTrue(api.adds.isEmpty)
        XCTAssertEqual(shownRows(viewModel).map(\.title), ["One", "Two", "One", "Four"])
        XCTAssertEqual(viewModel.trackMutationToast?.text, SpotiglassL10n.string("playlist.mutation.otherCopiesStay"))
    }

    /// The same song twice in a row (A, A, B) and only the first copy picked (#1140). Spotify can't
    /// tell the copies apart, so if the first one went elsewhere meanwhile, a removal of position 0
    /// would take the copy I didn't pick. Wax doesn't offer it: Delete and Remove send nothing.
    func testRemovingTheFirstOfTwoCopiesInARowSendsNothing() async throws {
        let api = MoveMockAPI()
        api.edits = [.reorderPlaylistTracks, .removeFromPlaylist]
        api.names = ["One", "One", "Two"]
        let viewModel = await makeViewModel(api)
        let rows = shownRows(viewModel)
        XCTAssertEqual(rows.map(\.title), ["One", "One", "Two"])
        // Meanwhile the first copy goes on another device.
        api.names = ["One", "Two"]

        XCTAssertTrue(viewModel.removalTakesOtherCopies(of: [rows[0]], fromPlaylist: "pl1"))
        let delete = try XCTUnwrap(viewModel.deleteKeyRemoval(of: [rows[0]], onPage: "pl1"))
        await viewModel.start(delete).value
        await viewModel.startRemovingRowsFromPlaylist([rows[0]], playlistID: "pl1", playlistName: "Mine").value

        XCTAssertTrue(api.removals.isEmpty, "\(api.removals)")
        XCTAssertEqual(api.names, ["One", "Two"])
        XCTAssertEqual(shownRows(viewModel).map(\.title), ["One", "One", "Two"])
        XCTAssertEqual(viewModel.trackMutationToast?.text, SpotiglassL10n.string("playlist.mutation.otherCopiesStay"))
    }

    /// Both copies selected: nothing is left behind that Spotify would take, so they go, and a
    /// song that is there once still goes alone.
    func testRemovingEveryCopyOfASongStillGoesThrough() async {
        let api = MoveMockAPI()
        api.edits = [.reorderPlaylistTracks, .removeFromPlaylist]
        api.names = ["One", "Two", "One", "Four"]
        let viewModel = await makeViewModel(api)
        let rows = shownRows(viewModel)
        XCTAssertFalse(viewModel.removalTakesOtherCopies(of: [rows[1]], fromPlaylist: "pl1"))

        await viewModel.startRemovingRowsFromPlaylist(
            [rows[0], rows[2]], playlistID: "pl1", playlistName: "Mine"
        ).value

        XCTAssertEqual(api.removals, [[MusicPlaylistTrackRemoval(uri: "spotify:track:t1", positions: [0, 2])]])
        XCTAssertEqual(shownRows(viewModel).map(\.title), ["Two", "Four"])
    }

    /// Both copies moved, but only the first reached the destination before the add failed (a
    /// batch boundary between them), and meanwhile I opened another playlist. Taking the first
    /// out of the source would take the second too, which never reached the destination: the
    /// song stays in both, nothing leaves the source, and the note says so instead of asking me
    /// to move the rest again (which would add the song a second time).
    func testAPartialMoveDoesNotTakeOutACopyThatStayedBehind() async {
        let api = MoveMockAPI()
        api.edits = [.reorderPlaylistTracks, .removeFromPlaylist]
        api.names = ["One", "Two", "One", "Four"]
        api.addError = MusicLibraryPartialEditError(
            step: "add to playlist", completed: 1, total: 2, underlying: URLError(.notConnectedToInternet))
        let viewModel = await makeViewModel(api)
        let rows = shownRows(viewModel)
        api.whileAdding = { await viewModel.selectPlaylist(id: "pl2") }

        await viewModel.moveRowsBetweenPlaylists([rows[0], rows[2]], from: "pl1", to: "pl2", destinationName: "Other")

        XCTAssertEqual(api.adds.count, 1)
        XCTAssertTrue(api.removals.allSatisfy(\.isEmpty), "\(api.removals)")
        XCTAssertEqual(api.names, ["One", "Two", "One", "Four"])
        XCTAssertEqual(
            viewModel.trackMutationToast?.text,
            SpotiglassL10n.format("playlist.mutation.partialMoveKeptCopies", Int64(1), Int64(2), "Other"))
    }

    /// The same with the source still open: nothing is left to move again, so neither copy stays
    /// selected for a Move that would add the song a second time.
    func testAPartialMoveOnTheSamePageLeavesTheKeptCopiesUnselected() async {
        let api = MoveMockAPI()
        api.edits = [.reorderPlaylistTracks, .removeFromPlaylist]
        api.names = ["One", "Two", "One", "Four"]
        api.addError = MusicLibraryPartialEditError(
            step: "add to playlist", completed: 1, total: 2, underlying: URLError(.notConnectedToInternet))
        let viewModel = await makeViewModel(api)
        let rows = shownRows(viewModel)
        viewModel.selectedDetailTrackIDs = [rows[0].id, rows[2].id]

        await viewModel.moveRowsBetweenPlaylists([rows[0], rows[2]], from: "pl1", to: "pl2", destinationName: "Other")

        XCTAssertTrue(api.removals.allSatisfy(\.isEmpty), "\(api.removals)")
        XCTAssertEqual(shownRows(viewModel).map(\.title), ["One", "Two", "One", "Four"])
        XCTAssertEqual(viewModel.selectedDetailTrackIDs, [])
    }

    /// The report (#1157): a partial move where a collaborator reordered the source while the
    /// add waited. One (kept in both, #1154) and Two reached the destination; the other One and
    /// Three didn't. Three isn't where it was counted to be any more, so the rows left out can't
    /// be selected again, and the old selection must not stay either: it holds One, which a
    /// second Move would add to the destination again.
    func testAPartialMoveWhoseRowsChangedLeavesNothingThatWentInSelected() async {
        let api = MoveMockAPI()
        api.edits = [.reorderPlaylistTracks, .removeFromPlaylist]
        api.names = ["One", "Two", "One", "Three", "Four"]
        api.addError = MusicLibraryPartialEditError(
            step: "add to playlist", completed: 2, total: 4, underlying: URLError(.notConnectedToInternet))
        let viewModel = await makeViewModel(api)
        let rows = shownRows(viewModel)
        let moving = Array(rows.prefix(4))
        viewModel.selectedDetailTrackIDs = Set(moving.map(\.id))
        api.whileAdding = { api.names.swapAt(3, 4) }

        await viewModel.moveRowsBetweenPlaylists(moving, from: "pl1", to: "pl2", destinationName: "Other")

        XCTAssertEqual(api.adds, [moving.compactMap(\.playableURI)])
        XCTAssertEqual(api.removals, [[MusicPlaylistTrackRemoval(uri: "spotify:track:t2", positions: [1])]])
        XCTAssertEqual(shownRows(viewModel).map(\.title), ["One", "One", "Four", "Three"])
        XCTAssertEqual(viewModel.selectedDetailTrackIDs, [])
        XCTAssertEqual(
            viewModel.trackMutationToast?.text,
            SpotiglassL10n.format("playlist.mutation.partialMoveKeptCopies", Int64(2), Int64(4), "Other"))
    }

    /// A long playlist shows its first rows a moment before the rest: a copy further down still
    /// counts.
    func testACopyBelowTheFirstRowsShownStillCounts() async throws {
        let api = MoveMockAPI()
        api.edits = [.reorderPlaylistTracks, .removeFromPlaylist]
        api.names = ["One", "Two", "One", "Four"]
        let viewModel = await makeViewModel(api)
        let rows = shownRows(viewModel)
        guard case .playlist(let detail)? = viewModel.detailState.currentValue else { return XCTFail("no playlist") }
        viewModel.completeRowsOnScreen = (viewModel.detailSession, "pl1", rows)
        viewModel.detailState = .loaded(
            .playlist(PlaylistDetailViewModel(playlist: detail.playlist, tracks: Array(rows.prefix(2)))))

        XCTAssertTrue(viewModel.removalTakesOtherCopies(of: [rows[0]], fromPlaylist: "pl1"))
    }

    /// A service that takes out only the copy it is given (Apple Music) keeps offering it.
    func testAServiceThatRemovesOneCopyStillRemovesIt() async {
        let api = MoveMockAPI()
        api.edits = [.reorderPlaylistTracks, .removeFromPlaylist, .removeOneCopy]
        api.names = ["One", "Two", "One", "Four"]
        let viewModel = await makeViewModel(api)
        let rows = shownRows(viewModel)
        XCTAssertFalse(viewModel.removalTakesOtherCopies(of: [rows[0]], fromPlaylist: "pl1"))

        await viewModel.startRemovingRowsFromPlaylist([rows[0]], playlistID: "pl1", playlistName: "Mine").value

        XCTAssertEqual(api.removals, [[MusicPlaylistTrackRemoval(uri: "spotify:track:t1", positions: [0])]])
        XCTAssertEqual(shownRows(viewModel).map(\.title), ["Two", "One", "Four"])
    }
}

/// A Spotify-like service with one playlist of mine to move songs out of and one to move them
/// into. Each edit gives the playlist a new snapshot.
private final class MoveMockAPI: MusicBrowsingProvider, @unchecked Sendable {
    var edits: MusicLibraryEdits = [.reorderPlaylistTracks]
    var playlists = [
        MusicPlaylistSummary(
            id: "pl1", name: "Mine", ownerID: "me", ownerName: "Me", imageURL: nil, trackCount: 4,
            snapshotID: "snap-1"),
        MusicPlaylistSummary(
            id: "pl2", name: "Other", ownerID: "me", ownerName: "Me", imageURL: nil, trackCount: 0,
            snapshotID: "other-1"),
    ]
    var reorderGate: LibraryEditsGate?
    var removalGate: LibraryEditsGate?
    /// The source playlist on the service.
    var names = ["One", "Two", "Three", "Four"]
    private var snapshot = 1
    private(set) var reorders: [MusicPlaylistReorder] = []
    private(set) var adds: [[String]] = []
    private(set) var removals: [[MusicPlaylistTrackRemoval]] = []
    private(set) var removalSnapshots: [String?] = []

    var supportedLibraryEdits: MusicLibraryEdits { edits }

    func reorderPlaylistTracks(playlistID: String, reorder: MusicPlaylistReorder, snapshotID: String?) async throws
        -> String?
    {
        await reorderGate?.wait()
        reorders.append(reorder)
        names = reorder.order.map { names[$0] }
        snapshot += 1
        return "snap-\(snapshot)"
    }

    /// Thrown after the add is recorded: the destination got some of the songs (#596).
    var addError: Error?
    /// Runs while the add waits for the service, as the user would meanwhile.
    var whileAdding: (@MainActor () async -> Void)?

    func addTracksToPlaylist(playlistID: String, uris: [String]) async throws -> String? {
        adds.append(uris)
        await whileAdding?()
        if let addError { throw addError }
        return "other-\(adds.count + 1)"
    }

    func removeTracksFromPlaylist(
        playlistID: String, items: [MusicPlaylistTrackRemoval], snapshotID: String?
    ) async throws -> String? {
        await removalGate?.wait()
        removals.append(items)
        removalSnapshots.append(snapshotID)
        let positions = Set(items.flatMap(\.positions))
        names = names.enumerated().filter { !positions.contains($0.offset) }.map(\.element)
        snapshot += 1
        return "snap-\(snapshot)"
    }

    func currentUserPlaylists(limit: Int) async throws -> [MusicPlaylistSummary] { playlists }
    func playlistTracks(playlistID: String, limit: Int, maxPages: Int) async throws -> [MusicPlaylistTrackItem] {
        guard playlistID == "pl1" else { return [] }
        return names.enumerated().map { position, name in
            let number = ["One", "Two", "Three", "Four"].firstIndex(of: name).map { $0 + 1 } ?? 0
            let track = MusicTrack(
                id: "t\(number)", name: name, artists: ["Artist"], albumArtworkURL: nil, durationMilliseconds: 1000,
                isExplicit: false, isPlayable: true, linkedFromID: nil, uri: "spotify:track:t\(number)"
            )
            // A second copy of a song is its own row, as Spotify's rows are (#1139).
            let copy = names[..<position].filter { $0 == name }.count
            return MusicPlaylistTrackItem(id: copy == 0 ? "t\(number)" : "t\(number):\(copy)", content: .track(track))
        }
    }
    func currentUserSavedTracks(limit: Int, maxPages: Int?) async throws -> MusicSavedTracksResult {
        MusicSavedTracksResult(tracks: [], totalAvailable: 0)
    }
    func currentUserProfile() async throws -> MusicUserProfile {
        MusicUserProfile(id: "me", displayName: nil, country: nil)
    }
    func artist(id: String, cacheMode: MusicRequestCacheMode) async throws -> MusicArtistDetail {
        throw AppleMusicBrowsingError.notFound
    }
    func artistCached(id: String, cacheMode: MusicRequestCacheMode) async throws -> MusicCachedResponse<
        MusicArtistDetail
    > {
        throw AppleMusicBrowsingError.notFound
    }
    func artistAlbumsCached(
        id: String,
        includeGroups: [MusicArtistAlbumGroup],
        limit: Int,
        cacheMode: MusicRequestCacheMode
    ) async throws -> MusicCachedResponse<[MusicArtistAlbum]> {
        MusicCachedResponse(value: [], isStale: false)
    }
    func artistAlbumsPage(
        id: String,
        includeGroups: [MusicArtistAlbumGroup],
        limit: Int,
        offset: Int,
        nextURL: URL?,
        cacheMode: MusicRequestCacheMode
    ) async throws -> MusicArtistAlbumsPage {
        MusicArtistAlbumsPage(items: [], next: nil)
    }
    func search(query: String, limit: Int) async throws -> MusicSearchResults {
        MusicSearchResults(tracks: [], artists: [], albums: [], playlists: [])
    }
    func albumTracks(albumID: String, market: String?, limit: Int) async throws -> [MusicTrack] { [] }
}
