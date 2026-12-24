import AppKit
import SwiftUI
import XCTest

@testable import Spotiglass

/// The arrow keys go on from a pinned playlist's row to the row next to it: the pin stays selected while its page is open (#1391). Real keys in the real browser's sidebar.
@MainActor
final class SidebarPinnedPlaylistKeysTests: XCTestCase {
    private var browser: PlaylistBrowserViewModel!
    private var store: PinnedItemsStore!
    private var window: NSWindow!
    private var table: NSTableView!

    private static let summaries = ["p1", "p2"].map { PlaylistBrowsingTestFixtures.playlist(id: $0, name: $0) }
    private static let playlist = PinnedItem.playlist(summaries[0])

    // The Library's header, Search, the two pins, Home, the playlists' header, Liked Songs and the
    // two playlists.
    private let playlistPinRow = 2
    private let secondPinRow = 3
    private let homeRow = 4
    private let playlistRow = 7

    override func setUp() async throws {
        // The pins' order is saved per account, and a test that unpins leaves another one behind.
        LibraryRowOrderStore.save([], userID: "u")
        let playbackHost = SpotiglassPlaybackHost(
            provider: SpotifyPlaybackProvider(playbackAPI: MockPlaybackAPI(), webCommander: MockWebPlaybackCommander()))
        browser = PlaylistBrowserViewModel(
            api: MockBrowsingAPI(
                playlistResults: Array(repeating: .success(Self.summaries), count: 9),
                trackResults: [
                    "p1": Array(repeating: .success([PlaylistBrowsingTestFixtures.track(id: "t1")]), count: 9),
                    "p2": Array(repeating: .success([PlaylistBrowsingTestFixtures.track(id: "t2")]), count: 9),
                ]),
            cache: MockBrowsingCache())
        await browser.load()
        store = PinnedItemsStore(cache: InMemoryPinnedItemsCache())
        // The account the browser binds the store to, so it keeps these pins.
        store.bind(userID: "u")
        for summary in Self.summaries { store.pin(.playlist(summary)) }
        let view = PlaylistBrowserView(
            viewModel: browser,
            playbackHost: playbackHost,
            catalogProvider: MockBrowsingAPI(playlistResults: [], trackResults: [:]),
            commandPaletteManager: CommandPaletteManager(),
            signOut: {}
        )
        .pinnedItemsStore(store)
        .environmentObject(LyricsOverlayController())
        window = try XCTUnwrap(
            ViewTestHost.host(view, size: CGSize(width: 1_600, height: 1_000), takesClicks: true).view.window)
        await AppKitTestSupport.settle()
        // The sidebar comes back with a widening, as when a real window opens.
        window.setContentSize(NSSize(width: 1_700, height: 1_000))
        window.makeKeyAndOrderFront(nil)
        await AppKitTestSupport.settle()
        await browser.selectSidebar(.home)
        await AppKitTestSupport.settle(
            until: {
                self.table = AppKitTestSupport.tables(in: self.window.contentView)
                    .first { $0.numberOfRows == 9 && $0.selectedRow == self.homeRow }
                return self.table != nil
            }, timeout: 10)
        let tables = AppKitTestSupport.tables(in: window.contentView)
            .map { "\(type(of: $0)): \($0.numberOfRows) rows, \($0.selectedRow) selected" }
        table = try XCTUnwrap(table, "no sidebar in \(tables)")
        XCTAssertTrue(window.makeFirstResponder(table))
    }

    override func tearDown() async throws {
        LibraryRowOrderStore.save([], userID: "u")
        browser = nil
        store = nil
        window = nil
        table = nil
        ViewTestHost.tearDownAll()
    }

    func testTheArrowKeysGoOnFromPinnedPlaylists() async throws {
        try await press(.up, opens: .playlist("p2"), at: secondPinRow)
        try await press(.up, opens: .playlist("p1"), at: playlistPinRow)
        try await press(.down, opens: .playlist("p2"), at: secondPinRow)
        try await press(.down, opens: .home, at: homeRow)
        XCTAssertEqual(
            browser.backNavigationStack,
            [.sidebar(.home), .sidebar(.playlist("p2")), .sidebar(.playlist("p1")), .sidebar(.playlist("p2"))])
    }

