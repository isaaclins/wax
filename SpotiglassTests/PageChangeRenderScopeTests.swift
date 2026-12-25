import AppKit
import Combine
import SwiftUI
import XCTest

@testable import Spotiglass

/// A page change must not re-announce what didn't change (#675). The browser binds the command
/// palette again on each page change, and every value it set announced a change, also the same
/// value again: going from Home to Search announced 19 changes, to a playlist 28. Each one
/// re-renders the window from its root (the scene observes the palette) and rebuilds the menus,
/// which took ⌘F to Search 94 ms and a sidebar click 82 ms in a Release build. The player bar was
/// built again on each of them too.
@MainActor
final class PageChangeRenderScopeTests: XCTestCase {
    override func tearDown() {
        ViewBodyTally.counts = nil
        ViewTestHost.tearDownAll()
        super.tearDown()
    }

    /// The real browser window at Home, with three playlists in the sidebar.
    private func hostBrowserAtHome() async throws -> (
        PlaylistBrowserViewModel, CommandPaletteManager, LyricsOverlayController
    ) {
        let (browser, palette, lyrics, _, _) = try await hostBrowserAtHomeWithAPI()
        return (browser, palette, lyrics)
    }

    private func hostBrowserAtHomeWithAPI() async throws -> (
        PlaylistBrowserViewModel, CommandPaletteManager, LyricsOverlayController, MockBrowsingAPI, NSWindow
    ) {
        let api = MockBrowsingAPI(
            playlistResults: [
                .success([
                    PlaylistBrowsingTestFixtures.playlist(id: "p1", name: "Focus"),
                    PlaylistBrowsingTestFixtures.playlist(id: "p2", name: "Daily"),
                    PlaylistBrowsingTestFixtures.playlist(id: "p3", name: "Gym"),
                ])
            ],
            trackResults: ["p2": [.success((1...20).map { PlaylistBrowsingTestFixtures.track(id: "t\($0)") })]]
        )
        let browserVM = PlaylistBrowserViewModel(api: api, cache: MockBrowsingCache())
        await browserVM.loadIfNeeded()
        await browserVM.selectSidebar(.home)
        let playbackHost = SpotiglassPlaybackHost(
            provider: SpotifyPlaybackProvider(playbackAPI: MockPlaybackAPI(), webCommander: MockWebPlaybackCommander())
        )
        let palette = CommandPaletteManager()
        let store = PinnedItemsStore(cache: InMemoryPinnedItemsCache())
        store.bind(userID: "u1")
        let lyrics = LyricsOverlayController()
        let controller = ViewTestHost.host(
            PlaylistBrowserView(
                viewModel: browserVM,
                playbackHost: playbackHost,
                catalogProvider: api,
                commandPaletteManager: palette,
                signOut: {}
            )
            .pinnedItemsStore(store)
            .environmentObject(lyrics),
            size: CGSize(width: 1_600, height: 1_000)
        )
        await AppKitTestSupport.settle()
        let window = try XCTUnwrap(controller.view.window)
        window.setContentSize(NSSize(width: 1_700, height: 1_000))
        await AppKitTestSupport.settle()
        return (browserVM, palette, lyrics, api, window)
    }

