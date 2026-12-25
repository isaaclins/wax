import AppKit
import SwiftUI
import XCTest

@testable import Spotiglass

/// The sidebar's right-click menu (#675). Each row had one of its own, and macOS built the pressed
/// row's whole menu on every plain click too, before the click could show. Now the list has one for
/// all its rows, built when it opens.
@MainActor
final class SidebarRowMenuTests: XCTestCase {
    private var browser: PlaylistBrowserViewModel!
    private var store: PinnedItemsStore!
    private var window: NSWindow!
    private var table: NSTableView!

    private let editTitle = SpotiglassL10n.string("browser.editPlaylistName")
    private let deleteTitle = SpotiglassL10n.string("browser.deletePlaylist")
    private let pinTitle = SpotiglassL10n.string("browser.pin")
    private let unpinTitle = SpotiglassL10n.string("browser.unpin.short")
    private let copyTitle = SpotiglassL10n.string("share.copyLink")

    private static func playlist(_ id: String, owner: String) -> MusicPlaylistSummary {
        MusicPlaylistSummary(
            id: id, name: "Name of \(id)", ownerID: owner, ownerName: owner, imageURL: nil, trackCount: 1,
            snapshotID: "s-\(id)")
    }

    private static let playlists = [
        playlist("p1", owner: "me"), playlist("p2", owner: "them"), playlist("p3", owner: "me"),
    ]

    override func setUp() async throws {
        let browser = PlaylistBrowserViewModel(api: LibraryEditsMockAPI(edits: .all), cache: MockBrowsingCache())
        browser.currentUserID = "me"
        browser.playlistsByID = Dictionary(uniqueKeysWithValues: Self.playlists.map { ($0.id, $0) })
        browser.playlistState = .loaded(Self.playlists.map { PlaylistRowViewModel($0) })
        browser.sidebarSelection = .home
        store = PinnedItemsStore(cache: InMemoryPinnedItemsCache())
        store.bind(userID: "me")
        store.pin(.playlist(Self.playlists[2]))
        let pinID = PinnedItem.playlist(Self.playlists[2]).id
        let sidebar = PlaylistBrowserSidebar(
            viewModel: browser,
            sidebar: browser.navigation.sidebar,
            playbackViewModel: PlaybackSessionViewModel(
                provider: SpotifyPlaybackProvider(
                    playbackAPI: MockPlaybackAPI(), webCommander: MockWebPlaybackCommander())),
            libraryRowOrder: [pinID, LibrarySidebarOrder.homeToken],
            likedSongsStubRow: PlaylistRowViewModel(
                likedSongsOwnerDisplay: "You", totalTrackCount: nil, artworkURL: nil),
            playlistSummaryFromRow: { row in Self.playlists.first { $0.id == row.id }! },
            onLibraryAppear: {},
            onSidebarListSelectionChange: { _, _ in },
            moveLibraryRows: { _, _ in },
            pinDroppedTransfers: { _ in false },
            pinDroppedTransfersAtLibraryRow: { _, _ in false }
        )
        .pinnedItemsStore(store)
        window = try XCTUnwrap(ViewTestHost.host(sidebar, size: CGSize(width: 320, height: 600)).view.window)
        window.setContentSize(NSSize(width: 320, height: 600))
        // Key, or the rename field loses the keyboard at once, which ends the rename.
        window.makeKeyAndOrderFront(nil)
        table = try XCTUnwrap(AppKitTestSupport.tables(in: window.contentView).first)
        self.browser = browser
        // Library's header, Search, the pin and Home; Playlists' header, Liked Songs and three playlists.
        let showsRows = await AppKitTestSupport.settle(until: { self.table.numberOfRows == 9 })
        XCTAssertTrue(showsRows, "the sidebar shows \(table.numberOfRows) rows")
    }

    override func tearDown() async throws {
        browser = nil
        store = nil
        window = nil
        table = nil
        ViewTestHost.tearDownAll()
    }