    /// The playlist has two rows, and each is a row of its own for the keys and for an album opened
    /// over the page.
    func testThePlaylistsOwnRowClosesAnAlbumOpenedFromThePin() async throws {
        try await press(.up, opens: .playlist("p2"), at: secondPinRow)
        try await press(.up, opens: .playlist("p1"), at: playlistPinRow)
        await browser.selectAlbum(id: "open", displayTitle: "Open", displaySubtitle: "Artist", artworkURL: nil)
        await AppKitTestSupport.settle(passes: 10)
        XCTAssertEqual(table.selectedRow, playlistPinRow)
        XCTAssertEqual(browser.sidebarSelection, .playlist("p1"))
        browser.navigation.sidebar.listSelection = .playlist("p1")
        try await expect(.playlist("p1"), at: playlistRow)
        try await press(.up, opens: .likedSongs, at: playlistRow - 1)
    }

    func testBackFromAnAlbumOpenedFromThePinStaysOnThePin() async throws {
        try await press(.up, opens: .playlist("p2"), at: secondPinRow)
        try await press(.up, opens: .playlist("p1"), at: playlistPinRow)
        await browser.selectAlbum(id: "open", displayTitle: "Open", displaySubtitle: "Artist", artworkURL: nil)
        await AppKitTestSupport.settle(passes: 10)
        await browser.navigateBack()
        try await expect(.playlist("p1"), at: playlistPinRow)
        try await press(.down, opens: .playlist("p2"), at: secondPinRow)
        // Back to a page left for another one selects its pin too (#1395).
        await browser.navigateBack()
        try await expect(.playlist("p1"), at: playlistPinRow)
    }

    /// Back opens the page once and selects the pin again, and the arrow keys go on from it (#1395).
    func testBackFromAnotherPageSelectsThePinAgain() async throws {
        try await press(.up, opens: .playlist("p2"), at: secondPinRow)
        let leaving: [(String, () async -> Void)] = [
            ("artist", { await self.browser.selectArtist(id: "a", origin: .reset, displayName: "A") }),
            ("Home", { self.browser.navigation.sidebar.listSelection = .home }),
            ("own row of another playlist", { self.browser.navigation.sidebar.listSelection = .playlist("p1") }),
        ]
        for (name, leave) in leaving {
            await leave()
            let left = await AppKitTestSupport.settle(
                until: { self.browser.currentNavigationTarget != .sidebar(.playlist("p2")) }, timeout: 10)
            XCTAssertTrue(left, name)
            await AppKitTestSupport.settle(passes: 10)
            XCTAssertNotEqual(table.selectedRow, secondPinRow, name)

            let session = browser.detailSession
            await browser.navigateBack()
            try await expect(.playlist("p2"), at: secondPinRow)
            XCTAssertEqual(browser.detailSession, session + 1, "the page opened again after \(name)")
            try await press(.down, opens: .home, at: homeRow)
            try await press(.up, opens: .playlist("p2"), at: secondPinRow)
        }
    }

    /// Back to the playlist's page opened from its own row still selects that row.
    func testBackToThePlaylistsOwnRowDoesNotSelectThePin() async throws {
        browser.navigation.sidebar.listSelection = .playlist("p1")
        try await expect(.playlist("p1"), at: playlistRow)
        await browser.selectArtist(id: "a", origin: .reset, displayName: "A")
        await AppKitTestSupport.settle(passes: 10)
        await browser.navigateBack()
        try await expect(.playlist("p1"), at: playlistRow)
    }

    func testBackAfterUnpinningSelectsThePlaylistsOwnRow() async throws {
        try await press(.up, opens: .playlist("p2"), at: secondPinRow)
        try await press(.up, opens: .playlist("p1"), at: playlistPinRow)
        await browser.selectArtist(id: "a", origin: .reset, displayName: "A")
        await AppKitTestSupport.settle(passes: 10)
        store.unpin(id: Self.playlist.id)
        let isGone = await AppKitTestSupport.settle(until: { self.table.numberOfRows == 8 }, timeout: 10)
        XCTAssertTrue(isGone)
        await browser.navigateBack()
        try await expect(.playlist("p1"), at: playlistRow - 1)
    }

