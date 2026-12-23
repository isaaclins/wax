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
        // Back to a page left for another one selects the playlist's own row.
        await browser.navigateBack()
        try await expect(.playlist("p1"), at: playlistRow)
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
