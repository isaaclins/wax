import AppKit
import SwiftUI
import ViewInspector
import XCTest

@testable import Spotiglass

/// The browser's library edits that only some providers offer (remove from playlist, delete
/// playlist, save album), and the URI rules that let Apple Music songs into the shared edits.
@MainActor
final class PlaylistBrowserLibraryEditsTests: XCTestCase {
    private let me = "apple-music-library"

    override func tearDown() {
        ViewTestHost.tearDownAll()
        super.tearDown()
    }

    private func playlist(_ id: String, _ name: String, owner: String? = nil) -> MusicPlaylistSummary {
        MusicPlaylistSummary(
            id: id, name: name, ownerID: owner ?? me, ownerName: "You", imageURL: nil, trackCount: 2,
            snapshotID: "applemusic")
    }

    private func row(_ id: String, position: Int) -> TrackRowViewModel {
        TrackRowViewModel(
            MusicPlaylistTrackItem(
                id: "\(position)-\(id)", content: .track(AppleMusicLibraryEditorTests.track(id: id, name: "Song \(id)"))
            ),
            listPosition: position
        )
    }

    private func makeViewModel(
        _ api: LibraryEditsMockAPI, albumStateRetryClock: any PlaybackClock = ContinuousClock()
    ) async -> PlaylistBrowserViewModel {
        let viewModel = PlaylistBrowserViewModel(
            api: api, cache: DisabledBrowsingCache(), albumStateRetryClock: albumStateRetryClock)
        await viewModel.load()
        return viewModel
    }

    // MARK: - Spotify stays as it was

    func testProvidersWithoutTheEditsOfferNoNewMenuItems() async {
        let api = LibraryEditsMockAPI(edits: [])
        api.playlists = [playlist("pl1", "Mine")]
        let viewModel = await makeViewModel(api)

        XCTAssertFalse(viewModel.canRemoveRows(fromPlaylist: "pl1"))
        XCTAssertFalse(viewModel.canDeletePlaylist(playlist("pl1", "Mine")))
        viewModel.requestPlaylistDeletion(playlist("pl1", "Mine"))
        XCTAssertNil(viewModel.playlistPendingDeletion)
        await viewModel.loadSavedAlbumState(for: "album")
        XCTAssertNil(viewModel.albumLibraryState(for: "album"))
        XCTAssertEqual(api.calls, [])
    }

    func testSpotifyURIRulesAreUnchangedAndAppleMusicSongsJoinThem() {
        XCTAssertEqual(LibraryEditableTrackURI.trackID("spotify:track:abc"), "abc")
        XCTAssertEqual(LibraryEditableTrackURI.trackID("applemusic:song:i.9"), "i.9")
        XCTAssertNil(LibraryEditableTrackURI.trackID("spotify:episode:abc"))
        XCTAssertNil(LibraryEditableTrackURI.trackID("spotify:local:a:b:c:1"))
        XCTAssertNil(LibraryEditableTrackURI.trackID("applemusic:music-video:1"))
        XCTAssertNil(LibraryEditableTrackURI.trackID("spotify:track:"))
        XCTAssertNil(LibraryEditableTrackURI.trackID(nil))
    }

    // MARK: - Remove from playlist

    func testRemoveFromPlaylistSendsPositionsAndReloadsTheList() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.playlists = [playlist("-1", "Spotiglass test")]
        let viewModel = await makeViewModel(api)
        XCTAssertTrue(viewModel.canRemoveRows(fromPlaylist: "-1"))
        XCTAssertFalse(viewModel.canRemoveRows(fromPlaylist: SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID))

        await viewModel.removeRowsFromPlaylist(
            [row("-30", position: 2)], playlistID: "-1", playlistName: "Spotiglass test")

