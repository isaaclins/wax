import SwiftUI
import ViewInspector
import XCTest

@testable import Spotiglass

/// Home's tiles and Recently played covers had no menu, and the artist names under a cover
/// were plain text (#478). These replay that: a Home tile and a cover offer the same entries
/// the sidebar row and the artist page's album cards do, reachable without a mouse, and the
/// names under a cover open their artists.
@MainActor
final class CollectionContextMenuTests: XCTestCase {
    override func tearDown() {
        ViewTestHost.tearDownAll()
        super.tearDown()
    }

    // MARK: - Fixtures

    private let pinTitle = SpotiglassL10n.string("browser.pin")
    private let unpinTitle = SpotiglassL10n.string("browser.unpin")
    private let editTitle = SpotiglassL10n.string("browser.editPlaylistName")
    private let deleteTitle = SpotiglassL10n.string("browser.deletePlaylist")

    private let ownPlaylist = MusicPlaylistSummary(
        id: "mine",
        name: "Road Trip",
        ownerID: "me",
        ownerName: "Me",
        imageURL: nil,
        trackCount: 12,
        snapshotID: "s1"
    )

    private func makeBrowserViewModel(api: MusicBrowsingProvider? = nil) -> PlaylistBrowserViewModel {
        let api = api ?? MockBrowsingAPI(playlistResults: [.success([ownPlaylist])], trackResults: [:])
        let viewModel = PlaylistBrowserViewModel(api: api, cache: MockBrowsingCache())
        viewModel.currentUserID = "me"
        viewModel.playlistsByID = [ownPlaylist.id: ownPlaylist]
        viewModel.playlistState = .loaded([PlaylistRowViewModel(ownPlaylist)])
        return viewModel
    }

    /// "Oh yeah?" by Steve Lacy, as Spotify's recently played returns it.
    private func recentlyPlayedTrack(
        artists: [MusicArtistRef] = [MusicArtistRef(id: "steve", name: "Steve Lacy")],
        names: [String]? = nil,
        uri: String = "spotify:track:t1"
    ) -> MusicTrack {
        MusicTrack(
            id: "t1",
            name: "Oh yeah?",
            artists: names ?? artists.map(\.name),
            artistRefs: artists,
            albumArtworkURL: nil,
            albumName: "Oh yeah?",
            albumID: "album-oh-yeah",
            durationMilliseconds: 180_000,
            isExplicit: false,
            isPlayable: true,
            linkedFromID: nil,
            uri: uri
        )
    }

    private func buttonTitles(in menu: some View) throws -> [String] {
        try menu.inspect().findAll(ViewType.Button.self).map { try $0.labelView().text().string() }
    }

    // MARK: - Menu entries

    func testHomePlaylistTileOffersTheSidebarRowsEntriesInItsOrder() throws {
        let viewModel = makeBrowserViewModel()
        let card = try XCTUnwrap(viewModel.homeQuickAccessCards.first { $0.id == ownPlaylist.id })
        let target = try XCTUnwrap(card.menuTarget)

        let homeMenu = CollectionMenu.menu(
            for: target,
            isPinned: false,
            canRename: viewModel.canRenamePlaylist(ownPlaylist),
            canDelete: viewModel.canDeletePlaylist(ownPlaylist)
        )
        // The sidebar row's menu before #478, written out: Edit playlist name, a divider,
        // Pin to Sidebar (Spotify can't delete playlists).
        XCTAssertEqual(homeMenu.sections, [[.editPlaylistName], [.pin]])

        let items = CollectionMenuItems(menu: homeMenu, placement: .content) { _ in }
        XCTAssertEqual(try buttonTitles(in: items), [editTitle, pinTitle])
    }

    func testDeleteFollowsRenameWhenTheServiceCanDeletePlaylists() throws {
        let menu = CollectionMenu.menu(for: .playlist(ownPlaylist), isPinned: true, canRename: true, canDelete: true)
        XCTAssertEqual(menu.sections, [[.editPlaylistName, .deletePlaylist], [.unpin]])
        let items = CollectionMenuItems(menu: menu, placement: .content) { _ in }
        XCTAssertEqual(try buttonTitles(in: items), [editTitle, deleteTitle, unpinTitle])

        let sidebar = CollectionMenuItems(menu: menu, placement: .sidebar) { _ in }
        XCTAssertEqual(try buttonTitles(in: sidebar).last, SpotiglassL10n.string("browser.unpin.short"))
    }

    func testSomeoneElsesPlaylistOnlyPins() {
        let theirs = PlaylistBrowsingTestFixtures.playlist(id: "theirs", name: "Theirs")
        let viewModel = makeBrowserViewModel()
        XCTAssertFalse(viewModel.canRenamePlaylist(theirs))
        XCTAssertEqual(
            CollectionMenu.menu(for: .playlist(theirs), isPinned: false, canRename: false, canDelete: true).entries,
            [.pin]
        )
    }

    /// A playlist made in another app shows up in Search before the library has loaded it, and
    /// renaming goes through the library's copy: Edit playlist name did nothing there.
    func testOwnPlaylistTheLibraryHasntLoadedOffersNoRename() {
        let viewModel = makeBrowserViewModel()
        let madeElsewhere = MusicPlaylistSummary(
            id: "new", name: "Made in Music", ownerID: "me", ownerName: "Me",
            imageURL: nil, trackCount: 0, snapshotID: "s"
        )
        XCTAssertFalse(viewModel.canRenamePlaylist(madeElsewhere))
        XCTAssertTrue(viewModel.canRenamePlaylist(ownPlaylist))
    }

    func testLikedSongsTileHasNoMenuLikeItsSidebarRow() {
        let viewModel = makeBrowserViewModel()
        let liked = viewModel.homeQuickAccessCards.first
        XCTAssertEqual(liked?.destination, .likedSongs)
        XCTAssertNil(liked?.menuTarget)
    }

    func testRecentlyPlayedCoverPinsTheSameAlbumTheAlbumPageDoes() throws {
        let card = try XCTUnwrap(HomeMediaCard(recentlyPlayed: recentlyPlayedTrack()))
        let pinned = try XCTUnwrap(card.menuTarget).pinnedItem
        XCTAssertEqual(pinned.id, PinnedItem.id(forKind: .album, spotifyID: "album-oh-yeah"))
        XCTAssertEqual(pinned.kind, .album)
        XCTAssertEqual(pinned.spotifyURI, "spotify:album:album-oh-yeah")
        XCTAssertEqual(
            CollectionMenu.menu(for: .pinnable(pinned), isPinned: false, canRename: true, canDelete: true).entries,
            [.pin],
            "an album's menu is the artist page's album menu: Pin only"
        )
    }

    func testAppleMusicCoverPinsAnAppleMusicAlbum() throws {
        let track = recentlyPlayedTrack(uri: "applemusic:song:1")
        let card = try XCTUnwrap(HomeMediaCard(recentlyPlayed: track))
        XCTAssertEqual(card.menuTarget?.pinnedItem.spotifyURI, "applemusic:album:album-oh-yeah")
    }

    // MARK: - Hosted views (keyboard and VoiceOver reach the same entries)

    func testHomeTilePinsItsPlaylistFromItsActions() throws {
        let viewModel = makeBrowserViewModel()
        let store = PinnedItemsStore(cache: InMemoryPinnedItemsCache())
        let card = try XCTUnwrap(viewModel.homeQuickAccessCards.first { $0.id == ownPlaylist.id })
        let tile = HomeQuickAccessTile(card: card, browserViewModel: viewModel) {}
            .pinnedItemsStore(store)
        // On screen: the menu acts on the pins it reads through the environment (#852), which an
        // offline inspection of the view doesn't carry.
        let window = try XCTUnwrap(ViewTestHost.host(tile).view.window)
        window.makeKeyAndOrderFront(nil)

        XCTAssertTrue(try AppKitTestSupport.performAccessibilityAction(titled: pinTitle, in: window), "no Pin action")

        XCTAssertTrue(store.isPinned(spotifyID: ownPlaylist.id, kind: .playlist))
    }

