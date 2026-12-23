import Combine
import SwiftUI
import XCTest

@testable import Spotiglass

/// Covers the dedicated catalog Search surface: sidebar routing, pill filtering,
/// the minimum-query-length network gate, and the command-palette handoff.
@MainActor
final class CatalogSearchViewTests: XCTestCase {
    override func tearDown() {
        ViewTestHost.tearDownAll()
        super.tearDown()
    }

    // MARK: - Fixtures

    private func makeBrowserViewModel() -> PlaylistBrowserViewModel {
        let api = MockBrowsingAPI(
            playlistResults: [.success([PlaylistBrowsingTestFixtures.playlist(id: "one", name: "One")])],
            trackResults: [:]
        )
        return PlaylistBrowserViewModel(api: api, cache: MockBrowsingCache())
    }

    private func makeCatalogResults() -> MusicSearchResults {
        MusicSearchResults(
            tracks: [
                MusicTrack(
                    id: "t1",
                    name: "Found Song",
                    artists: ["Found Artist"],
                    albumArtworkURL: nil,
                    durationMilliseconds: 120_000,
                    isExplicit: false,
                    isPlayable: true,
                    linkedFromID: nil,
                    uri: "spotify:track:t1"
                )
            ],
            artists: [
                MusicArtist(id: "a1", name: "Found Artist", imageURL: nil, uri: "spotify:artist:a1")
            ],
            albums: [
                MusicAlbum(
                    id: "al1", name: "Found Album", artists: ["Found Artist"], imageURL: nil, uri: "spotify:album:al1")
            ],
            playlists: [
                PlaylistBrowsingTestFixtures.playlist(id: "p1", name: "Found Playlist")
            ]
        )
    }

    /// Search view model whose provider records every call it receives.
    private func makeSearchViewModel(
        results: MusicSearchResults? = nil,
        onCall: (@Sendable () -> Void)? = nil
    ) -> CatalogSearchViewModel {
        let viewModel = CatalogSearchViewModel()
        let payload = results ?? makeCatalogResults()
        viewModel.searchProvider = { _, offset, _ in
            onCall?()
            // Only the first page carries results, so paging terminates.
            return offset == 0
                ? payload
                : MusicSearchResults(tracks: [], artists: [], albums: [], playlists: [])
        }
        return viewModel
    }

    // MARK: - Sidebar routing

    func testSidebarSearchSelectionRoutesToSearchSurface() async {
        let viewModel = makeBrowserViewModel()

        await viewModel.selectSidebar(.search)

        XCTAssertEqual(viewModel.sidebarSelection, .search)
        XCTAssertEqual(viewModel.detailState, .loaded(.search))
    }

    func testSidebarSearchSelectionShowsSearchBreadcrumb() async {
        let viewModel = makeBrowserViewModel()

        await viewModel.selectSidebar(.search)

        XCTAssertEqual(viewModel.breadcrumbPath.count, 1)
        XCTAssertEqual(viewModel.breadcrumbPath.first?.kind, .search)
        XCTAssertEqual(viewModel.breadcrumbPath.first?.systemImage, "magnifyingglass")
        XCTAssertEqual(
            viewModel.breadcrumbPath.first?.label,
            ViewTestHost.localizedString("browser.search")
        )
    }

    func testCatalogSearchTrackOptionsUseTheSearchRowTargetWithoutMove() throws {
        let track = TrackRowViewModel.numberedTopTracks([makeCatalogResults().tracks[0]])[0]
        let browserViewModel = makeBrowserViewModel()
        browserViewModel.detailState = .loaded(.search)
        let menu = TrackOpsMenuItems(
            targets: [track],
            browserViewModel: browserViewModel,
            sourcePlaylistID: nil
        )
        .pinnedItemsStore(PinnedItemsStore(cache: InMemoryPinnedItemsCache()))

        XCTAssertNoThrow(try menu.inspect().find(text: SpotiglassL10n.string("browser.addToPlaylist")))
        XCTAssertThrowsError(
            try menu.inspect().find(text: SpotiglassL10n.string("browser.moveToPlaylist"))
        )
    }

    func testSearchSurfaceRendersTheCatalogSearchView() async {
        let viewModel = makeBrowserViewModel()
        await viewModel.selectSidebar(.search)
        // The pills only exist once there is a query to filter: with an empty
        // query they were presenting themselves as active filters over nothing
        // (#164).
        viewModel.catalogSearch.query = "daft punk"

        let view = CatalogSearchView(
            viewModel: viewModel,
            searchViewModel: viewModel.catalogSearch,
            playbackViewModel: PlaybackSessionViewModel(
                provider: SpotifyPlaybackProvider(
                    playbackAPI: MockPlaybackAPI(), webCommander: MockWebPlaybackCommander()),
                defaults: makeEphemeralDefaults()
            ),
            queueViewModel: QueueViewModel(
                provider: SpotifyPlaybackProvider(playbackAPI: MockPlaybackAPI()),
                playbackSession: PlaybackSessionViewModel(
                    provider: SpotifyPlaybackProvider(
                        playbackAPI: MockPlaybackAPI(), webCommander: MockWebPlaybackCommander()),
                    defaults: makeEphemeralDefaults()
                )
            ),
            hasPlaybackDevice: false
        )
        .pinnedItemsStore(PinnedItemsStore(cache: InMemoryPinnedItemsCache()))

        ViewTestHost.host(view, size: CGSize(width: 900, height: 600))
        ViewTestHost.assertFindLocalizedText("search.category.all", in: view)
    }