        XCTAssertEqual(api.removals.map(\.uri), ["applemusic:song:-30"])
        XCTAssertEqual(api.removals.map(\.positions), [[1]])
        XCTAssertEqual(
            viewModel.trackMutationToast?.text,
            SpotiglassL10n.format("playlist.mutation.removedFromPlaylist", Int64(1), "Spotiglass test"))
    }

    func testRemoveFromSomeoneElsesPlaylistIsNotOffered() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.playlists = [playlist("pl.apple", "Today's Hits", owner: "Apple Music")]
        let viewModel = await makeViewModel(api)
        XCTAssertFalse(viewModel.canRemoveRows(fromPlaylist: "pl.apple"))
        XCTAssertFalse(viewModel.canDeletePlaylist(playlist("pl.apple", "Today's Hits", owner: "Apple Music")))
    }

    func testAFailedRemovalShowsTheProvidersOneLineHint() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.playlists = [playlist("-1", "Spotiglass test")]
        api.error = AppleMusicLibraryEditError.musicControlDenied
        let viewModel = await makeViewModel(api)

        await viewModel.removeRowsFromPlaylist(
            [row("-30", position: 1)], playlistID: "-1", playlistName: "Spotiglass test")

        XCTAssertEqual(
            viewModel.trackMutationToast?.text, SpotiglassL10n.string("appleMusic.edit.error.musicControlDenied"))
    }

    /// A removal whose rows aren't on screen (the playlist isn't open, or its list is still
    /// reading its rows) leaves them to the service's answer: a refusal keeps the songs selected,
    /// as before #1121.
    func testARefusedRemovalOfRowsNotOnScreenKeepsTheSelection() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.playlists = [playlist("-1", "Spotiglass test")]
        api.error = AppleMusicLibraryEditError.musicControlDenied
        let viewModel = await makeViewModel(api)
        let song = row("-30", position: 1)
        viewModel.selectedDetailTrackIDs = [song.id]

        await viewModel.removeRowsFromPlaylist([song], playlistID: "-1", playlistName: "Spotiglass test")

        XCTAssertEqual(viewModel.selectedDetailTrackIDs, [song.id])
        XCTAssertTrue(viewModel.playlistsSavingRemoval.isEmpty)
    }

    // MARK: - The Delete key (#1066)

    /// The report: songs selected in my own playlist, Delete pressed, nothing happened. The
    /// playlist page's list now has a Delete, and it takes the selected songs out as the menu's
    /// Remove does: one removal, the same message.
    func testDeleteOnSelectedSongsOfMyPlaylistRemovesThem() async throws {
        let api = LibraryEditsMockAPI(edits: .all)
        let mine = playlist("-1", "Spotiglass test")
        api.playlists = [mine]
        let viewModel = await makeViewModel(api)
        let rows = [row("-10", position: 1), row("-20", position: 2), row("-30", position: 3)]
        let detail = PlaylistDetailViewModel(playlist: PlaylistRowViewModel(mine), tracks: rows)

        let delete = try XCTUnwrap(
            try listDelete(onPageOf: detail, viewModel: viewModel), "my playlist's list has no Delete")
        delete([rows[2].id, rows[0].id], false)

        let happened = await AppKitTestSupport.settle(until: { viewModel.trackMutationToast != nil })
        XCTAssertTrue(happened, "Delete removed nothing from my playlist")
        XCTAssertEqual(api.calls.filter { $0.hasPrefix("removeTracks") }, ["removeTracks(-1)"])
        XCTAssertEqual(api.removals.map(\.uri), ["applemusic:song:-10", "applemusic:song:-30"])
        XCTAssertEqual(api.removals.map(\.positions), [[0], [2]])
        XCTAssertEqual(
            viewModel.trackMutationToast?.text,
            SpotiglassL10n.format("playlist.mutation.removedFromPlaylist", Int64(2), "Spotiglass test"))
    }

    /// Delete pressed again while the first removal still waits for the service sends nothing: on
    /// Apple Music the same songs again would take out a second copy or report them missing, and
    /// other songs' positions count from an order the service doesn't have yet (#1121). The menu's
    /// Remove and Delete share the guard.
    func testASecondRemovalBeforeTheServiceAnswersSendsNothing() async throws {
        let api = LibraryEditsMockAPI(edits: .all)
        api.playlists = [playlist("-1", "Spotiglass test")]
        let gate = LibraryEditsGate()
        api.removeGate = gate
        let viewModel = await makeViewModel(api)
        let song = row("-30", position: 1)
        let removal = try XCTUnwrap(viewModel.deleteKeyRemoval(of: [song], onPage: "-1"))

        let first = Task { await viewModel.start(removal).value }
        let started = await AppKitTestSupport.settle(until: { viewModel.playlistsSavingRemoval.contains("-1") })
        XCTAssertTrue(started, "the first removal never started")
        await viewModel.start(removal).value
        await viewModel.removeRowsFromPlaylist([song], playlistID: "-1", playlistName: "Spotiglass test")
        await viewModel.removeRowsFromPlaylist(
            [row("-40", position: 2)], playlistID: "-1", playlistName: "Spotiglass test")
        gate.open()
        await first.value

        XCTAssertEqual(api.removals.map(\.uri), ["applemusic:song:-30"], "a second removal went out meanwhile")
        XCTAssertTrue(viewModel.playlistsSavingRemoval.isEmpty)

        // Once it answered, the next Delete removes again.
        await viewModel.start(removal).value
        XCTAssertEqual(api.removals.count, 2)
    }

    /// A removal from one playlist still saving doesn't hold up another playlist: its positions
    /// don't depend on the first one, so Remove there goes out as before.
    func testARemovalFromAnotherPlaylistGoesOutWhileTheFirstSaves() async throws {
        let api = LibraryEditsMockAPI(edits: .all)
        api.playlists = [playlist("-1", "Spotiglass test"), playlist("-2", "Other")]
        let gate = LibraryEditsGate()
        api.removeGate = gate
        let viewModel = await makeViewModel(api)

        let first = viewModel.startRemovingRowsFromPlaylist(
            [row("-30", position: 1)], playlistID: "-1", playlistName: "Spotiglass test")
        let second = viewModel.startRemovingRowsFromPlaylist(
            [row("-40", position: 1)], playlistID: "-2", playlistName: "Other")
        XCTAssertEqual(viewModel.playlistsSavingRemoval, ["-1", "-2"])
        gate.open()
        await first.value
        await second.value

        XCTAssertEqual(Set(api.removals.map(\.uri)), ["applemusic:song:-30", "applemusic:song:-40"])
        XCTAssertTrue(viewModel.playlistsSavingRemoval.isEmpty)
    }

    /// #1122: a gate opened with several removals waiting (as in the test above) resumes them
    /// together off the main actor, and two recording at once sometimes crashed the test host
    /// ("Insufficient space allocated to copy array contents"). Many held edits released
    /// together all land in the record.
    func testEditsReleasedTogetherAreAllRecorded() async {
        let api = LibraryEditsMockAPI(edits: .all)
        let gate = LibraryEditsGate()
        api.removeGate = gate
        let count = 200

        await withTaskGroup(of: Void.self) { group in
            for index in 0..<count {
                group.addTask {
                    let item = MusicPlaylistTrackRemoval(uri: "applemusic:song:\(index)", positions: [index])
                    _ = try? await api.removeTracksFromPlaylist(playlistID: "-1", items: [item], snapshotID: nil)
                }
                group.addTask { try? await api.removeSavedTracks(ids: ["\(index)"]) }
            }
            await gate.waitUntilHolding(count * 2)
            gate.open()
        }

        XCTAssertEqual(api.removals.count, count)
        XCTAssertEqual(Set(api.removals.map(\.uri)).count, count)
        XCTAssertEqual(api.calls.count, count * 2)
    }

    /// Delete again in Liked Songs while the first removal still waits for the service sends
    /// nothing more (#1066).
    func testDeleteWhileALikedSongsRemovalRunsSendsNothingMore() async throws {
        let api = LibraryEditsMockAPI(edits: .all)
        let gate = LibraryEditsGate()
        api.removeGate = gate
        let viewModel = await makeViewModel(api)
        let song = row("699902614", position: 1)
        let removal = try XCTUnwrap(
            viewModel.deleteKeyRemoval(of: [song], onPage: SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID))

        let first = viewModel.start(removal)
        let started = await AppKitTestSupport.settle(until: { !viewModel.songRemovalsInFlight.isEmpty })
        XCTAssertTrue(started, "the removal never started")

        await viewModel.start(removal).value
        gate.open()
        await first.value

        XCTAssertNil(viewModel.pendingLibraryRemoval, "an unlike never asks (#1268)")
        XCTAssertEqual(api.calls.filter { $0.hasPrefix("removeSavedTracks") }, ["removeSavedTracks(699902614)"])
        XCTAssertTrue(viewModel.songRemovalsInFlight.isEmpty)
    }

    /// An album page has no Remove, so its list has no Delete: the key does nothing there.
    func testAnAlbumPageHasNoDelete() async throws {
        let viewModel = await makeViewModel(LibraryEditsMockAPI(edits: .all))
        let album = MusicPlaylistSummary(
            id: "album.1", name: "An Album", ownerID: me, ownerName: "Artist", imageURL: nil, trackCount: 1,
            snapshotID: "album-1")
        let detail = PlaylistDetailViewModel(playlist: PlaylistRowViewModel(album), tracks: [row("-10", position: 1)])

        XCTAssertNil(try listDelete(onPageOf: detail, viewModel: viewModel))
    }

    /// Delete does what the song menu's Remove offers on that page, and nothing where it offers none.
    func testDeleteFollowsWhatTheSongMenuOffersAsRemove() async throws {
        let api = LibraryEditsMockAPI(edits: .all)
        api.playlists = [playlist("-1", "Mine"), playlist("pl.apple", "Today's Hits", owner: "Apple Music")]
        let viewModel = await makeViewModel(api)
        let songs = [row("699902614", position: 1)]

        guard case .fromPlaylist(let removed, "-1") = viewModel.deleteKeyRemoval(of: songs, onPage: "-1") else {
            return XCTFail("Delete in my playlist isn't its Remove")
        }
        XCTAssertEqual(removed.map(\.id), songs.map(\.id))
        XCTAssertNil(viewModel.deleteKeyRemoval(of: songs, onPage: "pl.apple"), "someone else's playlist")
        XCTAssertNil(viewModel.deleteKeyRemoval(of: songs, onPage: nil), "a list that isn't a playlist")
        XCTAssertNil(viewModel.deleteKeyRemoval(of: [], onPage: "-1"), "nothing selected")

        // A provider that can't remove songs from playlists offers no Remove: Delete stays quiet.
        let noEdits = await makeViewModel(LibraryEditsMockAPI(edits: []))
        XCTAssertNil(noEdits.deleteKeyRemoval(of: songs, onPage: "-1"))
    }

    /// #1268: in Liked Songs Delete and ⌘Delete are Remove from Liked Songs, and neither asks:
    /// an unlike takes the songs only out of Liked Songs, also in Apple Music (`.all` edits).
    func testDeleteInLikedSongsRemovesWithoutAsking() async throws {
        for withCommand in [false, true] {
            let api = LibraryEditsMockAPI(edits: .all)
            let viewModel = await makeViewModel(api)
            let song = row("699902614", position: 1)
            let liked = PlaylistDetailViewModel(
                playlist: PlaylistRowViewModel(likedSongsOwnerName: "You", totalTrackCount: 1, artworkURL: nil),
                tracks: [song])

            let delete = try XCTUnwrap(
                try listDelete(onPageOf: liked, viewModel: viewModel), "Liked Songs has no Delete")
            delete([song.id], withCommand)

            let happened = await AppKitTestSupport.settle(until: { viewModel.trackMutationToast != nil })
            XCTAssertTrue(happened, "Delete in Liked Songs removed nothing, ⌘: \(withCommand)")
            XCTAssertNil(viewModel.pendingLibraryRemoval, "Delete asked first, ⌘: \(withCommand)")
            XCTAssertEqual(api.calls.filter { $0.hasPrefix("removeSavedTracks") }, ["removeSavedTracks(699902614)"])
            XCTAssertEqual(
                viewModel.trackMutationToast?.text,
                SpotiglassL10n.format("playlist.mutation.removedFromLikedSongs", Int64(1)))
        }
    }

    /// In my own playlist ⌘Delete is Delete: the same single removal.
    func testCommandDeleteInMyPlaylistDoesWhatDeleteDoes() async throws {
        let api = LibraryEditsMockAPI(edits: .all)
        let mine = playlist("-1", "Spotiglass test")
        api.playlists = [mine]
        let viewModel = await makeViewModel(api)
        let rows = [row("-10", position: 1), row("-20", position: 2)]
        let detail = PlaylistDetailViewModel(playlist: PlaylistRowViewModel(mine), tracks: rows)

        let delete = try XCTUnwrap(try listDelete(onPageOf: detail, viewModel: viewModel))
        delete([rows[1].id], true)

        let happened = await AppKitTestSupport.settle(until: { viewModel.trackMutationToast != nil })
        XCTAssertTrue(happened, "⌘Delete removed nothing from my playlist")
        XCTAssertEqual(api.calls.filter { $0.hasPrefix("removeTracks") }, ["removeTracks(-1)"])
        XCTAssertEqual(api.removals.map(\.uri), ["applemusic:song:-20"])
        XCTAssertNil(viewModel.pendingLibraryRemoval)
    }

    /// Only ⌘ with Delete is ⌘Delete: Delete alone keeps its question, and ⇧⌘ or ⌥⌘ with Delete
    /// remove nothing.
    func testOnlyCommandAloneWithDeleteRemovesWithoutAsking() throws {
        func delete(_ flags: NSEvent.ModifierFlags, code: UInt16 = 51) throws -> NSEvent {
            try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                    context: nil, characters: "\u{7F}", charactersIgnoringModifiers: "\u{7F}", isARepeat: false,
                    keyCode: code))
        }
        XCTAssertTrue(TrackListSelectionShortcuts.isCommandDelete(try delete(.command)))
        XCTAssertTrue(TrackListSelectionShortcuts.isCommandDelete(try delete([.command, .capsLock])))
        XCTAssertFalse(TrackListSelectionShortcuts.isCommandDelete(try delete([])))
        XCTAssertFalse(TrackListSelectionShortcuts.isCommandDelete(try delete([.command, .shift])))
        XCTAssertFalse(TrackListSelectionShortcuts.isCommandDelete(try delete([.command, .option])))
        XCTAssertFalse(TrackListSelectionShortcuts.isCommandDelete(try delete(.command, code: 117)), "forward delete")
    }

    /// The Delete the playlist page gives its song list (`nil` for none), as the list runs it on
    /// the selected songs when the key is pressed.
    private func listDelete(
        onPageOf detail: PlaylistDetailViewModel, viewModel: PlaylistBrowserViewModel
    ) throws -> ((Set<String>, Bool) -> Void)? {
        let pins = PinnedItemsStore(cache: InMemoryPinnedItemsCache())
        pins.bind(userID: "delete-key-tests")
        let view = PlaylistDetailContent(
            detail: detail, playTrack: { _ in }, playback: .nothingPlaying, togglePlayPause: {},
            hasPlaybackDevice: false, addToQueue: { _ in }, openArtist: { _ in }, browserViewModel: viewModel
        )
        .pinnedItemsStore(pins)
        ViewTestHost.host(view, size: CGSize(width: 720, height: 520))
        let delete = try view.inspect().find(
            TrackListView<PlaybackValueReader<TrackRowPlaybackMark, TrackListRow>>.self
        )
        .actualView().deleteSelection
        return delete.map { delete in { ids, withoutAsking in delete(ids, withoutAsking)?.apply() } }
    }

    // MARK: - Spotify (#1091)

    private func spotifyPlaylist(_ id: String, owner: String, collaborative: Bool = false) -> MusicPlaylistSummary {
        MusicPlaylistSummary(
            id: id, name: "Road trip", ownerID: owner, ownerName: owner, imageURL: nil, trackCount: 3,
            // Spotify lists every playlist with its description, empty here (#1178).
            snapshotID: "snapshot-1", isCollaborative: collaborative, description: "")
    }

    private func spotifyViewModel(
        _ httpClient: QueueHTTPClient, playlists: [MusicPlaylistSummary],
        editPermissions: (any MusicLibraryEditPermissions)? = nil
    ) -> PlaylistBrowserViewModel {
        let client = SpotifyAPIClient(
            tokenProvider: StaticSpotifyAccessTokenProvider(token: "token"), httpClient: httpClient)
        let viewModel = PlaylistBrowserViewModel(
            api: client, cache: DisabledBrowsingCache(), editPermissions: editPermissions)
        viewModel.currentUserID = "spotify-me"
        viewModel.playlistsByID = Dictionary(uniqueKeysWithValues: playlists.map { ($0.id, $0) })
        return viewModel
    }

    /// The report: songs selected in my own Spotify playlist, Delete pressed, nothing happened,
    /// and the song menu had no Remove. Delete now sends the removal to Spotify, by position and
    /// with the playlist's snapshot, and says so with the same message as Apple Music.
    func testDeleteOnSelectedSongsOfMySpotifyPlaylistRemovesThem() async throws {
        let http = QueueHTTPClient([.json(#"{"snapshot_id":"snapshot-1"}"#), .json(#"{"snapshot_id":"snapshot-2"}"#)])
        let mine = spotifyPlaylist("pl-mine", owner: "spotify-me")
        let viewModel = spotifyViewModel(http, playlists: [mine])
        let rows = TrackRowViewModel.numberedPlaylistRows(
            ["a", "b", "c"].map { PlaylistBrowsingTestFixtures.track(id: $0) })
        let detail = PlaylistDetailViewModel(playlist: PlaylistRowViewModel(mine), tracks: rows)

        let delete = try XCTUnwrap(
            try listDelete(onPageOf: detail, viewModel: viewModel), "my Spotify playlist's list has no Delete")
        delete([rows[0].id, rows[2].id], false)

        let happened = await AppKitTestSupport.settle(until: { viewModel.trackMutationToast != nil })
        XCTAssertTrue(happened, "Delete removed nothing from my Spotify playlist")
        XCTAssertEqual(http.requests.count, 2, "the playlist's snapshot, then the removal")
        let request = try XCTUnwrap(http.requests.last)
        XCTAssertEqual(request.httpMethod, "DELETE")
        XCTAssertEqual(request.url?.absoluteString, "https://api.spotify.com/v1/playlists/pl-mine/items")
        let body = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["snapshot_id"] as? String, "snapshot-1")
        let items = try XCTUnwrap(body["items"] as? [[String: Any]])
        XCTAssertEqual(Set(items.compactMap { $0["uri"] as? String }), ["spotify:track:a", "spotify:track:c"])
        XCTAssertEqual(Set(items.compactMap { ($0["positions"] as? [Int])?.first }), [0, 2])
        XCTAssertEqual(
            viewModel.trackMutationToast?.text,
            SpotiglassL10n.format("playlist.mutation.removedFromPlaylist", Int64(2), "Road trip"))
        XCTAssertEqual(viewModel.playlistsByID["pl-mine"]?.snapshotID, "snapshot-2")
    }

    /// The rows on screen were read at one snapshot and a library refresh put a newer one in the
    /// sidebar: their positions only hold at the first, so the removal names that one, as a
    /// reorder does (Spotify still has it).
    func testASpotifyRemovalNamesTheSnapshotOfTheRowsOnScreen() async throws {
        let http = QueueHTTPClient([.json(#"{"snapshot_id":"snapshot-1"}"#), .json(#"{"snapshot_id":"snapshot-3"}"#)])
        let shown = spotifyPlaylist("pl-mine", owner: "spotify-me")
        let viewModel = spotifyViewModel(http, playlists: [shown.with(snapshotID: "snapshot-newer")])
        let rows = TrackRowViewModel.numberedPlaylistRows(
            ["a", "b", "c"].map { PlaylistBrowsingTestFixtures.track(id: $0) })
        viewModel.detailState = .loaded(
            .playlist(PlaylistDetailViewModel(playlist: PlaylistRowViewModel(shown), tracks: rows)))

        await viewModel.removeRowsFromPlaylist([rows[1]], playlistID: "pl-mine", playlistName: "Road trip")

        let request = try XCTUnwrap(http.requests.last, "nothing was sent to Spotify")
        XCTAssertEqual(request.httpMethod, "DELETE")
        let body = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["snapshot_id"] as? String, "snapshot-1")
    }

    /// Remove is on my own playlists and the ones I collaborate on; someone else's playlist,
    /// Liked Songs and a playlist the browser doesn't know (Search, an album) have none.
    func testSpotifyOffersRemoveOnlyWhereIMayEditThePlaylist() {
        let viewModel = spotifyViewModel(
            QueueHTTPClient([]),
            playlists: [
                spotifyPlaylist("pl-mine", owner: "spotify-me"),
                spotifyPlaylist("pl-shared", owner: "friend", collaborative: true),
                spotifyPlaylist("pl-theirs", owner: "friend"),
            ])

        XCTAssertTrue(viewModel.canRemoveRows(fromPlaylist: "pl-mine"))
        XCTAssertTrue(viewModel.canRemoveRows(fromPlaylist: "pl-shared"))
        XCTAssertFalse(viewModel.canRemoveRows(fromPlaylist: "pl-theirs"))
        XCTAssertFalse(viewModel.canRemoveRows(fromPlaylist: SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID))
        XCTAssertFalse(viewModel.canRemoveRows(fromPlaylist: "album-or-search"))
        XCTAssertFalse(viewModel.canRemoveRows(fromPlaylist: nil))
        XCTAssertFalse(viewModel.supportedLibraryEdits.contains(.deletePlaylist))
    }

    /// A session authorized without the playlist-edit scope sends nothing and points at Reconnect,
    /// like adding to a playlist does, instead of Spotify's bare 403.
    func testASpotifyRemovalWithoutTheEditScopeSendsNothing() async {
        let http = QueueHTTPClient([])
        let mine = spotifyPlaylist("pl-mine", owner: "spotify-me")
        let viewModel = spotifyViewModel(
            http, playlists: [mine],
            editPermissions: SpotifyLibraryEditPermissions(
                scopes: StaticSpotifyScopeProvider(scopes: ["playlist-read-private"])))
        let rows = TrackRowViewModel.numberedPlaylistRows([PlaylistBrowsingTestFixtures.track(id: "a")])

        await viewModel.removeRowsFromPlaylist(rows, playlistID: "pl-mine", playlistName: "Road trip")

        XCTAssertTrue(http.requests.isEmpty)
        XCTAssertEqual(
            viewModel.trackMutationToast?.text, SpotiglassL10n.string("playlist.mutation.playlistRequiresReconnect"))
    }

    // MARK: - Delete playlist

    func testDeletingAPlaylistRemovesItFromTheSidebarAndLeavesItsPage() async {
        let api = LibraryEditsMockAPI(edits: .all)
        let doomed = playlist("-1", "Spotiglass test")
        api.playlists = [doomed, playlist("-2", "Italian")]
        let viewModel = await makeViewModel(api)
        await viewModel.selectSidebar(.playlist("-1"))

        viewModel.requestPlaylistDeletion(doomed)
        XCTAssertEqual(viewModel.playlistPendingDeletion, doomed)
        await viewModel.deletePlaylist(doomed)

        XCTAssertEqual(api.calls, ["deletePlaylist(-1)"])
        XCTAssertNil(viewModel.playlistPendingDeletion)
        XCTAssertEqual(viewModel.playlistState.currentValue?.map(\.id), ["-2"])
        XCTAssertEqual(viewModel.sidebarSelection, .home)
        XCTAssertEqual(
            viewModel.trackMutationToast?.text,
            SpotiglassL10n.format("playlist.mutation.deletedPlaylist", "Spotiglass test"))
    }

    /// A deleted playlist leaves the back history: back names the place
    /// before it and opens that, not "Playlist" and an unavailable page.
    func testBackSkipsADeletedPlaylist() async {
        let api = LibraryEditsMockAPI(edits: .all)
        let doomed = playlist("-1", "Spotiglass test")
        api.playlists = [doomed, playlist("-2", "Italian")]
        let viewModel = await makeViewModel(api)
        await viewModel.selectSidebar(.playlist("-2"))
        await viewModel.selectSidebar(.playlist("-1"))

        await viewModel.deletePlaylist(doomed)

        XCTAssertEqual(viewModel.sidebarSelection, .home)
        XCTAssertFalse(viewModel.backNavigationStack.contains(.sidebar(.playlist("-1"))))
        XCTAssertEqual(viewModel.backDestination, .sidebar(.playlist("-2")))
        XCTAssertEqual(viewModel.backDestination.map { viewModel.displayName(for: $0) }, "Italian")

        await viewModel.navigateBack()
        XCTAssertEqual(viewModel.sidebarSelection, .playlist("-2"))
    }

    /// Nor does Back to an album opened in it select its row, which is gone (#1377).
    func testBackToAnAlbumOpenedInADeletedPlaylistSelectsHome() async {
        let api = LibraryEditsMockAPI(edits: .all)
        let doomed = playlist("-1", "Spotiglass test")
        api.playlists = [doomed, playlist("-2", "Italian")]
        let viewModel = await makeViewModel(api)
        await viewModel.selectSidebar(.playlist("-1"))
        await viewModel.selectAlbum(id: "album", displayTitle: "Album", displaySubtitle: "Artist", artworkURL: nil)
        await viewModel.selectSidebar(.playlist("-2"))

        await viewModel.deletePlaylist(doomed)
        await viewModel.navigateBack()

        guard case .album("album", _, _, _)? = viewModel.currentNavigationTarget else {
            return XCTFail("the album isn't open")
        }
        XCTAssertEqual(viewModel.sidebarSelection, .home)
    }

    /// The same for a playlist deleted on another device, which a refresh finds gone. Its row would
    /// make the next refresh replace the album with Home.
    func testBackToAnAlbumOpenedInAPlaylistDeletedElsewhereSelectsHome() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.playlists = [playlist("-1", "Spotiglass test"), playlist("-2", "Italian")]
        let viewModel = await makeViewModel(api)
        await viewModel.selectSidebar(.playlist("-1"))
        await viewModel.selectAlbum(id: "album", displayTitle: "Album", displaySubtitle: "Artist", artworkURL: nil)

        api.playlists = [playlist("-2", "Italian")]
        await viewModel.refreshPlaylists(trigger: .automatic)
        XCTAssertEqual(viewModel.sidebarSelection, .home)
        // The sidebar reports its new row, which opens Home.
        await viewModel.selectSidebar(.home)
        await viewModel.navigateBack()
        XCTAssertEqual(viewModel.sidebarSelection, .home)

        let session = viewModel.detailSession
        await viewModel.refreshPlaylists(trigger: .automatic)
        guard case .album("album", _, _, _)? = viewModel.currentNavigationTarget else {
            return XCTFail("the album isn't open")
        }
        XCTAssertEqual(viewModel.detailSession, session)
    }

    /// The same for an album opened over the playlist's pin (#1395).
    func testBackToAnAlbumOpenedOverThePinOfADeletedPlaylistSelectsHome() async {
        let api = LibraryEditsMockAPI(edits: .all)
        let doomed = playlist("-1", "Spotiglass test")
        api.playlists = [doomed, playlist("-2", "Italian")]
        let viewModel = await makeViewModel(api)
        await viewModel.selectPlaylist(summary: doomed, openedFrom: .pinnedItem("playlist:-1"))
        await viewModel.selectAlbum(id: "album", displayTitle: "Album", displaySubtitle: "Artist", artworkURL: nil)
        await viewModel.selectSidebar(.playlist("-2"))

        await viewModel.deletePlaylist(doomed)
        await viewModel.navigateBack()

        guard case .album("album", _, _, _)? = viewModel.currentNavigationTarget else {
            return XCTFail("the album isn't open")
        }
        XCTAssertEqual(viewModel.navigation.sidebar.selection, .home)
    }

    /// Deleted on another device, the playlist keeps its pin, so Back selects that, and the next
    /// refresh leaves the album open (#1395).
    func testBackToAnAlbumOpenedOverThePinOfAPlaylistDeletedElsewhereSelectsThePin() async {
        let api = LibraryEditsMockAPI(edits: .all)
        let doomed = playlist("-1", "Spotiglass test")
        api.playlists = [doomed, playlist("-2", "Italian")]
        let viewModel = await makeViewModel(api)
        await viewModel.selectPlaylist(summary: doomed, openedFrom: .pinnedItem("playlist:-1"))
        await viewModel.selectAlbum(id: "album", displayTitle: "Album", displaySubtitle: "Artist", artworkURL: nil)
        await viewModel.selectSidebar(.playlist("-2"))

        api.playlists = [playlist("-2", "Italian")]
        await viewModel.refreshPlaylists(trigger: .automatic)
        await viewModel.navigateBack()
        XCTAssertEqual(viewModel.navigation.sidebar.selection, .pinnedItem("playlist:-1"))

        let session = viewModel.detailSession
        await viewModel.refreshPlaylists(trigger: .automatic)
        guard case .album("album", _, _, _)? = viewModel.currentNavigationTarget else {
            return XCTFail("the album isn't open")
        }
        XCTAssertEqual(viewModel.detailSession, session)
        XCTAssertEqual(viewModel.navigation.sidebar.selection, .pinnedItem("playlist:-1"))
    }

    /// Deleting a playlist while an artist opened from it is showing: back goes
    /// to the place before the playlist, and the title follows instead of
    /// keeping the deleted playlist's name.
    func testDeletingThePlaylistBehindTheCurrentPageLeavesTheTitleToo() async {
        let api = LibraryEditsMockAPI(edits: .all)
        let doomed = playlist("-1", "Spotiglass test")
        api.playlists = [doomed, playlist("-2", "Italian")]
        let viewModel = await makeViewModel(api)
        await viewModel.selectSidebar(.home)
        await viewModel.selectSidebar(.playlist("-1"))
        await viewModel.selectArtist(id: "artist-bonobo", origin: .extend, displayName: "Bonobo")

        await viewModel.deletePlaylist(doomed)

        XCTAssertEqual(viewModel.backDestination, .sidebar(.home))
        XCTAssertFalse(viewModel.breadcrumbPath.contains { $0.kind == .playlist(id: "-1") })
        await viewModel.navigateBack()
        XCTAssertEqual(viewModel.sidebarSelection, .home)
        XCTAssertNotEqual(
            BrowserToolbarPresentation.windowTitle(
                for: viewModel.breadcrumbPath, selection: viewModel.sidebarSelection), "Spotiglass test")
        XCTAssertEqual(
            BrowserToolbarPresentation.windowTitle(
                for: viewModel.breadcrumbPath, selection: viewModel.sidebarSelection),
            ViewTestHost.localizedString("browser.home")
        )
    }

    func testAFailedDeletionKeepsThePlaylist() async {
        let api = LibraryEditsMockAPI(edits: .all)
        let doomed = playlist("-1", "Spotiglass test")
        api.playlists = [doomed]
        api.error = AppleMusicLibraryEditError.notInMusicYet
        let viewModel = await makeViewModel(api)

        await viewModel.deletePlaylist(doomed)

        XCTAssertEqual(viewModel.playlistState.currentValue?.map(\.id), ["-1"])
        XCTAssertEqual(viewModel.trackMutationToast?.text, SpotiglassL10n.string("appleMusic.edit.error.notInMusicYet"))
    }

    // MARK: - An album page's library marks (#668)

    /// Opens album 1440 with three songs; `saved` come with the "In your library" mark.
    private func openAlbum(
        _ api: LibraryEditsMockAPI, saved: Set<String>, uriPrefix: String = "applemusic:song:"
    ) async -> PlaylistBrowserViewModel {
        api.albumTracksByID["1440"] = ["101", "102", "103"].map { id in
            var track = AppleMusicLibraryEditorTests.track(id: id, name: "Song \(id)")
            track = MusicTrack(
                id: track.id, name: track.name, artists: track.artists, albumArtworkURL: nil,
                durationMilliseconds: track.durationMilliseconds, isExplicit: false, isPlayable: true,
                linkedFromID: nil, uri: uriPrefix + id)
            track.isInLibrary = saved.contains(id)
            return track
        }
        let viewModel = await makeViewModel(api)
        await viewModel.selectAlbum(
            id: "1440", displayTitle: "Computer World", displaySubtitle: "Kraftwerk", artworkURL: nil)
        return viewModel
    }

    private func markedSongs(_ viewModel: PlaylistBrowserViewModel) -> [String] {
        PlaylistBrowsingTestFixtures.playlistTracks(viewModel.detailState).filter(\.isInLibrary).map(\.title)
    }

    private func albumRow(_ viewModel: PlaylistBrowserViewModel, _ title: String) throws -> TrackRowViewModel {
        try XCTUnwrap(PlaylistBrowsingTestFixtures.playlistTracks(viewModel.detailState).first { $0.title == title })
    }

    /// Right-click a song on the open album page and like it: its check shows at once, where it
    /// stayed as loaded until the album opened again. An unlike leaves the song in the library
    /// (#1268), so its check stays.
    func testALikeOnAnAlbumPageChecksTheSongAtOnceAndAnUnlikeKeepsTheCheck() async throws {
        let api = LibraryEditsMockAPI(edits: .all)
        let viewModel = await openAlbum(api, saved: ["101"])
        XCTAssertEqual(markedSongs(viewModel), ["Song 101"])

        await viewModel.favoriteRows([try albumRow(viewModel, "Song 102")])

        XCTAssertEqual(api.calls.last, "saveTracks(102)")
        XCTAssertEqual(markedSongs(viewModel), ["Song 101", "Song 102"])

        await viewModel.unfavoriteRows([try albumRow(viewModel, "Song 101")])

        XCTAssertEqual(api.calls.last, "removeSavedTracks(101)")
        XCTAssertEqual(markedSongs(viewModel), ["Song 101", "Song 102"])
        XCTAssertEqual(viewModel.savedTrackState(for: "101"), false, "the heart shows the unlike")
    }

    /// The heart likes a song while its album page is open, and that page's song menu unlikes it
    /// before the like came back (#989): the unlike goes out last and wins. The like put the song
    /// in the library and the unlike leaves it there (#1268), so the page's check stays on.
    func testAHeartLikeThenASongMenuUnlikeOnTheAlbumPageEndsUnlikedAndChecked() async throws {
        let api = LibraryEditsMockAPI(edits: .all)
        let viewModel = await openAlbum(api, saved: [])
        api.knownStatuses["102"] = false
        let hub = LikedSongsHub { $0 == .appleMusic ? api : nil }
        viewModel.followLikedSongs(hub, service: .appleMusic)
        let gate = LibraryEditsGate()
        api.saveGate = gate
        let key = LikedSongsHub.Key(service: .appleMusic, id: "102")

        let liking = Task { await hub.toggle(key) }
        await settle { hub.isLiked(key) == true }
        let row = try albumRow(viewModel, "Song 102")
        let removing = Task { await viewModel.unfavoriteRows([row]) }
        await settle { hub.isLiked(key) == false }
        gate.open()
        await liking.value
        await removing.value
        await settle { false }

        XCTAssertEqual(api.calls, ["saveTracks(102)", "removeSavedTracks(102)"])
        XCTAssertEqual(hub.isLiked(key), false)
        XCTAssertEqual(markedSongs(viewModel), ["Song 102"])
    }

    /// Add to Liked Songs twice on an album page's unchecked song, the second while the first
    /// is on its way (#989); the first fails, the second goes through. The first's failure takes
    /// the check off, and the second's success puts it back.
    func testASecondSongMenuLikeThatGoesThroughAfterAFailedOneKeepsTheCheck() async throws {
        let api = LibraryEditsMockAPI(edits: .all)
        let viewModel = await openAlbum(api, saved: [])
        let hub = LikedSongsHub { $0 == .appleMusic ? api : nil }
        viewModel.followLikedSongs(hub, service: .appleMusic)
        let gate = LibraryEditsGate()
        api.saveGate = gate
        api.saveOutcomes = [URLError(.notConnectedToInternet), nil]
        let key = LikedSongsHub.Key(service: .appleMusic, id: "102")

        let row = try albumRow(viewModel, "Song 102")
        let first = Task { await viewModel.favoriteRows([row]) }
        await settle { hub.isLiked(key) == true }
        let second = Task { await viewModel.favoriteRows([row]) }
        await settle { false }
        gate.open()
        await first.value
        await second.value
        await settle { false }

        XCTAssertEqual(api.calls, ["saveTracks(102)"])
        XCTAssertEqual(markedSongs(viewModel), ["Song 102"])
        XCTAssertEqual(hub.isLiked(key), true)
    }

    /// Lets the main actor run what an edit scheduled (a window takes in a change on a task).
    private func settle(until condition: () -> Bool) async {
        for _ in 0..<200 where !condition() {
            await Task.yield()
        }
    }

    func testAFailedSaveLeavesTheAlbumPagesChecksAsTheyWere() async throws {
        let api = LibraryEditsMockAPI(edits: .all)
        let viewModel = await openAlbum(api, saved: ["101"])
        api.error = URLError(.notConnectedToInternet)

        await viewModel.favoriteRows([try albumRow(viewModel, "Song 102")])

        XCTAssertEqual(markedSongs(viewModel), ["Song 101"])
    }

    /// The check moves when Save to Library is picked, not once Apple Music has answered.
    func testTheCheckMovesBeforeTheSaveIsAnswered() async throws {
        let api = LibraryEditsMockAPI(edits: .all)
        let viewModel = await openAlbum(api, saved: [])
        let gate = LibraryEditsGate()
        api.saveGate = gate

        let row = try albumRow(viewModel, "Song 102")
        let saving = Task { await viewModel.favoriteRows([row]) }
        await waitUntil("the row's check", changes: viewModel.page.$detailState) {
            self.markedSongs(viewModel) == ["Song 102"]
        }
        XCTAssertEqual(api.calls, [], "the save is still waiting for its answer")
        gate.open()
        await saving.value

        XCTAssertEqual(markedSongs(viewModel), ["Song 102"])
    }

    /// A save of two songs that stops after the first: only that one keeps its check.
    func testASaveThatPartlyWentThroughChecksOnlyTheSongsItSaved() async throws {
        let api = LibraryEditsMockAPI(edits: .all)
        let viewModel = await openAlbum(api, saved: [])
        api.error = MusicLibraryPartialEditError(
            step: "save to library", completed: 1, total: 2, underlying: URLError(.notConnectedToInternet))

        await viewModel.favoriteRows([try albumRow(viewModel, "Song 102"), try albumRow(viewModel, "Song 103")])

        XCTAssertEqual(markedSongs(viewModel), ["Song 102"])
    }

    /// Apple Music unlikes each song on its own, so the one that stayed liked can be any of them
    /// (#1270): exactly that one is asked again, the others show unliked, and the toast says how
    /// many went. Every song stays in the library (#1268), so every check stays.
    func testAnUnlikeThatLeftSomeSongsShowsExactlyTheOthersUnliked() async throws {
        let api = LibraryEditsMockAPI(edits: .all)
        let viewModel = await openAlbum(api, saved: ["101", "102", "103"])
        api.error = MusicLibraryPartialEditError(
            step: "unlike", completed: 2, total: 3, underlying: URLError(.timedOut), unchangedIDs: ["101"])

        await viewModel.unfavoriteRows([
            try albumRow(viewModel, "Song 101"), try albumRow(viewModel, "Song 102"),
            try albumRow(viewModel, "Song 103"),
        ])

        XCTAssertEqual(markedSongs(viewModel), ["Song 101", "Song 102", "Song 103"])
        XCTAssertEqual(viewModel.savedTrackState(for: "102"), false)
        XCTAssertEqual(viewModel.savedTrackState(for: "103"), false)
        XCTAssertNotEqual(viewModel.savedTrackState(for: "101"), false, "the one that stayed is asked again")
        let toast = try XCTUnwrap(viewModel.trackMutationToast?.text)
        XCTAssertTrue(toast.contains("2") && toast.contains("3"), toast)
    }

    func testAFailedAlbumRemovalPutsTheChecksBack() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.albumSaved = true
        let viewModel = await openAlbum(api, saved: ["101", "102", "103"])
        await viewModel.loadSavedAlbumState(for: "1440")
        api.error = URLError(.notConnectedToInternet)

        await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World", confirmed: true)

        XCTAssertEqual(markedSongs(viewModel), ["Song 101", "Song 102", "Song 103"])
    }

    /// Add Album to Library and Remove Album from Library on the open album mark or clear every song.
    func testSavingOrRemovingTheOpenAlbumMarksOrClearsEverySong() async {
        let api = LibraryEditsMockAPI(edits: .all)
        let viewModel = await openAlbum(api, saved: ["101"])
        await viewModel.loadSavedAlbumState(for: "1440")

        await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World")
        XCTAssertEqual(markedSongs(viewModel), ["Song 101", "Song 102", "Song 103"])

        await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World", confirmed: true)
        XCTAssertEqual(markedSongs(viewModel), [])
    }

    func testSavingAnotherAlbumLeavesTheOpenAlbumsChecksAlone() async {
        let api = LibraryEditsMockAPI(edits: .all)
        let viewModel = await openAlbum(api, saved: ["101"])
        await viewModel.loadSavedAlbumState(for: "other")

        await viewModel.toggleAlbumInLibrary(albumID: "other", albumName: "Radio-Activity")

        XCTAssertEqual(markedSongs(viewModel), ["Song 101"])
    }

    /// Spotify's album pages never show the check, not even after Save to Library.
    func testSpotifyAlbumPagesNeverShowTheCheck() async throws {
        let api = LibraryEditsMockAPI(edits: [.reorderPlaylistTracks])
        let viewModel = await openAlbum(api, saved: [], uriPrefix: "spotify:track:")

        await viewModel.favoriteRows([try albumRow(viewModel, "Song 102")])

        XCTAssertEqual(api.calls.last, "saveTracks(102)")
        XCTAssertEqual(markedSongs(viewModel), [])
    }

    // MARK: - Albums

    func testAlbumToggleShowsTheNewStateAtOnceAndGoesBackOnFailure() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.albumSaved = false
        let viewModel = await makeViewModel(api)
        await viewModel.loadSavedAlbumState(for: "1440")
        XCTAssertEqual(viewModel.albumLibraryState(for: "1440"), .add)

        await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World")
        XCTAssertEqual(viewModel.albumLibraryState(for: "1440"), .remove)
        XCTAssertEqual(api.calls.last, "saveAlbums(1440)")

        api.error = AppleMusicLibraryEditError.requestFailed
        await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World", confirmed: true)
        XCTAssertEqual(viewModel.albumLibraryState(for: "1440"), .remove, "the failed removal goes back")
        XCTAssertEqual(viewModel.trackMutationToast?.text, SpotiglassL10n.string("appleMusic.edit.error.requestFailed"))
    }

    /// #1269: the toast for a removal Music on this Mac can't carry out yet says it finishes
    /// once Music has the album, not "try again in a minute".
    func testARemovalWaitingForMusicSaysItFinishesOnceMusicHasTheAlbum() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.albumSaved = true
        api.albumRemovalsWaiting = ["1440"]
        let viewModel = await makeViewModel(api)
        await viewModel.loadSavedAlbumState(for: "1440")

        await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World", confirmed: true)

        XCTAssertEqual(viewModel.albumLibraryState(for: "1440"), .add)
        XCTAssertEqual(
            viewModel.trackMutationToast?.text,
            SpotiglassL10n.format("playlist.mutation.removedAlbumWaitingForMusic", "Computer World"))
    }

    /// #1284: a removal Music on this Mac never gets the album for showed the album removed with
    /// no word. Once it is stuck the album page says what stops it, and not once the album is
    /// added back.
    func testAStuckAlbumRemovalIsSaidOnTheAlbumPageUntilTheAlbumIsAddedBack() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.albumSaved = true
        api.albumRemovalsWaiting = ["1440"]
        let viewModel = await makeViewModel(api)
        await viewModel.loadSavedAlbumState(for: "1440")
        await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World", confirmed: true)
        XCTAssertFalse(viewModel.albumRemovalIsStuck(for: "1440"), "waiting, not stuck yet")

        api.albumRemovalsStuck = ["1440"]
        XCTAssertTrue(viewModel.albumRemovalIsStuck(for: "1440"))

        await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World")
        XCTAssertEqual(viewModel.albumLibraryState(for: "1440"), .remove)
        XCTAssertFalse(viewModel.albumRemovalIsStuck(for: "1440"), "added back: nothing to say")
    }

    /// #1269: a failed removal was logged as `saveAlbum` with the generic title, while the toast
    /// said something else. The line names the removal and what the toast said.
    func testAFailedAlbumRemovalIsLoggedAsARemovalWithWhatTheToastSaid() async throws {
        let api = LibraryEditsMockAPI(edits: .all)
        api.albumSaved = true
        let viewModel = await makeViewModel(api)
        await viewModel.loadSavedAlbumState(for: "1440")
        api.error = AppleMusicLibraryEditError.albumNotOnThisMac

        await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World", confirmed: true)

        let shown = SpotiglassL10n.string("appleMusic.edit.error.albumNotOnThisMac")
        XCTAssertEqual(viewModel.trackMutationToast?.text, shown)
        let line = try XCTUnwrap(try SpotiglassLogReader.lines(containing: "albumNotOnThisMac").last)
        XCTAssertTrue(line.contains("editing the library (removeAlbum) failed"), line)
        XCTAssertTrue(line.contains("saying \(SpotiglassLog.personal(shown))"), line)
    }

    /// The album page's header button and its right-click menu read one state (#1069): a save
    /// from either shows as "In Library" on both at once, before the service answers, and a
    /// failed save puts both back to "Add" with a message.
    func testTheAlbumHeaderButtonAndMenuShowASaveAtOnceAndGoBackWhenItFails() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.albumSaved = false
        let viewModel = await makeViewModel(api)
        XCTAssertEqual(viewModel.albumLibraryState(for: "1440"), .unavailable, "not known yet: shown, not pressable")
        await viewModel.loadSavedAlbumState(for: "1440")
        XCTAssertEqual(viewModel.albumLibraryState(for: "1440"), .add)

        let gate = LibraryEditsGate()
        api.albumGate = gate
        api.error = URLError(.notConnectedToInternet)
        let saving = Task { await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World") }
        await settle { viewModel.albumLibraryState(for: "1440") == .remove }
        XCTAssertEqual(viewModel.albumLibraryState(for: "1440"), .remove, "the button changed before the answer")
        XCTAssertNil(viewModel.trackMutationToast)
        gate.open()
        await saving.value

        XCTAssertEqual(viewModel.albumLibraryState(for: "1440"), .add)
        XCTAssertNotNil(viewModel.trackMutationToast, "a failed save says so")
    }

    /// Spotify saves albums too (#1069), but an album there is not its songs: saving one leaves
    /// the songs' Liked state alone and doesn't mark the album page's songs.
    func testSavingAnAlbumOnSpotifyLeavesItsSongsAlone() async {
        let api = LibraryEditsMockAPI(edits: [.reorderPlaylistTracks, .saveAlbums])
        let viewModel = await openAlbum(api, saved: [], uriPrefix: "spotify:track:")
        await viewModel.loadSavedAlbumState(for: "1440")
        XCTAssertEqual(viewModel.albumLibraryState(for: "1440"), .add)

        await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World")

        XCTAssertEqual(api.calls.last, "saveAlbums(1440)")
        XCTAssertEqual(viewModel.albumLibraryState(for: "1440"), .remove)
        XCTAssertEqual(markedSongs(viewModel), [])
        XCTAssertNil(viewModel.pendingLibraryRemoval)
    }

    /// A quick second press on the album button, while the save is still on its way (#1069): the
    /// button shows it at once, but the removal goes out only after the save has answered, so the
    /// two can't reach the service the other way round.
    func testASecondPressOnTheAlbumButtonWaitsForTheFirstEdit() async {
        let api = LibraryEditsMockAPI(edits: [.reorderPlaylistTracks, .saveAlbums])
        api.albumSaved = false
        let viewModel = await makeViewModel(api)
        await viewModel.loadSavedAlbumState(for: "1440")
        let gate = LibraryEditsGate()
        api.albumGate = gate

        let save = Task { await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World") }
        await settle { api.startedAlbumCalls == ["saveAlbums(1440)"] }
        let removal = Task { await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World") }
        await settle { viewModel.albumLibraryState(for: "1440") == .add }
        XCTAssertEqual(viewModel.albumLibraryState(for: "1440"), .add, "the second press shows at once")
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(api.startedAlbumCalls, ["saveAlbums(1440)"], "the removal waits for the save")

        gate.open()
        await save.value
        await removal.value
        XCTAssertEqual(api.calls, ["saveAlbums(1440)", "removeSavedAlbums(1440)"])
        XCTAssertEqual(viewModel.albumLibraryState(for: "1440"), .add)
    }

    /// Add, then In Library at once, on a network that fails both (#1069): the button ends where
    /// the service is (not saved), not where the second press started, and the removal of an
    /// album that was never saved isn't sent.
    func testTwoQuickPressesThatBothFailLeaveTheButtonWhereTheServiceIs() async {
        let api = LibraryEditsMockAPI(edits: [.reorderPlaylistTracks, .saveAlbums])
        api.albumSaved = false
        let viewModel = await makeViewModel(api)
        await viewModel.loadSavedAlbumState(for: "1440")
        let gate = LibraryEditsGate()
        api.albumGate = gate
        api.error = URLError(.timedOut)

        let save = Task { await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World") }
        await settle { api.startedAlbumCalls == ["saveAlbums(1440)"] }
        let removal = Task { await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World") }
        await settle { viewModel.albumLibraryState(for: "1440") == .add }
        gate.open()
        await save.value
        await removal.value

        XCTAssertEqual(api.startedAlbumCalls, ["saveAlbums(1440)"])
        XCTAssertEqual(viewModel.albumLibraryState(for: "1440"), .add)
        XCTAssertNotNil(viewModel.trackMutationToast, "the failed save says so")
        XCTAssertTrue(viewModel.albumLibraryEdits.isEmpty)
    }

    /// Apple Music, while the first save is still on its way: a confirmed removal, then Add again
    /// (#1069). The first save fails and the last one goes through: the button ends on In Library
    /// and the album's songs keep the marks the last press gave them; the failure doesn't take
    /// them away, and the removal between (of an album that wasn't saved) isn't sent.
    func testAFailedSaveBeforeALaterOneLeavesTheLaterPressesMarks() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.albumSaved = false
        let viewModel = await openAlbum(api, saved: [])
        await viewModel.loadSavedAlbumState(for: "1440")
        let gate = LibraryEditsGate()
        api.albumGate = gate
        api.failingAlbumCalls = 1

        let first = Task { await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World") }
        await settle { api.startedAlbumCalls == ["saveAlbums(1440)"] }
        let removal = Task {
            await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World", confirmed: true)
        }
        await settle { viewModel.albumLibraryState(for: "1440") == .add }
        let last = Task { await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World") }
        await settle { viewModel.albumLibraryState(for: "1440") == .remove }
        gate.open()
        await first.value
        await removal.value
        await last.value

        XCTAssertEqual(api.startedAlbumCalls, ["saveAlbums(1440)", "saveAlbums(1440)"])
        XCTAssertEqual(viewModel.albumLibraryState(for: "1440"), .remove)
        XCTAssertEqual(markedSongs(viewModel), ["Song 101", "Song 102", "Song 103"])
    }

    /// Liking a song on an album page in Apple Music, where it may change the album's saved state
    /// (#1069): the album is asked again at once, so its header button doesn't stay off.
    func testLikingASongOnAnAlbumPageAsksTheAlbumsStateAgainInAppleMusic() async throws {
        let api = LibraryEditsMockAPI(edits: .all)
        api.albumSaved = false
        let viewModel = await openAlbum(api, saved: [])
        await viewModel.loadSavedAlbumState(for: "1440")
        XCTAssertEqual(api.albumStatusChecks, 1)
        api.albumSaved = true

        await viewModel.favoriteRows([try albumRow(viewModel, "Song 102")])
        await settle { viewModel.albumLibraryState(for: "1440") == .remove }

        XCTAssertEqual(viewModel.albumLibraryState(for: "1440"), .remove, "known again, not left off")
        XCTAssertEqual(api.albumStatusChecks, 2)
    }

    /// On Spotify a song like changes no album (#1069): the button keeps its state and nothing is
    /// asked again.
    func testLikingASongOnAnAlbumPageLeavesTheAlbumButtonAloneOnSpotify() async throws {
        let api = LibraryEditsMockAPI(edits: [.reorderPlaylistTracks, .saveAlbums])
        api.albumSaved = false
        let viewModel = await openAlbum(api, saved: [], uriPrefix: "spotify:track:")
        await viewModel.loadSavedAlbumState(for: "1440")

        await viewModel.favoriteRows([try albumRow(viewModel, "Song 102")])
        for _ in 0..<20 { await Task.yield() }

        XCTAssertEqual(viewModel.albumLibraryState(for: "1440"), .add)
        XCTAssertEqual(api.albumStatusChecks, 1)
    }

    /// A check whether the album is saved that fails once (#1115): it's tried again 2 s later, and
    /// the button comes on with the answer instead of staying off until the page is reopened.
    func testAFailedAlbumCheckIsTriedAgainAndTheButtonComesOn() async {
        let api = LibraryEditsMockAPI(edits: [.reorderPlaylistTracks, .saveAlbums])
        api.albumSaved = true
        api.failingAlbumStatusChecks = 1
        let clock = ManualPlaybackClock()
        let viewModel = await makeViewModel(api, albumStateRetryClock: clock)

        let load = Task { await viewModel.loadSavedAlbumState(for: "1440") }
        let waiting = await clock.waitForSleepers(1)
        XCTAssertTrue(waiting)
        XCTAssertEqual(viewModel.albumLibraryState(for: "1440"), .unavailable)
        XCTAssertFalse(viewModel.albumStateCheckFailed(for: "1440"))
        clock.advance(by: .seconds(2))
        await load.value

        XCTAssertEqual(viewModel.albumLibraryState(for: "1440"), .remove)
        XCTAssertEqual(api.albumStatusChecks, 2)
        XCTAssertFalse(viewModel.albumStateCheckFailed(for: "1440"))
    }

    /// Every try fails (#1115): after the tries 2 s and 6 s later the button stays off and says
    /// it couldn't find out.
    func testAnAlbumCheckThatKeepsFailingSaysSo() async {
        let api = LibraryEditsMockAPI(edits: [.reorderPlaylistTracks, .saveAlbums])
        api.failingAlbumStatusChecks = 3
        let clock = ManualPlaybackClock()
        let viewModel = await makeViewModel(api, albumStateRetryClock: clock)

        let load = Task { await viewModel.loadSavedAlbumState(for: "1440") }
        var waiting = await clock.waitForSleepers(1)
        XCTAssertTrue(waiting)
        clock.advance(by: .seconds(2))
        waiting = await clock.waitForSleeper(dueAt: clock.now.advanced(by: .seconds(6)))
        XCTAssertTrue(waiting, "tried again, and waits 6 s before the last try")
        XCTAssertEqual(api.albumStatusChecks, 2)
        clock.advance(by: .seconds(6))
        await load.value

        XCTAssertEqual(api.albumStatusChecks, 3)
        XCTAssertEqual(viewModel.albumLibraryState(for: "1440"), .unavailable)
        XCTAssertTrue(viewModel.albumStateCheckFailed(for: "1440"))
    }

    /// Apple Music: Add on the album, then a heart on one of its songs while the save is still on
    /// its way (#1069). The like has the albums asked again, but this one keeps In Library: Apple
    /// Music doesn't have it saved yet, and the save sets the state when it's answered.
    func testALikeWhileAnAlbumSaveIsOnItsWayKeepsTheButtonOnInLibrary() async throws {
        let api = LibraryEditsMockAPI(edits: .all)
        api.albumSaved = false
        let viewModel = await openAlbum(api, saved: [])
        await viewModel.loadSavedAlbumState(for: "1440")
        let gate = LibraryEditsGate()
        api.albumGate = gate

        let save = Task { await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World") }
        await settle { api.startedAlbumCalls == ["saveAlbums(1440)"] }
        await viewModel.favoriteRows([try albumRow(viewModel, "Song 102")])
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(viewModel.albumLibraryState(for: "1440"), .remove, "kept while the save is on its way")

        gate.open()
        await save.value
        XCTAssertEqual(viewModel.albumLibraryState(for: "1440"), .remove)
    }

    func testProvidersThatCantSaveAlbumsShowNoAlbumButton() async {
        let viewModel = await makeViewModel(LibraryEditsMockAPI(edits: [.reorderPlaylistTracks]))
        XCTAssertNil(viewModel.albumLibraryState(for: "1440"))
    }

    // MARK: - Removing from the library asks first

    /// #1268: in Apple Music an unlike only takes the love off, so the songs stay in the library
    /// and in every playlist: it goes out at once, without the question an album removal asks.
    func testUnlikeGoesOutWithoutAsking() async throws {
        let api = LibraryEditsMockAPI(edits: .all)
        let viewModel = await makeViewModel(api)

        await viewModel.unfavoriteRows([row("699902614", position: 1)])

        XCTAssertNil(viewModel.pendingLibraryRemoval)
        XCTAssertEqual(api.calls, ["removeSavedTracks(699902614)"])
        XCTAssertEqual(viewModel.savedTrackState(for: "699902614"), false)
    }

    /// A song removed from the library leaves every playlist it was in. A playlist's kept track
    /// list must go too, or reopening it shows the removed song (#442).
    func testRemovingASongFromTheLibraryDropsKeptPlaylistTracks() async throws {
        let api = LibraryEditsMockAPI(edits: .all)
        api.playlists = [playlist("pl1", "Mine")]
        let cache = MemoryBrowsingCache()
        let viewModel = PlaylistBrowserViewModel(api: api, cache: cache)
        await viewModel.load()
        let kept = [
            MusicPlaylistTrackItem(
                id: "1-699902614",
                content: .track(AppleMusicLibraryEditorTests.track(id: "699902614", name: "Computer Love")))
        ]
        try cache.saveTracks(kept, playlistID: "pl1", snapshotID: "applemusic", cachedAt: Date())

        await viewModel.unfavoriteRows([row("699902614", position: 1)])

        XCTAssertEqual(api.calls, ["removeSavedTracks(699902614)"])
        XCTAssertNil(try cache.loadTracksIgnoringAge(playlistID: "pl1", snapshotID: "applemusic"))
    }

    func testAlbumRemovalAsksFirstAndSavingDoesNot() async throws {
        let api = LibraryEditsMockAPI(edits: .all)
        api.albumSaved = true
        let viewModel = await makeViewModel(api)
        await viewModel.loadSavedAlbumState(for: "1440")

        await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World")
        XCTAssertEqual(api.calls, [])
        XCTAssertEqual(viewModel.albumLibraryState(for: "1440"), .remove, "the menu keeps the state until confirmed")
        guard case .album(let id, let name) = try XCTUnwrap(viewModel.pendingLibraryRemoval) else {
            return XCTFail("expected the album confirmation")
        }
        XCTAssertEqual(id, "1440")
        XCTAssertEqual(name, "Computer World")

        let albumRemoval = try XCTUnwrap(viewModel.pendingLibraryRemoval)
        viewModel.pendingLibraryRemoval = nil
        await viewModel.confirmLibraryRemoval(albumRemoval)
        XCTAssertEqual(api.calls, ["removeSavedAlbums(1440)"])
        XCTAssertEqual(viewModel.albumLibraryState(for: "1440"), .add)

        await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World")
        XCTAssertNil(viewModel.pendingLibraryRemoval, "saving needs no confirmation")
        XCTAssertEqual(api.calls.last, "saveAlbums(1440)")
    }

    /// Removing an album takes its songs out of the library (Apple Music), so a song menu opened
    /// before must not keep offering what it knew. Adding one likes none of its songs (#1268): what
    /// the menus knew stays.
    func testOnlyAnAlbumRemovalForgetsTheCachedLikedStates() async throws {
        let api = LibraryEditsMockAPI(edits: .all)
        api.albumSaved = false
        let viewModel = await makeViewModel(api)
        await viewModel.favoriteRows([row("11", position: 1)])
        XCTAssertEqual(viewModel.savedTrackState(for: "11"), true)
        await viewModel.loadSavedAlbumState(for: "1440")

        await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World")
        XCTAssertEqual(viewModel.savedTrackState(for: "11"), true, "an add changes no like")

        await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World", confirmed: true)
        XCTAssertNil(viewModel.savedTrackState(for: "11"), "loads again from the library")
    }

    /// The reverse: unliking an album's songs may change the album's state (a service that keeps
    /// Liked Songs in the library), so the album menu loads it again instead of guessing.
    func testASongEditForgetsTheCachedAlbumStates() async throws {
        let api = LibraryEditsMockAPI(edits: .all)
        api.albumSaved = true
        let viewModel = await makeViewModel(api)
        await viewModel.loadSavedAlbumState(for: "1440")
        XCTAssertEqual(viewModel.albumLibraryState(for: "1440"), .remove)

        await viewModel.unfavoriteRows([row("11", position: 1)])

        XCTAssertEqual(viewModel.albumLibraryState(for: "1440"), .unavailable)
        api.albumSaved = false
        await viewModel.loadSavedAlbumState(for: "1440")
        XCTAssertEqual(viewModel.albumLibraryState(for: "1440"), .add, "the album menu now offers Add")
    }

    // MARK: - Track counts (#407)

    private func uncounted(_ id: String, _ name: String) -> MusicPlaylistSummary {
        MusicPlaylistSummary(
            id: id, name: name, ownerID: me, ownerName: "You", imageURL: nil, trackCount: nil, snapshotID: "applemusic")
    }

    /// Music takes a song removed from the library out of every playlist, so the sidebar counts
    /// again instead of keeping the old numbers until the next refresh.
    func testAnUnlikeRecountsTheSidebar() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.playlists = [uncounted("-1", "Road")]
        api.trackCounts = ["-1": 10]
        let viewModel = await makeViewModel(api)
        await viewModel.playlistTrackCountTask?.value
        XCTAssertEqual(viewModel.playlistState.currentValue?.last?.trackCount, 10)

        api.trackCounts = ["-1": 9]
        await viewModel.unfavoriteRows([row("699902614", position: 1)])
        XCTAssertEqual(
            viewModel.playlistState.currentValue?.last?.trackCount, 10, "the row keeps its count while it is counted")
        await viewModel.playlistTrackCountTask?.value

        XCTAssertEqual(viewModel.playlistState.currentValue?.last?.trackCount, 9)
    }

    /// A rename that fails puts the old name back, not the count from before the request.
    func testAFailedRenameKeepsACountThatArrivedMeanwhile() async throws {
        let api = LibraryEditsMockAPI(edits: .all)
        api.playlists = [uncounted("-1", "Road")]
        api.trackCounts = ["-1": 8]
        let counts = LibraryEditsGate()
        let update = LibraryEditsGate()
        api.trackCountsGate = counts
        api.updateGate = update
        api.error = AppleMusicLibraryEditError.musicUnavailable
        let viewModel = await makeViewModel(api)

        let renaming = Task { await viewModel.renamePlaylist(id: "-1", name: "Road trip") }
        await waitUntil("the playlist's title", changes: viewModel.$playlistState) {
            viewModel.playlistState.currentValue?.last?.title == "Road trip"
        }
        counts.open()
        await viewModel.playlistTrackCountTask?.value
        update.open()
        await renaming.value

        let row = try XCTUnwrap(viewModel.playlistState.currentValue?.last)
        XCTAssertEqual(row.title, "Road")
        XCTAssertEqual(row.trackCount, 8)
    }

    /// An edit while the row still shows its count from before the refresh: the count read
    /// before the edit is dropped and asked for again, so the row ends with the real number,
    /// not the old one plus the edit.
    func testAnEditOnAStandInCountEndsWithTheFreshCount() async throws {
        let api = LibraryEditsMockAPI(edits: .all)
        api.playlists = [uncounted("-1", "Road")]
        api.trackCounts = ["-1": 10]
        let viewModel = await makeViewModel(api)
        await viewModel.playlistTrackCountTask?.value

        // Changed on another device meanwhile: the library has 11.
        api.trackCounts = ["-1": 11]
        let gate = LibraryEditsGate()
        api.trackCountsGate = gate
        await viewModel.refreshPlaylists()
        XCTAssertEqual(viewModel.playlistState.currentValue?.last?.trackCount, 10, "the stand-in")
        await viewModel.addRowsToPlaylist(
            [row("699902614", position: 1), row("1", position: 2)], playlistID: "-1", playlistName: "Road")
        api.trackCounts = ["-1": 13]
        gate.open()
        await viewModel.playlistTrackCountTask?.value
        await waitUntil("the playlist's track count", changes: viewModel.$playlistState) {
            viewModel.playlistState.currentValue?.last?.trackCount == 13
        }

        XCTAssertEqual(viewModel.playlistState.currentValue?.last?.trackCount, 13)
    }

    /// A count that already has an add (the pending edit is recorded before the add returns)
    /// must not get the add again on top: the edit counts the playlist afterwards.
    func testACountThatAlreadyHasTheEditDoesNotGetItTwice() async throws {
        let api = LibraryEditsMockAPI(edits: .all)
        api.playlists = [uncounted("-1", "Road")]
        // The library read already sees the song being added.
        api.trackCounts = ["-1": 11]
        let viewModel = await makeViewModel(api)
        await viewModel.playlistTrackCountTask?.value
        XCTAssertEqual(viewModel.playlistState.currentValue?.last?.trackCount, 11)

        await viewModel.addRowsToPlaylist([row("699902614", position: 1)], playlistID: "-1", playlistName: "Road")
        await waitUntil("the playlist's track count", changes: viewModel.$playlistState) {
            viewModel.playlistState.currentValue?.last?.trackCount == 11
        }

        XCTAssertEqual(viewModel.playlistState.currentValue?.last?.trackCount, 11)
    }

    /// An empty playlist has no count; adding songs to it counts it.
    func testAddingToAPlaylistWithoutACountCountsIt() async throws {
        let api = LibraryEditsMockAPI(edits: .all)
        api.playlists = [uncounted("-1", "Road")]
        let viewModel = await makeViewModel(api)
        await viewModel.playlistTrackCountTask?.value
        XCTAssertNil(viewModel.playlistState.currentValue?.last?.trackCount)

        api.trackCounts = ["-1": 3]
        await viewModel.addRowsToPlaylist([row("699902614", position: 1)], playlistID: "-1", playlistName: "Road")
        await waitUntil("the playlist's track count", changes: viewModel.$playlistState) {
            viewModel.playlistState.currentValue?.last?.trackCount != nil
        }

        XCTAssertEqual(viewModel.playlistState.currentValue?.last?.trackCount, 3)
    }

    /// Counts saved with the playlist list are shown at launch but counted again, so a count
    /// changed meanwhile doesn't wait for the next refresh.
    func testCountsSavedWithTheListAreCountedAgain() async throws {
        let api = LibraryEditsMockAPI(edits: .all)
        api.playlists = [uncounted("-1", "Road")]
        api.trackCounts = ["-1": 6]
        let gate = LibraryEditsGate()
        api.trackCountsGate = gate
        let saved = MusicPlaylistSummary(
            id: "-1", name: "Road", ownerID: me, ownerName: "You", imageURL: nil, trackCount: 5,
            snapshotID: "applemusic")
        let viewModel = PlaylistBrowserViewModel(
            api: api, cache: MockBrowsingCache(cachedPlaylists: [saved], playlistListCacheAge: 1))
        await viewModel.load()
        XCTAssertEqual(viewModel.playlistState.currentValue?.last?.trackCount, 5, "shown while it is counted")

        gate.open()
        await viewModel.playlistTrackCountTask?.value
        XCTAssertEqual(viewModel.playlistState.currentValue?.last?.trackCount, 6)
    }

    /// Spotify lists its counts: nothing is asked for, and a playlist without a total says so
    /// at once, as before.
    func testSpotifyNeverAsksForCounts() async throws {
        let api = LibraryEditsMockAPI(edits: [])
        api.playlists = [playlist("pl1", "Mine")]
        let viewModel = await makeViewModel(api)
        api.playlists = [uncounted("pl1", "Mine")]
        await viewModel.refreshPlaylists()

        XCTAssertNil(viewModel.playlistTrackCountTask)
        XCTAssertNil(viewModel.playlistState.currentValue?.last?.trackCount)
        XCTAssertEqual(api.trackCountLookups, 0)
    }

    /// An edit saves the playlist list, and the next launch shows it as saved: in the
    /// sidebar's order, not a dictionary's.
    func testAnEditSavesThePlaylistsInSidebarOrder() async throws {
        let api = LibraryEditsMockAPI(edits: .all)
        api.playlists = (1...12).map { playlist("-\($0)", "Playlist \($0)") }
        let cache = MockBrowsingCache()
        let viewModel = PlaylistBrowserViewModel(api: api, cache: cache)
        await viewModel.load()

        await viewModel.addRowsToPlaylist([row("699902614", position: 1)], playlistID: "-3", playlistName: "Playlist 3")

        XCTAssertEqual(cache.savedPlaylists?.map(\.id), api.playlists.map(\.id))
    }

    /// Spotify's unlike only leaves Liked Songs, so it keeps going through at once.
    func testProvidersWithoutTheConfirmationUnlikeAtOnce() async {
        let api = LibraryEditsMockAPI(edits: [.removeFromPlaylist, .deletePlaylist, .saveAlbums])
        let viewModel = await makeViewModel(api)

        await viewModel.unfavoriteRows([row("abc", position: 1)])

        XCTAssertNil(viewModel.pendingLibraryRemoval)
        XCTAssertEqual(api.calls, ["removeSavedTracks(abc)"])
    }

    // MARK: - Shared edits accept Apple Music songs

    func testLikeAndAddToPlaylistTakeAppleMusicSongs() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.playlists = [playlist("-1", "Spotiglass test")]
        let viewModel = await makeViewModel(api)
        let song = row("699902614", position: 1)

        await viewModel.favoriteRows([song])
        await viewModel.addRowsToPlaylist([song], playlistID: "-1", playlistName: "Spotiglass test")

        XCTAssertEqual(api.calls, ["saveTracks(699902614)", "addTracks(-1,applemusic:song:699902614)"])
        XCTAssertEqual(viewModel.savedTrackState(for: "699902614"), true)
    }

    // MARK: - #395

    /// A provider that creates a playlist with its songs in one step (the mock, like Apple Music) gets one call, so a song
    /// it can't add leaves no empty playlist behind.
    func testNewPlaylistWithSongsIsOneProviderCall() async {
        let api = LibraryEditsMockAPI(edits: .all)
        let viewModel = await makeViewModel(api)

        await viewModel.createPlaylistWithRows(name: "Spotiglass test", rows: [row("-30", position: 1)])

        XCTAssertEqual(api.calls, ["createPlaylist(Spotiglass test,applemusic:song:-30)"])
        XCTAssertEqual(viewModel.playlistState.currentValue?.first?.title, "Spotiglass test")
    }

    func testAFailedNewPlaylistAddsNothingToTheSidebar() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.error = AppleMusicLibraryEditError.notEditable
        let viewModel = await makeViewModel(api)

        await viewModel.createPlaylistWithRows(name: "Spotiglass test", rows: [row("-30", position: 1)])

        XCTAssertEqual(viewModel.playlistState.currentValue?.map(\.title) ?? [], [])
        XCTAssertEqual(viewModel.trackMutationToast?.text, AppleMusicLibraryEditError.notEditable.localizedDescription)
    }

    func testRemovingFromAPlaylistUpdatesItsSidebarCount() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.playlists = [playlist("-1", "Spotiglass test")]
        let viewModel = await makeViewModel(api)

        await viewModel.removeRowsFromPlaylist(
            [row("-30", position: 2)], playlistID: "-1", playlistName: "Spotiglass test")

        XCTAssertEqual(viewModel.playlistsByID["-1"]?.trackCount, 1)
        XCTAssertEqual(viewModel.playlistState.currentValue?.first?.trackCount, 1)
    }

    /// Add one, remove one: the count is back where it was, not one short (seen in a real run).
    func testAddingAndRemovingKeepTheCountInStep() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.playlists = [playlist("-1", "Spotiglass test")]
        let viewModel = await makeViewModel(api)

        await viewModel.addRowsToPlaylist(
            [row("699902614", position: 1)], playlistID: "-1", playlistName: "Spotiglass test")
        XCTAssertEqual(viewModel.playlistsByID["-1"]?.trackCount, 3)
        await viewModel.removeRowsFromPlaylist(
            [row("699902614", position: 3)], playlistID: "-1", playlistName: "Spotiglass test")
        XCTAssertEqual(viewModel.playlistsByID["-1"]?.trackCount, 2)
    }

    /// The add went through, taking the songs out of the source didn't: the destination still
    /// has them, so its count says so.
    func testAPartialMoveStillCountsTheSongsInTheDestination() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.playlists = [playlist("-1", "18P1"), playlist("-2", "Spotiglass test")]
        api.removeError = AppleMusicLibraryEditError.musicControlDenied
        let viewModel = await makeViewModel(api)

        await viewModel.moveRowsBetweenPlaylists(
            [row("-30", position: 1)], from: "-1", to: "-2", destinationName: "Spotiglass test")

        XCTAssertEqual(viewModel.playlistsByID["-2"]?.trackCount, 3)
        XCTAssertEqual(viewModel.playlistsByID["-1"]?.trackCount, 2, "nothing left the source")
    }

    /// Spotify (and screenshot mode): adding 2 songs to a playlist of 2 went through, but its
    /// sidebar row kept saying 2 tracks, and so did its header, which reads the same count (#1082).
    func testAddingOnSpotifyUpdatesTheSidebarCountAndTheHeader() async {
        let api = LibraryEditsMockAPI(edits: [])
        api.playlists = [playlist("pl1", "Mine"), playlist("pl2", "Other")]
        let viewModel = await makeViewModel(api)

        await viewModel.addRowsToPlaylist(
            [row("abc", position: 1), row("def", position: 2)], playlistID: "pl1", playlistName: "Mine")

        XCTAssertEqual(viewModel.playlistsByID["pl1"]?.trackCount, 4)
        let sidebarRow = viewModel.playlistState.currentValue?.first { $0.id == "pl1" }
        XCTAssertEqual(sidebarRow?.trackCount, 4)
        XCTAssertEqual(sidebarRow?.trackCountText, SpotiglassL10n.format("browser.trackCount", Int64(4)))
        XCTAssertEqual(viewModel.playlistState.currentValue?.first { $0.id == "pl2" }?.trackCount, 2)
    }

    /// A song dropped on a playlist in the sidebar (#1078) counts the same way.
    func testDroppingASongOnSpotifyUpdatesTheSidebarCount() async {
        let api = LibraryEditsMockAPI(edits: [])
        api.playlists = [playlist("pl1", "Mine")]
        let viewModel = await makeViewModel(api)

        await viewModel.addDroppedSongs(
            [SongDragTransfer(uri: "spotify:track:abc")], playlistID: "pl1", playlistName: "Mine")

        XCTAssertEqual(viewModel.playlistState.currentValue?.first?.trackCount, 3)
    }

    func testRenamingTheOpenPlaylistRenamesTheWindowTitle() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.playlists = [playlist("-1", "Spotiglass test")]
        let viewModel = await makeViewModel(api)
        await viewModel.selectSidebar(.playlist("-1"))
        XCTAssertEqual(viewModel.breadcrumbPath.map(\.label), ["Spotiglass test"])

        await viewModel.renamePlaylist(id: "-1", name: "Spotiglass test renamed")

        XCTAssertEqual(viewModel.breadcrumbPath.map(\.label), ["Spotiglass test renamed"])
    }

    /// 18P1's row cached "not liked" under its persistent ID; the song is then liked from
    /// search under its catalog ID, and the provider now knows the row is liked.
    func testALikeUnderAnotherIDOfTheSongReachesARowsCachedAnswer() async {
        let api = LibraryEditsMockAPI(edits: .all)
        let viewModel = await makeViewModel(api)
        viewModel.savedTrackStates = ["-1192152853020385209": false, "-30": true]

        api.knownStatuses = ["-1192152853020385209": true, "-30": true]
        await viewModel.favoriteRows([row("1441154439", position: 1)])

        XCTAssertEqual(viewModel.savedTrackState(for: "-1192152853020385209"), true)
        XCTAssertEqual(viewModel.savedTrackState(for: "1441154439"), true)

        api.knownStatuses = ["-1192152853020385209": false, "-30": true]
        await viewModel.unfavoriteRows([row("1441154439", position: 1)])

        XCTAssertEqual(viewModel.savedTrackState(for: "-1192152853020385209"), false)
        XCTAssertEqual(viewModel.savedTrackStates["-30"], true, "an answer the provider agrees with stays")
    }

    /// The menu cached "not liked" before an album save reached this Mac; the row, read again,
    /// now knows better, and opening the menu again must not keep the old answer.
    func testOpeningAMenuAgainDropsAnAnswerTheProviderNowKnowsBetter() async {
        let api = LibraryEditsMockAPI(edits: .all)
        let viewModel = await makeViewModel(api)
        viewModel.savedTrackStates = ["-30": false]

        api.knownStatuses = ["-30": true]
        await viewModel.loadSavedTrackStates(for: [row("-30", position: 1)])

        XCTAssertEqual(viewModel.savedTrackState(for: "-30"), true)
    }

    func testTheMenuShowsWhatTheProviderAlreadyKnowsBeforeTheLookup() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.knownStatuses = ["-30": true]
        let viewModel = await makeViewModel(api)

        XCTAssertEqual(viewModel.savedTrackState(for: "-30"), true, "not unknown, which showed a disabled Add")
        XCTAssertNil(viewModel.savedTrackState(for: "699902614"))
    }
}

