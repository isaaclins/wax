import AppKit
import OSLog
import SwiftUI
import XCTest

@testable import Spotiglass

/// Launching, selecting a sidebar row and moving an equalizer band with the arrow keys changed what
/// views observe inside SwiftUI's own update, which SwiftUI calls undefined behavior and logs as
/// "Publishing changes from within view updates is not allowed" (#1341). These read that warning
/// from the log of the test's own process.
@MainActor
final class PublishingInsideUpdatesTests: XCTestCase {
    override func tearDown() {
        ViewTestHost.tearDownAll()
        super.tearDown()
    }

    /// The "Publishing changes" warnings SwiftUI logs while `body` runs.
    private func warnings(during body: () async throws -> Void) async throws -> [String] {
        let logger = Logger(subsystem: "com.isaaclins.spotiglass.tests", category: "PublishingInsideUpdates")
        let start = "start \(UUID().uuidString)"
        let end = "end \(UUID().uuidString)"
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let position = store.position(date: Date().addingTimeInterval(-1))
        logger.error("\(start, privacy: .public)")
        try await body()
        logger.error("\(end, privacy: .public)")

        var messages: [String] = []
        // Both marks have to be readable: the log is complete between them then.
        let isComplete = await AppKitTestSupport.settle(until: {
            messages = ((try? store.getEntries(at: position)) ?? AnySequence([])).map(\.composedMessage)
            return messages.contains(start) && messages.contains(end)
        })
        XCTAssertTrue(isComplete, "the log never showed what this test wrote to it")
        let between = messages.drop { $0 != start }.prefix { $0 != end }
        return between.filter { $0.contains("Publishing changes from within view updates") }
    }