    // MARK: - Keyboard focus

    @MainActor
    private final class ResultRows: ObservableObject {
        /// The row that holds the keyboard, by its position in the results; 0 is none.
        @Published var focused = 0
        /// The row that has it now.
        var hasKeyboard: Int?
        /// Where each row's place sits in the results' scroll view, by its position.
        var frames: [Int: CGRect] = [:]
        /// The rows that are built, by their position.
        var built: Set<Int> = []
        /// Every height the results were scrolled to.
        var offsets: [CGFloat] = []
    }

    /// Song rows in search results' scroll view and stack, under the Tracks heading, in a window too low for
    /// three rows.
    private struct KeyboardResults: View {
        @ObservedObject var model: ResultRows
        @State private var selection = TrackStackSelection()
        @FocusState private var focused: Int?

        static let height = TrackListRow.listRowHeight * 3.2
        private static let tracks = (1...8).map { index in
            TrackRowViewModel(
                topTrack: PlaylistBrowsingTestFixtures.fallbackTrack(
                    id: "r\(index)", name: "Row \(index)", artistId: "a1"),
                listPosition: index)
        }

        var body: some View {
            let order = Self.tracks.map(\.id)
            LookRingRoomScrollView {
                VStack(spacing: SpotiglassDesign.Layout.sectionTitleSpacing) {
                    HomeSectionHeader(title: "Tracks")
                    ForEach(Self.tracks) { track in
                        TrackStackRow(trackID: track.id, activate: { false }) {
                            KeyboardResultRow(track: track, model: model)
                        }
                        .onGeometryChange(for: CGRect.self) {
                            $0.frame(in: .named("results"))
                        } action: { frame in
                            model.frames[track.listPosition] = frame
                        }
                        .focused($focused, equals: track.listPosition)
                        .trackStackSelectable(track.id, in: order, selection: $selection)
                    }
                }
                .trackStackKeyboard(order: order, selection: $selection) { _ in }
            }
            .onChange(of: model.focused) { focused = model.focused }
            .onChange(of: focused) { model.hasKeyboard = focused }
            .onScrollGeometryChange(for: CGFloat.self) {
                $0.contentOffset.y
            } action: { _, offset in
                model.offsets.append(offset)
            }
            .frame(width: 600, height: Self.height)
            .coordinateSpace(.named("results"))
        }
    }

    private struct KeyboardResultRow: View {
        let track: TrackRowViewModel
        let model: ResultRows

        var body: some View {
            TrackListRow(
                trackNumber: track.listPosition, track: track, playURI: { _ in }, togglePlayPause: {},
                isCurrent: false, isPlaying: false, openArtist: { _ in }
            )
            .onAppear { model.built.insert(track.listPosition) }
            .onDisappear { model.built.remove(track.listPosition) }
        }
    }

    func testAResultRowThatTakesTheKeyboardOutOfViewScrollsWhollyIntoView() async throws {
        // Tab moved the keyboard onto a row half below the results' bottom edge and left it there,
        // while the arrow keys scrolled (#1320).
        let model = ResultRows()
        let view = KeyboardResults(model: model)
            .pinnedItemsStore(PinnedItemsStore(cache: InMemoryPinnedItemsCache()))
        let controller = ViewTestHost.host(
            view, size: CGSize(width: 600, height: KeyboardResults.height), takesClicks: true)
        let window = try XCTUnwrap(controller.view.window)
        window.orderFront(nil)
        let laidOut = await AppKitTestSupport.settle(until: { model.frames[3] != nil })
        XCTAssertTrue(laidOut, "the rows never came on screen")
        let isWhollyInView = { (row: Int) -> Bool in
            guard let frame = model.frames[row] else { return false }
            // With its focus ring.
            let ring = frame.insetBy(dx: 0, dy: -LookFocusRing<Rectangle>.outset)
            return ring.minY >= -0.5 && ring.maxY <= KeyboardResults.height + 0.5
        }
        XCTAssertFalse(isWhollyInView(3), "row 3 has to start partly out of view")

        // Tab gives row 3 the keyboard, cut by the bottom edge.
        model.focused = 3
        let scrolled = await AppKitTestSupport.settle(until: { isWhollyInView(3) }, timeout: 10)
        XCTAssertTrue(scrolled, "row 3 stayed at \(String(describing: model.frames[3]))")
        await AppKitTestSupport.settle()

        // Shift-Tab to row 2, still wholly in view: nothing moves.
        XCTAssertTrue(isWhollyInView(2))
        model.offsets = []
        model.focused = 2
        await AppKitTestSupport.settle()
        XCTAssertEqual(model.offsets, [], "a row already in view made the results scroll")

        // Shift-Tab again, to row 1, now cut by the top edge.
        XCTAssertFalse(isWhollyInView(1))
        model.focused = 1
        let scrolledBack = await AppKitTestSupport.settle(until: { isWhollyInView(1) }, timeout: 10)
        XCTAssertTrue(scrolledBack, "row 1 stayed at \(String(describing: model.frames[1]))")
    }