/// A provider that records the optional edits; `edits` decides which it claims to support.
final class LibraryEditsMockAPI: MusicBrowsingProvider {
    let edits: MusicLibraryEdits
    var playlists: [MusicPlaylistSummary] = []
    var albumSaved = false
    var error: Error?

    /// What the edits recorded. They are written after a gate wait, off the main actor, and
    /// several held edits resume at once when a gate opens, so every write and read goes
    /// through `lock` (#1122: two removals appending together crashed the test host).
    private let lock = NSLock()
    private var recordedCalls: [String] = []
    private var recordedRemovals: [MusicPlaylistTrackRemoval] = []
    private var recordedTrackCountLookups = 0
    private var pendingSaveOutcomes: [Error?] = []

    var calls: [String] { lock.withLock { recordedCalls } }
    var removals: [MusicPlaylistTrackRemoval] { lock.withLock { recordedRemovals } }
    var trackCountLookups: Int { lock.withLock { recordedTrackCountLookups } }

    private func record(_ call: String, removing items: [MusicPlaylistTrackRemoval] = []) {
        lock.withLock {
            recordedRemovals += items
            recordedCalls.append(call)
        }
    }

    init(edits: MusicLibraryEdits) {
        self.edits = edits
    }

    var supportedLibraryEdits: MusicLibraryEdits { edits }
    /// Like Apple Music: the providers with their own edits list playlists without counts.
    var listsPlaylistsWithoutTrackCounts: Bool { edits.contains(.removeFromPlaylist) }

