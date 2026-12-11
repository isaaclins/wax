import XCTest

@testable import Spotiglass

final class PlaylistBrowserLibraryActionsTests: XCTestCase {
    func testLibraryRowsMapTokensAndHideLikedSongs() {
        let playlist = PlaylistBrowsingTestFixtures.playlist(id: "p1", name: "One")
        let pinned = PinnedItem.playlist(playlist)
        let order = [
            LibrarySidebarOrder.homeToken,
            LibrarySidebarOrder.pinnedToken(for: pinned.id),
        ]
        let rows = PlaylistBrowserLibraryActions.libraryRows(
            order: order,
            pinnedItems: [pinned, PinnedItem.likedSongs(ownerDisplay: "You", artworkURL: nil)]
        )
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0], .home)
        if case .pinned(let item) = rows[1] {
            XCTAssertEqual(item.id, pinned.id)
        } else {
            XCTFail("expected pinned row")
        }
    }

    func testLibraryRowsDropStaleTokens() {
        let playlist = PlaylistBrowsingTestFixtures.playlist(id: "p1", name: "One")
        let pinned = PinnedItem.playlist(playlist)
        let order = [
            "pinned:removed",
            LibrarySidebarOrder.pinnedToken(for: pinned.id),
            LibrarySidebarOrder.homeToken,
        ]
        let rows = PlaylistBrowserLibraryActions.libraryRows(order: order, pinnedItems: [pinned])
        XCTAssertEqual(rows.count, 2)
    }

    func testMovedLibraryRowOrderMovesRowDown() {
        let pinA = PinnedItem.playlist(PlaylistBrowsingTestFixtures.playlist(id: "p1", name: "One"))
        let pinB = PinnedItem.playlist(PlaylistBrowsingTestFixtures.playlist(id: "p2", name: "Two"))
        let rows: [LibrarySidebarRow] = [.pinned(pinA), .pinned(pinB), .home]

        // List.onMove semantics: moving index 0 to offset 2 places A between B and Home.
        let moved = PlaylistBrowserLibraryActions.movedLibraryRowOrder(
            rows: rows,
            fromOffsets: IndexSet(integer: 0),
            toOffset: 2
        )
        XCTAssertEqual(
            moved,
            [
                LibrarySidebarOrder.pinnedToken(for: pinB.id),
                LibrarySidebarOrder.pinnedToken(for: pinA.id),
                LibrarySidebarOrder.homeToken,
            ]
        )
    }

    func testMovedLibraryRowOrderMovesRowUp() {
        let pinA = PinnedItem.playlist(PlaylistBrowsingTestFixtures.playlist(id: "p1", name: "One"))
        let pinB = PinnedItem.playlist(PlaylistBrowsingTestFixtures.playlist(id: "p2", name: "Two"))
        let rows: [LibrarySidebarRow] = [.home, .pinned(pinA), .pinned(pinB)]

        let moved = PlaylistBrowserLibraryActions.movedLibraryRowOrder(
            rows: rows,
            fromOffsets: IndexSet(integer: 2),
            toOffset: 0
        )
        XCTAssertEqual(
            moved,
            [
                LibrarySidebarOrder.pinnedToken(for: pinB.id),
                LibrarySidebarOrder.homeToken,
                LibrarySidebarOrder.pinnedToken(for: pinA.id),
            ]
        )
    }

    /// #1147: an album dropped in the gap just below Home (the list's slot 2 of [pin, Home]) is
    /// pinned there, under Home, and shows there once the rows are rebuilt from the new order.
    func testDropInTheGapBelowHomePinsTheItemInThatSlot() {
        let pinA = PinnedItem.playlist(PlaylistBrowsingTestFixtures.playlist(id: "p1", name: "One"))
        let album = PinnedItem.playlist(PlaylistBrowsingTestFixtures.playlist(id: "p2", name: "Two"))
        let rowsBefore = PlaylistBrowserLibraryActions.libraryRows(
            order: [LibrarySidebarOrder.pinnedToken(for: pinA.id), LibrarySidebarOrder.homeToken],
            pinnedItems: [pinA]
        )

        let order = PlaylistBrowserLibraryActions.libraryRowOrder(
            inserting: [album.id], at: 2, into: rowsBefore)

        let rows = PlaylistBrowserLibraryActions.libraryRows(order: order, pinnedItems: [pinA, album])
        XCTAssertEqual(rows, [.pinned(pinA), .home, .pinned(album)])
    }

    /// #1147: the gap between two rows puts the pin between them, and the gap above the first
    /// row (under Search) puts it first.
    func testDropInAGapBetweenRowsPinsTheItemBetweenThem() {
        let pinA = PinnedItem.playlist(PlaylistBrowsingTestFixtures.playlist(id: "p1", name: "One"))
        let pinB = PinnedItem.playlist(PlaylistBrowsingTestFixtures.playlist(id: "p2", name: "Two"))
        let dropped = PinnedItem.playlist(PlaylistBrowsingTestFixtures.playlist(id: "p3", name: "Three"))
        let rows: [LibrarySidebarRow] = [.pinned(pinA), .pinned(pinB), .home]

        XCTAssertEqual(
            PlaylistBrowserLibraryActions.libraryRowOrder(inserting: [dropped.id], at: 1, into: rows),
            [pinA, dropped, pinB].map { LibrarySidebarOrder.pinnedToken(for: $0.id) } + [LibrarySidebarOrder.homeToken]
        )
        XCTAssertEqual(
            PlaylistBrowserLibraryActions.libraryRowOrder(inserting: [dropped.id], at: 0, into: rows).first,
            LibrarySidebarOrder.pinnedToken(for: dropped.id)
        )
        // A slot past the end (the list's index after a row it no longer shows) lands last.
        XCTAssertEqual(
            PlaylistBrowserLibraryActions.libraryRowOrder(inserting: [dropped.id], at: 9, into: rows).last,
            LibrarySidebarOrder.pinnedToken(for: dropped.id)
        )
    }

    /// #1147: a gap drop pins into the store where the slot is, before the first pin under it,
    /// so the store's order already matches the rows and isn't rewritten inside the drop.
    func testGapDropPinsIntoTheStoreBeforeThePinUnderTheSlot() {
        let pinA = PinnedItem.playlist(PlaylistBrowsingTestFixtures.playlist(id: "p1", name: "One"))
        let pinB = PinnedItem.playlist(PlaylistBrowsingTestFixtures.playlist(id: "p2", name: "Two"))
        let rows: [LibrarySidebarRow] = [.home, .pinned(pinB), .pinned(pinA)]
        let storeIDs = [pinA.id, pinB.id]

        // Under Home, above Two: before Two in the store, whatever its own order.
        XCTAssertEqual(
            PlaylistBrowserLibraryActions.pinnedStoreIndex(forLibraryRow: 1, in: rows, pinnedIDs: storeIDs), 1)
        // Above Home: Home isn't a pin, so the first pin under it decides.
        XCTAssertEqual(
            PlaylistBrowserLibraryActions.pinnedStoreIndex(forLibraryRow: 0, in: rows, pinnedIDs: storeIDs), 1)
        XCTAssertEqual(
            PlaylistBrowserLibraryActions.pinnedStoreIndex(forLibraryRow: 2, in: rows, pinnedIDs: storeIDs), 0)
        // Under the last row, or a slot past the end: after every pin.
        XCTAssertEqual(
            PlaylistBrowserLibraryActions.pinnedStoreIndex(forLibraryRow: 3, in: rows, pinnedIDs: storeIDs), 2)
        XCTAssertEqual(
            PlaylistBrowserLibraryActions.pinnedStoreIndex(forLibraryRow: 9, in: rows, pinnedIDs: storeIDs), 2)
    }

    func testLibraryRowOrderAfterSyncKeepsNewPinsAboveTrailingHome() {
        let synced = PlaylistBrowserLibraryActions.libraryRowOrderAfterSync(
            existing: ["pinned:a", LibrarySidebarOrder.homeToken],
            visiblePinnedItemIDs: ["a", "b"]
        )
        XCTAssertEqual(synced, ["pinned:a", "pinned:b", LibrarySidebarOrder.homeToken])
    }

    func testLibraryRowOrderStoreRoundTrip() throws {
        let suiteName = "LibraryRowOrderStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertNil(LibraryRowOrderStore.load(userID: "user-a", defaults: defaults))

        let order = ["pinned:a", LibrarySidebarOrder.homeToken, "pinned:b"]
        LibraryRowOrderStore.save(order, userID: "user-a", defaults: defaults)
        XCTAssertEqual(LibraryRowOrderStore.load(userID: "user-a", defaults: defaults), order)
        XCTAssertNil(LibraryRowOrderStore.load(userID: "user-b", defaults: defaults))
    }

    func testLibraryRowOrderStoreOverwritesPreviousOrder() throws {
        let suiteName = "LibraryRowOrderStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        LibraryRowOrderStore.save(["pinned:a", LibrarySidebarOrder.homeToken], userID: "user-a", defaults: defaults)
        LibraryRowOrderStore.save([LibrarySidebarOrder.homeToken, "pinned:a"], userID: "user-a", defaults: defaults)
        XCTAssertEqual(
            LibraryRowOrderStore.load(userID: "user-a", defaults: defaults),
            [LibrarySidebarOrder.homeToken, "pinned:a"]
        )
    }

    func testPlaylistSummaryFromRow() {
        let row = PlaylistRowViewModel(PlaylistBrowsingTestFixtures.playlist(id: "x", name: "Title"))
        let summary = PlaylistBrowserLibraryActions.playlistSummaryFromRow(row)
        XCTAssertEqual(summary.id, "x")
        XCTAssertEqual(summary.name, "Title")
    }
}