    func testEveryResultRowTakesTheKeyboardAlsoTheOnesOutOfView() async throws {
        // Rows out of view didn't exist, so Tab left the results at the last row in view, and a row
        // that had only just been built lost the keyboard again (#1337).
        let model = ResultRows()
        let view = KeyboardResults(model: model)
            .pinnedItemsStore(PinnedItemsStore(cache: InMemoryPinnedItemsCache()))
        let controller = ViewTestHost.host(
            view, size: CGSize(width: 600, height: KeyboardResults.height), takesClicks: true)
        try XCTUnwrap(controller.view.window).orderFront(nil)
        let laidOut = await AppKitTestSupport.settle(until: { model.built.contains(1) && model.frames.count == 8 })
        XCTAssertTrue(laidOut, "the rows never came on screen")
        XCTAssertFalse(model.built.contains(8), "row 8 is built far below the results")

        // Down to the last row, as Tab goes, and back up to the first, as Shift-Tab does.
        for row in Array(1...8) + (1...7).reversed() {
            model.focused = row
            let arrived = await AppKitTestSupport.settle(
                until: {
                    guard model.hasKeyboard == row, model.built.contains(row), let frame = model.frames[row]
                    else { return false }
                    // The last row's ring stands past the end of the results.
                    return frame.minY >= -0.5 && frame.maxY <= KeyboardResults.height + 0.5
                }, timeout: 10)
            XCTAssertTrue(arrived, "row \(row): \(String(describing: model.frames[row])), built \(model.built)")
            // It keeps it once the scroll is over.
            await AppKitTestSupport.settle()
            XCTAssertEqual(model.hasKeyboard, row)
        }
        XCTAssertFalse(model.built.contains(8), "row 8 stays built once it's far out of view")
    }

    func testLongResultsOpenWithTheFirstPlacesAndAddTheRestWithoutMoving() async throws {
        // 300 places at once made Search open in over 70 ms instead of 15 (#1337).
        final class Places {
            var ids: Set<String> = []
            var heights: Set<CGFloat> = []
        }
        let step = TrackStackRows<EmptyView>.step
        let tracks = (1...(3 * step + 5)).map { index in
            TrackRowViewModel(
                topTrack: PlaylistBrowsingTestFixtures.fallbackTrack(
                    id: "r\(index)", name: "Row \(index)", artistId: "a1"),
                listPosition: index)
        }
        let places = Places()
        let firstFrame = AsyncSignal()
        let view = ScrollView {
            VStack(spacing: SpotiglassDesign.Layout.sectionTitleSpacing) {
                TrackStackRows(tracks: tracks, nextFrame: { await firstFrame.wait() }) { track in
                    let _ = places.ids.insert(track.id)
                    Color.clear.frame(height: TrackListRow.listRowHeight)
                }
            }
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: { height in
                places.heights.insert(height)
            }
        }
        ViewTestHost.host(view, size: CGSize(width: 600, height: 400))
        await AppKitTestSupport.settle()
        XCTAssertEqual(places.ids.count, step, "the page opened with more than the first places")

        firstFrame.signal()
        let allPlaced = await AppKitTestSupport.settle(until: { places.ids.count == tracks.count })
        XCTAssertTrue(allPlaced, "only \(places.ids.count) of \(tracks.count) songs got a place")
        await AppKitTestSupport.settle()
        XCTAssertEqual(places.heights.count, 1, "the results changed height: \(places.heights)")
    }