    /// Fails only the removal, for a move whose add went through.
    var removeError: Error?

    func removeTracksFromPlaylist(playlistID: String, items: [MusicPlaylistTrackRemoval], snapshotID: String?)
        async throws -> String?
    {
        await removeGate?.wait()
        if let error = error ?? removeError { throw error }
        record("removeTracks(\(playlistID))", removing: items)
        return nil
    }

    func deletePlaylist(playlistID: String) async throws {
        if let error { throw error }
        record("deletePlaylist(\(playlistID))")
    }

    /// Holds Add album to library and its removal until `open()`.
    var albumGate: LibraryEditsGate?
    private var recordedStartedAlbumCalls: [String] = []
    /// Album saves and removals as they start, before `albumGate` holds them.
    var startedAlbumCalls: [String] { lock.withLock { recordedStartedAlbumCalls } }

    /// The first this many album saves and removals fail, the ones after them go through.
    var failingAlbumCalls = 0

    func saveAlbums(ids: [String]) async throws {
        let call = "saveAlbums(\(ids.joined(separator: ",")))"
        lock.withLock { recordedStartedAlbumCalls.append(call) }
        await albumGate?.wait()
        if let error { throw error }
        if startedAlbumCalls.count <= failingAlbumCalls { throw URLError(.timedOut) }
        record(call)
    }

