import AppKit
import SwiftUI
import XCTest

@testable import Spotiglass

/// A click on a sidebar row gives the sidebar the keyboard, so ↑ and ↓ go on from that row (#1385).
/// These click a real sidebar, with the keyboard in a text field next to it as in Search.
@MainActor
final class SidebarClickKeyboardTests: XCTestCase {
    private var browser: PlaylistBrowserViewModel!
    private var window: NSWindow!
    private var table: NSTableView!

    override func setUp() async throws {
        try XCTSkipIf(
            ProcessInfo.processInfo.environment["WAX_POSTED_CLICKS_DONT_SELECT"] == "1",
            "posted clicks don't select rows here, see LongListScrollCostTests")
        let playlists = ["p1", "p2", "p3"].map { PlaylistBrowsingTestFixtures.playlist(id: $0, name: $0) }
        let browser = PlaylistBrowserViewModel(
            api: MockBrowsingAPI(playlistResults: [.success(playlists)], trackResults: [:]), cache: MockBrowsingCache())
        await browser.load()
        browser.sidebarSelection = .home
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
        let view = HStack(spacing: 0) {
            sidebar.frame(width: 280)
            TextField(text: .constant("")) { EmptyView() }
        }
        window = try XCTUnwrap(
            ViewTestHost.host(view, size: CGSize(width: 480, height: 600), takesClicks: true).view.window)
        window.setContentSize(NSSize(width: 480, height: 600))
        window.makeKeyAndOrderFront(nil)
        table = try XCTUnwrap(AppKitTestSupport.tables(in: window.contentView).first)
        self.browser = browser
        // Search, Home, Liked Songs and the playlists, with the two sections' headers.
        let showsRows = await AppKitTestSupport.settle(until: { self.table.numberOfRows == 8 })
        XCTAssertTrue(showsRows, "the sidebar shows \(table.numberOfRows) rows")
    }

    override func tearDown() async throws {
        browser = nil
        window = nil
        table = nil
        ViewTestHost.tearDownAll()
    }

    func testAfterAClickOnARowTheArrowKeysMoveThroughTheSidebar() async throws {
        // The window opens with the keyboard in the sidebar, which the app's page takes from it.
        try typeInTheField()
        try await click(row: 6)
        try await expect(.playlist("p2"))
        XCTAssertTrue(window.firstResponder === table, "the click left the keyboard elsewhere")
        try press(NSDownArrowFunctionKey, keyCode: 125)
        try await expect(.playlist("p3"))
        try press(NSUpArrowFunctionKey, keyCode: 126)
        try press(NSUpArrowFunctionKey, keyCode: 126)
        try await expect(.playlist("p1"))
    }

    /// The row that is selected already, clicked after typing somewhere else.
    func testAClickOnTheSelectedRowBringsTheKeyboardBack() async throws {
        try await click(row: 6)
        try await expect(.playlist("p2"))
        try typeInTheField()
        try await click(row: 6)
        XCTAssertTrue(window.firstResponder === table, "the click left the keyboard elsewhere")
    }

    /// Search's page puts the keyboard in its field as it opens: the click that opens it doesn't
    /// take it from there afterwards.
    func testAClickThatOpensSearchLeavesTheKeyboardToItsField() async throws {
        try typeInTheField()
        try await click(row: 1)
        select(row: 1)
        try await expect(.search)
        await AppKitTestSupport.settle()
        XCTAssertTrue(window.firstResponder is NSText, "the click took the keyboard out of the field")
    }

    /// A row that is pressed and dragged isn't selected. When a key selects it later, as ⌘K does,
    /// the keyboard stays where it is: that press is over.
    func testARowSelectedAfterAnotherKeyDoesNotTakeTheKeyboard() async throws {
        for keyInBetween in [false, true] {
            browser.sidebarSelection = .home
            let isHome = await AppKitTestSupport.settle(until: { self.table.selectedRow == 2 })
            XCTAssertTrue(isHome, "row \(table.selectedRow) is selected, not Home")
            try typeInTheField()
            try await click(row: 4)
            XCTAssertEqual(table.selectedRow, 2, "the press alone selected the row")
            if keyInBetween {
                // Through the app's queue, where the sidebar sees it.
                for event in try keyEvents(NSRightArrowFunctionKey, keyCode: 124) {
                    NSApp.postEvent(event, atStart: false)
                }
                handOutEvents()
            }
            select(row: 4)
            await AppKitTestSupport.settle()
            XCTAssertEqual(window.firstResponder === table, !keyInBetween, "key in between: \(keyInBetween)")
        }
    }