    func testAppleMusicHomeTileDeletesAndRenamesLikeTheSidebar() async throws {
        let viewModel = makeBrowserViewModel(api: LibraryEditsMockAPI(edits: .all))
        let store = PinnedItemsStore(cache: InMemoryPinnedItemsCache())
        let card = try XCTUnwrap(viewModel.homeQuickAccessCards.first { $0.id == ownPlaylist.id })
        let tile = HomeQuickAccessTile(card: card, browserViewModel: viewModel) {}
            .pinnedItemsStore(store)
        ViewTestHost.host(tile)

        try tile.inspect().find(button: deleteTitle).tap()
        XCTAssertEqual(viewModel.playlistPendingDeletion, ownPlaylist, "asks first, like the sidebar")

        try tile.inspect().find(button: editTitle).tap()
        await waitUntil("the rename asked for", changes: viewModel.$playlistNameEditRequestID) {
            viewModel.playlistNameEditRequestID != nil
        }
        XCTAssertEqual(viewModel.playlistNameEditRequestID, ownPlaylist.id)
    }

    func testRecentlyPlayedCoverPinsAndUnpinsItsAlbum() throws {
        let viewModel = makeBrowserViewModel()
        let store = PinnedItemsStore(cache: InMemoryPinnedItemsCache())
        let card = try XCTUnwrap(HomeMediaCard(recentlyPlayed: recentlyPlayedTrack()))
        let view = HomeMediaCardView(card: card, browserViewModel: viewModel, openArtist: { _ in }) {}
            .pinnedItemsStore(store)
        // On screen: the menu reads and acts on the pins through the environment (#852), which an
        // offline inspection of the view doesn't carry.
        let window = try XCTUnwrap(ViewTestHost.host(view).view.window)
        window.makeKeyAndOrderFront(nil)

        XCTAssertTrue(try AppKitTestSupport.performAccessibilityAction(titled: pinTitle, in: window), "no Pin action")
        XCTAssertTrue(store.isPinned(spotifyID: "album-oh-yeah", kind: .album))

        // The menu turns to Unpin once the album is pinned.
        XCTAssertTrue(
            try AppKitTestSupport.performAccessibilityAction(titled: unpinTitle, in: window), "no Unpin action")
        XCTAssertFalse(store.isPinned(spotifyID: "album-oh-yeah", kind: .album))
    }

    func testEachArtistUnderACoverOpensThatArtist() throws {
        let artists = [MusicArtistRef(id: "steve", name: "Steve Lacy"), MusicArtistRef(id: "fousheé", name: "Fousheé")]
        let card = try XCTUnwrap(HomeMediaCard(recentlyPlayed: recentlyPlayedTrack(artists: artists)))
        var opened: [MusicArtistRef] = []
        let view = HomeMediaCardView(
            card: card,
            browserViewModel: makeBrowserViewModel(),
            openArtist: { opened.append($0) }
        ) {}
        .pinnedItemsStore(PinnedItemsStore(cache: InMemoryPinnedItemsCache()))
        ViewTestHost.host(view)

        try view.inspect().find(button: "Steve Lacy").tap()
        try view.inspect().find(button: "Fousheé").tap()

        XCTAssertEqual(opened, artists)
    }

    func testCoverTitleOpensTheAlbum() throws {
        let card = try XCTUnwrap(HomeMediaCard(recentlyPlayed: recentlyPlayedTrack()))
        var openedAlbum = false
        let view = HomeMediaCardView(card: card, browserViewModel: makeBrowserViewModel(), openArtist: { _ in }) {
            openedAlbum = true
        }
        .pinnedItemsStore(PinnedItemsStore(cache: InMemoryPinnedItemsCache()))
        ViewTestHost.host(view)

        try view.inspect().find(text: "Oh yeah?").find(ViewType.Button.self, relation: .parent).tap()

        XCTAssertTrue(openedAlbum)
    }

    /// A line without links (a search playlist's owner) used to be part of the card's button.
    /// Moving the artist links out of it left that line dead; it opens the item again.
    func testALineWithoutLinksStillOpensTheCard() throws {
        let theirs = MusicPlaylistSummary(
            id: "theirs", name: "Today's Top Hits", ownerID: "spotify", ownerName: "Spotify",
            imageURL: nil, trackCount: 50, snapshotID: "s"
        )
        var opened = false
        let view = HomeMediaCardView(
            card: HomeMediaCard(playlist: theirs, subtitle: theirs.ownerName),
            browserViewModel: makeBrowserViewModel(),
            openArtist: { _ in XCTFail("an owner is not an artist") }
        ) {
            opened = true
        }
        .pinnedItemsStore(PinnedItemsStore(cache: InMemoryPinnedItemsCache()))
        ViewTestHost.host(view)

        try view.inspect().find(text: "Spotify").find(ViewType.Button.self, relation: .parent).tap()

        XCTAssertTrue(opened)
    }

    func testNamesWithoutIDsStayPlainText() throws {
        let card = HomeMediaCard(
            album: MusicAlbum(
                id: "a",
                name: "Album",
                artists: ["Unknown Artist"],
                imageURL: nil,
                uri: "spotify:album:a"
            ))
        let view = HomeCardArtistCredits(subtitle: card.subtitle, credits: card.artistCredits, openArtist: { _ in })
        XCTAssertNoThrow(try view.inspect().find(text: "Unknown Artist"))
        XCTAssertThrowsError(try view.inspect().find(button: "Unknown Artist"))
    }

    /// Spotify names every artist and gives IDs only for some (a local file's has none). The
    /// one without an ID used to drop out of the line under the cover.
    func testAnArtistWithoutAnIDStaysInTheLineAsPlainText() throws {
        var opened: [MusicArtistRef] = []
        let card = HomeMediaCard(
            recentlyPlayed: recentlyPlayedTrack(
                artists: [MusicArtistRef(id: "steve", name: "Steve Lacy")],
                names: ["Steve Lacy", "Local Friend"]
            ))
        let line = try XCTUnwrap(card).artistCredits
        XCTAssertEqual(line, [.link(MusicArtistRef(id: "steve", name: "Steve Lacy")), .name("Local Friend")])

        var openedCard = false
        let view = HomeCardArtistCredits(
            subtitle: try XCTUnwrap(card).subtitle,
            credits: line,
            openArtist: { opened.append($0) },
            openCard: { openedCard = true }
        )
        try view.inspect().find(button: "Steve Lacy").tap()
        XCTAssertEqual(opened.map(\.id), ["steve"])
        XCTAssertFalse(openedCard)
        // The name without an ID opens the card, like a line without any links does.
        try view.inspect().find(text: "Local Friend").find(ViewType.Button.self, relation: .parent).tap()
        XCTAssertTrue(openedCard)
        XCTAssertEqual(opened.map(\.id), ["steve"], "it opens no artist")
    }

    /// Apple Music names all of a song's artists in one string and lists them apart by ID.
    func testAppleMusicsJoinedArtistNameLinksEachArtist() {
        let line = HomeArtistCredit.credits(
            names: ["Steve Lacy & Faye Webster"],
            refs: [MusicArtistRef(id: "1", name: "Steve Lacy"), MusicArtistRef(id: "2", name: "Faye Webster")]
        )
        XCTAssertEqual(
            line,
            [
                .link(MusicArtistRef(id: "1", name: "Steve Lacy")),
                .link(MusicArtistRef(id: "2", name: "Faye Webster")),
            ])
    }

    // MARK: - Edit playlist name from Home