    /// What macOS asks each row for on a plain click: a menu on the row is built then and there.
    func testNoRowHasAMenuOfItsOwnThatAPlainClickWouldBuild() throws {
        for row in 0..<table.numberOfRows {
            var views: [NSView] = [try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true))]
            while let view = views.popLast() {
                XCTAssertNil(view.menu, "row \(row) built its menu: \(type(of: view))")
                views.append(contentsOf: view.subviews)
            }
        }
    }

    func testARightClickOpensTheMenuOfItsRow() throws {
        XCTAssertEqual(try titles(row: 1), [], "Search has no menu")
        XCTAssertEqual(try titles(row: 2), [copyTitle, unpinTitle], "the pin")
        XCTAssertEqual(try titles(row: 3), [], "Home has no menu")
        XCTAssertEqual(try titles(row: 5), [], "Liked Songs has no menu")
        XCTAssertEqual(try titles(row: 6), [editTitle, deleteTitle, copyTitle, pinTitle], "a playlist of mine")
        XCTAssertEqual(try titles(row: 7), [copyTitle, pinTitle], "someone else's playlist")
        XCTAssertEqual(try titles(row: 8), [editTitle, deleteTitle, copyTitle, unpinTitle], "a pinned playlist")
        // Read as it opens, not as it was when the row was drawn.
        store.pin(.playlist(Self.playlists[1]))
        let isListed = AppKitTestSupport.pumpRunLoop(until: { self.table.numberOfRows == 10 })
        XCTAssertTrue(isListed, "the new pin isn't in the Library")
        XCTAssertEqual(try titles(row: 8), [copyTitle, unpinTitle], "pinned since")
    }

    /// Edit playlist name edits in the row. The rename stays while the sidebar draws again, and
    /// ends when another row is selected.
    func testEditPlaylistNameEditsInItsRowUntilAnotherRowIsSelected() async throws {
        let menu = try XCTUnwrap(menu(row: 6))
        let index = try XCTUnwrap(menu.items.firstIndex { $0.title == editTitle })
        menu.performActionForItem(at: index)
        let edits = await AppKitTestSupport.settle(until: { self.renameField() != nil })
        XCTAssertTrue(edits, "no field to rename in")
        XCTAssertEqual(renameField()?.stringValue, Self.playlists[0].name)

        browser.objectWillChange.send()
        await AppKitTestSupport.settle()
        XCTAssertNotNil(renameField(), "the sidebar drew again and the rename was gone")

        browser.sidebarSelection = .playlist("p2")
        let ended = await AppKitTestSupport.settle(until: { self.renameField() == nil })
        XCTAssertTrue(ended, "still renaming after another row was selected")
    }

    /// VoiceOver's Show Menu, which a row's own menu used to answer.
    func testVoiceOversShowMenuOpensTheMenuOfItsRow() async throws {
        let application = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        guard AppKitTestSupport.axAttribute(application, kAXWindowsAttribute) != nil else {
            throw XCTSkip("The test host has no accessibility tree in this environment.")
        }
        window.title = "AXTestSidebarMenu"
        // VoiceOver finds the rows before the list has drawn them, and only a drawn row has a menu.
        await AppKitTestSupport.settle()
        var opened: [String] = []
        let popUpMenu = TrackListTableFocus.popUpMenu
        TrackListTableFocus.popUpMenu = { menu, _, _ in opened = menu.items.map(\.title).filter { !$0.isEmpty } }
        defer { TrackListTableFocus.popUpMenu = popUpMenu }

        let expected = [
            ("Name of p1", [editTitle, deleteTitle, copyTitle, pinTitle]),
            ("Name of p2", [copyTitle, pinTitle]),
            // The pin comes before the playlist's own row.
            ("Name of p3", [copyTitle, unpinTitle]),
        ]
        for (name, titles) in expected {
            var row: AXUIElement?
            let found = await AppKitTestSupport.settle(until: {
                row = Self.rowOfferingShowMenu(named: name, inWindowTitled: window.title)
                return row != nil
            })
            XCTAssertTrue(found, "the row of \(name) offers no show-menu action")
            guard let row else { continue }
            opened = []
            XCTAssertEqual(AXUIElementPerformAction(row, kAXShowMenuAction as CFString), .success)
            _ = await AppKitTestSupport.settle(until: { !opened.isEmpty })
            XCTAssertEqual(opened, titles, "show-menu on the row of \(name)")
        }
    }

    private static func rowOfferingShowMenu(named name: String, inWindowTitled title: String) -> AXUIElement? {
        func find(_ element: AXUIElement) -> AXUIElement? {
            var actions: CFArray?
            let texts = [kAXDescriptionAttribute, kAXValueAttribute]
                .compactMap { AppKitTestSupport.axAttribute(element, $0) as? String }
            if texts.contains(where: { $0.contains(name) }),
                AXUIElementCopyActionNames(element, &actions) == .success,
                (actions as? [String] ?? []).contains(kAXShowMenuAction)
            {
                return element
            }
            let children = AppKitTestSupport.axAttribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
            return children.lazy.compactMap(find).first
        }
        let application = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        let windows = AppKitTestSupport.axAttribute(application, kAXWindowsAttribute) as? [AXUIElement] ?? []
        return windows.first { AppKitTestSupport.axAttribute($0, kAXTitleAttribute) as? String == title }.flatMap(find)
    }

    /// An album of the Albums section has an album card's menu, a row that is gone none.
    func testTargetsOfRowsAndWhatTheirEntriesDo() throws {
        let album = MusicAlbum(
            id: "a1", name: "Dive", artists: ["Tycho"], artistRefs: [MusicArtistRef(id: "tycho", name: "Tycho")],
            imageURL: nil, uri: "spotify:album:a1")
        browser.savedAlbums = [album]
        let item = PinnedItem.album(album)
        let row = rowMenu(.pinnedItem(item.id))
        let target = try XCTUnwrap(row.target)
        XCTAssertEqual(target, .album(item, artists: album.artistRefs))
        XCTAssertEqual(row.menu(for: target).entries, [.copyLink, .pin])
        row.perform(.pin, on: target, menu: row.menu(for: target))
        XCTAssertTrue(store.isPinned(id: item.id))
        row.perform(.unpin, on: target, menu: row.menu(for: target))
        XCTAssertFalse(store.isPinned(id: item.id))
        XCTAssertNil(rowMenu(.playlist("gone")).target)
        XCTAssertNil(rowMenu(.pinnedItem("gone")).target)

        let playlist = rowMenu(.playlist("p1"))
        let own = try XCTUnwrap(playlist.target)
        playlist.perform(.deletePlaylist, on: own, menu: playlist.menu(for: own))
        XCTAssertEqual(browser.playlistPendingDeletion?.id, "p1", "Delete playlist… asks first")
    }

    private func rowMenu(_ row: SidebarSelection) -> SidebarRowMenu {
        SidebarRowMenu(
            row: row, viewModel: browser, pinnedStore: store, playbackActions: nil,
            playlistSummaryFromRow: { row in Self.playlists.first { $0.id == row.id }! },
            rename: SidebarPlaylistRename())
    }

    private func titles(row: Int) throws -> [String] {
        try menu(row: row)?.items.filter { !$0.isSeparatorItem }.map(\.title) ?? []
    }

    private func menu(row: Int) throws -> NSMenu? {
        let rect = table.rect(ofRow: row)
        let event = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let menu = table.menu(for: event)
        menu?.update()
        return menu
    }

    private func renameField() -> NSTextField? {
        var views: [NSView] = window.contentView.map { [$0] } ?? []
        while let view = views.popLast() {
            if let field = view as? NSTextField, field.isEditable { return field }
            views.append(contentsOf: view.subviews)
        }
        return nil
    }
}