    /// A click on another row while Search is open: the keyboard leaves its field for the list.
    func testAClickThatLeavesSearchBringsTheKeyboardToTheSidebar() async throws {
        browser.sidebarSelection = .search
        let isSelected = await AppKitTestSupport.settle(until: { self.table.selectedRow == 1 })
        XCTAssertTrue(isSelected, "row \(table.selectedRow) is selected, not Search")
        try typeInTheField()
        try await click(row: 6)
        try await expect(.playlist("p2"))
        XCTAssertTrue(window.firstResponder === table, "the click left the keyboard elsewhere")
    }

    /// Search's page has the keyboard in its field: clicking its row again leaves it there.
    func testAClickOnSearchWhileItIsOpenLeavesTheKeyboardInItsField() async throws {
        browser.sidebarSelection = .search
        let isSelected = await AppKitTestSupport.settle(until: { self.table.selectedRow == 1 })
        XCTAssertTrue(isSelected, "row \(table.selectedRow) is selected, not Search")
        try typeInTheField()
        try await click(row: 1)
        XCTAssertTrue(window.firstResponder is NSText, "the click took the keyboard out of the field")
    }

    /// A section's header is a row of the list too, but none the arrow keys could go on from.
    func testAClickOnASectionHeaderLeavesTheKeyboardWhereItIs() async throws {
        try typeInTheField()
        try await click(row: 0)
        XCTAssertTrue(window.firstResponder is NSText, "the click took the keyboard out of the field")
        XCTAssertEqual(browser.sidebarSelection, .home)
    }

    private func typeInTheField() throws {
        var views: [NSView] = window.contentView.map { [$0] } ?? []
        while let view = views.popLast() {
            if let field = view as? NSTextField, field.isEditable {
                XCTAssertTrue(window.makeFirstResponder(field))
                XCTAssertTrue(window.firstResponder is NSText, "the field has no caret")
                return
            }
            views.append(contentsOf: view.subviews)
        }
        XCTFail("no text field next to the sidebar")
    }

    private func expect(_ selection: SidebarSelection, line: UInt = #line) async throws {
        let followed = await AppKitTestSupport.settle(
            until: { self.browser.sidebarSelection == selection }, timeout: 20)
        XCTAssertTrue(followed, "\(String(describing: browser.sidebarSelection)) is selected", line: line)
    }

    /// A click as a hand makes it: the app has handled the press before the button comes up. The
    /// list selects the row only then, so anything that looks at the selection earlier finds the
    /// old one.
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
        // The list may hold the press back until the button comes up, or not follow it (a header).
        if !isUp {
            NSApp.postEvent(up, atStart: false)
            handOutEvents()
        }
        await AppKitTestSupport.settle()
    }

    private func handOutEvents() {
        while let next = NSApp.nextEvent(matching: .any, until: Date(), inMode: .default, dequeue: true) {
            NSApp.sendEvent(next)
        }
    }

    /// The list selects `row` itself: a posted click selects only the rows that can be dragged.
    private func select(row: Int) {
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    }

    private func press(_ key: Int, keyCode: UInt16) throws {
        for event in try keyEvents(key, keyCode: keyCode) { window.sendEvent(event) }
    }

    private func keyEvents(_ key: Int, keyCode: UInt16) throws -> [NSEvent] {
        let characters = String(try XCTUnwrap(UnicodeScalar(key)))
        return try [NSEvent.EventType.keyDown, .keyUp].map { type in
            try XCTUnwrap(
                NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [.function, .numericPad],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: characters, charactersIgnoringModifiers: characters,
                    isARepeat: false, keyCode: keyCode))
        }
    }
}
