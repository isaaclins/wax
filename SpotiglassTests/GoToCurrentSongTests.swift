import AppKit
import SwiftUI
import XCTest

@testable import Spotiglass

/// Go to Current Song (#1062): ⌘L, the menu and the palette open the list the song in the player
/// bar plays from and select its row, or the song's album when no list in Wax plays it.
@MainActor
final class GoToCurrentSongTests: XCTestCase {
    private func song(_ id: String, albumID: String? = "album-1") -> PlaybackNowPlaying {
        PlaybackNowPlaying(
            name: "Track \(id)", artists: ["Artist"], albumName: "Album", albumID: albumID, albumArtURL: nil,
            durationMilliseconds: 180_000, positionMilliseconds: 0, uri: "spotify:track:\(id)")
    }

    private func library(
        _ tracksOfTwo: [String], saved: [String] = [], cache: MockBrowsingCache = MockBrowsingCache(),
        albumTracks: [String] = []
    ) -> (PlaylistBrowserViewModel, MockBrowsingAPI) {
        let api = MockBrowsingAPI(
            playlistResults: [
                .success([
                    PlaylistBrowsingTestFixtures.playlist(id: "one", name: "One"),
                    PlaylistBrowsingTestFixtures.playlist(id: "two", name: "Two", snapshotID: "two-snapshot"),
                ])
            ],
            trackResults: [
                "one": [.success([PlaylistBrowsingTestFixtures.track(id: "x")])],
                "two": [.success(tracksOfTwo.map(PlaylistBrowsingTestFixtures.track(id:)))],
            ],
            albumTracksHandler: { _, _, _ in
                albumTracks.map { id in
                    guard case .track(let track) = PlaylistBrowsingTestFixtures.track(id: id).content else {
                        fatalError()
                    }
                    return track
                }
            },
            savedTracksResult: .success(
                MusicSavedTracksResult(
                    tracks: saved.map(PlaylistBrowsingTestFixtures.track(id:)),
                    totalAvailable: saved.count))
        )
        return (PlaylistBrowserViewModel(api: api, cache: cache), api)
    }

    func testOpensThePlaylistTheSongPlaysFromAndSelectsAndRevealsItsRow() async {
        let (viewModel, _) = library(["a", "b", "c"])
        await viewModel.load()
        XCTAssertEqual(viewModel.sidebarSelection, .home)
        var openedAlbum = false

        await viewModel.goToCurrentSong(song("c"), playingFrom: "two") { _ in openedAlbum = true }

        XCTAssertEqual(viewModel.sidebarSelection, .playlist("two"))
        XCTAssertEqual(viewModel.selectedDetailTrackIDs, ["c"])
        XCTAssertEqual(viewModel.detailTrackSelection.reveal.take(), "c", "the list scrolls to the row")
        XCTAssertFalse(openedAlbum)
        // Back returns to where you were.
        XCTAssertTrue(viewModel.canNavigateBack)
    }

    func testLikedSongs() async {
        let (viewModel, _) = library(["a"], saved: ["l1", "l2"])
        await viewModel.load()

        await viewModel.goToCurrentSong(
            song("l2"), playingFrom: SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID
        ) { _ in XCTFail("Liked Songs holds the song") }

        XCTAssertEqual(viewModel.sidebarSelection, .likedSongs)
        XCTAssertEqual(viewModel.selectedDetailTrackIDs, ["l2"])
    }

    /// On the list already: nothing loads again, the row is selected at once.
    func testListOnScreenSelectsTheRowWithoutLoadingAgain() async {
        let (viewModel, api) = library(["a", "b", "c"])
        await viewModel.load()
        await viewModel.selectPlaylist(id: "two")
        let reads = api.playlistTracksInvocationCountByID["two"]

        await viewModel.goToCurrentSong(song("b"), playingFrom: "two") { _ in XCTFail("the list holds the song") }

        XCTAssertEqual(viewModel.selectedDetailTrackIDs, ["b"])
        XCTAssertEqual(api.playlistTracksInvocationCountByID["two"], reads)
    }

    /// The saved songs show before the service answers: the row is selected then, not after the read.
    func testRowIsSelectedFromTheSavedSongsBeforeTheReadIsBack() async {
        let two = PlaylistBrowsingTestFixtures.playlist(id: "two", name: "Two", snapshotID: "two-snapshot")
        let cache = MockBrowsingCache(
            cachedPlaylists: [two], cachedTracks: ["two": ["a", "c"].map(PlaylistBrowsingTestFixtures.track(id:))],
            playlistListCacheAge: 0, expiredTrackIDs: ["two"])
        let (viewModel, api) = library(["a", "c"], cache: cache)
        await viewModel.load()
        let hold = AsyncSignal()
        api.playlistTracksHold = hold

        let going = Task { await viewModel.goToCurrentSong(song("c"), playingFrom: "two") { _ in } }
        for _ in 0..<10_000 where viewModel.selectedDetailTrackIDs.isEmpty { await Task.yield() }

        XCTAssertEqual(viewModel.selectedDetailTrackIDs, ["c"], "selected while the read is still out")
        hold.signal()
        await going.value
        XCTAssertEqual(viewModel.selectedDetailTrackIDs, ["c"])
    }

