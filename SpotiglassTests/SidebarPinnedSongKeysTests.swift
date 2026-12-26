import AppKit
import SwiftUI
import XCTest

@testable import Spotiglass

/// The arrow keys in the sidebar stop on a pinned song without playing it and go on from there;
/// Return and a click play it (#1389). Real keys and clicks in the real browser's sidebar.
@MainActor
final class SidebarPinnedSongKeysTests: XCTestCase {
    private var browser: PlaylistBrowserViewModel!
    private var playbackHost: SpotiglassPlaybackHost!
    private var store: PinnedItemsStore!
    private var window: NSWindow!
    private var table: NSTableView!
    private var homeRow = 0

    private static let songs = ["one", "two"].map {
        PinnedItem.track(PlaylistBrowsingTestFixtures.fallbackTrack(id: $0, name: $0, artistId: "artist"))
    }
    private var plays: Int { Int(playbackHost.playbackViewModel.playbackCommandCount) }

    override func setUp() async throws {
        // The pins' order is saved per account, and an earlier test may have left another one.
        LibraryRowOrderStore.save([], userID: "u")
        playbackHost = SpotiglassPlaybackHost(
            provider: SpotifyPlaybackProvider(playbackAPI: MockPlaybackAPI(), webCommander: MockWebPlaybackCommander()))
        playbackHost.playbackViewModel.handle(.ready(deviceID: "device"))
        browser = PlaylistBrowserViewModel(
            api: MockBrowsingAPI(playlistResults: [.success([])], trackResults: [:]), cache: MockBrowsingCache())
        await browser.load()
        store = PinnedItemsStore(cache: InMemoryPinnedItemsCache())
        // The account the browser binds the store to, so it keeps these pins.
        store.bind(userID: "u")
        for song in Self.songs { store.pin(song) }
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
        // The Library's header, Search, the two songs, Home, the playlists' header, Liked Songs and "No playlists".
        // The page has lists of its own.
        await AppKitTestSupport.settle(
            until: {
                self.table = AppKitTestSupport.tables(in: self.window.contentView)
                    .first { $0.numberOfRows == 8 && $0.selectedRow == 4 }
                return self.table != nil
            }, timeout: 10)
        let tables = AppKitTestSupport.tables(in: window.contentView)
            .map { "\(type(of: $0)): \($0.numberOfRows) rows, \($0.selectedRow) selected" }
        table = try XCTUnwrap(table, "no sidebar in \(tables)")
        homeRow = table.selectedRow
        XCTAssertTrue(window.makeFirstResponder(table))
    }

    override func tearDown() async throws {
        browser = nil
        playbackHost = nil
        store = nil
        window = nil
        table = nil
        ViewTestHost.tearDownAll()
    }

    func testTheArrowKeysGoPastPinnedSongsWithoutPlayingThem() async throws {
        for row in [homeRow - 1, homeRow - 2] {
            try await press(.up)
            XCTAssertEqual(table.selectedRow, row)
            XCTAssertEqual(browser.currentNavigationTarget, .sidebar(.home), "the page stays")
        }
        try await press(.up)
        XCTAssertEqual(table.selectedRow, homeRow - 3)
        try await expect(.search)
        // Search's page takes the keyboard into its field.
        await AppKitTestSupport.settle(passes: 10)
        XCTAssertTrue(window.makeFirstResponder(table))
        // And back down again, two presses before the app gets to act on the first.
        try send(.down)
        try send(.down)
        await AppKitTestSupport.settle(passes: 10)
        XCTAssertEqual(table.selectedRow, homeRow - 1)
        XCTAssertEqual(browser.sidebarSelection, .search)
        try await press(.down)
        try await expect(.home)
        XCTAssertEqual(browser.currentNavigationTarget, .sidebar(.home))
        XCTAssertEqual(plays, 0, "a song played")
    }

    /// A pin that is gone opens nothing either.
    func testTheArrowKeysGoPastAPinThatIsGone() async throws {
        store.markStale(id: Self.songs[1].id, true)
        await AppKitTestSupport.settle()
        try await press(.up)
        XCTAssertEqual(table.selectedRow, homeRow - 1)
        try await press(.up)
        XCTAssertEqual(table.selectedRow, homeRow - 2)
        XCTAssertEqual(plays, 0)
    }