    /// Records every value each of the palette's published properties announces, starting with
    /// the one it holds now, and returns those that announced a value they already had.
    private func repeatedAnnouncements(
        of palette: CommandPaletteManager,
        lyrics: LyricsOverlayController,
        during change: () async -> Void
    ) async -> [String] {
        var repeated: [String] = []
        var subscriptions: [AnyCancellable] = []
        func watch<Value: Equatable>(_ name: String, _ publisher: Published<Value>.Publisher) {
            var last: Value?
            publisher.sink { value in
                if let last, last == value { repeated.append("\(name) = \(value)") }
                last = value
            }
            .store(in: &subscriptions)
        }
        watch("canEnqueueTrackSelection", palette.$canEnqueueTrackSelection)
        watch("trackSelectionPinState", palette.$trackSelectionPinState)
        watch("canNavigateBack", palette.$canNavigateBack)
        watch("isSidebarVisible", palette.$isSidebarVisible)
        watch("canTogglePlayback", palette.$canTogglePlayback)
        watch("canToggleLyrics", palette.$canToggleLyrics)
        watch("canSkipTrack", palette.$canSkipTrack)
        watch("canConnectPlayback", palette.$canConnectPlayback)
        watch("shuffleEnabled", palette.$shuffleEnabled)
        watch("repeatMode", palette.$repeatMode)
        watch("canMutatePlaybackTransport", palette.$canMutatePlaybackTransport)
        watch("canMutateRepeat", palette.$canMutateRepeat)
        watch("isPrefetchRunning", palette.$isPrefetchRunning)
        watch("availableSearchCategories", palette.viewModel.$availableSearchCategories)
        // The lyrics as well: every page change closes them. The lyrics' layer observes the
        // first, the frame around them, the page, the toolbar and the menus the others (#674, #752).
        watch("lyrics.presentation", lyrics.presentation.$isPresented)
        watch("lyrics.chromePresentation", lyrics.chromePresentation.$isPresented)
        watch("lyrics.coverPresentation", lyrics.coverPresentation.$isPresented)
        watch("lyrics.toolbarPresentation", lyrics.toolbarPresentation.$isPresented)
        watch("lyrics.menuPresentation", lyrics.menuPresentation.$isPresented)
        ViewBodyTally.counts = [:]
        await change()
        await AppKitTestSupport.settle()
        subscriptions.removeAll()
        // The player bar shows nothing of the page: building it again measured its whole layout
        // before the new page could show.
        for bar in ["BrowserTransportBar", "PlaybackControlsView"] {
            XCTAssertNil(ViewBodyTally.counts?[bar], "\(bar) was built again for a page change")
        }
        ViewBodyTally.counts = nil
        return repeated
    }

    func testOpeningSearchAnnouncesOnlyWhatChanged() async throws {
        let (browser, palette, lyrics) = try await hostBrowserAtHome()
        let repeated = await repeatedAnnouncements(of: palette, lyrics: lyrics) {
            // What ⌘F, the View menu and the palette's Search run.
            palette.execute(commandID: CommandPaletteCommandID.openSearch)
            let opened = await AppKitTestSupport.settle(until: { browser.sidebarSelection == .search })
            XCTAssertTrue(opened, "Search never opened")
        }
        XCTAssertEqual(browser.sidebarSelection, .search)
        XCTAssertEqual(repeated, [], "announced again without a change")
    }

    func testOpeningAPlaylistAnnouncesOnlyWhatChanged() async throws {
        let (browser, palette, lyrics) = try await hostBrowserAtHome()
        let repeated = await repeatedAnnouncements(of: palette, lyrics: lyrics) {
            // What a click on its sidebar row does: the list sets its selection.
            browser.sidebarSelection = .playlist("p2")
            let opened = await AppKitTestSupport.settle(until: {
                PlaylistBrowsingTestFixtures.playlistTracks(browser.detailState).count == 20
            })
            XCTAssertTrue(opened, "the playlist never opened")
        }
        XCTAssertEqual(repeated, [], "announced again without a change")
    }