    /// Started from another app, from Home or search, or from a list that is gone: the album opens.
    func testWithoutAListInWaxTheSongsAlbumOpensWithTheSongSelected() async {
        for listID in [nil, "a-list-not-in-the-library"] as [String?] {
            let (viewModel, _) = library(["a"], albumTracks: ["s1", "s2"])
            await viewModel.load()
            var opened: [String?] = []

            await viewModel.goToCurrentSong(song("s2"), playingFrom: listID) { song in
                opened.append(song.albumID)
                await viewModel.selectAlbum(
                    id: song.albumID!, displayTitle: "Album", displaySubtitle: "Artist", artworkURL: nil)
            }

            XCTAssertEqual(opened, ["album-1"], "playing from \(listID ?? "nowhere")")
            XCTAssertEqual(viewModel.shownPlaylistDetail?.playlist.id, "album-1")
            XCTAssertEqual(viewModel.selectedDetailTrackIDs, ["s2"])
        }
    }

    /// The song was removed from its playlist since it started: the album opens instead.
    func testAListThatNoLongerHoldsTheSongFallsBackToTheAlbum() async {
        let (viewModel, _) = library(["a", "b"])
        await viewModel.load()
        var openedAlbum = false

        await viewModel.goToCurrentSong(song("gone"), playingFrom: "two") { _ in openedAlbum = true }

        XCTAssertTrue(openedAlbum)
    }

    /// An Apple Music song started from another list carries that list's URI: the row with the same
    /// title, artists and length is the one.
    func testRowIsFoundBySongWhenTheURIDiffers() {
        let rows = TrackRowViewModel.numberedPlaylistRows(["a", "b"].map(PlaylistBrowsingTestFixtures.track(id:)))
        let playing = PlaybackNowPlaying(
            name: "Track b", artists: ["Artist"], albumName: nil, albumID: nil, albumArtURL: nil,
            durationMilliseconds: 180_500, positionMilliseconds: 0, uri: "applemusic:song:999")
        XCTAssertEqual(PlaylistBrowserViewModel.row(of: playing, in: rows)?.id, "b")
    }

    // MARK: - Command

    func testCommandIsOnCommandLAndRebindable() throws {
        let spec = try XCTUnwrap(
            CommandPaletteCommandCatalog.bindable.first { $0.commandID == CommandPaletteCommandID.goToCurrentSong })
        XCTAssertEqual(spec.defaultKeystroke, "cmd-l")
        XCTAssertEqual(spec.title, SpotiglassL10n.string("palette.command.navigation.currentSong.reveal.title"))
        XCTAssertTrue(CommandPaletteCommandCatalog.defaultKeymapJSON.contains(CommandPaletteCommandID.goToCurrentSong))
        let keymap = CommandPaletteKeymapStore(
            settingsStore: SpotiglassSettingsStore(fileURL: makeCommandPaletteTestsTempSettingsURL()))
        let shortcut = try XCTUnwrap(keymap.menuShortcut(for: CommandPaletteCommandID.goToCurrentSong))
        XCTAssertEqual(shortcut.key, KeyEquivalent("l"))
        XCTAssertEqual(shortcut.modifiers, .command)
    }

    /// Dimmed and left out of the palette with nothing in the player bar; ⌘L then goes on to the app.
    func testCommandNeedsASongInThePlayerBar() {
        let keymap = CommandPaletteKeymapStore(
            settingsStore: SpotiglassSettingsStore(fileURL: makeCommandPaletteTestsTempSettingsURL()))
        let manager = CommandPaletteManager(keymapStore: keymap)
        manager.isSignedIn = true
        var runs = 0
        manager.goToCurrentSong = { runs += 1 }
        func listed() -> Bool {
            manager.viewModel.staticItemsProvider().contains { $0.id == CommandPaletteCommandID.goToCurrentSong }
        }
        let commandL = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0, windowNumber: 0,
            context: nil, characters: "l", charactersIgnoringModifiers: "l", isARepeat: false, keyCode: 37)!

        XCTAssertFalse(listed())
        XCTAssertFalse(manager.handleKeyEvent(commandL))

        manager.setCurrentSongAvailability(true)
        XCTAssertTrue(listed())
        XCTAssertTrue(manager.handleKeyEvent(commandL))
        let ran = expectation(description: "runs")
        Task { @MainActor in
            for _ in 0..<1_000 where runs == 0 { await Task.yield() }
            ran.fulfill()
        }
        wait(for: [ran], timeout: 5)
        XCTAssertEqual(runs, 1)
    }

    /// The other service's song (the one you hear) isn't in this window's library (#396).
    func testAvailabilityFollowsTheSongOfThisService() async {
        let playback = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: MockPlaybackAPI(), webCommander: MockWebPlaybackCommander()))
        let manager = CommandPaletteManager()
        manager.bindPlaybackReadiness(to: playback)
        XCTAssertFalse(manager.canGoToCurrentSong)

        playback.setConnectionState(.paused(song("a")))
        for _ in 0..<1_000 where !manager.canGoToCurrentSong { await Task.yield() }
        XCTAssertTrue(manager.canGoToCurrentSong)

        playback.setConnectionState(.ready(deviceID: "device"))
        for _ in 0..<1_000 where manager.canGoToCurrentSong { await Task.yield() }
        XCTAssertFalse(manager.canGoToCurrentSong)
    }
}