    func testOnlyAMouseClickKeepsAFocusedResultRowWhereItIs() throws {
        // A press gives the row the keyboard for a moment. Scrolling it into view then would move
        // it away from under the second click of a double-click (#1320). On a busy Mac the release
        // can be the current event by then.
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp] {
            let click = try XCTUnwrap(
                NSEvent.mouseEvent(
                    with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            XCTAssertTrue(TrackStackFocusScroll.isMouseClick(click), "\(type.rawValue)")
        }
        let tab = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
        XCTAssertFalse(TrackStackFocusScroll.isMouseClick(tab))
        XCTAssertFalse(TrackStackFocusScroll.isMouseClick(nil))
    }

    // MARK: - Category filtering

    func testCategoryPillNarrowsVisibleSections() async {
        let viewModel = makeSearchViewModel()
        viewModel.query = "found"
        viewModel.queryDidChange()
        await viewModel.waitForSearchCompletion()

        let all = viewModel.visibleResults
        XCTAssertFalse(all.tracks.isEmpty)
        XCTAssertFalse(all.artists.isEmpty)
        XCTAssertFalse(all.albums.isEmpty)
        XCTAssertFalse(all.playlists.isEmpty)

        viewModel.selectCategory(.artists)
        await viewModel.waitForSearchCompletion()

        let artistsOnly = viewModel.visibleResults
        XCTAssertEqual(viewModel.category, .artists)
        XCTAssertFalse(artistsOnly.artists.isEmpty)
        XCTAssertTrue(artistsOnly.tracks.isEmpty)
        XCTAssertTrue(artistsOnly.albums.isEmpty)
        XCTAssertTrue(artistsOnly.playlists.isEmpty)
    }

    func testFocusedCategoryLoadMoreAppendsResultsPastInitialThirty() async {
        let viewModel = CatalogSearchViewModel()
        viewModel.searchProvider = { _, offset, _ in
            let indexes: [Int]
            switch offset {
            case 0, 10, 20:
                indexes = Array((offset + 1)...(offset + 10))
            case 30:
                indexes = [31]
            default:
                indexes = []
            }
            let tracks = indexes.map { index in
                MusicTrack(
                    id: "track-\(index)",
                    name: "Track \(index)",
                    artists: ["Artist"],
                    albumArtworkURL: nil,
                    durationMilliseconds: 120_000,
                    isExplicit: false,
                    isPlayable: true,
                    linkedFromID: nil,
                    uri: "spotify:track:track-\(index)"
                )
            }
            return MusicSearchResults(tracks: tracks, artists: [], albums: [], playlists: [])
        }

        viewModel.query = "many results"
        viewModel.selectCategory(.tracks)
        await viewModel.waitForSearchCompletion()
        XCTAssertEqual(viewModel.visibleResults.tracks.count, 30)

        await viewModel.loadMore()

        XCTAssertEqual(viewModel.visibleResults.tracks.count, 31)
        XCTAssertEqual(viewModel.visibleResults.tracks.last?.id, "track-31")
    }

    // MARK: - Minimum length + debounce gate

    func testSingleCharacterQueryDoesNotInvokeSearchProvider() async {
        var callCount = 0
        let viewModel = makeSearchViewModel { callCount += 1 }

        viewModel.query = "a"
        viewModel.queryDidChange()

        XCTAssertEqual(callCount, 0, "A one-character query must not reach /v1/search.")
        XCTAssertFalse(viewModel.meetsMinimumQueryLength)
        guard case .empty = viewModel.state else {
            return XCTFail("Expected the empty prompt state, got \(viewModel.state)")
        }
    }

    func testQueryAtMinimumLengthInvokesSearchProviderOnce() async {
        var callCount = 0
        let viewModel = makeSearchViewModel { callCount += 1 }

        viewModel.query = String(repeating: "a", count: CatalogSearchViewModel.minimumQueryCharacters)
        viewModel.queryDidChange()
        await viewModel.waitForSearchCompletion()

        XCTAssertEqual(callCount, 1)
    }

    func testDebounceCollapsesRapidKeystrokesIntoOneRequest() async {
        var callCount = 0
        let viewModel = makeSearchViewModel { callCount += 1 }

        for text in ["fo", "fou", "foun", "found"] {
            viewModel.query = text
            viewModel.queryDidChange()
        }
        await viewModel.waitForSearchCompletion()

        XCTAssertEqual(callCount, 1, "Rapid keystrokes must collapse into a single search.")
    }

    func testRefreshingSameQueryCallsProviderAgainAndReplacesResults() async {
        let browserViewModel = makeBrowserViewModel()
        await browserViewModel.selectSidebar(.search)
        var callCount = 0
        var cacheModes: [MusicRequestCacheMode] = []
        browserViewModel.catalogSearch.searchProvider = { _, offset, cacheMode in
            cacheModes.append(cacheMode)
            guard offset == 0 else {
                return MusicSearchResults(tracks: [], artists: [], albums: [], playlists: [])
            }
            callCount += 1
            let trackID = callCount == 1 ? "before-refresh" : "after-refresh"
            let track = MusicTrack(
                id: trackID,
                name: trackID,
                artists: ["Artist"],
                albumArtworkURL: nil,
                durationMilliseconds: 120_000,
                isExplicit: false,
                isPlayable: true,
                linkedFromID: nil,
                uri: "spotify:track:\(trackID)"
            )
            return MusicSearchResults(tracks: [track], artists: [], albums: [], playlists: [])
        }
        browserViewModel.catalogSearch.query = "found"
        browserViewModel.catalogSearch.queryDidChange()
        await browserViewModel.catalogSearch.waitForSearchCompletion()

        await browserViewModel.unifiedRefreshMainSurface()
        await browserViewModel.catalogSearch.waitForSearchCompletion()

        XCTAssertEqual(callCount, 2)
        XCTAssertEqual(cacheModes, [.freshOnly, .bypassCache])
        XCTAssertEqual(browserViewModel.catalogSearch.visibleResults.tracks.map(\.id), ["after-refresh"])
    }

    func testSupersededSearchErrorCannotReplaceNewerResults() async {
        let viewModel = CatalogSearchViewModel()
        let oldRequestGate = CatalogSearchErrorGate()
        let oldRequestFinished = expectation(description: "old search finished")
        viewModel.searchProvider = { query, _, _ in
            if query == "old" {
                await oldRequestGate.waitForRelease()
                oldRequestFinished.fulfill()
                throw SpotifyAPIError.rateLimited(retryAfter: 1)
            }
            return self.makeCatalogResults()
        }

        viewModel.query = "old"
        viewModel.queryDidChange()
        await oldRequestGate.waitUntilStarted()

        viewModel.query = "new"
        viewModel.queryDidChange()
        await viewModel.waitForSearchCompletion()
        guard case .loaded = viewModel.state else {
            return XCTFail("The newer query should load before the old request fails")
        }

        await oldRequestGate.release()
        await fulfillment(of: [oldRequestFinished], timeout: mustHappenTimeout)

        guard case .loaded(let results) = viewModel.state else {
            return XCTFail("A late error from the old query must not replace the newer results")
        }
        XCTAssertEqual(results.tracks.map(\.id), ["t1"])
    }

    func testMinimumQueryLengthIsSharedWithTheCommandPalette() {
        XCTAssertEqual(
            CatalogSearchViewModel.minimumQueryCharacters,
            CommandPaletteViewModel.minimumPaletteSearchQueryCharacters
        )
    }

    // MARK: - Palette handoff

    /// The palette's "Show all results" row, wired the way the browser wires it, hands its query
    /// and scope to the Search page, opens that page and closes the lyrics over it.
    func testPaletteShowAllResultsRowSetsQueryAndScopeOnSearchViewModel() async throws {
        let browserViewModel = makeBrowserViewModel()
        let searchViewModel = browserViewModel.catalogSearch
        let playback = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: MockPlaybackAPI(), webCommander: MockWebPlaybackCommander())
        )
        let manager = CommandPaletteManager()
        var lyricsShown = true
        PlaylistBrowserCommandPaletteConfiguration.apply(
            to: manager,
            dependencies: .init(
                viewModel: browserViewModel,
                playbackViewModel: playback,
                queueViewModel: QueueViewModel(provider: playback.provider, playbackSession: playback),
                commandPaletteManager: manager,
                pinnedStore: PinnedItemsStore(cache: InMemoryPinnedItemsCache()),
                catalogProvider: MockBrowsingAPI(playlistResults: [], trackResults: [:]),
                signOut: {},
                syncUnifiedRefreshRouting: {},
                isPlaybackAvailable: true,
                canDisconnect: true
            ),
            queueVisible: .constant(false),
            lyricsPresented: Binding(get: { lyricsShown }, set: { lyricsShown = $0 })
        )
        let palette = manager.viewModel
        palette.searchProvider = { _, _ in CommandPaletteSearchResults() }