    /// Return on a playlist in the palette (#799), and a click on its sidebar row (#675), show the
    /// new place in the sidebar, the title and Back before the page has anything to show. That
    /// first frame ran every view that observes the browser (the window's body, Home under it,
    /// the queue column), which took a pick 48-60 ms and a click 56-62 ms in a Release build. Now
    /// it runs only the views that show where the browser is.
    func testOpeningAPlaylistFromThePaletteShowsItWithoutRunningTheWholeBrowser() async throws {
        let (browser, palette, _, api, window) = try await hostBrowserAtHomeWithAPI()
        // The page waits on its last read, after the sidebar, the trail and Back have changed
        // and before the page's own state does: the frame the latency probe times.
        let hold = MockBrowsingAPI.LastReadHold()
        api.lastReadHolds["p2"] = hold
        defer { hold.release.signal() }
        XCTAssertNotEqual(window.title, "Daily")

        ViewBodyTally.counts = [:]
        // What Return on the palette's "Daily" result runs.
        palette.execute(commandID: "navigation.playlist.open", args: ["playlistID": .string("p2")])
        let reading = await hold.entered.wait(timeout: .seconds(mustHappenTimeout))
        XCTAssertTrue(reading, "the playlist never started loading")
        await AppKitTestSupport.settle()

        XCTAssertEqual(browser.sidebarSelection, .playlist("p2"))
        XCTAssertTrue(browser.canNavigateBack)
        XCTAssertNotNil(ViewBodyTally.counts?["SidebarSelectionList"], "the sidebar didn't show the playlist")
        XCTAssertEqual(window.title, "Daily", "the window wasn't named after the playlist")
        // The list alone follows the selection: with it, the sidebar built each of its rows again.
        for view in [
            "PlaylistBrowserView", "HomeView", "PlaylistBrowserMainDetailColumn", "BrowserTransportBar",
            "PlaylistBrowserSidebar", "PlaylistsSidebarSectionContent",
        ] {
            XCTAssertNil(ViewBodyTally.counts?[view], "\(view) ran before the page had anything new to show")
        }
        ViewBodyTally.counts = nil

        hold.release.signal()
        let opened = await AppKitTestSupport.settle(until: {
            PlaylistBrowsingTestFixtures.playlistTracks(browser.detailState).count == 20
        })
        XCTAssertTrue(opened, "the playlist never opened")
    }

    /// ⌘L on Home (#1325) took 54-82 ms to show the album: the title and Back came first, in a
    /// frame of their own, and the page then ran the window's body and the sidebar again before it
    /// could show. Now the album's page is up in the same turn as the title, and only the page's
    /// own column runs for it.
    func testOpeningAnAlbumShowsItsPageAtOnceWithoutRunningTheWholeBrowser() async throws {
        let (browser, _, _, _, window) = try await hostBrowserAtHomeWithAPI()
        XCTAssertEqual(browser.detailState, .loaded(.home))

        // `immediate`: up to the album's read, the part that runs before the next frame.
        ViewBodyTally.counts = [:]
        let opening = Task.immediate {
            await browser.selectAlbum(id: "a1", displayTitle: "Album", displaySubtitle: "Artist", artworkURL: nil)
        }
        XCTAssertTrue(browser.canNavigateBack)
        XCTAssertEqual(browser.detailState, .loading, "the page waits a turn behind the title")
        await opening.value
        await AppKitTestSupport.settle()
        XCTAssertEqual(window.title, "Album")
        XCTAssertNotNil(ViewBodyTally.counts?["PlaylistBrowserMainDetailColumn"], "the page didn't show the change")
        // The closed lyrics over the page stay built (#674): the page's own identity must not reach
        // what is laid over it, or each load throws them away and builds them again.
        for view in [
            "PlaylistBrowserView", "PlaylistBrowserSidebar", "SidebarSelectionList", "BrowserTransportBar",
            "LyricsOverlayLayer",
        ] {
            XCTAssertNil(ViewBodyTally.counts?[view], "\(view) ran for a change of the page")
        }
    }

    /// Taking Home down was half the frame that shows the loading sign (#1325): it waits for the
    /// frame after. A page that comes before then still starts as a page of its own, not with the
    /// scroll position of the one it replaces.
    func testThePageLeftForALoadComesDownInTheNextFrame() async {
        let page = BrowserPageState()
        func playlist(_ id: String) -> BrowsingLoadState<BrowsingDetailContent> {
            .loaded(
                .playlist(
                    PlaylistDetailViewModel(
                        playlist: PlaylistRowViewModel(
                            PlaylistBrowsingTestFixtures.playlist(id: id, name: id, snapshotID: "s")),
                        tracks: [])))
        }
        page.detailState = playlist("a")
        let first = page.drawn.page.visit
        XCTAssertEqual(page.drawn.page.state, playlist("a"), "a page is built at once")

        page.detailState = .loading
        XCTAssertEqual(page.drawn.page.state, playlist("a"), "the frame with the loading sign takes the page down")
        let down = await AppKitTestSupport.settle(until: { page.drawn.page.state == .loading })
        XCTAssertTrue(down, "the page left stays built under the loading sign")

        page.detailState = playlist("b")
        let second = page.drawn.page.visit
        XCTAssertGreaterThan(second, first)
        page.detailState = .loading
        page.detailState = playlist("c")
        XCTAssertEqual(page.drawn.page.state, playlist("c"))
        XCTAssertGreaterThan(page.drawn.page.visit, second, "the new page took over the old one's place")
        await AppKitTestSupport.settle()
        XCTAssertEqual(page.drawn.page.state, playlist("c"), "a late take-down hid the new page")

        // A refresh keeps the page, and with it where you scrolled to.
        let visit = page.drawn.page.visit
        page.detailState = .refreshing(playlist("c").currentValue!)
        XCTAssertEqual(page.drawn.page.visit, visit)
    }