    func removeSavedAlbums(ids: [String]) async throws {
        let call = "removeSavedAlbums(\(ids.joined(separator: ",")))"
        lock.withLock { recordedStartedAlbumCalls.append(call) }
        await albumGate?.wait()
        if let error { throw error }
        if startedAlbumCalls.count <= failingAlbumCalls { throw URLError(.timedOut) }
        record(call)
    }

    private var recordedAlbumStatusChecks = 0
    /// How many times the albums' saved states were asked for.
    var albumStatusChecks: Int { lock.withLock { recordedAlbumStatusChecks } }

    /// The first this many checks whether an album is saved fail.
    var failingAlbumStatusChecks = 0

    /// Albums whose removal waits for the service on this Mac (#1269).
    var albumRemovalsWaiting: Set<String> = []

    func albumRemovalIsWaiting(id: String) -> Bool {
        albumRemovalsWaiting.contains(id)
    }

    /// Albums whose waiting removal is stuck: the service on this Mac still lacks them (#1284).
    var albumRemovalsStuck: Set<String> = []

    func albumRemovalIsStuck(id: String) -> Bool {
        albumRemovalsStuck.contains(id)
    }

    func savedAlbumStatuses(ids: [String]) async throws -> [Bool] {
        let check = lock.withLock {
            recordedAlbumStatusChecks += 1
            return recordedAlbumStatusChecks
        }
        if check <= failingAlbumStatusChecks { throw URLError(.notConnectedToInternet) }
        return ids.map { _ in albumSaved }
    }