        palette.show()
        palette.query = "daft punk"
        palette.searchCategoryFilter = .artists
        palette.refresh()
        await palette.waitForSearchCompletion()

        let showAllRow = try XCTUnwrap(palette.visibleItems.last)
        XCTAssertEqual(showAllRow.id, "palette.showAllResults")
        XCTAssertEqual(palette.sections.last?.section, .showAll)

        // The page opens on a later turn of the main actor: wait for the selection to change.
        let searchOpened = expectation(description: "the Search page opened")
        searchOpened.assertForOverFulfill = false
        // The browser's place announces a change before storing it: look once it is stored.
        let opening = browserViewModel.navigation.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { _ in
                if browserViewModel.sidebarSelection == .search { searchOpened.fulfill() }
            }
        await showAllRow.action()
        await fulfillment(of: [searchOpened], timeout: mustHappenTimeout)
        opening.cancel()

        XCTAssertEqual(searchViewModel.query, "daft punk")
        XCTAssertEqual(searchViewModel.category, .artists)
        XCTAssertEqual(browserViewModel.sidebarSelection, .search)
        XCTAssertFalse(lyricsShown, "the Search page opened under the lyrics")
    }

    func testPaletteShowAllResultsRowIsAbsentInCommandScope() async {
        let palette = CommandPaletteViewModel()
        palette.searchProvider = { _, _ in CommandPaletteSearchResults() }
        palette.staticItemsProvider = {
            [
                CommandPaletteItem(
                    id: "cmd",
                    title: "Some Command",
                    subtitle: nil,
                    iconSystemName: "gearshape",
                    section: .commands,
                    keywords: []
                ) {}
            ]
        }
        palette.showAllResults = { _, _ in XCTFail("Command scope must not offer a catalog handoff.") }

        palette.show()
        palette.query = ">some"
        palette.refresh()
        await palette.waitForSearchCompletion()

        XCTAssertFalse(palette.sections.contains { $0.section == .showAll })
    }

    func testPaletteShowAllResultsRowIsAbsentBelowMinimumQueryLength() async {
        let palette = CommandPaletteViewModel()
        palette.searchProvider = { _, _ in CommandPaletteSearchResults() }
        palette.showAllResults = { _, _ in }

        palette.show()
        palette.query = "a"
        palette.refresh()
        await palette.waitForSearchCompletion()

        XCTAssertFalse(palette.sections.contains { $0.section == .showAll })
    }

    func testPaletteCategoryMapsOntoSearchPill() {
        XCTAssertEqual(CatalogSearchCategory.fromPaletteCategory(.tracks), .tracks)
        XCTAssertEqual(CatalogSearchCategory.fromPaletteCategory(.artists), .artists)
        XCTAssertEqual(CatalogSearchCategory.fromPaletteCategory(.all), .all)
        // Palette-only scopes have no catalog equivalent.
        XCTAssertEqual(CatalogSearchCategory.fromPaletteCategory(.thisPlaylist), .all)
        XCTAssertEqual(CatalogSearchCategory.fromPaletteCategory(.myPlaylists), .all)
    }

    // MARK: - Keymap integration

    func testOpenSearchCommandIsRegisteredWithCommandFDefault() throws {
        let spec = try XCTUnwrap(
            CommandPaletteCommandCatalog.editable.first { $0.commandID == CommandPaletteCommandID.openSearch }
        )

        XCTAssertEqual(spec.iconSystemName, "magnifyingglass")
        XCTAssertEqual(spec.defaultWhen, .signedIn)
        XCTAssertEqual(spec.defaultKeystroke, "cmd-f")
        XCTAssertFalse(spec.isDestructive)
        XCTAssertTrue(
            CommandPaletteCommandCatalog.defaultKeymapJSON.contains(CommandPaletteCommandID.openSearch),
            "The command must ship in the default keymap file."
        )
    }

    /// Pin shipped bound and unpin shipped unbound, so the reversible half of
    /// one pair was keyboard-only in one direction (#168).
    func testPinAndUnpinBothShipWithDefaults() throws {
        let pin = try XCTUnwrap(
            CommandPaletteCommandCatalog.editable.first { $0.commandID == CommandPaletteCommandID.pinSelected }
        )
        let unpin = try XCTUnwrap(
            CommandPaletteCommandCatalog.editable.first { $0.commandID == CommandPaletteCommandID.unpinSelected }
        )

        XCTAssertEqual(pin.defaultKeystroke, "cmd-return")
        XCTAssertEqual(unpin.defaultKeystroke, "shift-cmd-return")
        XCTAssertEqual(pin.defaultWhen, unpin.defaultWhen, "a pair should apply in the same context")

        // The paired chord has to be free, and a real shortcut.
        let chords = CommandPaletteCommandCatalog.editable.compactMap(\.defaultKeystroke)
        XCTAssertEqual(chords.count, Set(chords).count, "no two commands may ship the same default")
        XCTAssertNoThrow(try CommandShortcut(keystroke: try XCTUnwrap(unpin.defaultKeystroke)))
    }

    /// Being in `editable` is what makes the command rebindable in Settings >
    /// Keyboard; this exercises the same store calls that screen makes.
    func testOpenSearchShortcutIsRebindableWithConflictAndReplace() throws {
        let settingsStore = SpotiglassSettingsStore(fileURL: makeCommandPaletteTestsTempSettingsURL())
        let store = CommandPaletteKeymapStore(settingsStore: settingsStore)

        XCTAssertEqual(
            store.primaryShortcut(for: CommandPaletteCommandID.openSearch),
            try CommandShortcut(keystroke: "cmd-f")
        )

        let rebound = try CommandShortcut(keystroke: "shift-cmd-8")
        try store.setBinding(
            commandID: CommandPaletteCommandID.openSearch, shortcut: rebound, replaceConflicting: false)
        XCTAssertEqual(store.primaryShortcut(for: CommandPaletteCommandID.openSearch), rebound)

        // Conflict detection and the Settings "Replace" flow come for free.
        let taken = try CommandShortcut(keystroke: "cmd-k")
        XCTAssertThrowsError(
            try store.setBinding(
                commandID: CommandPaletteCommandID.openSearch, shortcut: taken, replaceConflicting: false)
        ) { error in
            XCTAssertEqual(
                error as? KeymapConflictError, .conflict(existingCommandID: CommandPaletteCommandID.openPalette))
        }
        try store.setBinding(commandID: CommandPaletteCommandID.openSearch, shortcut: taken, replaceConflicting: true)
        XCTAssertEqual(store.primaryShortcut(for: CommandPaletteCommandID.openSearch), taken)
        XCTAssertNil(store.primaryShortcut(for: CommandPaletteCommandID.openPalette))
    }

    /// ⌘K must keep opening the palette out of the box.
    func testCommandKStillOpensThePalette() throws {
        let settingsStore = SpotiglassSettingsStore(fileURL: makeCommandPaletteTestsTempSettingsURL())
        let store = CommandPaletteKeymapStore(settingsStore: settingsStore)

        XCTAssertEqual(
            store.primaryShortcut(for: CommandPaletteCommandID.openPalette),
            try CommandShortcut(keystroke: "cmd-k")
        )
    }

    func testOpenSearchCommandExecutesTheWiredHandler() {
        let manager = CommandPaletteManager(
            keymapStore: CommandPaletteKeymapStore(
                settingsStore: SpotiglassSettingsStore(fileURL: makeCommandPaletteTestsTempSettingsURL())
            )
        )
        var opened = 0
        manager.openSearch = { opened += 1 }

        manager.execute(commandID: CommandPaletteCommandID.openSearch)

        XCTAssertEqual(opened, 1)
    }

    // MARK: - Localization

    /// Guards the regression where a section header rendered as its raw key.
    func testEverySearchStringResolvesToRealCopy() {
        var keys = [
            "browser.search", "menu.view.search", "palette.section.showAll",
            "palette.showAllResults.subtitle", "search.field.placeholder",
            "search.field.clear", "search.loadMore", "search.loadingMore",
            "search.state.searching", "search.empty.title",
            "palette.command.\(CommandPaletteCommandID.openSearch).title",
            "palette.command.\(CommandPaletteCommandID.openSearch).subtitle",
        ]
        keys += CatalogSearchCategory.allCases.map { "search.category.\($0.rawValue)" }

        for key in keys {
            let resolved = ViewTestHost.localizedString(key)
            XCTAssertNotEqual(resolved, key, "\(key) leaked its raw key into the UI")
            XCTAssertFalse(resolved.isEmpty, "\(key) resolved to an empty string")
        }

        // Section headers reuse the pill labels, so they resolve too.
        for pill in CatalogSearchCategory.allCases {
            XCTAssertFalse(pill.pillLabel.isEmpty)
            XCTAssertNotEqual(pill.pillLabel, "search.category.\(pill.rawValue)")
        }
    }

    // MARK: - #595: a search that answered in part

    /// Offline, the library half answers: its rows show under a note with Retry instead of
    /// "No results", and the answer isn't cached, so a pill switch asks the service again.
    func testAPartialSearchShowsItsRowsUnderANoteAndIsNotCached() async {
        let viewModel = CatalogSearchViewModel()
        let calls = CatalogSearchCallCount()
        let loaded = makeCatalogResults()
        viewModel.searchProvider = { _, offset, _ in
            calls.increment()
            guard offset == 0 else { return MusicSearchResults(tracks: [], artists: [], albums: [], playlists: []) }
            throw MusicSearchPartialFailure(
                results: loaded, missing: .catalog, underlying: URLError(.notConnectedToInternet))
        }
        viewModel.query = "found"
        viewModel.queryDidChange()
        await viewModel.waitForSearchCompletion()

        guard case .staleCache(let results, let error) = viewModel.state else {
            return XCTFail("expected the rows under a note, got \(viewModel.state)")
        }
        XCTAssertEqual(results.tracks.map(\.id), ["t1"])
        XCTAssertEqual(error?.canRetry, true)
        XCTAssertEqual(
            error?.message,
            ErrorMessage.partialSearch(
                MusicSearchPartialFailure(
                    results: loaded, missing: .catalog, underlying: URLError(.notConnectedToInternet))
            ).message
        )
        XCTAssertEqual(calls.count, 1, "the loop stops at the partial page")

        viewModel.selectCategory(.artists)
        await viewModel.waitForSearchCompletion()
        XCTAssertGreaterThan(calls.count, 1, "a partial answer isn't served from the cache")
    }
    /// The library half failing doesn't cut the catalog's paging short: a focused tab still
    /// loads its pages and Load More, and the note stays until the library answers.
    func testAFailedLibraryHalfKeepsLoadMoreAndTheNote() async {
        let viewModel = CatalogSearchViewModel()
        let missing = MusicSearchPartialFailure(
            results: MusicSearchResults(tracks: [], artists: [], albums: [], playlists: []),
            missing: .library,
            underlying: URLError(.timedOut)
        )
        viewModel.searchProvider = { _, offset, _ in
            let indexes: [Int]
            switch offset {
            case 0, 10, 20: indexes = Array((offset + 1)...(offset + 10))
            case 30: indexes = [31]
            default: indexes = []
            }
            let page = MusicSearchResults(
                tracks: indexes.map { index in
                    MusicTrack(
                        id: "track-\(index)", name: "Track \(index)", artists: ["Artist"], albumArtworkURL: nil,
                        durationMilliseconds: 120_000, isExplicit: false, isPlayable: true, linkedFromID: nil,
                        uri: "spotify:track:track-\(index)"
                    )
                },
                artists: [], albums: [], playlists: []
            )
            guard offset == 0 else { return page }
            throw MusicSearchPartialFailure(results: page, missing: .library, underlying: missing.underlying)
        }

        viewModel.query = "many results"
        viewModel.selectCategory(.tracks)
        await viewModel.waitForSearchCompletion()
        XCTAssertEqual(viewModel.visibleResults.tracks.count, 30)
        XCTAssertTrue(viewModel.canLoadMore)

        await viewModel.loadMore()

        XCTAssertEqual(viewModel.visibleResults.tracks.count, 31)
        guard case .staleCache(_, let error) = viewModel.state else {
            return XCTFail("the note went away while the library is still missing: \(viewModel.state)")
        }
        XCTAssertEqual(error?.message, ErrorMessage.partialSearch(missing).message)
    }
}