    private func press(_ key: Int, in window: NSWindow) throws {
        let scalar = try XCTUnwrap(UnicodeScalar(key))
        let keyCodes = [NSUpArrowFunctionKey: 126, NSDownArrowFunctionKey: 125]
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [.function, .numericPad],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: String(scalar), charactersIgnoringModifiers: String(scalar), isARepeat: false,
                    keyCode: UInt16(try XCTUnwrap(keyCodes[key]))))
            window.sendEvent(event)
        }
    }

    /// The window reports itself key, as the real one is, so the views take keys and clicks.
    private func show(_ view: some View, size: CGSize) throws -> NSWindow {
        let window = try XCTUnwrap(ViewTestHost.host(view, size: size, takesClicks: true).view.window)
        window.makeKeyAndOrderFront(nil)
        AppKitTestSupport.settle()
        return window
    }

    /// The check itself: a value published in a view's body is caught.
    func testAPublishInsideAnUpdateIsSeen() async throws {
        final class Model: ObservableObject { @Published var value = 0 }
        struct Publisher: View {
            @ObservedObject var model: Model
            var body: some View {
                if model.value == 0 { model.value = 1 }
                return Text(verbatim: "\(model.value)")
            }
        }
        let seen = try await warnings { _ = try show(Publisher(model: Model()), size: CGSize(width: 100, height: 100)) }
        XCTAssertFalse(seen.isEmpty)
    }

    /// Observes the registry, as the app's scenes and menus do, and makes the window key again
    /// inside SwiftUI's update when `becomesKey` turns on.
    private struct Launch<Content: View>: View {
        final class Model: ObservableObject { @Published var becomesKey = false }
        struct KeyInsideTheUpdate: NSViewRepresentable {
            let becomesKey: Bool
            func makeNSView(context: Context) -> NSView { NSView() }
            func updateNSView(_ view: NSView, context: Context) {
                guard becomesKey, let window = view.window else { return }
                NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
            }
        }
        @ObservedObject var registry: SpotiglassSceneRegistry
        @ObservedObject var model: Model
        let content: Content
        var body: some View { content.background(KeyInsideTheUpdate(becomesKey: model.becomesKey)) }
    }

    private func mainWindow(_ registry: SpotiglassSceneRegistry) throws -> some View {
        let settings = try ViewTestHost.makeSettingsStore()
        return RootView(
            keymapStore: CommandPaletteKeymapStore(settingsStore: settings),
            sceneRegistry: registry,
            playbackHosts: .forTests(spotify: SpotiglassPlaybackHost.standIn()),
            serviceStore: MusicServiceStore(
                storage: InMemoryMusicServiceSelectionStorage(services: [.spotify], active: .spotify)),
            appleMusicSession: AppleMusicSession()
        )
        .environmentObject(settings)
        .environmentObject(
            AuthViewModel(
                settings: SpotifyAuthSettings(defaults: makeEphemeralDefaults()),
                refreshTokenStore: MemoryOnlyRefreshTokenStore(), initialState: .signedOut)
        )
        .pinnedItemsStore(PinnedItemsStore(cache: InMemoryPinnedItemsCache()))
    }

    /// The window is key before SwiftUI puts the probe that follows it in there, inside its update.
    func testLaunchingPublishesNothingInsideAnUpdate() async throws {
        let registry = SpotiglassSceneRegistry()
        let view = Launch(registry: registry, model: .init(), content: try mainWindow(registry))
        let seen = try await warnings {
            _ = try show(view, size: CGSize(width: 720, height: 520))
            let isActive = await AppKitTestSupport.settle(until: { registry.activeScene != nil })
            XCTAssertTrue(isActive, "the window never became the active one")
        }
        XCTAssertEqual(seen, [])
    }

    /// What a launch from the Finder or the Dock does: the window becomes key inside the update,
    /// after the probe is in it.
    func testAWindowBecomingKeyInsideAnUpdatePublishesNothingThere() async throws {
        let registry = SpotiglassSceneRegistry()
        let model = Launch<AnyView>.Model()
        let view = Launch(registry: registry, model: model, content: AnyView(try mainWindow(registry)))
        _ = try show(view, size: CGSize(width: 720, height: 520))
        // Another window's scene is the active one until this window becomes key.
        let other = SpotiglassSceneHost(commandPaletteManager: CommandPaletteManager())
        await AppKitTestSupport.settle()
        registry.activate(other)

        let seen = try await warnings {
            model.becomesKey = true
            let isActive = await AppKitTestSupport.settle(until: { registry.activeScene !== other })
            XCTAssertTrue(isActive, "the window that became key never became the active one")
        }
        XCTAssertEqual(seen, [])
    }

    func testSelectingASidebarRowPublishesNothingInsideAnUpdate() async throws {
        let browser = PlaylistBrowserViewModel(
            api: MockBrowsingAPI(playlistResults: [], trackResults: [:]),
            cache: MockBrowsingCache())
        let sidebar = PlaylistBrowserSidebar(
            viewModel: browser,
            sidebar: browser.navigation.sidebar,
            playbackViewModel: PlaybackSessionViewModel(
                provider: SpotifyPlaybackProvider(
                    playbackAPI: MockPlaybackAPI(), webCommander: MockWebPlaybackCommander())),
            libraryRowOrder: [LibrarySidebarOrder.homeToken],
            likedSongsStubRow: PlaylistRowViewModel(
                likedSongsOwnerDisplay: "You", totalTrackCount: nil, artworkURL: nil),
            playlistSummaryFromRow: { row in
                MusicPlaylistSummary(
                    id: row.id, name: row.title, ownerID: "o", ownerName: row.owner, imageURL: nil, trackCount: 0,
                    snapshotID: row.snapshotID)
            },
            onLibraryAppear: {},
            onSidebarListSelectionChange: { _, _ in },
            moveLibraryRows: { _, _ in },
            pinDroppedTransfers: { _ in false },
            pinDroppedTransfersAtLibraryRow: { _, _ in false }
        )
        .pinnedItemsStore(PinnedItemsStore(cache: InMemoryPinnedItemsCache()))
        let window = try show(sidebar, size: CGSize(width: 280, height: 480))
        let table = try XCTUnwrap(AppKitTestSupport.tables(in: window.contentView).first)
        XCTAssertTrue(window.makeFirstResponder(table))
        let seen = try await warnings {
            // From no row to the first two, Search and Home.
            for expected in [SidebarSelection.search, .home] {
                try press(NSDownArrowFunctionKey, in: window)
                let row = table.selectedRow
                let followed = await AppKitTestSupport.settle(until: { browser.sidebarSelection == expected })
                XCTAssertTrue(followed, "the selection never followed the key")
                await AppKitTestSupport.settle()
                XCTAssertGreaterThan(row, 0)
                XCTAssertEqual(table.selectedRow, row, "the list stays on the row the key picked")
            }
        }
        XCTAssertEqual(seen, [])
    }

    func testMovingABandWithTheKeyboardPublishesNothingInsideAnUpdate() async throws {
        let store = try ViewTestHost.makeSettingsStore()
        try store.mutate { $0.equalizer.enabled = true }
        let window = try show(
            EqualizerSettingsView(settingsStore: store, engine: AudioEqualizerEngine()),
            size: CGSize(width: 980, height: 900))
        // The bands are the first controls that take the keyboard without macOS's keyboard navigation.
        window.selectNextKeyView(nil)
        await AppKitTestSupport.settle()
        let before = store.settings.equalizer.bands
        let seen = try await warnings {
            // Two in one go, as a held key on a busy Mac sends them: each one counts.
            try press(NSUpArrowFunctionKey, in: window)
            try press(NSUpArrowFunctionKey, in: window)
            let moved = await AppKitTestSupport.settle(
                until: { store.settings.equalizer.bands != before })
            XCTAssertTrue(moved, "the key never moved the band")
            await AppKitTestSupport.settle()
        }
        XCTAssertEqual(
            store.settings.equalizer.bands.filter { $0 != 0 }, [2 * EqualizerSettingsView.bandGainStep],
            "one band moved by both presses")
        XCTAssertEqual(seen, [])
    }

    // MARK: - What the sidebar's list picks

    func testTheListReadsItsPickAtOnceAndTheSelectionFollows() {
        let navigation = BrowserNavigationState()
        navigation.sidebarSelection = .home
        navigation.sidebar.listSelection = .search
        XCTAssertEqual(navigation.sidebar.listSelection, .search, "the list never goes back to the old row")
        XCTAssertEqual(navigation.sidebarSelection, .home, "nothing observed changes inside the update")

        navigation.sidebar.listSelection = .likedSongs
        XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { navigation.sidebarSelection != .home }))
        XCTAssertEqual(navigation.sidebarSelection, .likedSongs, "the last pick counts")
        XCTAssertEqual(navigation.sidebar.listSelection, .likedSongs)
    }

    func testAPageOpenedMeanwhileWinsOverTheListsPick() {
        let navigation = BrowserNavigationState()
        navigation.sidebarSelection = .home
        navigation.sidebar.listSelection = .likedSongs
        navigation.sidebarSelection = .search
        XCTAssertEqual(navigation.sidebar.listSelection, .search)
        runWhatIsQueued()
        XCTAssertEqual(navigation.sidebarSelection, .search)
    }

    /// An album leaves the sidebar on its row, so the selection alone doesn't tell it was opened.
    func testAnAlbumOpenedMeanwhileWinsOverTheListsPick() async {
        let browser = PlaylistBrowserViewModel(
            api: MockBrowsingAPI(playlistResults: [], trackResults: [:]),
            cache: MockBrowsingCache())
        // From Home, and from the page of a pin.
        for row in [SidebarSelection.home, .pinnedItem("pin")] {
            browser.sidebarSelection = row
            browser.navigation.sidebar.listSelection = .likedSongs
            await browser.selectAlbum(id: "album", displayTitle: "Album", displaySubtitle: "Artist", artworkURL: nil)
            await AppKitTestSupport.settle()
            XCTAssertEqual(browser.sidebarSelection, row)
            XCTAssertEqual(
                browser.navigation.sidebar.listSelection, row, "the list is back on the row that stays selected")
            guard case .album("album", _, _, _)? = browser.currentNavigationTarget else {
                return XCTFail("the album is no longer the open page")
            }
        }
    }

    func testAnArtistOpenedMeanwhileWinsOverTheListsPick() async {
        let browser = PlaylistBrowserViewModel(
            api: MockBrowsingAPI(playlistResults: [], trackResults: [:]),
            cache: MockBrowsingCache())
        // On another artist's page no row is selected, before and after.
        browser.sidebarSelection = nil
        browser.navigation.sidebar.listSelection = .likedSongs
        await browser.selectArtist(id: "artist", origin: .reset, displayName: "Artist")
        await AppKitTestSupport.settle()
        XCTAssertNil(browser.sidebarSelection)
        XCTAssertEqual(browser.currentNavigationTarget, .artist("artist"))
    }

    /// A row's page opens a moment after the row is selected; a second key press can come first.
    /// Whatever the row before opens, a pinned artist or album too, the next pick wins.
    func testTheRowBeforeOpensNothingOnceTheListPickedTheNext() {
        let pins = Self.pins + [.likedSongs(ownerDisplay: "You", artworkURL: nil)]
        for row in [SidebarSelection.search, .playlist("playlist")] + pins.map({ .pinnedItem($0.id) }) {
            let sidebar = BrowserSidebarState.on(row)
            func opens() -> PlaylistBrowserSidebarSelectionHandling.SelectionChangeAction {
                PlaylistBrowserSidebarSelectionHandling.selectionChangeAction(
                    oldValue: .likedSongs, newValue: row, pinnedItems: pins, sidebar: sidebar)
            }
            XCTAssertNotEqual(opens(), .none, "with no newer pick its page opens")

            sidebar.listSelection = .home
            XCTAssertEqual(opens(), .none)
            XCTAssertEqual(sidebar.selection, .home)
            runWhatIsQueued()
            XCTAssertEqual(sidebar.selection, .home)
        }
    }

    private static let pinnedPlaylist = PlaylistBrowsingTestFixtures.playlist(id: "pinned", name: "Pinned")
    private static let pins: [PinnedItem] = [
        .artist(MusicArtist(id: "artist", name: "Artist", imageURL: nil, uri: "spotify:artist:artist")),
        .playlist(pinnedPlaylist),
        PinnedItem(
            id: PinnedItem.id(forKind: .album, spotifyID: "album"), kind: .album, title: "Album", subtitle: "Artist",
            artworkURL: nil, spotifyURI: "spotify:album:album", isStale: false),
    ]

    /// The real browser, with pins in its sidebar.
    private func browserWithPins(
        _ api: MockBrowsingAPI, pins: [PinnedItem] = pins,
        playbackHost: SpotiglassPlaybackHost? = nil
    ) async throws -> PlaylistBrowserViewModel {
        let browser = PlaylistBrowserViewModel(api: api, cache: MockBrowsingCache())
        await browser.load()
        let store = PinnedItemsStore(cache: InMemoryPinnedItemsCache())
        // The account the browser binds the store to, so it keeps these pins.
        store.bind(userID: "u")
        for pin in pins { store.pin(pin) }
        let view = PlaylistBrowserView(
            viewModel: browser,
            playbackHost: playbackHost ?? .standIn(),
            catalogProvider: MockBrowsingAPI(playlistResults: [], trackResults: [:]),
            commandPaletteManager: CommandPaletteManager(),
            signOut: {}
        )
        .pinnedItemsStore(store)
        .environmentObject(LyricsOverlayController())
        let window = try XCTUnwrap(ViewTestHost.host(view, size: CGSize(width: 1_600, height: 1_000)).view.window)
        await AppKitTestSupport.settle()
        // The sidebar comes back with a widening, as when a real window opens.
        window.setContentSize(NSSize(width: 1_700, height: 1_000))
        await AppKitTestSupport.settle()
        XCTAssertTrue(browser.isSidebarShown)
        XCTAssertEqual(store.items.count, pins.count)
        return browser
    }

    /// Selects the row and lets the sidebar report it, without letting its page open yet: that
    /// waits for the main queue, which doesn't run before the test suspends.
    private func selectWithoutOpening(_ row: SidebarSelection, in browser: PlaylistBrowserViewModel) {
        browser.sidebarSelection = row
        AppKitTestSupport.settle()
    }

    private func checkTheNextPickWins(over kind: PinnedItemKind, line: UInt = #line) async throws {
        let pin = try XCTUnwrap(Self.pins.first { $0.kind == kind })
        let browser = try await browserWithPins(
            MockBrowsingAPI(playlistResults: [.success([Self.pinnedPlaylist])], trackResults: [:]))
        await browser.selectSidebar(.home)
        await AppKitTestSupport.settle()

        selectWithoutOpening(.pinnedItem(pin.id), in: browser)
        XCTAssertEqual(browser.currentNavigationTarget, .sidebar(.home), "the pin's page is still to open", line: line)
        browser.navigation.sidebar.listSelection = .search
        await AppKitTestSupport.settle()
        XCTAssertEqual(browser.sidebarSelection, .search, line: line)
        XCTAssertEqual(browser.currentNavigationTarget, .sidebar(.search), line: line)
    }

    /// The pin's page opens just after its row is selected; the next key press can come first (#1360).
    func testTheNextPickWinsOverAPinnedArtistAboutToOpen() async throws {
        try await checkTheNextPickWins(over: .artist)
    }

    func testTheNextPickWinsOverAPinnedPlaylistAboutToOpen() async throws {
        try await checkTheNextPickWins(over: .playlist)
    }

    /// A row picked while the pin's page still loads stays selected when that load ends (#1360).
    private func checkARowPickedDuringTheLoadStays(_ kind: PinnedItemKind, line: UInt = #line) async throws {
        let pin = try XCTUnwrap(Self.pins.first { $0.kind == kind })
        let mayEnd = AsyncSignal()
        let browser = try await browserWithPins(
            MockBrowsingAPI(
                playlistResults: [.success([])], trackResults: [:],
                artistAlbumsPageHandler: { _, _, _, _, _ in
                    await mayEnd.wait()
                    return MusicArtistAlbumsPage(items: [], next: nil)
                },
                albumTracksHandler: { _, _, _ in
                    await mayEnd.wait()
                    return []
                }))
        browser.navigation.sidebar.listSelection = .pinnedItem(pin.id)
        let isLoading = await AppKitTestSupport.settle(
            until: {
                switch browser.currentNavigationTarget {
                case .artist, .album: return true
                default: return false
                }
            }, timeout: 10)
        XCTAssertTrue(isLoading, "the pin's page never started to load", line: line)
        browser.navigation.sidebar.listSelection = .search
        await AppKitTestSupport.settle()
        mayEnd.signal()
        await AppKitTestSupport.settle(passes: 10)
        XCTAssertEqual(browser.sidebarSelection, .search, line: line)
        XCTAssertEqual(browser.currentNavigationTarget, .sidebar(.search), line: line)
    }

    func testARowPickedWhileAPinnedArtistLoadsStays() async throws {
        try await checkARowPickedDuringTheLoadStays(.artist)
    }

    /// An artist's load selects no row, and the sidebar reports that a moment later. A row picked
    /// in between is the later choice: the report used to deselect it, and the pin came back at the
    /// end of the load (#1434).
    func testARowPickedBeforeTheArtistsEmptySelectionIsReportedStays() async throws {
        let mayEnd = AsyncSignal()
        let browser = try await browserWithPins(
            MockBrowsingAPI(
                playlistResults: [.success([])], trackResults: [:],
                artistAlbumsPageHandler: { _, _, _, _, _ in
                    await mayEnd.wait()
                    return MusicArtistAlbumsPage(items: [], next: nil)
                }))
        selectWithoutOpening(.pinnedItem(Self.pins[0].id), in: browser)
        // Only yields: the load starts, but no view updates, so the sidebar hasn't seen its row go.
        for _ in 0..<1_000 where browser.currentNavigationTarget != .artist("artist") { await Task.yield() }
        XCTAssertEqual(browser.currentNavigationTarget, .artist("artist"))
        XCTAssertNil(browser.sidebarSelection)

        pickBeforeTheReport(.search, in: browser)
        XCTAssertNil(browser.sidebarSelection, "the pick is still on its way")
        await AppKitTestSupport.settle()
        XCTAssertEqual(browser.sidebarSelection, .search)
        mayEnd.signal()
        await AppKitTestSupport.settle(passes: 10)
        XCTAssertEqual(browser.sidebarSelection, .search)
        XCTAssertEqual(browser.currentNavigationTarget, .sidebar(.search))
    }

    /// Picks the row, then lets the sidebar report the selection from before it. Both wait for the
    /// main queue, which doesn't run before the test suspends, and the pick is first in it.
    private func pickBeforeTheReport(_ row: SidebarSelection, in browser: PlaylistBrowserViewModel) {
        browser.navigation.sidebar.listSelection = row
        AppKitTestSupport.settle()
    }

    func testARowPickedWhileAPinnedAlbumLoadsStays() async throws {
        try await checkARowPickedDuringTheLoadStays(.album)
    }

    /// Left alone, a pin still opens its page and keeps its row.
    func testAPinnedArtistOpensAndKeepsItsRow() async throws {
        let browser = try await browserWithPins(
            MockBrowsingAPI(playlistResults: [.success([])], trackResults: [:]))
        browser.navigation.sidebar.listSelection = .pinnedItem(Self.pins[0].id)
        let opened = await AppKitTestSupport.settle(
            until: {
                browser.currentNavigationTarget == .artist("artist")
                    && browser.sidebarSelection == .pinnedItem(Self.pins[0].id)
            }, timeout: 10)
        XCTAssertTrue(opened)
        await AppKitTestSupport.settle()
        XCTAssertEqual(browser.sidebarSelection, .pinnedItem(Self.pins[0].id))
    }

    // MARK: - A pinned song, which opens no page

    private static func song(_ id: String) -> PinnedItem {
        .track(PlaylistBrowsingTestFixtures.fallbackTrack(id: id, name: id, artistId: "artist"))
    }

    /// Clicks pinned songs one after the other over the page `open` left on screen. They start
    /// once all are clicked and `meanwhile` ran. The page that is open then has to stay, not
    /// opened again either, with `row` selected (#1367).
    private func checkPinnedSongs(
        _ songs: [String] = ["song"], leave row: SidebarSelection?,
        open: (PlaylistBrowserViewModel) async -> Void,
        meanwhile: (PlaylistBrowserViewModel) async -> Void = { _ in }, line: UInt = #line
    ) async throws {
        let songs = songs.map(Self.song)
        let mayStart = AsyncSignal()
        let playbackAPI = MockPlaybackAPI()
        playbackAPI.onPlay = { _ in await mayStart.wait() }
        let playbackHost = SpotiglassPlaybackHost(
            provider: SpotifyPlaybackProvider(playbackAPI: playbackAPI, webCommander: MockWebPlaybackCommander()))
        playbackHost.playbackViewModel.handle(.ready(deviceID: "device"))
        let browser = try await browserWithPins(
            MockBrowsingAPI(playlistResults: [.success([])], trackResults: [:]), pins: Self.pins + songs,
            playbackHost: playbackHost)
        await browser.selectSidebar(.home)
        await AppKitTestSupport.settle()
        await open(browser)
        await AppKitTestSupport.settle()

        for (index, song) in songs.enumerated() {
            browser.navigation.sidebar.listSelection = .pinnedItem(song.id)
            let isStarting = await AppKitTestSupport.settle(
                until: { playbackHost.playbackViewModel.diagnostics.playCommandSentCount == index + 1 }, timeout: 10)
            XCTAssertTrue(isStarting, "the song never started", line: line)
            XCTAssertEqual(browser.sidebarSelection, .pinnedItem(song.id), line: line)
        }
        await meanwhile(browser)
        await AppKitTestSupport.settle()
        let page = browser.currentNavigationTarget
        let session = browser.detailSession

        mayStart.signal()
        let isBack = await AppKitTestSupport.settle(until: { browser.sidebarSelection == row }, timeout: 10)
        XCTAssertTrue(isBack, "the row is \(String(describing: browser.sidebarSelection))", line: line)
        await AppKitTestSupport.settle(passes: 10)
        XCTAssertEqual(browser.sidebarSelection, row, line: line)
        XCTAssertEqual(browser.currentNavigationTarget, page, line: line)
        XCTAssertEqual(browser.detailSession, session, "a page was opened", line: line)
        XCTAssertEqual(playbackHost.playbackViewModel.diagnostics.playCommandSentCount, songs.count, line: line)
    }

    private func openAlbum(in browser: PlaylistBrowserViewModel) async {
        await browser.selectAlbum(id: "open", displayTitle: "Open", displaySubtitle: "Artist", artworkURL: nil)
        guard case .album("open", _, _, _)? = browser.currentNavigationTarget else {
            return XCTFail("the album isn't open")
        }
    }

    func testAPinnedSongLeavesAnAlbumOpenOverTheSelectedRow() async throws {
        try await checkPinnedSongs(leave: .home, open: openAlbum)
    }

    func testAPinnedSongLeavesAnAlbumOpenedWhileItStarts() async throws {
        try await checkPinnedSongs(leave: .home, open: { _ in }, meanwhile: openAlbum)
    }

    /// An artist's page has no row in the sidebar.
    func testAPinnedSongLeavesAnArtistsPage() async throws {
        try await checkPinnedSongs(
            leave: nil, open: { await $0.selectArtist(id: "artist", origin: .reset, displayName: "Artist") })
    }

    /// The row before the second song is the first song's, which must not play again.
    func testASecondPinnedSongGoesBackToTheRowOfThePage() async throws {
        try await checkPinnedSongs(["one", "two"], leave: .home, open: openAlbum)
    }

    /// The row left for the song opens its page when it is picked again, over the album too.
    func testTheRowSelectedAgainStillOpensItsPageLater() {
        let sidebar = BrowserSidebarState.on(.home)
        sidebar.listSelection = .pinnedItem("song")
        runWhatIsQueued()
        sidebar.goBackToPageRow()
        XCTAssertEqual(sidebar.selection, .home)
        func opens(from old: SidebarSelection) -> PlaylistBrowserSidebarSelectionHandling.SelectionChangeAction {
            PlaylistBrowserSidebarSelectionHandling.selectionChangeAction(
                oldValue: old, newValue: .home, pinnedItems: [], sidebar: sidebar)
        }
        XCTAssertEqual(opens(from: .pinnedItem("song")), .none)

        sidebar.listSelection = .search
        runWhatIsQueued()
        sidebar.listSelection = .home
        runWhatIsQueued()
        XCTAssertEqual(opens(from: .search), .selectSidebar(.home))
    }

    /// A pin whose item is gone opens nothing either.
    func testAPinThatIsGoneLeavesAnAlbumOpenOverTheSelectedRow() async throws {
        var gone = Self.pins[2]
        gone.isStale = true
        let browser = try await browserWithPins(
            MockBrowsingAPI(playlistResults: [.success([])], trackResults: [:]), pins: [gone])
        await browser.selectSidebar(.home)
        await openAlbum(in: browser)
        await AppKitTestSupport.settle()
        let page = browser.currentNavigationTarget

        var rows: [SidebarSelection?] = []
        let selections = browser.navigation.sidebar.$selection.dropFirst().sink { rows.append($0) }
        defer { selections.cancel() }
        browser.navigation.sidebar.listSelection = .pinnedItem(gone.id)
        let isBack = await AppKitTestSupport.settle(until: { rows.count == 2 }, timeout: 10)
        XCTAssertTrue(isBack)
        XCTAssertEqual(rows, [.pinnedItem(gone.id), .home])
        await AppKitTestSupport.settle(passes: 10)
        XCTAssertEqual(browser.currentNavigationTarget, page)
    }

    // MARK: - Back selects the row of the page it opens (#1377)

    private static let savedAlbum = MusicAlbum(
        id: "saved", name: "Saved", artists: ["Artist"], artistRefs: [], imageURL: nil, uri: "spotify:album:saved")

    /// Opens a page with `open`, then the page of the row `next`, and goes Back. The first page's
    /// row is selected again, and the page is opened once, by Back, not again by its row.
    private func checkBack(
        to row: SidebarSelection?, open: (PlaylistBrowserViewModel) async -> Void,
        leaveFor next: SidebarSelection, line: UInt = #line
    ) async throws {
        defer { ViewTestHost.tearDownAll() }
        let browser = try await browserWithPins(
            // Listed on every read, or the refresh after the window opens finds it deleted.
            MockBrowsingAPI(playlistResults: [], trackResults: [:], playlistsHandler: { [Self.pinnedPlaylist] }))
        browser.savedAlbums = [Self.savedAlbum]
        await browser.selectSidebar(.home)
        await AppKitTestSupport.settle()
        await open(browser)
        await AppKitTestSupport.settle(passes: 10)
        XCTAssertEqual(browser.sidebarSelection, row, "before leaving", line: line)
        let page = try XCTUnwrap(browser.currentNavigationTarget, line: line)

        await click(next, in: browser, line: line)
        XCTAssertEqual(browser.backDestination, page, line: line)

        let session = browser.detailSession
        await browser.navigateBack()
        await AppKitTestSupport.settle(passes: 10)
        XCTAssertEqual(browser.sidebarSelection, row, line: line)
        XCTAssertEqual(browser.navigation.sidebar.listSelection, row, line: line)
        XCTAssertEqual(browser.currentNavigationTarget, page, line: line)
        XCTAssertEqual(browser.detailSession, session + 1, "the page was opened again", line: line)

        // The row left behind still opens its page.
        await click(next, in: browser, line: line)
        XCTAssertEqual(browser.backDestination, page, line: line)
    }

    /// Picks the row in the sidebar's list and waits for its page.
    private func click(_ row: SidebarSelection, in browser: PlaylistBrowserViewModel, line: UInt = #line) async {
        let page = browser.currentNavigationTarget
        browser.navigation.sidebar.listSelection = row
        let isOpen = await AppKitTestSupport.settle(
            until: { browser.currentNavigationTarget != page && browser.sidebarSelection == row }, timeout: 10)
        XCTAssertTrue(isOpen, "the row never opened its page", line: line)
        await AppKitTestSupport.settle(passes: 10)
    }

    private static let pinnedAlbumRow = SidebarSelection.pinnedItem(pins[2].id)
    private static let savedAlbumRow = SidebarSelection.pinnedItem(PinnedItem.album(savedAlbum).id)

    func testBackToAnAlbumSelectsItsOwnRow() async throws {
        for (row, next) in [
            (Self.pinnedAlbumRow, Self.savedAlbumRow), (Self.savedAlbumRow, Self.pinnedAlbumRow),
            (Self.savedAlbumRow, .search),
        ] {
            try await checkBack(to: row, open: { await self.click(row, in: $0) }, leaveFor: next)
        }
    }

    func testBackToAnAlbumOpenedFromAnotherPageSelectsThatPagesRow() async throws {
        for row in [SidebarSelection.home, .playlist("pinned"), .search] {
            try await checkBack(
                to: row,
                open: { browser in
                    if row != .home { await self.click(row, in: browser) }
                    await self.openAlbum(in: browser)
                }, leaveFor: Self.savedAlbumRow)
        }
    }

    /// An artist's page has no row in the sidebar, and neither has an album opened on it.
    func testBackToAnAlbumOpenedFromAnArtistsPageSelectsNoRow() async throws {
        try await checkBack(
            to: nil,
            open: { browser in
                await browser.selectArtist(id: "open", origin: .reset, displayName: "Open")
                await self.openAlbum(in: browser)
            }, leaveFor: Self.savedAlbumRow)
    }

    /// Unless its pin opened it.
    func testBackToAPinnedArtistSelectsItsRow() async throws {
        let row = SidebarSelection.pinnedItem(Self.pins[0].id)
        try await checkBack(to: row, open: { await self.click(row, in: $0) }, leaveFor: Self.savedAlbumRow)
        try await checkBack(to: row, open: { await self.click(row, in: $0) }, leaveFor: .search)
    }

    /// Going Back to an artist a link opened, then leaving and going Back once more, doesn't select
    /// the row of the album that was left first.
    func testBackTwiceToAnArtistWithoutARowSelectsNoRow() async throws {
        defer { ViewTestHost.tearDownAll() }
        let browser = try await browserWithPins(
            MockBrowsingAPI(playlistResults: [], trackResults: [:], playlistsHandler: { [Self.pinnedPlaylist] }))
        browser.savedAlbums = [Self.savedAlbum]
        await browser.selectArtist(id: "open", origin: .reset, displayName: "Open")
        await AppKitTestSupport.settle(passes: 10)
        for next in [Self.savedAlbumRow, .search] {
            await click(next, in: browser)
            await browser.navigateBack()
            await AppKitTestSupport.settle(passes: 10)
            XCTAssertEqual(browser.currentNavigationTarget, .artist("open"))
            XCTAssertNil(browser.sidebarSelection, "after \(next)")
        }
    }

    /// Clicks a pinned song and, while it starts, a pin whose item turns out to be gone. The song
    /// must not play again, and the sidebar goes back to the row of the page before (#1371).
    private func checkAPinFoundGoneAfterAPinnedSong(
        _ kind: PinnedItemKind, over row: SidebarSelection = .home, songStartsFirst: Bool = false,
        line: UInt = #line
    ) async throws {
        let gone = try XCTUnwrap(Self.pins.first { $0.kind == kind })
        let song = Self.song("song")
        let mayStart = AsyncSignal()
        let mayAnswer = AsyncSignal()
        let playbackAPI = MockPlaybackAPI()
        playbackAPI.onPlay = { _ in await mayStart.wait() }
        let playbackHost = SpotiglassPlaybackHost(
            provider: SpotifyPlaybackProvider(playbackAPI: playbackAPI, webCommander: MockWebPlaybackCommander()))
        playbackHost.playbackViewModel.handle(.ready(deviceID: "device"))
        let api = MockBrowsingAPI(
            playlistResults: [.success([])], trackResults: [:],
            artistAlbumsPageHandler: { id, _, _, _, _ in
                guard id == "artist" else { return MusicArtistAlbumsPage(items: [], next: nil) }
                await mayAnswer.wait()
                throw SpotifyAPIError.notFound(message: nil)
            },
            albumTracksHandler: { _, _, _ in
                await mayAnswer.wait()
                throw SpotifyAPIError.notFound(message: nil)
            })
        let kept = PinnedItem.artist(MusicArtist(id: "kept", name: "Kept", imageURL: nil, uri: "spotify:artist:kept"))
        let browser = try await browserWithPins(api, pins: Self.pins + [kept, song], playbackHost: playbackHost)
        await browser.selectSidebar(.home)
        await AppKitTestSupport.settle()
        if row != .home {
            browser.navigation.sidebar.listSelection = row
            await AppKitTestSupport.settle(passes: 10)
        }
        XCTAssertEqual(browser.sidebarSelection, row, line: line)
        let page = browser.currentNavigationTarget

        browser.navigation.sidebar.listSelection = .pinnedItem(song.id)
        let isStarting = await AppKitTestSupport.settle(
            until: { playbackHost.playbackViewModel.diagnostics.playCommandSentCount == 1 }, timeout: 10)
        XCTAssertTrue(isStarting, "the song never started", line: line)
        browser.navigation.sidebar.listSelection = .pinnedItem(gone.id)
        let isOpening = await AppKitTestSupport.settle(
            until: { browser.currentNavigationTarget != page }, timeout: 10)
        XCTAssertTrue(isOpening, "the pin never opened its page", line: line)
        if songStartsFirst {
            mayStart.signal()
            await AppKitTestSupport.settle(passes: 10)
        }

        mayAnswer.signal()
        let isBack = await AppKitTestSupport.settle(
            until: { browser.sidebarSelection == row && browser.currentNavigationTarget == page }, timeout: 10)
        XCTAssertTrue(isBack, "the row is \(String(describing: browser.sidebarSelection))", line: line)
        mayStart.signal()
        await AppKitTestSupport.settle(passes: 10)
        XCTAssertEqual(browser.sidebarSelection, row, line: line)
        XCTAssertEqual(browser.currentNavigationTarget, page, line: line)
        // What was asked for, not what was sent: the player drops a repeat this soon after the first.
        XCTAssertEqual(playbackHost.playbackViewModel.playbackCommandCount, 1, "the song played again", line: line)
    }

    func testAPinnedAlbumFoundGoneDoesNotPlayTheSongBeforeAgain() async throws {
        try await checkAPinFoundGoneAfterAPinnedSong(.album)
    }

    func testAPinnedArtistFoundGoneDoesNotPlayTheSongBeforeAgain() async throws {
        try await checkAPinFoundGoneAfterAPinnedSong(.artist)
    }

    func testAPinFoundGoneOnceTheSongPlaysDoesNotPlayItAgain() async throws {
        try await checkAPinFoundGoneAfterAPinnedSong(.album, songStartsFirst: true)
    }

    /// The page before can be a pin's own: the sidebar goes back to that pin, not to the last regular row.
    func testAPinFoundGoneAfterASongGoesBackToThePinnedPageBefore() async throws {
        try await checkAPinFoundGoneAfterAPinnedSong(
            .album, over: .pinnedItem(PinnedItem.id(forKind: .artist, spotifyID: "kept")))
    }

    /// Clicks pins whose items turn out to be gone, one after the other, on an artist's page. That
    /// page has no row to go back to, so the last pin's page stays, saying so, with Back to the
    /// page before (#1373).
    private func checkPinsFoundGoneOnAnArtistsPage(
        _ pins: [PinnedItem], saved: [MusicAlbum] = [], leave row: SidebarSelection?, page: BrowserNavigationTarget,
        line: UInt = #line
    ) async throws {
        let gone = SpotifyAPIError.notFound(message: nil)
        let browser = try await browserWithPins(
            MockBrowsingAPI(
                playlistResults: [.success([])],
                trackResults: ["pinned": Array(repeating: .failure(gone), count: 4)],
                artistAlbumsPageHandler: { id, _, _, _, _ in
                    guard id == "artist" else { return MusicArtistAlbumsPage(items: [], next: nil) }
                    throw gone
                },
                albumTracksHandler: { _, _, _ in throw gone }))
        browser.savedAlbums = saved
        await browser.selectSidebar(.home)
        await AppKitTestSupport.settle()
        await browser.selectArtist(id: "open", origin: .reset, displayName: "Open")
        await AppKitTestSupport.settle()
        XCTAssertNil(browser.sidebarSelection, line: line)
        XCTAssertEqual(browser.currentNavigationTarget, .artist("open"), line: line)

        for pin in pins {
            let before = browser.detailSession
            browser.navigation.sidebar.listSelection = .pinnedItem(pin.id)
            let hasAnswered = await AppKitTestSupport.settle(
                until: {
                    guard browser.detailSession > before, case .error = browser.detailState else { return false }
                    return true
                }, timeout: 10)
            XCTAssertTrue(hasAnswered, "the pin never opened its page", line: line)
            // The empty page came a turn after the answer.
            await AppKitTestSupport.settle(passes: 10)
        }

        guard case .error(let error) = browser.detailState else {
            return XCTFail("the page is \(browser.detailState)", line: line)
        }
        XCTAssertTrue(PlaylistBrowserPinnedSidebarPolicy.isPermanentPinnedLoadError(error), line: line)
        XCTAssertEqual(browser.sidebarSelection, row, line: line)
        XCTAssertEqual(browser.currentNavigationTarget, page, line: line)
        if pins.count == 1 {
            XCTAssertEqual(browser.backDestination, .artist("open"), line: line)
        }
    }

    private static let goneAlbumPage = BrowserNavigationTarget.album(
        id: "album", title: "Album", subtitle: "Artist", artworkURL: nil)

    func testAPinnedAlbumFoundGoneOnAnArtistsPageSaysSo() async throws {
        try await checkPinsFoundGoneOnAnArtistsPage(
            [Self.pins[2]], leave: .pinnedItem(Self.pins[2].id), page: Self.goneAlbumPage)
    }

    func testAPinnedPlaylistFoundGoneOnAnArtistsPageSaysSo() async throws {
        try await checkPinsFoundGoneOnAnArtistsPage(
            [Self.pins[1]], leave: .playlist("pinned"), page: .sidebar(.playlist("pinned")))
    }

    func testAPinnedArtistFoundGoneOnAnArtistsPageSaysSo() async throws {
        try await checkPinsFoundGoneOnAnArtistsPage([Self.pins[0]], leave: nil, page: .artist("artist"))
    }

    /// The first pin's row is still selected then, and must not come back over the second's page.
    func testASecondPinFoundGoneDoesNotGoBackToTheFirst() async throws {
        try await checkPinsFoundGoneOnAnArtistsPage(
            [Self.pins[2], Self.pins[0]], leave: nil, page: .artist("artist"))
    }

    /// A pinned playlist selects the playlist's own row, which is a regular one.
    func testAPinFoundGoneDoesNotGoBackToAGonePlaylist() async throws {
        try await checkPinsFoundGoneOnAnArtistsPage(
            [Self.pins[1], Self.pins[2]], leave: .pinnedItem(Self.pins[2].id), page: Self.goneAlbumPage)
    }

    /// Nor does the pin after that, whose page before is another gone pin's.
    func testAThirdPinFoundGoneDoesNotGoBackToAGonePlaylist() async throws {
        try await checkPinsFoundGoneOnAnArtistsPage(
            [Self.pins[1], Self.pins[2], Self.pins[0]], leave: nil, page: .artist("artist"))
    }

    /// The library's albums open like pins, but no pin remembers that one is gone.
    func testAPinFoundGoneDoesNotGoBackToAGoneSavedAlbum() async throws {
        let saved = MusicAlbum(
            id: "saved", name: "Saved", artists: ["Artist"], artistRefs: [], imageURL: nil, uri: "spotify:album:saved")
        try await checkPinsFoundGoneOnAnArtistsPage(
            [.album(saved), Self.pins[2]], saved: [saved], leave: .pinnedItem(Self.pins[2].id),
            page: Self.goneAlbumPage)
    }

    func testGoingBackToTheRowTheListJustLeftChangesNothing() {
        let navigation = BrowserNavigationState()
        navigation.sidebarSelection = .home
        navigation.sidebar.listSelection = .search
        navigation.sidebar.listSelection = .home
        runWhatIsQueued()
        XCTAssertEqual(navigation.sidebarSelection, .home)
        XCTAssertEqual(navigation.sidebar.listSelection, .home)
    }

    private func runWhatIsQueued() {
        var ran = false
        DispatchQueue.main.async { ran = true }
        XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { ran }))
    }
}