    /// Holds Save to Library until `open()`.
    var saveGate: LibraryEditsGate?
    /// Holds a removal (from a playlist or from Liked Songs) until opened.
    var removeGate: LibraryEditsGate?

    /// What the next saves do, in turn, before `error`: a failure, or `nil` to go through.
    var saveOutcomes: [Error?] {
        get { lock.withLock { pendingSaveOutcomes } }
        set { lock.withLock { pendingSaveOutcomes = newValue } }
    }

    private func nextSaveOutcome() -> Error?? {
        lock.withLock { pendingSaveOutcomes.isEmpty ? nil : pendingSaveOutcomes.removeFirst() }
    }

    func saveTracks(ids: [String]) async throws {
        await saveGate?.wait()
        if case let outcome?? = nextSaveOutcome() { throw outcome }
        if let error { throw error }
        record("saveTracks(\(ids.joined(separator: ",")))")
    }

    func removeSavedTracks(ids: [String]) async throws {
        if let error { throw error }
        await removeGate?.wait()
        record("removeSavedTracks(\(ids.joined(separator: ",")))")
    }

    func addTracksToPlaylist(playlistID: String, uris: [String]) async throws -> String? {
        if let error { throw error }
        record("addTracks(\(playlistID),\(uris.joined(separator: ",")))")
        return nil
    }