private final class CatalogSearchCallCount: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func increment() { lock.withLock { value += 1 } }
}

private actor CatalogSearchErrorGate {
    private var hasStarted = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var isReleased = false
    private var releaseWaiter: CheckedContinuation<Void, Never>?

    func waitUntilStarted() async {
        if hasStarted {
            return
        }
        await withCheckedContinuation { continuation in
            startWaiters.append(continuation)
        }
    }

    func waitForRelease() async {
        hasStarted = true
        let waiters = startWaiters
        startWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
        if isReleased {
            return
        }
        await withCheckedContinuation { continuation in
            releaseWaiter = continuation
        }
    }

    func release() {
        isReleased = true
        releaseWaiter?.resume()
        releaseWaiter = nil
    }
}

// MARK: - Menus looked up before they open (#728)

extension CatalogSearchViewTests {
    /// The first right-click on a liked song in the search results showed "Add to Liked Songs"
    /// greyed out, as in the queue: its menu asked only as it opened. The result rows on screen
    /// are now looked up once they settle, in one request, before any menu opens.
    func testSearchResultRowsOnScreenAreLookedUpBeforeAMenuOpens() async throws {
        let menuClock = ManualPlaybackClock()
        let api = MockBrowsingAPI(
            playlistResults: [.success([PlaylistBrowsingTestFixtures.playlist(id: "one", name: "One")])],
            trackResults: [:],
            savedTrackStatusesHandler: { ids in ids.map { $0 == "t1" } })
        let browser = PlaylistBrowserViewModel(api: api, cache: MockBrowsingCache(), menuPreparationClock: menuClock)
        await browser.selectSidebar(.search)
        let search = makeSearchViewModel()
        search.query = "found"
        search.queryDidChange()
        await search.waitForSearchCompletion()
        let session = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: MockPlaybackAPI(), webCommander: MockWebPlaybackCommander()),
            defaults: makeEphemeralDefaults())
        let view = CatalogSearchView(
            viewModel: browser,
            searchViewModel: search,
            playbackViewModel: session,
            queueViewModel: QueueViewModel(
                provider: SpotifyPlaybackProvider(playbackAPI: MockPlaybackAPI()), playbackSession: session),
            hasPlaybackDevice: false
        )
        .pinnedItemsStore(PinnedItemsStore(cache: InMemoryPinnedItemsCache()))
        let window = try XCTUnwrap(ViewTestHost.host(view, size: CGSize(width: 900, height: 600)).view.window)
        // In the window list, as a real window is: rows off it never come on screen.
        window.orderFrontRegardless()
        // The window starts at the page's ideal size; a real window has its size, and the rows
        // come on screen.
        window.setContentSize(NSSize(width: 900, height: 600))
        await AppKitTestSupport.settle()

        let armed = await menuClock.waitForSleepers(1)
        XCTAssertTrue(armed, "the result rows on screen never waited to have their menus prepared")
        XCTAssertEqual(api.savedTrackStatusesCalls, [], "nothing is asked before the rows settle")
        menuClock.advance(by: PlaylistBrowserViewModel.menuPreparationSettle)
        let lookedUp = await AppKitTestSupport.settle(until: { browser.savedTrackState(for: "t1") != nil })
        XCTAssertTrue(lookedUp, "the result rows on screen weren't looked up")
        XCTAssertEqual(api.savedTrackStatusesCalls, [["t1"]])

        let row = try XCTUnwrap(search.visibleResults.tracks.first)
        let menu = TrackOpsMenuItems(targets: [row], browserViewModel: browser)
            .pinnedItemsStore(PinnedItemsStore(cache: InMemoryPinnedItemsCache()))
        let remove = SpotiglassL10n.format(
            "playlist.detail.likedSongs.remove", SpotiglassL10n.format("playlist.mutation.trackLabel", Int64(1)))
        XCTAssertNoThrow(try menu.inspect().find(text: remove))
    }
}