    /// The window doesn't observe the page any more (#1325), so what follows it has to hear of it
    /// by itself: here the menu bar's items for the selected songs.
    func testTheMenuBarFollowsThePageOnItsOwn() async throws {
        let (browser, palette, _) = try await hostBrowserAtHome()
        await browser.selectSidebar(.playlist("p2"))
        browser.selectedDetailTrackIDs = ["t1"]
        await AppKitTestSupport.settle()
        XCTAssertEqual(palette.trackSelectionPinState, .pin)

        browser.detailState = .loading
        let followed = await AppKitTestSupport.settle(until: { palette.trackSelectionPinState == .unavailable })
        XCTAssertTrue(followed, "the menu bar still offers to pin a song that isn't on screen")
    }

    /// A playlist's row takes no songs while its own page is open, and takes them again after; only
    /// that row runs for it. Refresh in the toolbar goes busy with the page.
    func testTheOpenPlaylistsRowAndRefreshFollowThePageOnTheirOwn() async throws {
        let (browser, _, _) = try await hostBrowserAtHome()
        browser.currentUserID = PlaylistBrowsingTestFixtures.playlist(id: "p2", name: "Daily").ownerID
        await AppKitTestSupport.settle()

        ViewBodyTally.counts = [:]
        await browser.selectSidebar(.playlist("p2"))
        var followed = await AppKitTestSupport.settle(until: {
            ViewBodyTally.counts?["PlaylistRowSongDrop:p2:false"] != nil
        })
        XCTAssertTrue(followed, "the open playlist's row still takes its own songs")

        let open = try XCTUnwrap(browser.detailState.currentValue)
        ViewBodyTally.counts = [:]
        browser.detailState = .refreshing(open)
        followed = await AppKitTestSupport.settle(until: {
            ViewBodyTally.counts?["UnifiedRefreshToolbarButton:busy"] != nil
        })
        XCTAssertTrue(followed, "Refresh doesn't show that the page is refreshing")

        ViewBodyTally.counts = [:]
        browser.detailState = .loaded(.home)
        followed = await AppKitTestSupport.settle(until: {
            ViewBodyTally.counts?["PlaylistRowSongDrop:p2:true"] != nil
        })
        XCTAssertTrue(followed, "the row takes no songs after its page closed")
        XCTAssertNil(ViewBodyTally.counts?["PlaylistRowSongDrop:p1:true"], "another playlist's row ran too")
    }

    /// The sidebar's rename of an empty playlist waits for its page to say it is empty (#478), and
    /// the sidebar doesn't observe the page.
    func testARenameWaitingForAnEmptyPageAnnouncesThePage() {
        let browser = PlaylistBrowserViewModel(
            api: MockBrowsingAPI(playlistResults: [], trackResults: [:]), cache: MockBrowsingCache())
        var announced = 0
        browser.playlistNameEditRequestID = "p1"
        let watch = browser.objectWillChange.sink { announced += 1 }
        defer { watch.cancel() }

        browser.detailState = .loading
        XCTAssertEqual(announced, 1, "the sidebar's row never hears that the page is up")

        browser.playlistNameEditRequestID = nil
        announced = 0
        browser.detailState = .loaded(.home)
        XCTAssertEqual(announced, 0, "every view of the browser runs for a new page")
    }
}