    /// An album opened over the pin's page belongs to the pin's row, and the sidebar still knows
    /// the playlist behind it.
    func testBackToAnAlbumOpenedFromThePinSelectsThePin() async throws {
        try await press(.up, opens: .playlist("p2"), at: secondPinRow)
        await browser.selectAlbum(id: "open", displayTitle: "Open", displaySubtitle: "Artist", artworkURL: nil)
        await AppKitTestSupport.settle(passes: 10)
        try await press(.down, opens: .home, at: homeRow)
        await browser.navigateBack()
        await AppKitTestSupport.settle(passes: 10)
        guard case .album("open", _, _, _)? = browser.currentNavigationTarget else {
            return XCTFail("the album isn't open")
        }
        XCTAssertEqual(table.selectedRow, secondPinRow)
        XCTAssertEqual(browser.sidebarSelection, .playlist("p2"))
        await browser.navigateBack()
        try await expect(.playlist("p2"), at: secondPinRow)
    }

    /// Back to an album or artist opened from a pin that was removed since selects no row, rather
    /// than one the sidebar doesn't list, and a refresh leaves the page open (#1399).
    func testBackAfterUnpinningAnAlbumOrArtistSelectsNoRow() async throws {
        for (pin, target) in Self.albumAndArtist {
            try await open(pin, target)
            browser.navigation.sidebar.listSelection = .home
            try await expect(.home, at: table.numberOfRows - 5)
            try await remove(pin)

            await browser.navigateBack()
            try await expectNoRow(on: target)
            await browser.refreshPlaylists(trigger: .automatic)
            try await expectNoRow(on: target)
            await browser.selectSidebar(.home)
            try await expect(.home, at: homeRow)
        }
    }

    /// The same when the pin goes while its page is open, also for an album opened from that page.
    func testUnpinningTheOpenAlbumOrArtistKeepsThePageAndSelectsNoRow() async throws {
        for (pin, target) in Self.albumAndArtist {
            try await open(pin, target)
            try await remove(pin)
            try await expectNoRow(on: target)

            await browser.selectAlbum(id: "over", displayTitle: "Over", displaySubtitle: "Artist", artworkURL: nil)
            let over = browser.currentNavigationTarget
            await browser.selectSidebar(.home)
            try await expect(.home, at: homeRow)
            await browser.navigateBack()
            try await expectNoRow(on: over)
            await browser.navigateBack()
            try await expectNoRow(on: target)
            await browser.selectSidebar(.home)
            try await expect(.home, at: homeRow)
        }
    }

    /// Unpinned, an album saved in the library keeps a row, under Albums. Removed from the library
    /// too, it has none.
    func testBackToAnUnpinnedAlbumSelectsItsRowUnderAlbumsWhileItIsSaved() async throws {
        let (pin, target) = Self.albumAndArtist[0]
        browser.savedAlbums = [Self.album]
        try await open(pin, target)
        await browser.selectSidebar(.home)
        store.unpin(id: pin.id)
        await AppKitTestSupport.settle(passes: 10)
        await browser.navigateBack()
        await AppKitTestSupport.settle(passes: 10)
        XCTAssertEqual(browser.currentNavigationTarget, target)
        XCTAssertEqual(browser.navigation.sidebar.selection, .pinnedItem(pin.id))
        XCTAssertEqual(table.selectedRow, table.numberOfRows - 1)

        await browser.selectSidebar(.home)
        browser.savedAlbums = []
        let isGone = await AppKitTestSupport.settle(until: { self.table.numberOfRows == 9 }, timeout: 10)
        XCTAssertTrue(isGone)
        await browser.navigateBack()
        try await expectNoRow(on: target)
    }

    private static let album = MusicAlbum(
        id: "al", name: "Album", artists: ["Artist"], imageURL: nil, uri: "spotify:album:al")
    private static let albumAndArtist: [(PinnedItem, BrowserNavigationTarget)] = [
        (.album(album), .album(id: "al", title: "Album", subtitle: "Artist", artworkURL: nil)),
        (
            .artist(MusicArtist(id: "ar", name: "Artist", imageURL: nil, uri: "spotify:artist:ar")),
            .artist("ar")
        ),
    ]

    /// Pins `pin` and opens it from its row.
    private func open(_ pin: PinnedItem, _ target: BrowserNavigationTarget, line: UInt = #line) async throws {
        let rows = table.numberOfRows
        store.pin(pin)
        await AppKitTestSupport.settle(until: { self.table.numberOfRows > rows }, timeout: 2)
        browser.navigation.sidebar.listSelection = .pinnedItem(pin.id)
        await AppKitTestSupport.settle(
            until: {
                self.browser.currentNavigationTarget == target
                    && self.browser.navigation.sidebar.selection == .pinnedItem(pin.id) && self.table.selectedRow >= 0
            }, timeout: 10)
        await AppKitTestSupport.settle(passes: 10)
        XCTAssertEqual(browser.currentNavigationTarget, target, line: line)
        XCTAssertEqual(browser.navigation.sidebar.selection, .pinnedItem(pin.id), line: line)
        XCTAssertEqual(browser.currentPageRow, .pinnedItem(pin.id), line: line)
    }