    func testReturnPlaysTheSongAndTheKeysGoOnFromIt() async throws {
        try await press(.up)
        try await press(.return)
        let played = await AppKitTestSupport.settle(until: { self.plays == 1 }, timeout: 10)
        XCTAssertTrue(played, "Return played nothing")
        await AppKitTestSupport.settle(passes: 10)
        XCTAssertEqual(table.selectedRow, homeRow - 1)
        XCTAssertEqual(browser.currentNavigationTarget, .sidebar(.home))
        try await press(.up)
        XCTAssertEqual(table.selectedRow, homeRow - 2)
        XCTAssertEqual(plays, 1)
    }

    /// The page's own row opens its page again from a song, as from any other row.
    func testComingBackToThePagesRowClosesAnAlbumOpenedOverIt() async throws {
        await browser.selectAlbum(id: "open", displayTitle: "Open", displaySubtitle: "Artist", artworkURL: nil)
        try await press(.up)
        guard case .album("open", _, _, _)? = browser.currentNavigationTarget else {
            return XCTFail("the album closed")
        }
        try await press(.down)
        let isBack = await AppKitTestSupport.settle(
            until: { self.browser.currentNavigationTarget == .sidebar(.home) }, timeout: 10)
        XCTAssertTrue(isBack)
        XCTAssertEqual(table.selectedRow, homeRow)
    }

    func testAnAlbumOpenedElsewhereTakesTheListBackToThePagesRow() async throws {
        try await press(.up)
        await browser.selectAlbum(id: "open", displayTitle: "Open", displaySubtitle: "Artist", artworkURL: nil)
        let isBack = await AppKitTestSupport.settle(until: { self.table.selectedRow == self.homeRow }, timeout: 10)
        XCTAssertTrue(isBack, "row \(table.selectedRow) is selected")
        guard case .album("open", _, _, _)? = browser.currentNavigationTarget else {
            return XCTFail("the album closed")
        }
    }

    func testUnpinningTheSongTakesTheListBackToThePagesRow() async throws {
        try await press(.up)
        guard case .pinnedItem(let id)? = browser.navigation.sidebar.restingRow else {
            return XCTFail("the list isn't on a pinned song")
        }
        store.unpin(id: id)
        let isBack = await AppKitTestSupport.settle(
            until: { self.table.numberOfRows == 7 && self.table.selectedRow == self.homeRow - 1 }, timeout: 10)
        XCTAssertTrue(isBack, "row \(table.selectedRow) of \(table.numberOfRows) is selected")
        XCTAssertEqual(browser.sidebarSelection, .home)
        XCTAssertEqual(browser.currentNavigationTarget, .sidebar(.home))
        try await press(.up)
        XCTAssertEqual(table.selectedRow, homeRow - 2)
        XCTAssertEqual(plays, 0)
    }

    /// The list tells no change for it, as the row is selected already. (A click on another song
    /// is in `PublishingInsideUpdatesTests`: posted ones don't select a row that can be dragged.)
    func testAClickOnTheSongTheKeysStoppedOnPlaysIt() async throws {
        try await press(.up)
        XCTAssertEqual(table.selectedRow, homeRow - 1)
        try await click(row: homeRow - 1)
        let isBack = await AppKitTestSupport.settle(
            until: { self.plays == 1 && self.table.selectedRow == self.homeRow }, timeout: 10)
        XCTAssertTrue(isBack, "\(plays) plays, row \(table.selectedRow)")
        XCTAssertEqual(browser.currentNavigationTarget, .sidebar(.home))
    }

    /// The ✕ that unpins the song shows only under a real pointer, so its area is put there by hand.
    func testAPressOnAButtonInTheRowTheKeysStoppedOnPlaysNothing() async throws {
        try await press(.up)
        let rowView = try XCTUnwrap(table.rowView(atRow: homeRow - 1, makeIfNecessary: false))
        let area = SidebarRowButtonArea.Area(frame: rowView.bounds)
        rowView.addSubview(area)
        try await click(row: homeRow - 1)
        await AppKitTestSupport.settle(passes: 20)
        XCTAssertEqual(plays, 0, "the press on the button played the song")
        XCTAssertEqual(table.selectedRow, homeRow - 1)
        area.removeFromSuperview()
        try await click(row: homeRow - 1)
        let played = await AppKitTestSupport.settle(until: { self.plays == 1 }, timeout: 10)
        XCTAssertTrue(played, "a click beside the button plays it")
    }