    var knownStatuses: [String: Bool] = [:]

    func createPlaylist(userID: String, name: String, isPublic: Bool, trackURIs: [String]) async throws
        -> MusicPlaylistSummary
    {
        if let error { throw error }
        record("createPlaylist(\(name),\(trackURIs.joined(separator: ",")))")
        return MusicPlaylistSummary(
            id: "p.new", name: name, ownerID: "apple-music-library", ownerName: "You",
            imageURL: nil, trackCount: trackURIs.count, snapshotID: "applemusic"
        )
    }

    func knownSavedTrackStatus(id: String) -> Bool? { knownStatuses[id] }

    var updateGate: LibraryEditsGate?

    func updatePlaylist(playlistID: String, name: String) async throws {
        await updateGate?.wait()
        if let error { throw error }
        record("updatePlaylist(\(playlistID),\(name))")
    }

    /// Counts the sidebar asks for after the listing (Apple Music lists playlists without one).
    var trackCounts: [String: Int] = [:]
    var trackCountsGate: LibraryEditsGate?

    /// Reads the counts first and then waits, like a library read that is slow to answer: what
    /// it returns is from before anything that happens while it waits.
    func playlistTrackCounts(playlistIDs: [String]) async -> [String: Int] {
        lock.withLock { recordedTrackCountLookups += 1 }
        let counts = trackCounts.filter { playlistIDs.contains($0.key) }
        await trackCountsGate?.wait()
        return counts
    }

    func currentUserPlaylists(limit: Int) async throws -> [MusicPlaylistSummary] { playlists }

    /// The albums the service lists for the sidebar's Albums section (#1268).
    var savedAlbumsList: [MusicAlbum] = []
    var savedAlbumsError: Error?
    func currentUserSavedAlbums() async throws -> [MusicAlbum] {
        if let savedAlbumsError { throw savedAlbumsError }
        return savedAlbumsList
    }
    func playlistTracks(playlistID: String, limit: Int, maxPages: Int) async throws -> [MusicPlaylistTrackItem] { [] }
    func currentUserSavedTracks(limit: Int, maxPages: Int?) async throws -> MusicSavedTracksResult {
        MusicSavedTracksResult(tracks: [], totalAvailable: 0)
    }
    func currentUserProfile() async throws -> MusicUserProfile {
        MusicUserProfile(id: "apple-music-library", displayName: nil, country: nil)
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
    /// An album page's songs, by album ID, as the provider lists them.
    var albumTracksByID: [String: [MusicTrack]] = [:]
    func albumTracks(albumID: String, market: String?, limit: Int) async throws -> [MusicTrack] {
        albumTracksByID[albumID] ?? []
    }
}

/// Holds a call until `open()`.
final class LibraryEditsGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var holdingWatch: (count: Int, continuation: CheckedContinuation<Void, Never>)?

    func wait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if isOpen {
                lock.unlock()
                continuation.resume()
            } else {
                waiters.append(continuation)
                let reached = holdingWatch.flatMap { waiters.count >= $0.count ? $0.continuation : nil }
                if reached != nil { holdingWatch = nil }
                lock.unlock()
                reached?.resume()
            }
        }
    }

    /// Returns once `count` calls are held, so a test opens the gate with all of them waiting.
    func waitUntilHolding(_ count: Int) async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if waiters.count >= count {
                lock.unlock()
                continuation.resume()
            } else {
                holdingWatch = (count, continuation)
                lock.unlock()
            }
        }
    }

    func open() {
        lock.lock()
        isOpen = true
        let resumed = waiters
        waiters = []
        lock.unlock()
        for waiter in resumed { waiter.resume() }
    }
}

extension PlaylistBrowserViewModel {
    /// A removal from a playlist run to its end: the rows leave the list at once, then the service
    /// answers (#1121).
    func removeRowsFromPlaylist(_ rows: [TrackRowViewModel], playlistID: String, playlistName: String) async {
        await startRemovingRowsFromPlaylist(rows, playlistID: playlistID, playlistName: playlistName).value
    }
}

// MARK: - Saved albums in the sidebar (#1268)