    func testEditPlaylistNameOpensThePlaylistAndAsksItsHeaderToEdit() async throws {
        let viewModel = makeBrowserViewModel(
            api: MockBrowsingAPI(
                playlistResults: [.success([ownPlaylist])],
                trackResults: [ownPlaylist.id: [.success([PlaylistBrowsingTestFixtures.track(id: "t1")])]]
            ))

        await viewModel.openPlaylistForNameEditing(ownPlaylist)

        XCTAssertEqual(viewModel.sidebarSelection, .playlist(ownPlaylist.id))
        guard case .playlist(let detail)? = viewModel.detailState.currentValue else {
            return XCTFail("The playlist's page should show, with the header that edits its name")
        }
        XCTAssertEqual(detail.playlist.id, ownPlaylist.id)
        XCTAssertEqual(viewModel.playlistNameEditRequestID, ownPlaylist.id)
        XCTAssertNil(viewModel.sidebarPlaylistNameEditRequestID, "The header edits, not the sidebar")
    }

    /// A new playlist is empty, and an empty playlist's page shows a message, not the header.
    /// Edit playlist name on its tile then did nothing; its sidebar row edits instead.
    func testEditPlaylistNameOnAnEmptyPlaylistEditsItsSidebarRow() async throws {
        let viewModel = makeBrowserViewModel(
            api: MockBrowsingAPI(
                playlistResults: [.success([ownPlaylist])],
                trackResults: [ownPlaylist.id: [.success([])]]
            ))

        await viewModel.openPlaylistForNameEditing(ownPlaylist)

        guard case .empty = viewModel.detailState else {
            return XCTFail("Expected the empty playlist's message, got \(viewModel.detailState)")
        }
        XCTAssertEqual(viewModel.sidebarPlaylistNameEditRequestID, ownPlaylist.id)

        let playbackViewModel = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: MockPlaybackAPI(), webCommander: MockWebPlaybackCommander()))
        let store = PinnedItemsStore(cache: InMemoryPinnedItemsCache())
        store.bind(userID: "me")
        let sidebar = PlaylistsSidebarSectionContent(
            playlistState: viewModel.playlistState,
            likedSongsStubRow: PlaylistRowViewModel(
                likedSongsOwnerDisplay: "You", totalTrackCount: nil, artworkURL: nil),
            viewModel: viewModel,
            sidebar: viewModel.navigation.sidebar,
            playbackViewModel: playbackViewModel,
            playlistSummaryFromRow: { _ in self.ownPlaylist }
        )
        .pinnedItemsStore(store)
        let host = ViewTestHost.host(sidebar, size: CGSize(width: 320, height: 400))

        // The row's name turns into the rename field, filled with the current name.
        var field: NSTextField?
        let fieldShown = AppKitTestSupport.pumpRunLoop(until: {
            field = textFields(in: host.view).first { $0.isEditable }
            return field != nil
        })
        XCTAssertTrue(fieldShown, "the rename field never showed")
        XCTAssertEqual(field?.stringValue, ownPlaylist.name)
        XCTAssertNil(viewModel.playlistNameEditRequestID, "The row took the request")
    }

    /// With the sidebar hidden, the row used to take the rename inside the hidden column and lose
    /// its field as the sidebar came back: nothing was editable. The row now waits for it to show.
    func testEmptyPlaylistsRenameWaitsForAHiddenSidebarToShow() async {
        let viewModel = makeBrowserViewModel(
            api: MockBrowsingAPI(
                playlistResults: [.success([ownPlaylist])],
                trackResults: [ownPlaylist.id: [.success([])]]
            ))
        viewModel.isSidebarShown = false

        await viewModel.openPlaylistForNameEditing(ownPlaylist)

        XCTAssertEqual(
            viewModel.pendingSidebarPlaylistNameEditID, ownPlaylist.id, "the window shows the sidebar for it")
        XCTAssertNil(viewModel.sidebarPlaylistNameEditRequestID, "the hidden row doesn't take it")
        viewModel.isSidebarShown = true
        XCTAssertEqual(viewModel.sidebarPlaylistNameEditRequestID, ownPlaylist.id)
    }

    func testEditPlaylistNameIsDroppedWhenThePlaylistDoesntOpen() async {
        let viewModel = makeBrowserViewModel(
            api: MockBrowsingAPI(
                playlistResults: [.success([ownPlaylist])],
                trackResults: [ownPlaylist.id: [.failure(URLError(.notConnectedToInternet))]]
            ))

        await viewModel.openPlaylistForNameEditing(ownPlaylist)

        // Otherwise opening the playlist later, once it loads, would start editing its name.
        XCTAssertNil(viewModel.playlistNameEditRequestID)
        XCTAssertNil(viewModel.sidebarPlaylistNameEditRequestID)
    }

    private func textFields(in view: NSView) -> [NSTextField] {
        ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap { textFields(in: $0) }
    }

    func testEditPlaylistNameIgnoresPlaylistsTheUserCantRename() async {
        let viewModel = makeBrowserViewModel()
        let theirs = PlaylistBrowsingTestFixtures.playlist(id: "theirs", name: "Theirs")

        await viewModel.openPlaylistForNameEditing(theirs)

        XCTAssertNil(viewModel.playlistNameEditRequestID)
        XCTAssertNotEqual(viewModel.sidebarSelection, .playlist(theirs.id))
    }

    // MARK: - Home as a whole (#1055)

    /// Right-clicking the second album of Recently played opened the menu of the second
    /// quick-access tile above it: "Edit playlist name" and "Delete playlist…" acted on a playlist.
    /// Home is laid out as it is in the app, a tile and a cover at the same position in their rows,
    /// and every tile and cover is right-clicked where it is on screen: each menu is its own.
    func testEveryHomeTileAndCoverOpensItsOwnMenuWhereItIs() async throws {
        let playlists = ["Night Drive", "Focus", "Road Trip", "Morning"].enumerated().map { index, name in
            MusicPlaylistSummary(
                id: "playlist-\(index)", name: name, ownerID: "me", ownerName: "Me", imageURL: nil,
                trackCount: 10, snapshotID: "s\(index)")
        }
        let albums = ["Awake", "Dive", "Epoch", "Weather"].enumerated().map { index, name in
            MusicTrack(
                id: "track-\(index)", name: "Song \(index)", artists: ["Tycho"],
                artistRefs: [MusicArtistRef(id: "tycho", name: "Tycho")], albumArtworkURL: nil,
                albumName: name, albumID: "album-\(index)", durationMilliseconds: 180_000, isExplicit: false,
                isPlayable: true, linkedFromID: nil, uri: "spotify:track:track-\(index)")
        }
        let viewModel = PlaylistBrowserViewModel(
            api: LibraryEditsMockAPI(edits: .all), cache: MockBrowsingCache())
        viewModel.currentUserID = "me"
        viewModel.playlistsByID = Dictionary(uniqueKeysWithValues: playlists.map { ($0.id, $0) })
        viewModel.playlistState = .loaded(playlists.map { PlaylistRowViewModel($0) })
        viewModel.homeRecentlyPlayed = .loaded(albums.compactMap { HomeMediaCard(recentlyPlayed: $0) })
        // A song in Your top tracks, in the same table: its right-click stays the table's.
        viewModel.homeTopTracks = .loaded([TrackRowViewModel(topTrack: albums[0], listPosition: 1)])
        let playback = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: MockPlaybackAPI(), webCommander: MockWebPlaybackCommander()))
        let store = PinnedItemsStore(cache: InMemoryPinnedItemsCache())
        store.bind(userID: "home-menus")
        let home = HomeView(
            viewModel: viewModel, playbackViewModel: playback,
            queueViewModel: QueueViewModel(provider: playback.provider, playbackSession: playback),
            hasPlaybackDevice: true
        )
        .pinnedItemsStore(store)
        let controller = ViewTestHost.host(home, size: CGSize(width: 1100, height: 800), takesClicks: true)
        let window = try XCTUnwrap(controller.view.window)
        window.setContentSize(NSSize(width: 1100, height: 800))
        window.makeKeyAndOrderFront(nil)
        await AppKitTestSupport.settle()

        /// The VoiceOver element with this label.
        func element(labelled label: String, prefixOnly: Bool = false) throws -> AXUIElement {
            var found: AXUIElement?
            func find(_ element: AXUIElement, depth: Int) -> AXUIElement? {
                guard depth < 80 else { return nil }
                let description = AppKitTestSupport.axAttribute(element, kAXDescriptionAttribute) as? String
                if prefixOnly ? description?.hasPrefix(label) == true : description == label {
                    return element
                }
                for child in AppKitTestSupport.axAttribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                    if let match = find(child, depth: depth + 1) { return match }
                }
                return nil
            }
            XCTAssertTrue(
                AppKitTestSupport.pumpRunLoop(until: {
                    found = (try? AppKitTestSupport.hostedWindowElement(window)).flatMap { find($0, depth: 0) }
                    return found != nil
                }), "\(label) never reached the accessibility tree")
            return try XCTUnwrap(found)
        }
        /// Where an element with this VoiceOver label sits, in the window's coordinates.
        func center(of label: String, prefixOnly: Bool = false) throws -> NSPoint {
            let element = try element(labelled: label, prefixOnly: prefixOnly)
            var position = CGPoint.zero
            var size = CGSize.zero
            let positionValue = try XCTUnwrap(AppKitTestSupport.axAttribute(element, kAXPositionAttribute))
            let sizeValue = try XCTUnwrap(AppKitTestSupport.axAttribute(element, kAXSizeAttribute))
            XCTAssertTrue(AXValueGetValue(positionValue as! AXValue, .cgPoint, &position))
            XCTAssertTrue(AXValueGetValue(sizeValue as! AXValue, .cgSize, &size))
            // Accessibility counts from the top of the main screen, the window from its bottom.
            let screenHeight = try XCTUnwrap(NSScreen.screens.first).frame.height
            let onScreen = NSPoint(x: position.x + size.width / 2, y: screenHeight - position.y - size.height / 2)
            return NSPoint(x: onScreen.x - window.frame.minX, y: onScreen.y - window.frame.minY)
        }
        /// The menu a right-click at `point` opens: the click goes through the app as a mouse's
        /// does, and the menu that would open is kept instead of shown.
        func menu(at point: NSPoint) throws -> NSMenu? {
            // Without a card there, the click would reach the table, which shows its own menu
            // and waits for it to close.
            guard CollectionMenuAnchorView.anchor(at: point, in: window) != nil else { return nil }
            var shown: NSMenu?
            let present = CollectionMenuAnchorView.present
            CollectionMenuAnchorView.present = { menu, _, _ in shown = menu }
            defer { CollectionMenuAnchorView.present = present }
            for type in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
                let event = try XCTUnwrap(
                    NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                        pressure: type == .rightMouseUp ? 0 : 1
                    ))
                NSApp.postEvent(event, atStart: false)
            }
            while let next = NSApp.nextEvent(matching: .any, until: Date(), inMode: .default, dequeue: true) {
                NSApp.sendEvent(next)
            }
            return shown
        }
        /// Chooses Pin to Sidebar in the menu at `point` and says what it pinned.
        func pinned(at point: NSPoint, label: String) async throws -> [String] {
            let menu = try XCTUnwrap(try menu(at: point), "no menu on \(label)")
            let index = menu.indexOfItem(withTitle: pinTitle)
            XCTAssertGreaterThanOrEqual(index, 0, "no Pin to Sidebar on \(label): \(menu.items.map(\.title))")
            guard index >= 0 else { return [] }
            menu.performActionForItem(at: index)
            await AppKitTestSupport.settle()
            let ids = store.items.map(\.id)
            for item in store.items { store.unpin(id: item.id) }
            await AppKitTestSupport.settle()
            return ids
        }

        func checkEveryCard(_ moment: String, albums: [MusicTrack]) async throws {
            for track in albums {
                let card = try XCTUnwrap(HomeMediaCard(recentlyPlayed: track))
                let label = "\(card.title), \(card.subtitle)"
                let point = try center(of: label)
                let titles = try XCTUnwrap(try menu(at: point), "no menu on \(label) \(moment)").items.map(\.title)
                XCTAssertFalse(titles.contains(editTitle), "the \(label) album offers \(titles) \(moment)")
                XCTAssertFalse(titles.contains(deleteTitle), "the \(label) album offers \(titles) \(moment)")
                let pinnedIDs = try await pinned(at: point, label: label)
                XCTAssertEqual(
                    pinnedIDs,
                    [PinnedItem.id(forKind: .album, spotifyID: try XCTUnwrap(track.albumID))],
                    "Pin to Sidebar on the \(label) album pinned something else \(moment)")
            }
            for playlist in playlists {
                let point = try center(of: playlist.name)
                let titles = try XCTUnwrap(try menu(at: point), "no menu on \(playlist.name) \(moment)").items.map(
                    \.title)
                XCTAssertTrue(titles.contains(editTitle), "the \(playlist.name) tile offers \(titles) \(moment)")
                let pinnedIDs = try await pinned(at: point, label: playlist.name)
                XCTAssertEqual(
                    pinnedIDs,
                    [PinnedItem.id(forKind: .playlist, spotifyID: playlist.id)],
                    "Pin to Sidebar on the \(playlist.name) tile pinned something else \(moment)")
            }
        }

        try await checkEveryCard("at first", albums: albums)

        // The song row in the same table keeps the table's song menu: no card claims its click.
        let songRow = try center(of: "1. \(albums[0].name)", prefixOnly: true)
        XCTAssertNil(CollectionMenuAnchorView.anchor(at: songRow, in: window), "a card claimed the song row's click")
        let table = try XCTUnwrap(
            sequence(first: window.contentView?.hitTest(songRow), next: { $0?.superview }).lazy
                .compactMap { $0 as? NSTableView }.first)
        let songEvent = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: songRow, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let songTitles = try XCTUnwrap(table.menu(for: songEvent), "the song row has no menu").items.map(\.title)
        XCTAssertFalse(songTitles.contains(editTitle), "the song row offers \(songTitles)")
        XCTAssertTrue(
            songTitles.contains(SpotiglassL10n.string("browser.track.play")), "the song row offers \(songTitles)")

        // A sheet in front (the Delete playlist… alert) keeps the cards behind it out of reach: a
        // right-click there used to open a card's menu under the open alert.
        let coverBehindSheet = try center(of: "Awake, Tycho")
        let sheet = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 120), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.beginSheet(sheet) { _ in }
        await AppKitTestSupport.settle()
        XCTAssertNil(
            CollectionMenuAnchorView.anchor(at: coverBehindSheet, in: window),
            "a right-click behind a sheet opened a card's menu")
        window.endSheet(sheet)
        await AppKitTestSupport.settle()
        XCTAssertNotNil(CollectionMenuAnchorView.anchor(at: coverBehindSheet, in: window))

        // VoiceOver's Show Menu (VO-Shift-M) opens the same menu: the card lost SwiftUI's menu,
        // which used to answer it.
        func showMenu(on label: String) throws -> NSMenu? {
            var shown: NSMenu?
            let presentAt = CollectionMenuAnchorView.presentAt
            CollectionMenuAnchorView.presentAt = { menu, _, _ in shown = menu }
            defer { CollectionMenuAnchorView.presentAt = presentAt }
            let card = try element(labelled: label)
            var names: CFArray?
            XCTAssertEqual(AXUIElementCopyActionNames(card, &names), .success)
            XCTAssertTrue(
                (names as? [String] ?? []).contains(kAXShowMenuAction), "\(label) has no Show Menu: \(names as Any)")
            XCTAssertEqual(AXUIElementPerformAction(card, kAXShowMenuAction as CFString), .success)
            return shown
        }
        for track in albums {
            let card = try XCTUnwrap(HomeMediaCard(recentlyPlayed: track))
            let label = "\(card.title), \(card.subtitle)"
            let titles = try XCTUnwrap(try showMenu(on: label), "Show Menu opened nothing on \(label)").items.map(
                \.title)
            XCTAssertTrue(titles.contains(pinTitle), "Show Menu on \(label) offers \(titles)")
            XCTAssertFalse(titles.contains(editTitle), "Show Menu on \(label) offers \(titles)")
        }
        for playlist in playlists {
            let titles = try XCTUnwrap(try showMenu(on: playlist.name), "Show Menu opened nothing on \(playlist.name)")
                .items.map(\.title)
            XCTAssertTrue(titles.contains(editTitle), "Show Menu on \(playlist.name) offers \(titles)")
        }

        // Narrower: the quick-access grid goes from three columns to two, so every tile moves.
        window.setContentSize(NSSize(width: 760, height: 800))
        await AppKitTestSupport.settle()
        try await checkEveryCard("after a resize", albums: albums)
        // Home reloads with the albums in another order: the covers change places.
        let reloaded = Array(albums.reversed())
        viewModel.homeRecentlyPlayed = .loaded(reloaded.compactMap { HomeMediaCard(recentlyPlayed: $0) })
        await AppKitTestSupport.settle()
        try await checkEveryCard("after a reload", albums: reloaded)
    }

    // MARK: - Search results carry the artist IDs

    func testSpotifySearchAlbumKeepsItsArtistIDs() throws {
        let json = Data(
            """
            {"id": "al1", "name": "Gemini Rights", "uri": "spotify:album:al1", "images": [],
             "artists": [{"id": "steve", "name": "Steve Lacy"}, {"name": "No ID"}]}
            """.utf8)
        let album = try JSONDecoder().decode(SpotifySearchAlbumDTO.self, from: json).domainModel()
        XCTAssertEqual(album.artists, ["Steve Lacy", "No ID"])
        XCTAssertEqual(album.artistRefs, [MusicArtistRef(id: "steve", name: "Steve Lacy")])
        XCTAssertEqual(HomeMediaCard(album: album).artistRefs, album.artistRefs)
    }

    func testAlbumsCachedBeforeArtistIDsStillDecode() throws {
        let json = Data(
            """
            {"id": "al1", "name": "Old", "artists": ["Someone"], "uri": "spotify:album:al1"}
            """.utf8)
        let album = try JSONDecoder().decode(MusicAlbum.self, from: json)
        XCTAssertEqual(album.artistRefs, [])
        let roundTrip = try JSONDecoder().decode(
            MusicAlbum.self,
            from: JSONEncoder().encode(
                MusicAlbum(
                    id: "x", name: "X", artists: ["A"], artistRefs: [MusicArtistRef(id: "a", name: "A")], imageURL: nil,
                    uri: "u")
            ))
        XCTAssertEqual(roundTrip.artistRefs, [MusicArtistRef(id: "a", name: "A")])
    }
    // MARK: - Play, Shuffle, Add to Queue, Go to Artist (#1068)

    /// The menus from the issue's screenshot: a playlist offered only Edit and Pin, an album
    /// only Pin. Where something can play, both now start with Play, Shuffle and Add to Queue.
    func testPlaylistAndAlbumMenusStartWithPlayShuffleAndAddToQueue() throws {
        let viewModel = makeBrowserViewModel()
        let tile = try XCTUnwrap(viewModel.homeQuickAccessCards.first { $0.id == ownPlaylist.id }?.menuTarget)
        let playlistMenu = CollectionMenu.menu(
            for: tile, isPinned: false, canRename: true, canDelete: false, canPlay: true)
        XCTAssertEqual(playlistMenu.sections, [[.play, .shuffle, .addToQueue], [.editPlaylistName], [.pin]])
        XCTAssertEqual(
            try buttonTitles(in: CollectionMenuItems(menu: playlistMenu, placement: .content) { _ in }),
            [
                SpotiglassL10n.string("playback.play"), SpotiglassL10n.string("menu.playback.shuffle"),
                SpotiglassL10n.string("browser.addToQueue"), editTitle, pinTitle,
            ])

        let cover = try XCTUnwrap(HomeMediaCard(recentlyPlayed: recentlyPlayedTrack())?.menuTarget)
        let searchAlbum = try XCTUnwrap(HomeMediaCard(album: album()).menuTarget)
        let pinnedAlbum = CollectionMenuTarget.pinnable(cover.pinnedItem)
        let pinnedPlaylist = CollectionMenuTarget.pinnable(.playlist(ownPlaylist))
        for target in [cover, searchAlbum, pinnedAlbum] {
            XCTAssertEqual(
                CollectionMenu.menu(for: target, isPinned: true, canRename: true, canDelete: true, canPlay: true)
                    .sections,
                [[.play, .shuffle, .addToQueue], [.goToArtist], [.unpin]]
            )
        }
        XCTAssertEqual(
            CollectionMenu.menu(for: pinnedPlaylist, isPinned: true, canRename: false, canDelete: false, canPlay: true)
                .sections,
            [[.play, .shuffle, .addToQueue], [.unpin]]
        )
    }

    func testArtistsAndPlacesThatCantPlayKeepTheirMenus() {
        let artist = CollectionMenuTarget.pinnable(
            .artist(MusicArtist(id: "steve", name: "Steve Lacy", imageURL: nil, uri: "spotify:artist:steve")))
        XCTAssertEqual(
            CollectionMenu.menu(for: artist, isPinned: false, canRename: false, canDelete: false, canPlay: true)
                .entries,
            [.pin])
        XCTAssertEqual(
            CollectionMenu.menu(
                for: .playlist(ownPlaylist), isPinned: false, canRename: true, canDelete: false, canPlay: false
            ).sections,
            [[.editPlaylistName], [.pin]],
            "Apple Music without a subscription can't play: no entries that would fail"
        )
    }

    /// Play starts the playlist or album itself, as its page's Play does, in the service that
    /// owns the ID, and marks its sidebar row.
    func testPlayStartsTheCollectionInItsOwnService() throws {
        let cover = try XCTUnwrap(HomeMediaCard(recentlyPlayed: recentlyPlayedTrack())?.menuTarget?.playableCollection)
        XCTAssertEqual(
            cover.playbackTarget(service: .spotify),
            .context(uri: "spotify:album:album-oh-yeah", playlistID: "album-oh-yeah"))
        let playlist = try XCTUnwrap(CollectionMenuTarget.pinnable(.playlist(ownPlaylist)).playableCollection)
        XCTAssertEqual(
            playlist.playbackTarget(service: .appleMusic),
            .context(uri: "\(AppleMusicItemMapping.uriScheme):playlist:mine", playlistID: "mine"))
    }

    /// "to queue up a whole album I have to open it and add its songs": Add to Queue on an album
    /// that isn't open puts all its songs in, in order, and says how many.
    func testAddToQueueOnAnAlbumQueuesAllItsSongsInOrder() async throws {
        let songs = (1...3).map {
            PlaylistBrowsingTestFixtures.fallbackTrack(id: "s\($0)", name: "Song \($0)", artistId: "steve")
        }
        let api = MockBrowsingAPI(
            playlistResults: [.success([ownPlaylist])], trackResults: [:],
            albumTracksHandler: { id, _, _ in id == "album-oh-yeah" ? songs : [] })
        let viewModel = makeBrowserViewModel(api: api)
        let album = try XCTUnwrap(HomeMediaCard(recentlyPlayed: recentlyPlayedTrack())?.menuTarget?.playableCollection)

        var queued: [[String]] = []
        await viewModel.enqueueCollection(album) { uris in
            queued.append(uris)
            return QueueEnqueueResult(requested: uris.count, enqueued: uris.count)
        }

        XCTAssertEqual(queued, [["spotify:track:s1", "spotify:track:s2", "spotify:track:s3"]])
        XCTAssertEqual(
            viewModel.trackMutationToast,
            .done(LocalizedText(SpotiglassL10n.format("browser.collection.queue.added", Int64(3), "Oh yeah?"))))
    }

    func testAddToQueueOfASingleSongAlbumSaysSong() async throws {
        let song = PlaylistBrowsingTestFixtures.fallbackTrack(id: "s1", name: "Song", artistId: "steve")
        let api = MockBrowsingAPI(
            playlistResults: [.success([ownPlaylist])], trackResults: [:],
            albumTracksHandler: { _, _, _ in [song] })
        let viewModel = makeBrowserViewModel(api: api)
        let album = try XCTUnwrap(HomeMediaCard(recentlyPlayed: recentlyPlayedTrack())?.menuTarget?.playableCollection)

        await viewModel.enqueueCollection(album) { uris in
            QueueEnqueueResult(requested: uris.count, enqueued: uris.count)
        }

        XCTAssertEqual(viewModel.trackMutationToast?.text, "Added 1 song from “Oh yeah?” to the queue.")
    }

    func testAddToQueueOnAPlaylistSaysInOneLineWhenPartOfItWasntAdded() async throws {
        let items = ["a", "b", "c", "d"].map(PlaylistBrowsingTestFixtures.track(id:))
        let api = MockBrowsingAPI(
            playlistResults: [.success([ownPlaylist])], trackResults: [ownPlaylist.id: [.success(items)]])
        let viewModel = makeBrowserViewModel(api: api)
        let playlist = try XCTUnwrap(CollectionMenuTarget.playlist(ownPlaylist).playableCollection)

        var queued: [String] = []
        await viewModel.enqueueCollection(playlist) { uris in
            queued = uris
            // The queue stopped after two, as a rate limit stops it.
            return QueueEnqueueResult(requested: uris.count, enqueued: 2)
        }

        XCTAssertEqual(queued, ["spotify:track:a", "spotify:track:b", "spotify:track:c", "spotify:track:d"])
        XCTAssertEqual(
            viewModel.trackMutationToast,
            .done(
                LocalizedText(
                    SpotiglassL10n.format("browser.collection.queue.partial", Int64(2), Int64(4), "Road Trip"))))
    }

    /// The queue took nothing (Apple Music with nothing loaded, no player): its reason shows
    /// where the click was, not only in the queue panel, which is often closed.
    func testAddToQueueTheQueueRefusesSaysWhyWhereTheClickWas() async throws {
        let items = ["a", "b"].map(PlaylistBrowsingTestFixtures.track(id:))
        let api = MockBrowsingAPI(
            playlistResults: [.success([ownPlaylist])], trackResults: [ownPlaylist.id: [.success(items)]])
        let viewModel = makeBrowserViewModel(api: api)
        let playlist = try XCTUnwrap(CollectionMenuTarget.playlist(ownPlaylist).playableCollection)

        await viewModel.enqueueCollection(
            playlist,
            enqueue: { uris in QueueEnqueueResult(requested: uris.count, enqueued: 0) },
            queueRefusal: { "Play something first, then add to the queue." }
        )

        XCTAssertEqual(viewModel.trackMutationToast?.isFailure, true)
        XCTAssertEqual(viewModel.trackMutationToast?.text, "Play something first, then add to the queue.")
    }

    /// One click on a long Spotify playlist was one request per song, thousands of them:
    /// only the first ones go in, and the line says so.
    func testAddToQueueOfALongPlaylistQueuesTheFirstSongsAndSaysSo() async throws {
        let items = (1...150).map { PlaylistBrowsingTestFixtures.track(id: "t\($0)") }
        let api = MockBrowsingAPI(
            playlistResults: [.success([ownPlaylist])], trackResults: [ownPlaylist.id: [.success(items)]])
        let viewModel = makeBrowserViewModel(api: api)
        let playlist = try XCTUnwrap(CollectionMenuTarget.playlist(ownPlaylist).playableCollection)

        var queued: [String] = []
        await viewModel.enqueueCollection(playlist) { uris in
            queued = uris
            return QueueEnqueueResult(requested: uris.count, enqueued: uris.count)
        }

        XCTAssertEqual(queued.count, PlaylistBrowserViewModel.collectionQueueLimit)
        XCTAssertEqual(queued.first, "spotify:track:t1")
        XCTAssertEqual(queued.last, "spotify:track:t\(PlaylistBrowserViewModel.collectionQueueLimit)")
        // The library says 12 songs, fewer than were read: that size is stale, so none is named
        // rather than the 150 that were read (#1095).
        XCTAssertEqual(
            viewModel.trackMutationToast?.text,
            "Added the first \(PlaylistBrowserViewModel.collectionQueueLimit) songs of “Road Trip” to the queue."
        )
    }

    /// A 2,000-song Search playlist that isn't in the library and was never opened: only its
    /// first pages are read, and the line named those as its size ("it has 150"). The card
    /// knows the real size (#1095).
    func testAddToQueueOfALongSearchPlaylistNamesTheSizeTheCardKnows() async throws {
        let searchPlaylist = MusicPlaylistSummary(
            id: "found", name: "Workout Mix", ownerID: "someone", ownerName: "Someone", imageURL: nil,
            trackCount: 2000, snapshotID: "s9")
        let firstPages = (1...150).map { PlaylistBrowsingTestFixtures.track(id: "t\($0)") }
        let api = MockBrowsingAPI(
            playlistResults: [.success([ownPlaylist])], trackResults: [searchPlaylist.id: [.success(firstPages)]])
        let viewModel = makeBrowserViewModel(api: api)
        await viewModel.load()
        XCTAssertNil(viewModel.playlistsByID[searchPlaylist.id], "the playlist must not be in the library")
        let playlist = try XCTUnwrap(CollectionMenuTarget.playlist(searchPlaylist).playableCollection)

        await viewModel.enqueueCollection(playlist) { uris in
            QueueEnqueueResult(requested: uris.count, enqueued: uris.count)
        }

        XCTAssertEqual(
            viewModel.trackMutationToast?.text,
            SpotiglassL10n.format(
                "browser.collection.queue.firstOnly", Int64(PlaylistBrowserViewModel.collectionQueueLimit),
                "Workout Mix", Int64(2000)))
    }

    /// A pinned playlist that isn't in the library names the size its pin kept (#1095).
    func testAddToQueueOfALongPinnedPlaylistNamesThePinsSize() async throws {
        let pinned = MusicPlaylistSummary(
            id: "pinned", name: "Old Favourites", ownerID: "someone", ownerName: "Someone", imageURL: nil,
            trackCount: 640, snapshotID: "s3")
        let firstPages = (1...150).map { PlaylistBrowsingTestFixtures.track(id: "t\($0)") }
        let api = MockBrowsingAPI(
            playlistResults: [.success([ownPlaylist])], trackResults: [pinned.id: [.success(firstPages)]])
        let viewModel = makeBrowserViewModel(api: api)
        let playlist = try XCTUnwrap(CollectionMenuTarget.pinnable(.playlist(pinned)).playableCollection)
        XCTAssertEqual(playlist.trackCount, 640)

        await viewModel.enqueueCollection(playlist) { uris in
            QueueEnqueueResult(requested: uris.count, enqueued: uris.count)
        }

        XCTAssertEqual(
            viewModel.trackMutationToast?.text,
            SpotiglassL10n.format(
                "browser.collection.queue.firstOnly", Int64(PlaylistBrowserViewModel.collectionQueueLimit),
                "Old Favourites", Int64(640)))
    }

    /// A pin keeps the size its playlist had when it was pinned. When the library knows the
    /// playlist, its size is the one named, even when the pin's is larger (#1095).
    func testAddToQueueOfALongPinnedPlaylistInTheLibraryNamesTheLibrarysSize() async throws {
        let whenPinned = MusicPlaylistSummary(
            id: "shrunk", name: "Old Favourites", ownerID: "someone", ownerName: "Someone", imageURL: nil,
            trackCount: 2000, snapshotID: "s3")
        let now = MusicPlaylistSummary(
            id: "shrunk", name: "Old Favourites", ownerID: "someone", ownerName: "Someone", imageURL: nil,
            trackCount: 500, snapshotID: "s4")
        let firstPages = (1...150).map { PlaylistBrowsingTestFixtures.track(id: "t\($0)") }
        let api = MockBrowsingAPI(
            playlistResults: [.success([ownPlaylist])], trackResults: [now.id: [.success(firstPages)]])
        let viewModel = makeBrowserViewModel(api: api)
        viewModel.playlistsByID[now.id] = now
        let playlist = try XCTUnwrap(CollectionMenuTarget.pinnable(.playlist(whenPinned)).playableCollection)

        await viewModel.enqueueCollection(playlist) { uris in
            QueueEnqueueResult(requested: uris.count, enqueued: uris.count)
        }

        XCTAssertEqual(
            viewModel.trackMutationToast?.text,
            SpotiglassL10n.format(
                "browser.collection.queue.firstOnly", Int64(PlaylistBrowserViewModel.collectionQueueLimit),
                "Old Favourites", Int64(500)))
    }

    /// A long playlist whose size nothing knows: the line leaves the number out (#1095).
    func testAddToQueueOfALongPlaylistOfUnknownSizeNamesNoSize() async throws {
        let unknown = MusicPlaylistSummary(
            id: "unknown", name: "Radio", ownerID: "someone", ownerName: "Someone", imageURL: nil,
            trackCount: nil, snapshotID: "s0")
        let firstPages = (1...150).map { PlaylistBrowsingTestFixtures.track(id: "t\($0)") }
        let api = MockBrowsingAPI(
            playlistResults: [.success([ownPlaylist])], trackResults: [unknown.id: [.success(firstPages)]])
        let viewModel = makeBrowserViewModel(api: api)
        let playlist = try XCTUnwrap(CollectionMenuTarget.playlist(unknown).playableCollection)

        await viewModel.enqueueCollection(playlist) { uris in
            QueueEnqueueResult(requested: uris.count, enqueued: uris.count)
        }

        XCTAssertEqual(
            viewModel.trackMutationToast?.text,
            "Added the first \(PlaylistBrowserViewModel.collectionQueueLimit) songs of “Radio” to the queue.")
    }

    /// A long playlist whose first page is mostly local files, as Spotify pages it (#1097):
    /// only its first three pages were read, so 60 songs went in although the playlist had more
    /// that could play further down. Pages are read until 100 can play, and no further.
    func testAddToQueueOfAPlaylistStartingWithLocalFilesReadsOnUntilItHasTheLimit() async throws {
        func item(_ n: Int, local: Bool) -> String {
            """
            {"added_at": null, "is_local": \(local), "item": {"type": "track", "id": "t\(n)",
             "name": "Song \(n)", "artists": [{"name": "A"}], "album": {"name": "Alb", "images": []},
             "duration_ms": 1000, "explicit": false, "is_playable": true,
             "uri": "\(local ? "spotify:local:a:b:song\(n):1" : "spotify:track:t\(n)")", "is_local": \(local)}}
            """
        }
        // Pages 1 and 2: 45 local files, then 5 songs each; pages 3 to 5: 50 songs each. 250 in
        // all, of which the first three pages hold 60 that can play: the line said "the first 60".
        let pages = (0..<5).map { page -> QueueHTTPClient.Response in
            let items = (0..<50).map { index -> String in
                let n = page * 50 + index + 1
                return item(n, local: page < 2 && index < 45)
            }
            let next =
                page < 4
                ? "\"https://api.spotify.com/v1/playlists/long/items?offset=\((page + 1) * 50)&limit=50\"" : "null"
            return .json(
                """
                {"href": "items", "limit": 50, "offset": \(page * 50), "next": \(next), "previous": null,
                 "total": 250, "items": [\(items.joined(separator: ","))]}
                """)
        }
        let http = QueueHTTPClient(pages)
        let client = SpotifyAPIClient(tokenProvider: StaticSpotifyAccessTokenProvider(token: "token"), httpClient: http)
        let long = MusicPlaylistSummary(
            id: "long", name: "Road Trip", ownerID: "me", ownerName: "Me", imageURL: nil, trackCount: 250,
            snapshotID: "s1")
        let viewModel = makeBrowserViewModel(api: client)
        viewModel.playlistsByID = [long.id: long]
        let playlist = try XCTUnwrap(CollectionMenuTarget.playlist(long).playableCollection)

        var queued: [String] = []
        await viewModel.enqueueCollection(playlist) { uris in
            queued = uris
            return QueueEnqueueResult(requested: uris.count, enqueued: uris.count)
        }

        XCTAssertEqual(queued.count, PlaylistBrowserViewModel.collectionQueueLimit)
        XCTAssertEqual(queued.first, "spotify:track:t46")
        XCTAssertEqual(queued.last, "spotify:track:t190")
        // 5 + 5 + 50 + 50 can play after four pages: the fifth is never asked for.
        XCTAssertEqual(http.requests.count, 4)
        XCTAssertEqual(
            viewModel.trackMutationToast?.text,
            "Added the first \(PlaylistBrowserViewModel.collectionQueueLimit) songs of “Road Trip” to the queue (it has 250)."
        )
    }

    /// Spotify: only a page without a `next` link ends the playlist (#1097). A 120-song
    /// playlist whose 100th playable song is on its last page was read to its end; one that had
    /// enough on a page with more after it wasn't, even when a `null` entry (which decoding
    /// drops) left fewer songs than asked for in the pages read.
    func testSpotifyReadEndsOnlyOnAPageWithoutANextLink() async throws {
        func page(_ range: ClosedRange<Int>, local: Int, offset: Int, last: Bool, null: Bool = false)
            -> QueueHTTPClient.Response
        {
            var items = range.map { n in
                let isLocal = n <= local
                return """
                    {"added_at": null, "is_local": \(isLocal), "item": {"type": "track", "id": "t\(n)",
                     "name": "Song \(n)", "artists": [{"name": "A"}], "album": {"name": "Alb", "images": []},
                     "duration_ms": 1000, "explicit": false, "is_playable": true,
                     "uri": "\(isLocal ? "spotify:local:a:b:song\(n):1" : "spotify:track:t\(n)")", "is_local": \(isLocal)}}
                    """
            }
            if null { items[0] = "null" }
            let next = last ? "null" : "\"https://api.spotify.com/v1/playlists/p/items?offset=\(offset + 50)&limit=50\""
            return .json(
                """
                {"href": "items", "limit": 50, "offset": \(offset), "next": \(next), "previous": null,
                 "total": 200, "items": [\(items.joined(separator: ","))]}
                """)
        }
        func enough(_ read: [MusicPlaylistTrackItem]) -> Bool {
            TrackRowViewModel.numberedPlaylistRows(read).compactMap(\.playableURI).count >= 100
        }
        func read(_ pages: [QueueHTTPClient.Response]) async throws -> MusicPlaylistTracksRead {
            let client = SpotifyAPIClient(
                tokenProvider: StaticSpotifyAccessTokenProvider(token: "token"), httpClient: QueueHTTPClient(pages))
            return try await client.playlistTracks(
                playlistID: "p", limit: 50, maxPages: 200, firstPages: 3, until: enough)
        }

        let shortLast = try await read([
            page(1...50, local: 20, offset: 0, last: false),
            page(51...100, local: 20, offset: 50, last: false),
            page(101...120, local: 20, offset: 100, last: true),
        ])
        XCTAssertEqual(shortLast.items.count, 120)
        XCTAssertTrue(shortLast.reachedEnd)

        let fullPage = try await read([
            page(1...50, local: 0, offset: 0, last: false),
            page(51...100, local: 0, offset: 50, last: false),
        ])
        XCTAssertEqual(fullPage.items.count, 100)
        XCTAssertFalse(fullPage.reachedEnd)

        // 49 + 50 + 50 songs: fewer than three full pages, but the third has a next link.
        let withNull = try await read([
            page(1...50, local: 0, offset: 0, last: false, null: true),
            page(51...100, local: 0, offset: 50, last: false),
            page(101...150, local: 0, offset: 100, last: false),
        ])
        XCTAssertEqual(withNull.items.count, 149)
        XCTAssertFalse(withNull.reachedEnd)
    }

    /// Apple Music reads a playlist's first tracks in one go, not page by page: the shared
    /// reading starts with `firstPages` and asks for twice as many each time until enough can
    /// play (#1097). A playlist whose first pages are enough still takes a single read.
    func testPlaylistTracksUntilEnoughAsksForMoreUntilTheCheckIsMet() async throws {
        let items = (1...700).map { n in
            n <= 240
                ? MusicPlaylistTrackItem(id: "l\(n)", content: .unavailable(reason: .track))
                : PlaylistBrowsingTestFixtures.track(id: "t\(n)")
        }
        let playable = (1...700).map { PlaylistBrowsingTestFixtures.track(id: "p\($0)") }
        // What Apple Music answers for 3, 6 and 12 pages of 50.
        let api = MockBrowsingAPI(
            playlistResults: [],
            trackResults: [
                "long": [150, 300, 600].map { .success(Array(items.prefix($0))) },
                "usual": [.success(Array(playable.prefix(150)))],
            ])
        func enough(_ read: [MusicPlaylistTrackItem]) -> Bool {
            read.filter { if case .track = $0.content { true } else { false } }.count >= 100
        }

        let long = try await api.playlistTracks(playlistID: "long", limit: 50, maxPages: 200, firstPages: 3) {
            enough($0)
        }
        // 300 tracks hold 60 that can play; the third read, 600, holds 360.
        XCTAssertEqual(api.playlistTracksInvocationCountByID["long"], 3)
        XCTAssertEqual(long.items.count, 600)
        XCTAssertFalse(long.reachedEnd)

        let usual = try await api.playlistTracks(playlistID: "usual", limit: 50, maxPages: 200, firstPages: 3) {
            enough($0)
        }
        XCTAssertEqual(api.playlistTracksInvocationCountByID["usual"], 1)
        XCTAssertEqual(usual.items.count, 150)
        XCTAssertFalse(usual.reachedEnd)
    }

    /// Apple Music leaves songs removed moments ago out of a read's rows: 150 listed can come
    /// back as 149 rows, which is no sign the playlist ended. Only fewer listed than asked for
    /// is, and a read stopped at the page ceiling never counts as the whole playlist (#1097).
    func testAGrowingReadEndsOnlyWhenTheServiceListedFewerThanAskedFor() async throws {
        let playable = (1...400).map { PlaylistBrowsingTestFixtures.track(id: "t\($0)") }
        let unplayable = (1...400).map { MusicPlaylistTrackItem(id: "l\($0)", content: .unavailable(reason: .track)) }
        func enough(_ read: [MusicPlaylistTrackItem]) -> Bool {
            read.filter { if case .track = $0.content { true } else { false } }.count >= 100
        }

        // 150 listed, one removed moments ago, none playable: read on.
        var asked: [Int] = []
        let removed = try await MusicPlaylistTracksRead.growing(limit: 50, maxPages: 200, firstPages: 3, until: enough)
        {
            pages in
            asked.append(pages)
            return pages == 3
                ? (Array(unplayable.prefix(149)), 150)
                : (Array(unplayable.prefix(149)) + Array(playable.prefix(150)), 300)
        }
        XCTAssertEqual(asked, [3, 6])
        XCTAssertFalse(removed.reachedEnd)
        XCTAssertEqual(removed.items.count, 299)

        // A 120-song playlist read whole in one go, enough or not, is the whole playlist.
        let whole = try await MusicPlaylistTracksRead.growing(limit: 50, maxPages: 200, firstPages: 3, until: enough) {
            _ in (Array(playable.prefix(120)), 120)
        }
        XCTAssertTrue(whole.reachedEnd)

        // Stopped at the ceiling with nothing playable yet: not the whole playlist.
        let capped = try await MusicPlaylistTracksRead.growing(limit: 50, maxPages: 4, firstPages: 3, until: enough) {
            pages in (Array(unplayable.prefix(50 * pages)), 50 * pages)
        }
        XCTAssertFalse(capped.reachedEnd)
        XCTAssertEqual(capped.items.count, 200)
    }

    /// Apple Music without a subscription can't play: the browser hands no playback actions
    /// down, which is what leaves Play, Shuffle and Add to Queue out of every menu.
    func testTheBrowserOffersPlaybackEntriesOnlyWhereSomethingCanPlay() {
        let viewModel = makeBrowserViewModel()
        let api = MockPlaybackAPI()
        let playback = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: api, webCommander: MockWebPlaybackCommander()))
        let queue = QueueViewModel(provider: SpotifyPlaybackProvider(playbackAPI: api), playbackSession: playback)
        let actions = CollectionPlaybackActions(browser: viewModel, playback: playback, queue: queue)
        XCTAssertTrue(PlaylistBrowserView.collectionPlaybackActions(actions, in: .live) === actions)
        XCTAssertNil(PlaylistBrowserView.collectionPlaybackActions(actions, in: .unavailable("No subscription")))
    }

    func testAddToQueueThatCantLoadTheSongsQueuesNothingAndSaysSo() async throws {
        let api = MockBrowsingAPI(
            playlistResults: [.success([ownPlaylist])], trackResults: [:],
            albumTracksHandler: { _, _, _ in throw URLError(.notConnectedToInternet) })
        let viewModel = makeBrowserViewModel(api: api)
        let album = try XCTUnwrap(HomeMediaCard(recentlyPlayed: recentlyPlayedTrack())?.menuTarget?.playableCollection)

        var queued = false
        await viewModel.enqueueCollection(album) { uris in
            queued = true
            return QueueEnqueueResult(requested: uris.count, enqueued: uris.count)
        }
        XCTAssertFalse(queued)
        XCTAssertEqual(viewModel.trackMutationToast?.isFailure, true)
    }

    /// A card knows its album's artist: Go to Artist opens it without asking the service.
    func testGoToArtistOnACoverOpensItsArtist() async throws {
        let api = MockBrowsingAPI(playlistResults: [.success([ownPlaylist])], trackResults: [:])
        let viewModel = makeBrowserViewModel(api: api)
        let album = try XCTUnwrap(HomeMediaCard(recentlyPlayed: recentlyPlayedTrack())?.menuTarget?.playableCollection)

        await viewModel.openArtist(ofAlbum: album)

        XCTAssertEqual(api.albumTracksCallCount, 0)
        XCTAssertEqual(viewModel.currentNavigationTarget, .artist("steve"))
    }

    /// A pinned album keeps no artist: Go to Artist reads the album's songs for it.
    func testGoToArtistOnAPinnedAlbumLooksUpItsArtist() async throws {
        let songs = [PlaylistBrowsingTestFixtures.fallbackTrack(id: "s1", name: "Song", artistId: "steve")]
        let api = MockBrowsingAPI(
            playlistResults: [.success([ownPlaylist])], trackResults: [:],
            albumTracksHandler: { _, _, _ in songs })
        let viewModel = makeBrowserViewModel(api: api)
        let pin = try XCTUnwrap(HomeMediaCard(recentlyPlayed: recentlyPlayedTrack())?.menuTarget?.pinnedItem)
        let album = try XCTUnwrap(CollectionMenuTarget.pinnable(pin).playableCollection)
        XCTAssertEqual(album.artists, [])

        await viewModel.openArtist(ofAlbum: album)

        XCTAssertEqual(api.albumTracksCallCount, 1)
        XCTAssertEqual(viewModel.currentNavigationTarget, .artist("steve"))
    }

    private func album() -> MusicAlbum {
        MusicAlbum(
            id: "al1", name: "Gemini Rights", artists: ["Steve Lacy"],
            artistRefs: [MusicArtistRef(id: "steve", name: "Steve Lacy")], imageURL: nil, uri: "spotify:album:al1")
    }
}