    private func remove(_ pin: PinnedItem, line: UInt = #line) async throws {
        store.unpin(id: pin.id)
        let isGone = await AppKitTestSupport.settle(until: { self.table.numberOfRows == 9 }, timeout: 10)
        XCTAssertTrue(isGone, line: line)
        await AppKitTestSupport.settle(passes: 10)
    }

    private func expectNoRow(on target: BrowserNavigationTarget?, line: UInt = #line) async throws {
        await AppKitTestSupport.settle(passes: 10)
        XCTAssertEqual(browser.currentNavigationTarget, target, line: line)
        XCTAssertNil(browser.navigation.sidebar.selection, line: line)
        XCTAssertEqual(table.selectedRow, -1, line: line)
    }

    func testUnpinningTheOpenPlaylistKeepsItsPageAndSelectsItsOwnRow() async throws {
        try await press(.up, opens: .playlist("p2"), at: secondPinRow)
        try await press(.up, opens: .playlist("p1"), at: playlistPinRow)
        await browser.selectAlbum(id: "open", displayTitle: "Open", displaySubtitle: "Artist", artworkURL: nil)
        store.unpin(id: Self.playlist.id)
        let moved = await AppKitTestSupport.settle(
            until: { self.table.numberOfRows == 8 && self.table.selectedRow == self.playlistRow - 1 }, timeout: 10)
        XCTAssertTrue(moved, "row \(table.selectedRow) of \(table.numberOfRows) is selected")
        await AppKitTestSupport.settle(passes: 10)
        XCTAssertEqual(browser.sidebarSelection, .playlist("p1"))
        guard case .album("open", _, _, _)? = browser.currentNavigationTarget else {
            return XCTFail("the album closed")
        }
    }

    /// A pinned song opens no page, so the row of the page on screen is selected again: the pin's.
    func testARowThatOpensNoPageGoesBackToThePin() async throws {
        let sidebar = browser.navigation.sidebar
        sidebar.select(.playlist("p1"), openedFrom: .pinnedItem(Self.playlist.id))
        sidebar.listSelection = .pinnedItem("song")
        XCTAssertTrue(sidebar.isStillSelected(.pinnedItem("song")))
        XCTAssertEqual(sidebar.page, .pinnedItem("song"))
        sidebar.goBackToPageRow()
        XCTAssertEqual(sidebar.selection, .pinnedItem(Self.playlist.id))
        XCTAssertEqual(sidebar.page, .playlist("p1"))
        sidebar.listSelection = .pinnedItem("song")
        XCTAssertTrue(sidebar.isStillSelected(.pinnedItem("song")))
        // Unpinned while the song starts: the playlist's own row is the page's then.
        sidebar.leavePinnedPageRow { _ in false }
        sidebar.goBackToPageRow()
        XCTAssertEqual(sidebar.selection, .playlist("p1"))
        XCTAssertEqual(sidebar.page, .playlist("p1"))
    }

    private enum Key: UInt16 {
        case down = 125
        case up = 126

        var characters: String { self == .down ? "\u{F701}" : "\u{F700}" }
    }

    private func press(_ key: Key, opens page: SidebarSelection, at row: Int, line: UInt = #line) async throws {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            window.sendEvent(
                try XCTUnwrap(
                    NSEvent.keyEvent(
                        with: type, location: .zero, modifierFlags: [.function, .numericPad],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, characters: key.characters, charactersIgnoringModifiers: key.characters,
                        isARepeat: false, keyCode: key.rawValue)))
        }
        try await expect(page, at: row, line: line)
    }

    private func expect(_ page: SidebarSelection, at row: Int, line: UInt = #line) async throws {
        await AppKitTestSupport.settle(
            until: { self.browser.currentNavigationTarget == .sidebar(page) && self.table.selectedRow == row },
            timeout: 10)
        // Past the page's load, which must not move the row either.
        await AppKitTestSupport.settle(passes: 10)
        XCTAssertEqual(browser.currentNavigationTarget, .sidebar(page), line: line)
        XCTAssertEqual(browser.sidebarSelection, page, line: line)
        XCTAssertEqual(table.selectedRow, row, line: line)
    }
}