    /// The row stays selected when it is dropped where it was. A drag fills the drag pasteboard.
    func testDraggingTheSongTheKeysStoppedOnPlaysNothing() async throws {
        try await press(.up)
        // Right after the press, whether this monitor hears of it before the sidebar's or after.
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            NSPasteboard(name: .drag).clearContents()
            RunLoop.main.perform(inModes: [.default]) { NSPasteboard(name: .drag).clearContents() }
            return event
        }
        defer { monitor.map(NSEvent.removeMonitor) }
        try await click(row: homeRow - 1)
        await AppKitTestSupport.settle(passes: 20)
        XCTAssertEqual(plays, 0, "the drag played the song")
        XCTAssertEqual(table.selectedRow, homeRow - 1)
    }

    /// Two presses before the app gets to act on the first count like two slow ones.
    func testComingBackFastOverASecondSongClosesAnAlbumOpenedOverThePage() async throws {
        await browser.selectAlbum(id: "open", displayTitle: "Open", displaySubtitle: "Artist", artworkURL: nil)
        try await press(.up)
        let sidebar = browser.navigation.sidebar
        let other = try XCTUnwrap(Self.songs.first { .pinnedItem($0.id) != sidebar.restingRow })
        sidebar.pick(.pinnedItem(other.id), rests: true)
        sidebar.pick(.home, rests: false)
        let isBack = await AppKitTestSupport.settle(
            until: { self.browser.currentNavigationTarget == .sidebar(.home) }, timeout: 10)
        XCTAssertTrue(isBack, "the album is still open")
        XCTAssertEqual(plays, 0)
    }

    private func expect(_ selection: SidebarSelection, line: UInt = #line) async throws {
        let followed = await AppKitTestSupport.settle(
            until: {
                self.browser.sidebarSelection == selection
                    && self.browser.currentNavigationTarget == .sidebar(selection)
            }, timeout: 10)
        XCTAssertTrue(followed, "\(String(describing: browser.sidebarSelection)) is selected", line: line)
    }

    private enum Key: UInt16 {
        case `return` = 36
        case down = 125
        case up = 126

        var characters: String {
            switch self {
            case .return: "\r"
            case .down: "\u{F701}"
            case .up: "\u{F700}"
            }
        }
    }

    private func press(_ key: Key) async throws {
        try send(key)
        await AppKitTestSupport.settle(passes: 10)
    }

    /// Through the app's event queue, as a real key: the event is then the app's current one.
    private func send(_ key: Key) throws {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: key == .return ? [] : [.function, .numericPad],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: key.characters, charactersIgnoringModifiers: key.characters, isARepeat: false,
                    keyCode: key.rawValue))
            NSApp.postEvent(event, atStart: false)
        }
        handOutEvents()
    }

    /// A click as a hand makes it: the button comes up only once the app has handled the press,
    /// which is when the list selects a row that can be dragged.
    private func click(row: Int) async throws {
        let rect = table.rect(ofRow: row)
        let point = table.convert(NSPoint(x: rect.minX + rect.width * 0.4, y: rect.midY), to: nil)
        func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(
                NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                    pressure: type == .leftMouseDown ? 1 : 0))
        }
        let up = try mouse(.leftMouseUp)
        var isUp = false
        let release = Timer(timeInterval: 0.01, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard !isUp else { return }
                isUp = true
                NSApp.postEvent(up, atStart: false)
            }
        }
        RunLoop.main.add(release, forMode: .eventTracking)
        defer { release.invalidate() }
        NSApp.postEvent(try mouse(.leftMouseDown), atStart: false)
        handOutEvents()
        // The list may hold the press back until the button comes up.
        if !isUp {
            NSApp.postEvent(up, atStart: false)
            handOutEvents()
        }
        await AppKitTestSupport.settle()
    }

    private func handOutEvents() {
        while let next = NSApp.nextEvent(matching: .any, until: Date(), inMode: .default, dequeue: true) {
            // Keys go to the window itself: the app sends them only to a real key window.
            if next.type == .keyDown || next.type == .keyUp { window.sendEvent(next) } else { NSApp.sendEvent(next) }
        }
    }
}