/// What #1268 was about: Add on an album page left the album nowhere to be found. The album now
/// shows in the sidebar's Albums section at once, also while Apple Music's library on this Mac
/// doesn't list it yet.
@MainActor
final class SavedAlbumsSidebarTests: XCTestCase {
    private final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
    }

    private let artwork = URL(string: "https://is1-ssl.mzstatic.com/image/thumb/computer-world/600x600bb.jpg")!

    private func album(_ id: String, _ name: String, artist: String = "Kraftwerk") -> MusicAlbum {
        MusicAlbum(id: id, name: name, artists: [artist], imageURL: nil, uri: "applemusic:album:\(id)")
    }

    private func makeViewModel(_ api: LibraryEditsMockAPI, clock: Clock = Clock()) async -> PlaylistBrowserViewModel {
        let viewModel = PlaylistBrowserViewModel(api: api, cache: DisabledBrowsingCache(), now: { clock.now })
        await viewModel.load()
        await viewModel.savedAlbumsTask?.value
        return viewModel
    }

    /// Opens the album page of "Computer World" (catalog ID 1440), not in the library yet.
    private func openComputerWorld(_ viewModel: PlaylistBrowserViewModel, _ api: LibraryEditsMockAPI) async {
        api.albumTracksByID["1440"] = [
            MusicTrack(
                id: "101", name: "Numbers", artists: ["Kraftwerk"], albumArtworkURL: nil, durationMilliseconds: 1000,
                isExplicit: false, isPlayable: true, linkedFromID: nil, uri: "applemusic:song:101")
        ]
        await viewModel.selectAlbum(
            id: "1440", displayTitle: "Computer World", displaySubtitle: "Kraftwerk", artworkURL: artwork)
        await viewModel.loadSavedAlbumState(for: "1440")
    }

    func testTheSidebarListsTheServicesSavedAlbums() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.savedAlbumsList = [album("l1", "Trans-Europe Express"), album("l2", "Autobahn")]
        let viewModel = await makeViewModel(api)

        XCTAssertEqual(viewModel.savedAlbums.map(\.name), ["Trans-Europe Express", "Autobahn"])
    }

    // MARK: A read that fails (#1296)

    /// Spotify refused `GET /v1/me/albums` and the section stayed away without a word. Now it says
    /// so, and Retry brings the albums.
    func testAFailedReadSaysSoAndRetryBringsTheAlbums() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.savedAlbumsError = SpotifyAPIError.server(statusCode: 503, message: "Service Unavailable", details: nil)
        let viewModel = await makeViewModel(api)

        XCTAssertEqual(viewModel.savedAlbums, [])
        XCTAssertEqual(viewModel.savedAlbumsError?.message, SpotiglassL10n.string("browser.albums.loadFailed"))
        XCTAssertEqual(viewModel.savedAlbumsError?.action, .retry)

        api.savedAlbumsError = nil
        api.savedAlbumsList = [album("l1", "Trans-Europe Express")]
        viewModel.retrySavedAlbums()
        XCTAssertTrue(viewModel.isRetryingSavedAlbums, "the press shows at once")
        XCTAssertNotNil(viewModel.savedAlbumsError, "the line stays until the answer is here")
        await viewModel.savedAlbumsTask?.value

        XCTAssertFalse(viewModel.isRetryingSavedAlbums)
        XCTAssertNil(viewModel.savedAlbumsError)
        XCTAssertEqual(viewModel.savedAlbums.map(\.id), ["l1"])
    }

    func testARetryThatFailsAgainOffersRetryAgain() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.savedAlbumsError = URLError(.notConnectedToInternet)
        let viewModel = await makeViewModel(api)

        viewModel.retrySavedAlbums()
        await viewModel.savedAlbumsTask?.value

        XCTAssertFalse(viewModel.isRetryingSavedAlbums)
        XCTAssertEqual(viewModel.savedAlbumsError?.action, .retry)
    }

    /// An old sign-in without `user-library-read`, through the real Spotify client: it asks to
    /// reconnect, and once the sign-in is back with the permission the albums load by themselves.
    func testASignInWithoutThePermissionAsksToReconnect() async throws {
        let client = SpotifyAPIClient(
            tokenProvider: ScopedSpotifyAccessTokenProvider(token: "token", scopes: ["playlist-read-private"]),
            httpClient: QueueHTTPClient([]))
        var refusal: Error?
        do { _ = try await client.currentUserSavedAlbums() } catch { refusal = error }
        let api = LibraryEditsMockAPI(edits: .all)
        api.savedAlbumsError = try XCTUnwrap(refusal)
        let viewModel = await makeViewModel(api)

        XCTAssertEqual(viewModel.savedAlbumsError?.message, SpotiglassL10n.string("browser.albums.reconnect"))
        XCTAssertEqual(viewModel.savedAlbumsError?.action, .reauthenticate)

        api.savedAlbumsError = nil
        api.savedAlbumsList = [album("l1", "Trans-Europe Express")]
        await viewModel.reloadSavedAlbumsIfFailed()
        XCTAssertNil(viewModel.savedAlbumsError)
        XCTAssertEqual(viewModel.savedAlbums.map(\.id), ["l1"])
    }

    /// An expired sign-in, through the real Spotify client: the line said "Disconnect and connect
    /// Spotify again." above a button named Reconnect (#1383). Both name the same step now, in
    /// every language.
    func testAnExpiredSignInAsksForTheStepItsButtonNames() async throws {
        let client = SpotifyAPIClient(
            tokenProvider: FailingRefreshTokenProvider(),
            httpClient: QueueHTTPClient([.json("{}", statusCode: 401)]))
        var refusal: Error?
        do { _ = try await client.currentUserSavedAlbums() } catch { refusal = error }
        guard case .unauthorized? = refusal as? SpotifyAPIError else {
            return XCTFail("Expected an expired sign-in, got \(String(describing: refusal))")
        }
        let api = LibraryEditsMockAPI(edits: .all)
        api.savedAlbumsError = refusal
        let viewModel = await makeViewModel(api)
        let error = try XCTUnwrap(viewModel.savedAlbumsError)

        let store = try ViewTestHost.makeSettingsStore()
        SpotiglassL10n.settingsStore = store
        defer {
            SpotiglassL10n.settingsStore = nil
            ViewTestHost.tearDownAll()
        }
        let expected: [(AppLanguage, text: String, button: String)] = [
            (.english, "Reconnect Spotify in Settings ▸ Account to see your saved albums.", "Reconnect"),
            (
                .german, "Verbinde Spotify unter Einstellungen ▸ Konto erneut, um deine gespeicherten Alben zu sehen.",
                "Erneut verbinden"
            ),
            (.spanish, "Vuelve a conectar Spotify en Ajustes ▸ Cuenta para ver tus álbumes guardados.", "Reconectar"),
        ]
        for (language, text, button) in expected {
            try store.mutate { $0.appearance.language = language }
            let line = SavedAlbumsFailureLine(error: error, isRetrying: false, retry: {})
            ViewTestHost.host(line)
            XCTAssertNoThrow(try line.inspect().find(text: text), "\(language)")
            XCTAssertNoThrow(try line.inspect().find(button: button), "\(language)")
        }
    }

    func testAnAlbumAddedOnItsPageShowsOnTopAtOnceAndStaysUntilTheLibraryListsIt() async throws {
        let api = LibraryEditsMockAPI(edits: .all)
        api.savedAlbumsList = [album("l1", "Trans-Europe Express")]
        let viewModel = await makeViewModel(api)
        await openComputerWorld(viewModel, api)

        await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World")

        let added = try XCTUnwrap(viewModel.savedAlbums.first)
        XCTAssertEqual(added.id, "1440")
        XCTAssertEqual(added.name, "Computer World")
        XCTAssertEqual(added.artists, ["Kraftwerk"])
        XCTAssertEqual(added.imageURL, artwork)
        XCTAssertEqual(added.uri, "applemusic:album:1440")
        XCTAssertEqual(viewModel.savedAlbums.map(\.id), ["1440", "l1"])

        // Apple Music's library on this Mac doesn't list it yet: it stays.
        await viewModel.savedAlbumsTask?.value
        XCTAssertEqual(viewModel.savedAlbums.map(\.id), ["1440", "l1"])

        // The library lists its copy under another ID: that one shows, once.
        api.savedAlbumsList = [album("-77", "Computer World"), album("l1", "Trans-Europe Express")]
        viewModel.refreshSavedAlbums()
        await viewModel.savedAlbumsTask?.value
        XCTAssertEqual(viewModel.savedAlbums.map(\.id), ["-77", "l1"])
        XCTAssertTrue(viewModel.savedAlbumEdits.isEmpty, "the add reached the library")
    }

    /// Lets the main actor run what the press scheduled, until the condition holds.
    private func settle(until condition: () -> Bool) async {
        for _ in 0..<200 where !condition() {
            await Task.yield()
        }
    }

    /// The row shows with the button, before the service answers, and leaves again with it when
    /// the save fails.
    func testTheAlbumsSectionShowsTheAddBeforeTheAnswerAndUndoesAFailedOne() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.savedAlbumsList = [album("l1", "Trans-Europe Express")]
        let viewModel = await makeViewModel(api)
        await openComputerWorld(viewModel, api)
        let gate = LibraryEditsGate()
        api.albumGate = gate
        api.error = URLError(.notConnectedToInternet)

        let saving = Task { await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World") }
        await settle { api.startedAlbumCalls == ["saveAlbums(1440)"] }
        XCTAssertEqual(viewModel.albumLibraryState(for: "1440"), .remove)
        XCTAssertEqual(viewModel.savedAlbums.map(\.id), ["1440", "l1"], "the row shows with the button")

        gate.open()
        await saving.value
        XCTAssertEqual(viewModel.albumLibraryState(for: "1440"), .add)
        XCTAssertEqual(viewModel.savedAlbums.map(\.id), ["l1"], "a failed save takes the row back out")
    }

    /// Removed, then added again while the removal is on its way. In Apple Music the removal
    /// takes the album out of the library, and this Mac's library lists the add minutes later:
    /// the album must stay in the section all along, not vanish until the library catches up.
    func testAnAlbumRemovedAndAddedAgainAtOnceStaysInTheSection() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.albumSaved = true
        api.savedAlbumsList = [album("1440", "Computer World"), album("l1", "Trans-Europe Express")]
        let viewModel = await makeViewModel(api)
        await openComputerWorld(viewModel, api)
        let gate = LibraryEditsGate()
        api.albumGate = gate

        let removal = Task {
            await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World", confirmed: true)
        }
        await settle { api.startedAlbumCalls == ["removeSavedAlbums(1440)"] }
        XCTAssertEqual(viewModel.savedAlbums.map(\.id), ["l1"])
        let save = Task { await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World") }
        await settle { viewModel.albumLibraryState(for: "1440") == .remove }
        XCTAssertEqual(viewModel.savedAlbums.map(\.id), ["1440", "l1"], "the add shows at once")

        // The removal reached the library; the add hasn't yet, and won't for minutes.
        api.savedAlbumsList = [album("l1", "Trans-Europe Express")]
        gate.open()
        await removal.value
        await viewModel.savedAlbumsTask?.value
        XCTAssertEqual(viewModel.savedAlbums.map(\.id), ["1440", "l1"], "a read between the two keeps it")
        await save.value
        await viewModel.savedAlbumsTask?.value

        XCTAssertEqual(api.startedAlbumCalls, ["removeSavedAlbums(1440)", "saveAlbums(1440)"])
        XCTAssertEqual(viewModel.savedAlbums.map(\.id), ["1440", "l1"], "it stays until the library lists it")
    }

    /// The same, with the removal answered before the add: this Mac's library still lists the
    /// album from before the removal, which must not end the add either.
    func testAnAlbumAddedAgainRightAfterItsRemovalStaysWhileTheLibraryCatchesUp() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.albumSaved = true
        api.savedAlbumsList = [album("1440", "Computer World"), album("l1", "Trans-Europe Express")]
        let viewModel = await makeViewModel(api)
        await openComputerWorld(viewModel, api)
        await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World", confirmed: true)
        await viewModel.savedAlbumsTask?.value
        XCTAssertEqual(viewModel.savedAlbums.map(\.id), ["l1"], "the list from before still has it")

        let gate = LibraryEditsGate()
        api.albumGate = gate
        let save = Task { await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World") }
        await settle { api.startedAlbumCalls.last == "saveAlbums(1440)" }
        XCTAssertEqual(viewModel.savedAlbums.map(\.id), ["1440", "l1"], "the add shows at once")

        // Music's removal reaches the library; the add doesn't for minutes.
        api.savedAlbumsList = [album("l1", "Trans-Europe Express")]
        viewModel.refreshSavedAlbums()
        await viewModel.savedAlbumsTask?.value
        XCTAssertEqual(viewModel.savedAlbums.map(\.id), ["1440", "l1"])
        gate.open()
        await save.value
        await viewModel.savedAlbumsTask?.value
        XCTAssertEqual(viewModel.savedAlbums.map(\.id), ["1440", "l1"])

        api.savedAlbumsList = [album("-77", "Computer World"), album("l1", "Trans-Europe Express")]
        viewModel.refreshSavedAlbums()
        await viewModel.savedAlbumsTask?.value
        XCTAssertEqual(viewModel.savedAlbums.map(\.id), ["-77", "l1"])
        XCTAssertTrue(viewModel.savedAlbumEdits.isEmpty, "the add reached the library")
    }

    /// The add is answered too while this Mac's library still lists the album from before the
    /// removal: that copy says nothing about the add, so the album stays once the removal reaches
    /// the library, until the library lists it again.
    func testAnAlbumAddedAgainAndAnsweredBeforeTheRemovalShowsStays() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.albumSaved = true
        api.savedAlbumsList = [album("1440", "Computer World"), album("l1", "Trans-Europe Express")]
        let viewModel = await makeViewModel(api)
        await openComputerWorld(viewModel, api)
        await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World", confirmed: true)
        await viewModel.savedAlbumsTask?.value

        await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World")
        await viewModel.savedAlbumsTask?.value
        XCTAssertEqual(viewModel.savedAlbums.map(\.id), ["1440", "l1"], "still the copy from before")

        api.savedAlbumsList = [album("l1", "Trans-Europe Express")]
        viewModel.refreshSavedAlbums()
        await viewModel.savedAlbumsTask?.value
        XCTAssertEqual(
            viewModel.savedAlbums.map(\.id), ["1440", "l1"], "the removal reached the library, the add not yet")

        api.savedAlbumsList = [album("-77", "Computer World"), album("l1", "Trans-Europe Express")]
        viewModel.refreshSavedAlbums()
        await viewModel.savedAlbumsTask?.value
        XCTAssertEqual(viewModel.savedAlbums.map(\.id), ["-77", "l1"])
        XCTAssertTrue(viewModel.savedAlbumEdits.isEmpty)
    }

    /// Removing an album from its page leaves another artist's album of the same title listed.
    func testRemovingAnAlbumKeepsAnotherArtistsAlbumOfTheSameTitle() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.albumSaved = true
        api.savedAlbumsList = [
            album("-77", "Computer World"), album("x", "Computer World", artist: "Someone Else"),
        ]
        let viewModel = await makeViewModel(api)
        await openComputerWorld(viewModel, api)

        await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World", confirmed: true)

        XCTAssertEqual(viewModel.savedAlbums.map(\.id), ["x"])
    }

    /// Opening the window again within the playlist list's cache time still reads the Albums
    /// section: it isn't saved with the list.
    func testTheAlbumsSectionLoadsWhenThePlaylistsComeFromTheCache() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.savedAlbumsList = [album("l1", "Trans-Europe Express")]
        let saved = MusicPlaylistSummary(
            id: "p.1", name: "Italian", ownerID: "me", ownerName: "You", imageURL: nil, trackCount: 2,
            snapshotID: "applemusic")
        let cache = MockBrowsingCache(cachedPlaylists: [saved], playlistListCacheAge: 60)
        let viewModel = PlaylistBrowserViewModel(api: api, cache: cache)

        await viewModel.load()
        await viewModel.savedAlbumsTask?.value

        XCTAssertEqual(viewModel.savedAlbums.map(\.id), ["l1"])
    }

    /// Another account's albums don't stay in the section.
    func testSigningOutClearsTheAlbumsSection() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.savedAlbumsList = [album("l1", "Trans-Europe Express")]
        let viewModel = await makeViewModel(api)
        await viewModel.loadSavedAlbumState(for: "999")
        await viewModel.toggleAlbumInLibrary(albumID: "999", albumName: "Radio-Activity")

        viewModel.forgetAccount()

        XCTAssertEqual(viewModel.savedAlbums, [])
        XCTAssertTrue(viewModel.savedAlbumEdits.isEmpty)
    }

    func testASameNamedAlbumOfAnotherArtistDoesntEndTheAdd() async {
        let api = LibraryEditsMockAPI(edits: .all)
        let viewModel = await makeViewModel(api)
        await openComputerWorld(viewModel, api)
        await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World")

        api.savedAlbumsList = [album("x", "Computer World", artist: "Someone Else")]
        viewModel.refreshSavedAlbums()
        await viewModel.savedAlbumsTask?.value

        XCTAssertEqual(viewModel.savedAlbums.map(\.id), ["1440", "x"])
    }

    func testAnAlbumAddedFromElsewhereShowsUnderItsName() async {
        let api = LibraryEditsMockAPI(edits: .all)
        let viewModel = await makeViewModel(api)
        await viewModel.loadSavedAlbumState(for: "999")

        await viewModel.toggleAlbumInLibrary(albumID: "999", albumName: "Radio-Activity")

        XCTAssertEqual(viewModel.savedAlbums.map(\.name), ["Radio-Activity"])
        XCTAssertEqual(viewModel.savedAlbums.first?.uri, "spotify:album:999")
    }

    func testARemovedAlbumLeavesAtOnceAndStaysOutWhileTheListStillHasIt() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.albumSaved = true
        api.savedAlbumsList = [album("-77", "Computer World"), album("l1", "Trans-Europe Express")]
        let viewModel = await makeViewModel(api)
        await viewModel.loadSavedAlbumState(for: "1440")

        // Removed from the catalog album's page: the library lists it under another ID.
        await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World", confirmed: true)
        XCTAssertEqual(viewModel.savedAlbums.map(\.id), ["l1"])

        await viewModel.savedAlbumsTask?.value
        XCTAssertEqual(viewModel.savedAlbums.map(\.id), ["l1"], "the library on this Mac still lists it")

        api.savedAlbumsList = [album("l1", "Trans-Europe Express")]
        viewModel.refreshSavedAlbums()
        await viewModel.savedAlbumsTask?.value
        XCTAssertEqual(viewModel.savedAlbums.map(\.id), ["l1"])
        XCTAssertTrue(viewModel.savedAlbumEdits.isEmpty, "the removal reached the library")
    }

    func testAnEditTheListNeverShowsEndsAfterItsLifetime() async {
        let api = LibraryEditsMockAPI(edits: .all)
        let clock = Clock()
        let viewModel = await makeViewModel(api, clock: clock)
        await openComputerWorld(viewModel, api)
        await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World")
        await viewModel.savedAlbumsTask?.value

        clock.now += PlaylistBrowserViewModel.savedAlbumEditLifetime - 1
        viewModel.refreshSavedAlbums()
        await viewModel.savedAlbumsTask?.value
        XCTAssertEqual(viewModel.savedAlbums.map(\.id), ["1440"])

        clock.now += 2
        viewModel.refreshSavedAlbums()
        await viewModel.savedAlbumsTask?.value
        XCTAssertEqual(viewModel.savedAlbums, [])
    }

    func testAFailedReadKeepsTheListTheSidebarHas() async {
        let api = LibraryEditsMockAPI(edits: .all)
        api.savedAlbumsList = [album("l1", "Trans-Europe Express")]
        let viewModel = await makeViewModel(api)

        api.savedAlbumsError = URLError(.notConnectedToInternet)
        api.savedAlbumsList = []
        viewModel.refreshSavedAlbums()
        await viewModel.savedAlbumsTask?.value

        XCTAssertEqual(viewModel.savedAlbums.map(\.id), ["l1"])
        XCTAssertNil(viewModel.savedAlbumsError, "albums are listed, so no line says otherwise (#1296)")
    }

    /// A library without albums is an answer too: a later failed read brings up no section (#1296).
    func testAFailedReadAfterAnEmptyListShowsNoLine() async {
        let api = LibraryEditsMockAPI(edits: .all)
        let viewModel = await makeViewModel(api)
        XCTAssertNil(viewModel.savedAlbumsError)

        api.savedAlbumsError = URLError(.notConnectedToInternet)
        viewModel.refreshSavedAlbums()
        await viewModel.savedAlbumsTask?.value

        XCTAssertNil(viewModel.savedAlbumsError)
    }

    func testAFailedAddPutsNothingInTheSidebar() async {
        let api = LibraryEditsMockAPI(edits: .all)
        let viewModel = await makeViewModel(api)
        await openComputerWorld(viewModel, api)
        api.error = AppleMusicLibraryEditError.requestFailed

        await viewModel.toggleAlbumInLibrary(albumID: "1440", albumName: "Computer World")

        XCTAssertEqual(viewModel.savedAlbums, [])
    }

    /// A pinned album that is also in the library is listed once, by its pin: two rows with one
    /// selection tag would both highlight.
    func testAPinnedSavedAlbumIsListedByItsPinAlone() {
        let saved = [album("l1", "Trans-Europe Express"), album("l2", "Autobahn")]
        let pins = SavedAlbumsSidebarSectionContent.pins([album("l2", "Autobahn")])

        let pinned = Set(pins.map(\.id))
        XCTAssertEqual(SavedAlbumsSidebarSectionContent.unpinned(saved, isPinned: pinned.contains).map(\.id), ["l1"])
        XCTAssertEqual(
            SavedAlbumsSidebarSectionContent.unpinned(saved, isPinned: { _ in false }).map(\.id), ["l1", "l2"])
    }

    /// A click on an album of the section opens it like its pin would, also when nothing is pinned.
    func testClickingASavedAlbumOpensIt() {
        let pins = SavedAlbumsSidebarSectionContent.pins([album("l1", "Trans-Europe Express")])
        let selection = SidebarSelection.pinnedItem(PinnedItem.id(forKind: .album, spotifyID: "l1"))

        XCTAssertEqual(
            PlaylistBrowserSidebarSelectionHandling.selectionChangeAction(
                oldValue: .home, newValue: selection, pinnedItems: pins, sidebar: .on(selection)),
            .activatePinned(pins[0]))
        XCTAssertEqual(
            PlaylistBrowserSidebarSelectionHandling.clickAction(
                clicked: selection, currentSelection: selection, currentTarget: .sidebar(.home), pinnedItems: pins),
            .activatePinned(pins[0]))
        XCTAssertEqual(pins[0].kind, .album)
        XCTAssertEqual(pins[0].subtitle, "Kraftwerk")
    }
}
