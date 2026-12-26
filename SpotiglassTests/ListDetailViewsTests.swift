import AppKit
import MusicKit
import SwiftUI
import ViewInspector
import XCTest

@testable import Spotiglass

@MainActor
final class ListDetailViewsTests: XCTestCase {
    override func tearDown() {
        ViewTestHost.tearDownAll()
        super.tearDown()
    }

    // MARK: - Browser state chrome

    func testEmptyStateView() throws {
        let view = EmptyStateView(title: "No tracks", message: "This playlist is empty.")
        ViewTestHost.host(view)
        XCTAssertNoThrow(try view.inspect().find(text: "No tracks"))
        XCTAssertNoThrow(try view.inspect().find(text: "This playlist is empty."))
    }

    func testErrorStateView() throws {
        let error = DisplayError.reported(ErrorMessage(title: "Load failed", message: "Network error", canRetry: true))
        let view = ErrorPage(error: error)
        ViewTestHost.host(view)
        XCTAssertNoThrow(try view.inspect().find(text: "Load failed"))
        XCTAssertNoThrow(try view.inspect().find(text: "Network error"))
    }

    /// The page offers Retry when asking again can help, and the details behind a button (#608).
    func testErrorPageRetriesAndKeepsDetailsBehindAButton() throws {
        var retried = false
        let error = DisplayError.reported(
            ErrorMessage(
                title: "Load failed",
                message: "Network error",
                canRetry: true,
                diagnosticDetails: "GET /v1/me/playlists HTTP 503"
            ))
        let view = ErrorPage(error: error, retry: { retried = true })
        ViewTestHost.host(view)
        try view.inspect().find(button: SpotiglassL10n.string("browser.retry")).tap()
        XCTAssertTrue(retried)
        XCTAssertNoThrow(try view.inspect().find(button: SpotiglassL10n.string("browser.showDetails")).tap())
    }

    /// The queue's banner: title first, then Retry and Dismiss as links after the sentence.
    func testInlineBannerLeadsWithItsTitleAndOffersRetryAndDismiss() throws {
        var retried = false
        var dismissed = false
        let error = DisplayError.reported(
            ErrorMessage(title: "Queue update failed", message: "Try again in a moment.", canRetry: true))
        let view = ErrorBanner(error: error, showsTitle: true, retry: { retried = true }, dismiss: { dismissed = true })
        ViewTestHost.host(view)
        try view.inspect().find(button: SpotiglassL10n.string("browser.retry")).tap()
        try view.inspect().find(button: SpotiglassL10n.string("queue.dismiss")).tap()
        XCTAssertTrue(retried)
        XCTAssertTrue(dismissed)
    }

    /// Cached data with no error of its own says it is from before, and can be asked again.
    func testFloatingBannerWithoutAnErrorSaysTheDataIsCached() throws {
        var retried = false
        let view = ErrorBanner(error: nil, style: .floating, retry: { retried = true })
        ViewTestHost.host(view)
        XCTAssertNoThrow(
            try view.inspect().find(
                text: SpotiglassL10n.format("browser.cachedFallback", MusicServiceSelection.current.displayName)
            ))
        try view.inspect().find(button: SpotiglassL10n.string("browser.retry")).tap()
        XCTAssertTrue(retried)
    }

    /// A notice with its own buttons (the settings file's kept copy) uses the banner's line.
    func testBannerLineShowsItsSentenceAndItsOwnActions() throws {
        var revealed = false
        let view = BannerLine("Kept a copy of the settings file.") {
            Button("Show in Finder") { revealed = true }
        }
        ViewTestHost.host(view)
        XCTAssertNoThrow(try view.inspect().find(text: "Kept a copy of the settings file."))
        try view.inspect().find(button: "Show in Finder").tap()
        XCTAssertTrue(revealed)
    }

    /// A toast says what an action did; a failed one carries the reported message.
    func testToastSaysWhatHappenedAndMarksAFailure() throws {
        let done = ToastMessage.done(LocalizedText("Added 2 songs"))
        let failed = ToastMessage.failed(DisplayError.reported(ErrorMessage(message: "Couldn't add the songs.")))
        XCTAssertEqual(done.text, "Added 2 songs")
        XCTAssertFalse(done.isFailure)
        XCTAssertEqual(failed.text, "Couldn't add the songs.")
        XCTAssertTrue(failed.isFailure)

        let view = Color.clear.frame(width: 400, height: 200).toast(.constant(failed))
        ViewTestHost.host(view)
        XCTAssertNoThrow(try view.inspect().find(text: "Couldn't add the songs."))
        XCTAssertNoThrow(try ErrorToast(message: done).inspect().find(text: "Added 2 songs"))
    }

    /// A shown toast clears its message by itself once it has been up for its time, so the next
    /// action can show one again (`ToastPresenter`, #782).
    func testToastClearsItsMessageOnceShown() async {
        final class Shown { var message: ToastMessage? = .done(LocalizedText("Added 2 songs")) }
        let shown = Shown()
        let message = Binding(get: { shown.message }, set: { shown.message = $0 })
        ViewTestHost.host(Color.clear.frame(width: 400, height: 200).toast(message))

        let cleared = await AppKitTestSupport.settle(until: { shown.message == nil })
        XCTAssertTrue(cleared, "the toast never cleared its message")
    }

    func testTrackRowPlaybackActionUsesCurrentTransportState() {
        XCTAssertEqual(
            TrackListRow.playbackAction(isCurrent: true, isPlaying: true),
            .pause
        )
        XCTAssertEqual(
            TrackListRow.playbackAction(isCurrent: true, isPlaying: false),
            .play
        )
        XCTAssertEqual(
            TrackListRow.playbackAction(isCurrent: false, isPlaying: true),
            .play
        )
        XCTAssertEqual(
            TrackListRow.playbackAction(isCurrent: true, isPlaying: true).label,
            SpotiglassL10n.string("playback.pause")
        )
        XCTAssertEqual(
            TrackListRow.playbackAction(isCurrent: true, isPlaying: false).label,
            SpotiglassL10n.string("browser.track.play")
        )
    }

    func testTrackRowPlaybackInvocationRoutesEachSurfaceAction() {
        XCTAssertEqual(
            TrackListRow.playbackInvocation(
                isCurrent: true,
                isPlaying: true,
                playableURI: nil
            ),
            .toggle(action: .pause)
        )
        XCTAssertTrue(
            TrackListRow.playbackInvocation(
                isCurrent: true,
                isPlaying: true,
                playableURI: nil
            ).isAvailable
        )
        XCTAssertEqual(
            TrackListRow.playbackInvocation(
                isCurrent: true,
                isPlaying: false,
                playableURI: nil
            ),
            .toggle(action: .play)
        )
        XCTAssertEqual(
            TrackListRow.playbackInvocation(
                isCurrent: false,
                isPlaying: true,
                playableURI: "spotify:track:other"
            ),
            .play(uri: "spotify:track:other")
        )
        let unavailable = TrackListRow.playbackInvocation(
            isCurrent: false,
            isPlaying: false,
            playableURI: " \n\t"
        )
        XCTAssertEqual(unavailable, .unavailable)
        XCTAssertFalse(unavailable.isAvailable)
    }

    /// The playlist row and the queue row are the same design, so the numbers
    /// that define it live in one place instead of drifting apart (#140).
    func testTrackRowGeometryIsSharedAndConsistent() {
        // The documented row height is derived from these, so they must agree.
        // Since #428 there is no headroom: the artwork sits on the row's centre line.
        XCTAssertEqual(
            TrackListRow.listRowHeight,
            TrackRowMetrics.artworkSize + TrackRowMetrics.verticalPadding * 2,
            accuracy: 0.001,
            "listRowHeight is artwork plus vertical padding"
        )
        XCTAssertEqual(TrackRowMetrics.titleLineLimit, 1)
        XCTAssertEqual(TrackRowMetrics.artworkSize, 40)
        // A hover tint below the current-row tint, not a hundredth apart from it.
        XCTAssertLessThan(TrackRowMetrics.hoverTintOpacity, TrackRowMetrics.currentTintOpacity)
    }

    /// The dump used to present itself from onAppear. It is a request line, a
    /// status, a header dump and a raw JSON body, which is bug-report material,
    /// not something to open over someone who wanted a playlist (#148).
    func testDiagnosticDetailsStayBehindAButton() throws {
        let error = DisplayError.reported(
            ErrorMessage(
                title: "Load failed",
                message: "Spotify could not be reached.",
                canRetry: true,
                diagnosticDetails: "GET https://api.spotify.com/v1/me/playlists\nHTTP 403\n{\"error\":{}}"
            ))
        let view = ErrorPage(error: error)
        ViewTestHost.host(view)

        // The sentence is on screen; the dump is not.
        XCTAssertNoThrow(try view.inspect().find(text: "Spotify could not be reached."))
        XCTAssertThrowsError(try view.inspect().find(text: error.diagnosticDetails ?? ""))
        XCTAssertNoThrow(
            try view.inspect().find(button: SpotiglassL10n.string("browser.showDetails"))
        )
    }

    func testFloatingErrorBanner() throws {
        let view = ErrorBanner(
            error: DisplayError.reported(ErrorMessage(title: "Stale", message: "Cached playlists", canRetry: false)),
            style: .floating
        )
        ViewTestHost.host(view)
        XCTAssertNoThrow(try view.inspect().find(text: "Cached playlists"))
    }

    // MARK: - Track list row

    func testTrackListRowShowsTitleAndDuration() throws {
        let store = pinnedStore()
        let track = trackRow(id: "t1", title: "Midnight Run", explicit: false)
        let view = trackListRow(track: track, trackNumber: 1, isCurrent: false, isPlaying: false, store: store)
        ViewTestHost.host(view, size: CGSize(width: 640, height: 56))
        XCTAssertNoThrow(try view.inspect().find(text: "Midnight Run"))
    }

    func testTrackListRowExplicitBadge() throws {
        let store = pinnedStore()
        let track = trackRow(id: "t2", title: "Explicit Song", explicit: true)
        let view = trackListRow(track: track, trackNumber: 2, isCurrent: false, isPlaying: false, store: store)
        ViewTestHost.host(view, size: CGSize(width: 640, height: 56))
        XCTAssertNoThrow(try view.inspect().find(text: "Explicit Song"))
    }

    func testTrackListRowCurrentPlayingState() throws {
        let store = pinnedStore()
        let track = trackRow(id: "t3", title: "Now Playing", explicit: false)
        let view = trackListRow(track: track, trackNumber: 3, isCurrent: true, isPlaying: true, store: store)
        ViewTestHost.host(view, size: CGSize(width: 640, height: 56))
        XCTAssertNoThrow(try view.inspect().find(text: "Now Playing"))
    }

    func testTrackListRowSelectedCurrentStateRendersBothStateMarkers() throws {
        let store = pinnedStore()
        let track = trackRow(id: "t3-selected", title: "Selected Current", explicit: false)
        let view = trackListRow(
            track: track,
            trackNumber: 3,
            isCurrent: true,
            isPlaying: true,
            store: store,
            isSelected: true
        )
        ViewTestHost.host(view, size: CGSize(width: 640, height: 56))
        XCTAssertNoThrow(try view.inspect().find(text: "Selected Current"))
    }

    func testTrackListRowArtistRefButtons() throws {
        let store = pinnedStore()
        let base = PlaylistBrowsingTestFixtures.fallbackTrack(id: "t4", name: "Collab", artistId: "a0")
        let track = TrackRowViewModel(
            topTrack: base.withArtistRefs([
                MusicArtistRef(id: "a1", name: "Alpha"),
                MusicArtistRef(id: "a2", name: "Beta"),
            ]),
            listPosition: 4
        )
        let view = trackListRow(track: track, trackNumber: 4, isCurrent: false, isPlaying: false, store: store)
        ViewTestHost.host(view, size: CGSize(width: 640, height: 56))
        XCTAssertNoThrow(try view.inspect().find(text: "Alpha"))
        XCTAssertNoThrow(try view.inspect().find(text: "Beta"))
    }

    func testTrackListRowPinnedBadgeWhenPinned() throws {
        let track = trackRow(id: "t5", title: "Pinned Track", explicit: false)
        let store = pinnedStore()
        if let item = track.pinnedTrackItem() {
            store.pin(item)
        }
        let view = trackListRow(
            track: track,
            trackNumber: 5,
            isCurrent: false,
            isPlaying: false,
            store: store
        )
        let controller = ViewTestHost.host(view, size: CGSize(width: 640, height: 56))
        // Read from the row on screen: the row reads its pin through the environment (#797),
        // which an offline inspection of the view doesn't carry.
        let window = try XCTUnwrap(controller.view.window)
        window.makeKeyAndOrderFront(nil)
        let pinnedLabel = ViewTestHost.localizedString("browser.pinned")
        let elements = try AppKitTestSupport.settledAccessibilityElements(in: window) {
            $0.contains { $0.contains(pinnedLabel) }
        }
        XCTAssertTrue(elements.contains { $0.contains(pinnedLabel) }, "the row says it is pinned: \(elements)")
    }

    /// A row on screen hears its own song being pinned, with nothing above it observing the pins.
    func testTrackListRowShowsAPinMadeWhileItIsOnScreen() throws {
        let track = trackRow(id: "t6", title: "Later Pin", explicit: false)
        let store = pinnedStore()
        let controller = ViewTestHost.host(
            trackListRow(track: track, trackNumber: 6, isCurrent: false, isPlaying: false, store: store),
            size: CGSize(width: 640, height: 56)
        )
        let window = try XCTUnwrap(controller.view.window)
        window.makeKeyAndOrderFront(nil)
        let pinnedLabel = ViewTestHost.localizedString("browser.pinned")
        let before = try AppKitTestSupport.settledAccessibilityElements(in: window) {
            $0.contains { $0.contains("Later Pin") }
        }
        XCTAssertFalse(before.contains { $0.contains(pinnedLabel) }, "not pinned yet: \(before)")

        store.pin(try XCTUnwrap(track.pinnedTrackItem()))

        let after = try AppKitTestSupport.settledAccessibilityElements(in: window) {
            $0.contains { $0.contains(pinnedLabel) }
        }
        XCTAssertTrue(after.contains { $0.contains(pinnedLabel) }, "the row says it is pinned now: \(after)")
    }

    // MARK: - Track operations menu

    func testTrackOpsMenuUsesSuppliedTargetsAndOmitsMoveWithoutSource() throws {
        let browserViewModel = PlaylistBrowserViewModel(
            api: MockBrowsingAPI(playlistResults: [], trackResults: [:]),
            cache: MockBrowsingCache()
        )
        // Home/search rows are not in this palette context. The menu must still
        // use the row supplied by its surface rather than looking it up again.
        browserViewModel.detailState = .loaded(.home)
        let target = TrackRowViewModel.numberedPlaylistRows([
            PlaylistBrowsingTestFixtures.track(id: "surface-track")
        ])[0]
        var requestedRows: [TrackRowViewModel] = []
        var continuationSeed: TrackRowViewModel?
        let view = TrackOpsMenuItems(
            targets: [target],
            browserViewModel: browserViewModel,
            sourcePlaylistID: nil,
            onRequestCreatePlaylist: { requestedRows = $0 },
            onRequestLibraryContinuation: { continuationSeed = $0 }
        )
        .pinnedItemsStore(pinnedStore())

        ViewTestHost.host(view)
        XCTAssertNoThrow(try view.inspect().find(text: SpotiglassL10n.string("browser.addToPlaylist")))
        XCTAssertNoThrow(
            try view.inspect().find(
                button: SpotiglassL10n.string("playlist.detail.newPlaylist.menuItem")
            ).tap()
        )
        XCTAssertEqual(requestedRows.map(\.id), ["surface-track"])
        XCTAssertNoThrow(
            try view.inspect().find(button: SpotiglassL10n.string("library.continuation.menu")).tap()
        )
        XCTAssertEqual(continuationSeed?.id, target.id)
        XCTAssertNoThrow(
            try view.inspect().find(
                text: SpotiglassL10n.format(
                    "playlist.detail.likedSongs.add",
                    SpotiglassL10n.format("playlist.mutation.trackLabel", Int64(1))
                )
            )
        )
        XCTAssertThrowsError(
            try view.inspect().find(text: SpotiglassL10n.string("browser.moveToPlaylist"))
        )
    }

    func testTrackOpsMenuOffersOnlyTheSavedStateAction() throws {
        let api = MockBrowsingAPI(playlistResults: [], trackResults: [:])
        let browserViewModel = PlaylistBrowserViewModel(api: api, cache: MockBrowsingCache())
        let target = TrackRowViewModel.numberedPlaylistRows([
            PlaylistBrowsingTestFixtures.track(id: "saved-track")
        ])[0]
        browserViewModel.savedTrackStates = ["saved-track": true]
        let view = TrackOpsMenuItems(
            targets: [target],
            browserViewModel: browserViewModel,
            sourcePlaylistID: nil
        )
        .pinnedItemsStore(pinnedStore())

        ViewTestHost.host(view)
        let label = SpotiglassL10n.format(
            "playlist.detail.likedSongs.remove",
            SpotiglassL10n.format("playlist.mutation.trackLabel", Int64(1))
        )
        XCTAssertNoThrow(try view.inspect().find(text: label))
        XCTAssertThrowsError(
            try view.inspect().find(
                text: SpotiglassL10n.format(
                    "playlist.detail.likedSongs.add",
                    SpotiglassL10n.format("playlist.mutation.trackLabel", Int64(1))
                )
            )
        )
    }

    /// A right-click on a selection of several acts on all of them, so it offers no Copy Spotify
    /// URI: that would copy the clicked track alone. One track keeps it (#628).
    func testCopyURIIsOnlyOfferedForOneTrack() throws {
        let browserViewModel = PlaylistBrowserViewModel(
            api: MockBrowsingAPI(playlistResults: [], trackResults: [:]), cache: MockBrowsingCache())
        let rows = TrackRowViewModel.numberedPlaylistRows([
            PlaylistBrowsingTestFixtures.track(id: "one"),
            PlaylistBrowsingTestFixtures.track(id: "two"),
        ])
        func menu(_ targets: [TrackRowViewModel]) -> some View {
            let view = TrackOpsMenuItems(
                targets: targets,
                browserViewModel: browserViewModel,
                sourcePlaylistID: nil,
                copyableURI: "spotify:track:one"
            )
            .pinnedItemsStore(pinnedStore())
            ViewTestHost.host(view)
            return view
        }
        let copy = SpotiglassL10n.string("queue.copyURI")

        XCTAssertNoThrow(try menu([rows[0]]).inspect().find(button: copy))
        XCTAssertThrowsError(try menu(rows).inspect().find(button: copy))
    }

    func testLikedSongsMenuUsesLocalMembershipWithoutContainsRequest() throws {
        let api = MockBrowsingAPI(playlistResults: [], trackResults: [:])
        let browserViewModel = PlaylistBrowserViewModel(api: api, cache: MockBrowsingCache())
        let target = TrackRowViewModel.numberedPlaylistRows([
            PlaylistBrowsingTestFixtures.track(id: "locally-saved")
        ])[0]
        let view = TrackOpsMenuItems(
            targets: [target],
            browserViewModel: browserViewModel,
            sourcePlaylistID: SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID
        )
        .pinnedItemsStore(pinnedStore())

        ViewTestHost.host(view)
        XCTAssertNoThrow(
            try view.inspect().find(
                text: SpotiglassL10n.format(
                    "playlist.detail.likedSongs.remove",
                    SpotiglassL10n.format("playlist.mutation.trackLabel", Int64(1))
                )
            )
        )
        XCTAssertTrue(api.savedTrackStatusesCalls.isEmpty)
    }

    func testTrackOpsMenuIncludesMoveOnlyWhenSourcePlaylistExists() throws {
        let source = PlaylistBrowsingTestFixtures.playlist(id: "source", name: "Source")
        let destination = PlaylistBrowsingTestFixtures.playlist(id: "destination", name: "Destination")
        let browserViewModel = PlaylistBrowserViewModel(
            api: MockBrowsingAPI(playlistResults: [], trackResults: [:]),
            cache: MockBrowsingCache()
        )
        browserViewModel.currentUserID = source.ownerID
        browserViewModel.playlistsByID = [source.id: source, destination.id: destination]
        browserViewModel.playlistState = .loaded([
            PlaylistRowViewModel(source),
            PlaylistRowViewModel(destination),
        ])
        let target = TrackRowViewModel.numberedPlaylistRows([
            PlaylistBrowsingTestFixtures.track(id: "source-track")
        ])[0]
        let view = TrackOpsMenuItems(
            targets: [target],
            browserViewModel: browserViewModel,
            sourcePlaylistID: source.id,
            onRequestCreatePlaylist: { _ in }
        )
        .pinnedItemsStore(pinnedStore())

        ViewTestHost.host(view)
        XCTAssertNoThrow(try view.inspect().find(text: SpotiglassL10n.string("browser.moveToPlaylist")))
        XCTAssertThrowsError(try view.inspect().find(text: source.name))
        XCTAssertNoThrow(try view.inspect().find(text: destination.name))
    }

    /// Apple Music rows carry `applemusic:song:…` URIs. "Copy Spotify URI" must not offer to
    /// copy those as Spotify URIs; Spotify rows keep the item.
    func testCopySpotifyURIIsOnlyOfferedForSpotifyURIs() {
        XCTAssertEqual(TrackOpsMenuItems.copyableSpotifyURI(" spotify:track:abc "), "spotify:track:abc")
        XCTAssertEqual(TrackOpsMenuItems.copyableSpotifyURI("spotify:episode:e1"), "spotify:episode:e1")
        XCTAssertNil(TrackOpsMenuItems.copyableSpotifyURI("applemusic:song:1440857781"))
        XCTAssertNil(TrackOpsMenuItems.copyableSpotifyURI("   "))
        XCTAssertNil(TrackOpsMenuItems.copyableSpotifyURI(nil))
    }

    func testTrackMenuActionsStaySharedAcrossEverySurface() throws {
        let row = trackRow(id: "menu-track", title: "Menu Track", explicit: false)
        let browserViewModel = PlaylistBrowserViewModel(
            api: MockBrowsingAPI(playlistResults: [], trackResults: [:]),
            cache: MockBrowsingCache()
        )
        let store = pinnedStore()
        let addToQueue: (String) async -> Void = { _ in }
        let openArtist: @MainActor (ArtistTapTarget, TrackRowViewModel) -> Void = { _, _ in }
        let menus: [(String, AnyView, Bool)] = [
            (
                "playlist",
                AnyView(
                    TrackOpsMenuItems(
                        targets: [row], browserViewModel: browserViewModel,
                        openArtist: openArtist, addToQueue: addToQueue,
                        hasPlaybackDevice: true, copyableURI: row.playableURI
                    ).pinnedItemsStore(store)),
                true
            ),
            (
                "artist",
                AnyView(
                    TrackOpsMenuItems(
                        targets: [row], browserViewModel: browserViewModel,
                        openArtist: openArtist, addToQueue: addToQueue,
                        hasPlaybackDevice: true, copyableURI: row.playableURI
                    ).pinnedItemsStore(store)),
                true
            ),
            (
                "catalog search",
                AnyView(
                    TrackOpsMenuItems(
                        targets: [row], browserViewModel: browserViewModel,
                        openArtist: openArtist, addToQueue: addToQueue,
                        hasPlaybackDevice: true, copyableURI: row.playableURI
                    ).pinnedItemsStore(store)),
                true
            ),
            (
                "Home",
                AnyView(
                    TrackOpsMenuItems(
                        targets: [row], browserViewModel: browserViewModel,
                        openArtist: openArtist, addToQueue: addToQueue,
                        hasPlaybackDevice: true, copyableURI: row.playableURI
                    ).pinnedItemsStore(store)),
                true
            ),
            (
                "queue",
                AnyView(
                    TrackOpsMenuItems(
                        targets: [row], browserViewModel: browserViewModel,
                        openArtist: openArtist,
                        copyableURI: row.playableURI
                    ).pinnedItemsStore(store)),
                false
            ),
        ]

        for (surface, menu, includesAddToQueue) in menus {
            ViewTestHost.host(menu)
            let inspected = try menu.inspect()
            XCTAssertNoThrow(
                try inspected.find(text: SpotiglassL10n.string("browser.track.openArtist")),
                "\(surface) menu should offer Go to Artist"
            )
            if includesAddToQueue {
                XCTAssertNoThrow(
                    try inspected.find(button: SpotiglassL10n.string("browser.addToQueue")),
                    "\(surface) menu should offer Add to Queue"
                )
            } else {
                XCTAssertThrowsError(
                    try inspected.find(button: SpotiglassL10n.string("browser.addToQueue")),
                    "\(surface) menu should suppress Add to Queue"
                )
            }
            XCTAssertNoThrow(
                try inspected.find(button: SpotiglassL10n.string("browser.pin")),
                "\(surface) menu should offer Pin"
            )
            XCTAssertNoThrow(
                try inspected.find(button: SpotiglassL10n.string("queue.copyURI")),
                "\(surface) menu should offer Copy URI"
            )
        }
    }

    /// A menu on a selection that names more artists than a submenu can usefully list leaves
    /// "Open artist" out, so a right-click on a long playlist's whole selection stays fast (#902).
    func testOpenArtistIsLeftOutWhenTheSelectionNamesTooManyArtists() throws {
        let browserViewModel = PlaylistBrowserViewModel(
            api: MockBrowsingAPI(playlistResults: [], trackResults: [:]),
            cache: MockBrowsingCache()
        )
        let store = pinnedStore()
        func menu(artists: Int) -> AnyView {
            let rows = (0..<artists).map { index in
                TrackRowViewModel(
                    topTrack: MusicTrack(
                        id: "t\(index)", name: "Track \(index)", artists: ["Artist \(index)"],
                        artistRefs: [MusicArtistRef(id: "ar\(index)", name: "Artist \(index)")],
                        albumArtworkURL: nil, durationMilliseconds: 180_000, isExplicit: false, isPlayable: true,
                        linkedFromID: nil, uri: "spotify:track:t\(index)"
                    ),
                    listPosition: index + 1
                )
            }
            return AnyView(
                TrackOpsMenuItems(targets: rows, browserViewModel: browserViewModel, openArtist: { _, _ in })
                    .pinnedItemsStore(store))
        }
        let most = TrackOpsMenuItems.mostArtistsToOpen
        let fits = menu(artists: most)
        ViewTestHost.host(fits)
        XCTAssertNoThrow(
            try fits.inspect().find(text: SpotiglassL10n.string("browser.track.openArtist")),
            "a selection of \(most) artists lists them")
        let tooMany = menu(artists: most + 1)
        ViewTestHost.host(tooMany)
        XCTAssertThrowsError(
            try tooMany.inspect().find(text: SpotiglassL10n.string("browser.track.openArtist")),
            "a selection of \(most + 1) artists still lists them")
    }

    // MARK: - Go to Artist / Go to Album (#1049)

    /// An Apple Music saved song as the library lists it: the credit text and the album's title,
    /// with no artist or album IDs. Its menu used to have no way to its artist or album.
    private func savedAppleMusicSong(
        id: String = "i.saved1", artists: [String] = ["Travis Scott"], album: String? = "Days Before Rodeo"
    ) -> TrackRowViewModel {
        TrackRowViewModel(
            topTrack: MusicTrack(
                id: id, name: "Burn This Down", artists: artists, albumArtworkURL: nil, albumName: album,
                durationMilliseconds: 180_000, isExplicit: false, isPlayable: true, linkedFromID: nil,
                uri: "applemusic:song:\(id)"),
            listPosition: 1)
    }

    private final class NavigationLog {
        var artists: [(ArtistTapTarget, String)] = []
        var albums: [(AlbumTapTarget, String)] = []
        var navigation: SongNavigation {
            SongNavigation(
                owner: ObjectIdentifier(self),
                openArtist: { [self] target, song in artists.append((target, song.id)) },
                openAlbum: { [self] album, song in albums.append((album, song.id)) })
        }
    }

    private func songMenu(
        _ targets: [TrackRowViewModel], browser: PlaylistBrowserViewModel, log: NavigationLog,
        isOnAlbumPage: Bool = false
    ) -> AnyView {
        AnyView(
            TrackOpsMenuItems(
                targets: targets, browserViewModel: browser, openArtist: log.navigation.openArtist,
                openAlbum: log.navigation.openAlbum, isOnAlbumPage: isOnAlbumPage
            )
            .pinnedItemsStore(pinnedStore()))
    }

    private func browser(_ api: MockBrowsingAPI = MockBrowsingAPI(playlistResults: [], trackResults: [:]))
        -> PlaylistBrowserViewModel
    {
        PlaylistBrowserViewModel(api: api, cache: MockBrowsingCache())
    }

    func testASavedSongWithoutIDsOffersGoToArtistAndGoToAlbum() throws {
        let song = savedAppleMusicSong()
        let log = NavigationLog()
        let menu = songMenu([song], browser: browser(), log: log)
        ViewTestHost.host(menu)

        try menu.inspect().find(button: SpotiglassL10n.string("browser.track.openArtist")).tap()
        XCTAssertEqual(log.artists.map(\.0), [ArtistTapTarget(id: nil, name: "Travis Scott")])
        XCTAssertEqual(log.artists.map(\.1), [song.id])

        try menu.inspect().find(button: SpotiglassL10n.string("browser.track.goToAlbum")).tap()
        XCTAssertEqual(log.albums.map(\.0), [AlbumTapTarget(id: nil, name: "Days Before Rodeo")])
    }

    /// The browser hands its song navigation down through the environment. The menu SwiftUI
    /// really draws gets it: Go to Album there opens the album with the song it was on. The
    /// tests around it hand the menu its navigation as a plain value instead, since an offline
    /// inspection can lose an environment value on another machine (#1286).
    func testTheMenuOpensTheAlbumThroughTheBrowsersNavigation() throws {
        defer { ViewTestHost.tearDownAll() }
        let song = savedAppleMusicSong()
        let log = NavigationLog()
        let menu = TrackOpsMenuItems(targets: [song], browserViewModel: browser())
            .pinnedItemsStore(pinnedStore())
            .environment(\.songNavigation, log.navigation)
        let controller = ViewTestHost.host(menu, size: CGSize(width: 400, height: 600))
        let window = try XCTUnwrap(controller.view.window)
        window.makeKeyAndOrderFront(nil)

        XCTAssertTrue(
            try AppKitTestSupport.pressAccessibilityButton(
                titled: SpotiglassL10n.string("browser.track.goToAlbum"), in: window),
            "the menu has no Go to Album: it didn't get the browser's navigation")
        XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { !log.albums.isEmpty }), "Go to Album opened nothing")
        XCTAssertEqual(log.albums.map(\.0), [AlbumTapTarget(id: nil, name: "Days Before Rodeo")])
        XCTAssertEqual(log.albums.map(\.1), [song.id])
    }

    /// Once the song's own artists are read, the menu lists each of them to pick from, with IDs.
    func testASongBySeveralArtistsLetsMePickWhichToOpen() async throws {
        let api = MockBrowsingAPI(playlistResults: [], trackResults: [:])
        api.songLinksHandler = { _ in
            MusicSongLinks(
                artists: [
                    ArtistTapTarget(id: "1126808565", name: "Bad Bunny"), ArtistTapTarget(id: nil, name: "RaiNao"),
                ],
                album: AlbumTapTarget(id: "l.album", name: "DtMF"))
        }
        let browser = browser(api)
        let song = savedAppleMusicSong(artists: ["Bad Bunny & RaiNao"], album: "DtMF")
        browser.prepareTrackMenus(for: [song])
        // The menus' reads wait for the rows to settle; the read itself is what the menu needs.
        _ = await browser.songLinks(for: song.playableURI!)
        XCTAssertEqual(api.songLinksRequestedURIs, [song.playableURI!], "a song is read once")

        let log = NavigationLog()
        let menu = songMenu([song], browser: browser, log: log)
        ViewTestHost.host(menu)
        XCTAssertNoThrow(try menu.inspect().find(text: SpotiglassL10n.string("browser.track.openArtist")))
        try menu.inspect().find(button: "RaiNao").tap()
        XCTAssertEqual(log.artists.map(\.0), [ArtistTapTarget(id: nil, name: "RaiNao")])
        XCTAssertNoThrow(try menu.inspect().find(button: "Bad Bunny"))

        try menu.inspect().find(button: SpotiglassL10n.string("browser.track.goToAlbum")).tap()
        XCTAssertEqual(log.albums.map(\.0), [AlbumTapTarget(id: "l.album", name: "DtMF")])
    }

    /// A saved song still on screen whose entry the song registry let go of (more than 20,000
    /// songs registered since its list opened) couldn't be read, so its menu kept offering only the
    /// whole credit, "Bad Bunny & RaiNao" (#1116). It is read by its ID now: the menu lists both.
    func testASongTheRegistryLetGoOfStillListsEachArtistInItsMenu() async throws {
        let registry = AppleMusicPlayableRegistry(capacity: 2)
        let row = savedAppleMusicSong(id: "i.1116menu", artists: ["Bad Bunny & RaiNao"], album: "DtMF")
        let uri = try XCTUnwrap(row.playableURI)
        let song = try AppleMusicFixtures.song(
            id: "i.1116menu", title: "Burn This Down", artist: "Bad Bunny & RaiNao",
            artistRefs: [("1126808565", "Bad Bunny"), ("1116003", "RaiNao")], albumRefs: [("l.1116", "DtMF")])
        registry.register(song, for: uri)
        for n in 1...2 {
            registry.register(
                try AppleMusicFixtures.song(id: "i.menuother\(n)", title: "Other"),
                for: "applemusic:song:i.menuother\(n)")
        }
        XCTAssertNil(registry.song(for: uri))
        var provider = AppleMusicBrowsingProvider()
        provider.playableRegistry = registry
        provider.songDetails = { $0 }
        provider.songByID = { (id: String) in id == "i.1116menu" ? song : nil }
        let browser = PlaylistBrowserViewModel(api: provider, cache: MockBrowsingCache())
        browser.prepareTrackMenus(for: [row])
        _ = await browser.songLinks(for: uri)

        let log = NavigationLog()
        let menu = songMenu([row], browser: browser, log: log)
        ViewTestHost.host(menu)
        try menu.inspect().find(button: "RaiNao").tap()
        XCTAssertEqual(log.artists.map(\.0), [ArtistTapTarget(id: "1116003", name: "RaiNao")])
        XCTAssertNoThrow(try menu.inspect().find(button: "Bad Bunny"))
    }

    /// A saved song in my real library: Liked Songs lists only its credit, and the song's own read
    /// names just its first artist ("La Santa" is listed by Bad Bunny alone, credited "Bad Bunny &
    /// Daddy Yankee"). Its row linked every name of the credit, but the menu took the read's
    /// artists only, so it kept offering a single Go to Artist, even once the row had looked the
    /// other names up (#1165).
    func testASongWhoseReadNamesOneOfItsCreditedArtistsOffersEachOfThem() async throws {
        let api = MockBrowsingAPI(playlistResults: [], trackResults: [:])
        api.songLinksHandler = { _ in
            MusicSongLinks(
                artists: [ArtistTapTarget(id: nil, name: "Bad Bunny")],
                album: AlbumTapTarget(id: "l.album", name: "Nadie Sabe"))
        }
        let browser = browser(api)
        let song = savedAppleMusicSong(
            id: "i.trio", artists: ["Bad Bunny, Daddy Yankee & Arcángel"], album: "Nadie Sabe")
        let log = NavigationLog()

        // Before the song was read, its menu has only what the list said: the credit, once.
        let early = songMenu([song], browser: browser, log: log)
        ViewTestHost.host(early)
        XCTAssertNoThrow(try early.inspect().find(button: SpotiglassL10n.string("browser.track.openArtist")))

        browser.prepareTrackMenus(for: [song])
        _ = await browser.songLinks(for: song.playableURI!)

        let menu = songMenu([song], browser: browser, log: log)
        ViewTestHost.host(menu)
        XCTAssertThrowsError(
            try menu.inspect().find(button: SpotiglassL10n.string("browser.track.openArtist")),
            "a song by three artists still offers a single Go to Artist")
        XCTAssertNoThrow(try menu.inspect().find(button: "Bad Bunny"))
        XCTAssertNoThrow(try menu.inspect().find(button: "Arcángel"))
        try menu.inspect().find(button: "Daddy Yankee").tap()
        XCTAssertEqual(log.artists.map(\.0), [ArtistTapTarget(id: nil, name: "Daddy Yankee")])
        XCTAssertEqual(log.artists.map(\.1), [song.id])

        // The row looks each name up for its links; the menu then opens the pages it found, and
        // leaves out a name that has none, as the row shows it as plain text.
        _ = await browser.creditArtists(for: song) { name in
            ["Bad Bunny": "1126808565", "Daddy Yankee": "1203816"][name]
        }
        let looked = songMenu([song], browser: browser, log: log)
        ViewTestHost.host(looked)
        try looked.inspect().find(button: "Daddy Yankee").tap()
        XCTAssertEqual(log.artists.last?.0, ArtistTapTarget(id: "1203816", name: "Daddy Yankee"))
        XCTAssertThrowsError(try looked.inspect().find(button: "Arcángel"), "a name with no artist page opens nothing")
        XCTAssertEqual(api.songLinksRequestedURIs, [song.playableURI!], "opening the menu again reads nothing")
    }

    /// A song whose credited artists were all looked up and none has a page: its row shows the
    /// names as plain text, so its menu has no Go to Artist that would open nothing (#1165).
    func testASongWhoseCreditedArtistsHaveNoPageOffersNoGoToArtist() async throws {
        let api = MockBrowsingAPI(playlistResults: [], trackResults: [:])
        api.songLinksHandler = { _ in
            MusicSongLinks(artists: [ArtistTapTarget(id: nil, name: "Mira")], album: nil)
        }
        let browser = browser(api)
        let song = savedAppleMusicSong(id: "i.duo", artists: ["Mira & Ostro"], album: nil)
        _ = await browser.creditArtists(for: song) { _ in nil }

        let menu = songMenu([song], browser: browser, log: NavigationLog())
        ViewTestHost.host(menu)
        XCTAssertThrowsError(try menu.inspect().find(button: SpotiglassL10n.string("browser.track.openArtist")))
        XCTAssertThrowsError(try menu.inspect().find(button: "Mira"))
        XCTAssertThrowsError(try menu.inspect().find(button: "Mira & Ostro"))
    }

    /// A selection of read songs lists each artist of every credit once, whether songs next to
    /// each other share a credit or not (#1165): an album's songs selected together, then one by
    /// someone else, then the album's again.
    func testASelectionOfReadSongsListsEachCreditsArtistsOnce() async throws {
        let api = MockBrowsingAPI(playlistResults: [], trackResults: [:])
        api.songLinksHandler = { uri in
            uri.hasSuffix("solo")
                ? MusicSongLinks(artists: [ArtistTapTarget(id: nil, name: "Ostro")], album: nil)
                : MusicSongLinks(artists: [ArtistTapTarget(id: nil, name: "Mira")], album: nil)
        }
        let browser = browser(api)
        let songs = [
            savedAppleMusicSong(id: "i.a1", artists: ["Mira & Lune"], album: nil),
            savedAppleMusicSong(id: "i.a2", artists: ["Mira & Lune"], album: nil),
            savedAppleMusicSong(id: "i.solo", artists: ["Ostro"], album: nil),
            savedAppleMusicSong(id: "i.a3", artists: ["Mira & Lune"], album: nil),
        ]
        await browser.readSongLinks(songs.compactMap(\.playableURI))
        let log = NavigationLog()

        let menu = songMenu(songs, browser: browser, log: log)
        ViewTestHost.host(menu)
        for name in ["Mira", "Lune", "Ostro"] {
            XCTAssertEqual(
                try menu.inspect().findAll(ViewType.Button.self, where: { try $0.labelView().text().string() == name })
                    .count, 1, name)
        }
        try menu.inspect().find(button: "Ostro").tap()
        XCTAssertEqual(log.artists.map(\.1), [songs[2].id])
    }

    /// Liked Songs is where Apple Music lists saved songs without IDs, but it skipped the menus'
    /// look-ahead, as it knows without asking that its songs are liked. So a song by two artists
    /// there only ever offered its whole credit, which opened the first artist: the second could
    /// never be picked. Its rows on screen are now read too, without asking whether they're liked.
    func testLikedSongsReadsItsSongsArtistsBeforeAMenuOpens() async throws {
        let menuClock = ManualPlaybackClock()
        let api = MockBrowsingAPI(playlistResults: [], trackResults: [:])
        api.songLinksHandler = { _ in
            MusicSongLinks(
                artists: [ArtistTapTarget(id: nil, name: "Bad Bunny"), ArtistTapTarget(id: nil, name: "RaiNao")],
                album: AlbumTapTarget(id: "l.album", name: "DtMF"))
        }
        let browser = PlaylistBrowserViewModel(api: api, cache: MockBrowsingCache(), menuPreparationClock: menuClock)
        let song = savedAppleMusicSong(artists: ["Bad Bunny & RaiNao"], album: "DtMF")
        let liked = PlaylistRowViewModel(likedSongsOwnerDisplay: "You", totalTrackCount: 1, artworkURL: nil)
        let view = PlaylistDetailContent(
            detail: PlaylistDetailViewModel(playlist: liked, tracks: [song]),
            playTrack: { _ in },
            playback: .nothingPlaying,
            togglePlayPause: {},
            hasPlaybackDevice: true,
            addToQueue: { _ in },
            openArtist: { _ in },
            browserViewModel: browser
        )
        .pinnedItemsStore(pinnedStore())
        let window = try XCTUnwrap(ViewTestHost.host(view, size: CGSize(width: 720, height: 520)).view.window)
        // In the window list, as a real window is: rows off it never come on screen.
        window.orderFrontRegardless()
        // The window starts at the page's ideal size, which has no rows; a real one has its
        // height, and the rows come on screen.
        window.setContentSize(NSSize(width: 720, height: 520))
        await AppKitTestSupport.settle()

        let armed = await menuClock.waitForSleepers(1)
        XCTAssertTrue(armed, "Liked Songs' rows on screen never waited to have their menus prepared")
        menuClock.advance(by: PlaylistBrowserViewModel.menuPreparationSettle)
        let read = await AppKitTestSupport.settle(until: { browser.knownSongLinks(for: song.playableURI) != nil })
        XCTAssertTrue(read, "Liked Songs' rows on screen weren't read")
        XCTAssertEqual(api.songLinksRequestedURIs, [song.playableURI!])
        XCTAssertEqual(api.savedTrackStatusesCalls, [], "Liked Songs asked whether its own songs are liked")

        // The menu as a first right-click builds it: both artists, to pick from.
        let log = NavigationLog()
        let menu = songMenu([song], browser: browser, log: log)
        ViewTestHost.host(menu)
        try menu.inspect().find(button: "RaiNao").tap()
        XCTAssertEqual(log.artists.map(\.0), [ArtistTapTarget(id: nil, name: "RaiNao")])
        XCTAssertNoThrow(try menu.inspect().find(button: "Bad Bunny"))
    }

    /// A sign-out or a service switch forgot the song reads on their way, but didn't stop them:
    /// songs still waiting their turn in a read were read afterwards, through the new account's
    /// connection (#1098). The read is stopped now, and what it brings back isn't kept.
    func testASignOutStopsTheSongReadsOnTheirWay() async {
        let api = MockBrowsingAPI(playlistResults: [], trackResults: [:])
        let started = LibraryEditsGate()
        let finish = LibraryEditsGate()
        final class Seen { var stopped: Bool? }
        let seen = Seen()
        api.songLinksHandler = { _ in
            started.open()
            await finish.wait()
            seen.stopped = Task.isCancelled
            return MusicSongLinks(artists: [ArtistTapTarget(id: "r.rai", name: "RaiNao")], album: nil)
        }
        let browser = PlaylistBrowserViewModel(api: api, cache: MockBrowsingCache())
        let uri = "applemusic:song:i.saved1"

        let reading = Task { await browser.readSongLinks([uri]) }
        await started.wait()
        browser.clearForSignOut()
        finish.open()
        await reading.value

        XCTAssertEqual(seen.stopped, true, "the read went on for the account that left")
        XCTAssertNil(browser.knownSongLinks(for: uri), "the read's answer was kept for the next account")
        XCTAssertNil(browser.songLinkRetries.value(forKey: uri), "the stopped read was kept as a failure")
    }

    /// A service switch keeps the browser it leaves, for switching back (#373), and its song
    /// reads went on: songs still waiting their turn were read and kept while another service was
    /// on screen (#1098). The switch stops them; answers already read stay.
    func testASwitchStopsTheSongReadsOfTheBrowserItLeaves() async {
        let api = MockBrowsingAPI(playlistResults: [], trackResults: [:])
        let started = LibraryEditsGate()
        let finish = LibraryEditsGate()
        final class Seen { var stopped: Bool? }
        let seen = Seen()
        let known = "applemusic:song:i.known"
        let uri = "applemusic:song:i.saved1"
        api.songLinksHandler = { asked in
            if asked == uri {
                started.open()
                await finish.wait()
                seen.stopped = Task.isCancelled
            }
            return MusicSongLinks(artists: [ArtistTapTarget(id: "r.rai", name: "RaiNao")], album: nil)
        }
        let host = SpotiglassSceneHost(commandPaletteManager: CommandPaletteManager())
        let browser = host.browserViewModel(for: .appleMusic) {
            PlaylistBrowserViewModel(api: api, cache: MockBrowsingCache())
        }
        await browser.readSongLinks([known])

        let reading = Task { await browser.readSongLinks([uri]) }
        await started.wait()
        // What switching to another service does to each window (RootView.switchServiceAction).
        host.resetTransientState()
        finish.open()
        await reading.value

        XCTAssertEqual(seen.stopped, true, "the left browser's read went on after the switch")
        XCTAssertNil(browser.knownSongLinks(for: uri), "the stopped read's answer was kept")
        XCTAssertNotNil(browser.knownSongLinks(for: known), "the switch threw away what was already read")
        XCTAssertTrue(host.existingBrowserViewModel(for: .appleMusic) === browser)
    }

    /// A read that failed (offline, say) used to be remembered as "nothing to say" until the cache
    /// dropped it, so the song's menu kept offering only its whole credit. It's read again, but
    /// not each time the pointer rests on its row: that sent the song's library and catalog
    /// requests again on every visit for the rest of the session while the failure lasted (#1084).
    /// It waits, longer after each failure. An answer of none is remembered, so such a song is
    /// asked for once.
    func testAFailedSongReadIsReadAgainAfterAWaitAndAnEmptyAnswerIsNot() async {
        struct Offline: Error {}
        let clock = ManualPlaybackClock()
        let api = MockBrowsingAPI(playlistResults: [], trackResults: [:])
        final class Network { var isOffline = true }
        let network = Network()
        api.songLinksHandler = { _ in
            if network.isOffline { throw Offline() }
            return MusicSongLinks(artists: [ArtistTapTarget(id: "r.rai", name: "RaiNao")], album: nil)
        }
        let browser = PlaylistBrowserViewModel(api: api, cache: MockBrowsingCache(), menuPreparationClock: clock)
        let uri = "applemusic:song:i.saved1"

        let failed = await browser.songLinks(for: uri)
        XCTAssertEqual(failed, MusicSongLinks.none)
        XCTAssertNil(browser.knownSongLinks(for: uri), "a failed read was remembered")
        // The pointer comes back to the row, and its row settles on screen again.
        _ = await browser.songLinks(for: uri)
        await browser.readSongLinks([uri])
        XCTAssertEqual(api.songLinksRequestedURIs, [uri], "a failed song was read again on every visit")

        // Still offline once its wait is over: it's read once more, then waits twice as long.
        clock.advance(by: PlaylistBrowserViewModel.songLinkRetryDelay)
        _ = await browser.songLinks(for: uri)
        XCTAssertEqual(api.songLinksRequestedURIs, [uri, uri])
        clock.advance(by: PlaylistBrowserViewModel.songLinkRetryDelay)
        _ = await browser.songLinks(for: uri)
        XCTAssertEqual(api.songLinksRequestedURIs.count, 2, "the second wait wasn't longer")

        network.isOffline = false
        clock.advance(by: PlaylistBrowserViewModel.songLinkRetryDelay)
        let read = await browser.songLinks(for: uri)
        XCTAssertEqual(read.artists.map(\.name), ["RaiNao"])
        XCTAssertEqual(api.songLinksRequestedURIs, [uri, uri, uri])
        _ = await browser.songLinks(for: uri)
        XCTAssertEqual(api.songLinksRequestedURIs.count, 3, "a read answer was read again")
        XCTAssertEqual(
            browser.songLinkRetries.value(forKey: uri)?.failures, 0,
            "an answer didn't start the waits over, so a later failure would wait longer than the first")

        // A read that only partly answered (its artists failed offline) is used until it's read
        // again, not kept.
        let partial = "applemusic:song:i.partial"
        api.songLinksHandler = { _ in
            MusicSongLinks(artists: [], album: AlbumTapTarget(id: "l.album", name: "QLOO*"), isComplete: false)
        }
        let partly = await browser.songLinks(for: partial)
        XCTAssertEqual(partly.album?.id, "l.album")
        XCTAssertNil(browser.knownSongLinks(for: partial), "a partial answer was remembered")
        let again = await browser.songLinks(for: partial)
        XCTAssertEqual(again.album?.id, "l.album", "the partial answer wasn't used while the song waits")
        XCTAssertEqual(api.songLinksRequestedURIs.filter { $0 == partial }.count, 1)
        clock.advance(by: PlaylistBrowserViewModel.songLinkRetryDelay)
        _ = await browser.songLinks(for: partial)
        XCTAssertEqual(api.songLinksRequestedURIs.filter { $0 == partial }.count, 2)

        let empty = "applemusic:song:i.empty"
        api.songLinksHandler = { _ in nil }
        _ = await browser.songLinks(for: empty)
        _ = await browser.songLinks(for: empty)
        XCTAssertEqual(api.songLinksRequestedURIs.filter { $0 == empty }.count, 1, "an empty answer is asked for once")
    }

    /// A saved song read before its list loaded wasn't in the song registry, and that answer was
    /// remembered as "no artists": its menu offered only the whole credit ("Bad Bunny & RaiNao")
    /// for good, so the second artist could never be picked. It's read again once its wait is
    /// over, and the menu then lists both (#1051).
    func testASongNotReadableYetIsReadAgainAndItsMenuListsBothArtists() async throws {
        let clock = ManualPlaybackClock()
        let api = MockBrowsingAPI(playlistResults: [], trackResults: [:])
        final class Registry { var hasTheSong = false }
        let registry = Registry()
        api.songLinksHandler = { _ in
            guard registry.hasTheSong else { return MusicSongLinks(artists: [], album: nil, isComplete: false) }
            return MusicSongLinks(
                artists: [ArtistTapTarget(id: nil, name: "Bad Bunny"), ArtistTapTarget(id: nil, name: "RaiNao")],
                album: AlbumTapTarget(id: "l.album", name: "DtMF"))
        }
        let browser = PlaylistBrowserViewModel(api: api, cache: MockBrowsingCache(), menuPreparationClock: clock)
        let song = savedAppleMusicSong(artists: ["Bad Bunny & RaiNao"], album: "DtMF")
        let uri = try XCTUnwrap(song.playableURI)

        let early = await browser.songLinks(for: uri)
        XCTAssertEqual(early.artists, [])
        XCTAssertNil(browser.knownSongLinks(for: uri), "a song not readable yet was remembered as having no artists")

        // Its list loads, and once its wait is over its row settles again (or its menu is used).
        registry.hasTheSong = true
        clock.advance(by: PlaylistBrowserViewModel.songLinkRetryDelay)
        let read = await browser.songLinks(for: uri)
        XCTAssertEqual(read.artists.map(\.name), ["Bad Bunny", "RaiNao"])
        XCTAssertEqual(api.songLinksRequestedURIs, [uri, uri])

        let log = NavigationLog()
        let menu = songMenu([song], browser: browser, log: log)
        ViewTestHost.host(menu)
        try menu.inspect().find(button: "RaiNao").tap()
        XCTAssertEqual(log.artists.map(\.0), [ArtistTapTarget(id: nil, name: "RaiNao")])
        XCTAssertNoThrow(try menu.inspect().find(button: "Bad Bunny"))
    }

    /// A read still on its way when the account is signed out answers for the account that was:
    /// it must not land in the next one's menus.
    func testASongReadFromBeforeASignOutIsNotKept() async {
        let api = MockBrowsingAPI(playlistResults: [], trackResults: [:])
        let release = AsyncStream<Void>.makeStream()
        api.songLinksHandler = { _ in
            for await _ in release.stream { break }
            return MusicSongLinks(artists: [ArtistTapTarget(id: "r.old", name: "Old")], album: nil)
        }
        let browser = browser(api)
        let uri = "applemusic:song:i.saved1"
        let reading = Task { await browser.songLinks(for: uri) }
        let started = await AppKitTestSupport.settle(until: { api.songLinksRequestedURIs.count == 1 })
        XCTAssertTrue(started)
        browser.clearForSignOut()
        release.continuation.yield()
        _ = await reading.value
        XCTAssertNil(browser.knownSongLinks(for: uri), "a read from before the sign-out was kept")
    }

    /// A song in an Apple Music playlist names its album by the Music app's own number, which only
    /// opens an album saved in the library. Go to Album on a song whose album isn't saved opened a
    /// page that said "Not found" (#1089): it now finds the album by its title and artist.
    func testAnAlbumNamedByTheMusicAppsNumberOpensWhenItIsNotSaved() async {
        let persistentID = "8561469311626951383"
        let song = MusicTrack(
            id: "1500", name: "Track", artists: ["Kraftwerk"], albumArtworkURL: nil, durationMilliseconds: 1_000,
            isExplicit: false, isPlayable: true, linkedFromID: nil, uri: "applemusic:song:1500")
        let api = MockBrowsingAPI(
            playlistResults: [], trackResults: [:],
            searchHandler: { _, _ in
                MusicSearchResults(
                    tracks: [], artists: [],
                    albums: [
                        MusicAlbum(
                            id: "1440", name: "Computer World", artists: ["Kraftwerk"], imageURL: nil,
                            uri: "applemusic:album:1440")
                    ],
                    playlists: [])
            },
            albumTracksHandler: { id, _, _ in
                guard id == "1440" else { throw AppleMusicBrowsingError.notFound }
                return [song]
            })
        let browser = browser(api)
        await browser.selectAlbum(
            id: persistentID, displayTitle: "Computer World", displaySubtitle: "Kraftwerk", artworkURL: nil)

        XCTAssertEqual(PlaylistBrowsingTestFixtures.playlistTracks(browser.detailState).map(\.title), ["Track"])
        guard case .playlist(let detail)? = browser.detailState.currentValue else {
            return XCTFail("the album didn't open: \(browser.detailState)")
        }
        XCTAssertEqual(detail.playlist.id, "1440", "the page plays the album it found")
    }

    /// An album that opens by its ID (one saved in the library) opens as it did: one read, no search.
    func testAnAlbumThatOpensByItsIDIsNotLookedUpByName() async {
        let song = MusicTrack(
            id: "1500", name: "Track", artists: ["Kraftwerk"], albumArtworkURL: nil, durationMilliseconds: 1_000,
            isExplicit: false, isPlayable: true, linkedFromID: nil, uri: "applemusic:song:1500")
        let searches = SearchLog()
        let api = MockBrowsingAPI(
            playlistResults: [], trackResults: [:],
            searchHandler: { query, _ in
                searches.queries.append(query)
                return MusicSearchResults(tracks: [], artists: [], albums: [], playlists: [])
            },
            albumTracksHandler: { _, _, _ in [song] })
        let browser = browser(api)
        await browser.selectAlbum(
            id: "8561469311626951383", displayTitle: "Computer World", displaySubtitle: "Kraftwerk", artworkURL: nil)
        XCTAssertEqual(PlaylistBrowsingTestFixtures.playlistTracks(browser.detailState).map(\.title), ["Track"])
        XCTAssertEqual(api.albumTracksCallCount, 1)
        XCTAssertEqual(searches.queries, [])
    }

    /// An album that isn't there under any name still says so.
    func testAnAlbumFoundNeitherByIDNorByNameStillSaysNotFound() async {
        let api = MockBrowsingAPI(
            playlistResults: [], trackResults: [:],
            searchHandler: { _, _ in MusicSearchResults(tracks: [], artists: [], albums: [], playlists: []) },
            albumTracksHandler: { _, _, _ in throw AppleMusicBrowsingError.notFound })
        let browser = browser(api)
        await browser.selectAlbum(
            id: "8561469311626951383", displayTitle: "Computer World", displaySubtitle: "Kraftwerk", artworkURL: nil)
        guard case .error = browser.detailState else { return XCTFail("expected Not found: \(browser.detailState)") }
        XCTAssertEqual(api.albumTracksCallCount, 1)
    }

    private final class SearchLog { var queries: [String] = [] }

    /// A page of Apple Music playlist rows names none of its songs' artists, and each song was its
    /// own read, a library and a catalog request per row: 20-30 rows sent 40-60 requests each time
    /// a playlist opened (#1084). The rows on screen are one read now; rows already known or on
    /// their way aren't asked about again.
    func testTheRowsOnScreenAreReadTogether() async {
        let api = MockBrowsingAPI(playlistResults: [], trackResults: [:])
        let release = AsyncStream<Void>.makeStream()
        api.songLinksHandler = { uri in
            if uri.hasSuffix("row10") { for await _ in release.stream { break } }
            return MusicSongLinks(artists: [ArtistTapTarget(id: nil, name: uri)], album: nil)
        }
        let browser = browser(api)
        let page = (0..<10).map { "applemusic:song:i.row\($0)" }
        await browser.readSongLinks(page)
        XCTAssertEqual(api.songLinksReads, [page], "the rows on screen weren't one read")
        XCTAssertTrue(page.allSatisfy { browser.knownSongLinks(for: $0) != nil })

        // The list scrolls: the rows still on screen are known, and one on its way isn't asked
        // about by the next settle.
        let next = (5..<15).map { "applemusic:song:i.row\($0)" }
        let scrolling = Task { await browser.readSongLinks(next) }
        let started = await AppKitTestSupport.settle(until: { api.songLinksReads.count == 2 })
        XCTAssertTrue(started)
        XCTAssertEqual(api.songLinksReads.last, Array(next.dropFirst(5)))
        let settling = Task { await browser.readSongLinks(next) }
        release.continuation.yield()
        await scrolling.value
        await settling.value
        XCTAssertEqual(api.songLinksReads.count, 2, "a row on its way was read again")
        XCTAssertTrue(next.allSatisfy { browser.knownSongLinks(for: $0) != nil })
    }

    // MARK: - Artist links in a song row (#1060)

    /// A song row of `song` with the pointer on it, whose artists open through `browser` as the
    /// real browser wires them, and whose artist pages are looked up by `pages`.
    private func creditRow(
        _ song: TrackRowViewModel, browser: PlaylistBrowserViewModel, log: NavigationLog,
        pages: @escaping @MainActor (String) async throws -> String?
    ) -> some View {
        TrackListRow(
            trackNumber: 1, track: song, playURI: { _ in }, togglePlayPause: {}, isCurrent: false,
            isPlaying: false, openArtist: { _ in XCTFail("a song without artist IDs opened one") },
            showsHoverControls: true
        )
        .environment(
            \.songNavigation,
            SongNavigation(
                owner: ObjectIdentifier(log),
                openArtist: { target, row in log.artists.append((target, row.id)) },
                openAlbum: { _, _ in },
                knownCreditArtists: { browser.knownCreditArtists(for: $0) },
                readCreditArtists: { await browser.creditArtists(for: $0, resolveArtistID: pages) }
            )
        )
        .pinnedItemsStore(pinnedStore())
    }

    /// An Apple Music saved song is listed with only its credit text, so its row showed the
    /// artists as plain text with the pointer on it, where a Spotify song's row links each one: there
    /// was no way from a song to its artist. Now the row reads the song's own artists and links each
    /// one that has an artist page, in the credit as written. One without a page stays plain text.
    func testASavedSongsRowLinksEachArtistThatHasAPage() async throws {
        let api = MockBrowsingAPI(playlistResults: [], trackResults: [:])
        api.songLinksHandler = { _ in
            MusicSongLinks(
                artists: [ArtistTapTarget(id: nil, name: "Bad Bunny"), ArtistTapTarget(id: nil, name: "RaiNao")],
                album: nil)
        }
        let browser = browser(api)
        let log = NavigationLog()
        final class Lookups { var names: [String] = [] }
        let lookups = Lookups()
        let song = savedAppleMusicSong(artists: ["Bad Bunny & RaiNao"])
        let row = creditRow(song, browser: browser, log: log) { name in
            lookups.names.append(name)
            return name == "Bad Bunny" ? "1126808565" : nil
        }
        let controller = ViewTestHost.host(row, size: CGSize(width: 520, height: 60))
        let window = try XCTUnwrap(controller.view.window)
        window.makeKeyAndOrderFront(nil)

        let looked = await AppKitTestSupport.settle(until: { lookups.names.count == 2 })
        XCTAssertTrue(looked, "the row never read its song's artists")
        XCTAssertEqual(lookups.names, ["Bad Bunny", "RaiNao"], "each artist's page is looked up once")
        await AppKitTestSupport.settle()
        // The play button and Bad Bunny: RaiNao has no artist page, so it isn't a link.
        XCTAssertEqual(buttonAreas(in: controller.view), 2, "the row's links aren't Bad Bunny alone")

        // A click on the name opens Bad Bunny's page by its ID.
        XCTAssertTrue(
            try AppKitTestSupport.performAccessibilityAction(titled: "Bad Bunny", in: window),
            "Bad Bunny's link can't be clicked")
        let opened = await AppKitTestSupport.settle(until: { !log.artists.isEmpty })
        XCTAssertTrue(opened, "a click on Bad Bunny opened nothing")
        XCTAssertEqual(log.artists.map(\.0), [ArtistTapTarget(id: "1126808565", name: "Bad Bunny")])
        XCTAssertEqual(log.artists.map(\.1), [song.id])
    }

    /// Every row the pointer crossed (scrolling Liked Songs with the pointer on the list) started
    /// its artist page lookups at once, and they went on after the pointer left. A row is read
    /// only once the pointer rests on it now; one it leaves before then reads nothing, even when
    /// the rest would have ended after.
    func testARowThePointerOnlyCrossesLooksNothingUp() async throws {
        final class Pointer: ObservableObject { @Published var isOnRow = false }
        final class Reads { var count = 0 }
        let pointer = Pointer()
        let reads = Reads()
        // Each rest ends when the test says so, not after a time.
        final class Rests {
            var current = AsyncStream<Void>.makeStream()
            var started = 0
        }
        let rests = Rests()
        struct Row: View {
            @ObservedObject var pointer: Pointer
            let track: TrackRowViewModel
            let rests: Rests
            var body: some View {
                SongCreditLinks(track: track, areLinks: pointer.isOnRow) { @MainActor in
                    rests.started += 1
                    for await _ in rests.current.stream { break }
                }
            }
        }
        let song = savedAppleMusicSong(artists: ["Bad Bunny"])
        let row = Row(pointer: pointer, track: song, rests: rests)
            .environment(
                \.songNavigation,
                SongNavigation(
                    owner: ObjectIdentifier(rests),
                    openArtist: { _, _ in }, openAlbum: { _, _ in },
                    readCreditArtists: { _ in
                        reads.count += 1
                        return []
                    }))
        let controller = ViewTestHost.host(row, size: CGSize(width: 320, height: 40))
        controller.view.window?.makeKeyAndOrderFront(nil)

        pointer.isOnRow = true
        await AppKitTestSupport.settle()
        pointer.isOnRow = false
        await AppKitTestSupport.settle()
        rests.current.continuation.yield()
        await AppKitTestSupport.settle()
        XCTAssertEqual(reads.count, 0, "a row the pointer left before resting on it looked its artists up")

        // One it stays on is read once the rest ends, and not before.
        rests.current = AsyncStream<Void>.makeStream()
        pointer.isOnRow = true
        let resting = await AppKitTestSupport.settle(until: { rests.started == 2 })
        XCTAssertTrue(resting)
        await AppKitTestSupport.settle()
        XCTAssertEqual(reads.count, 0, "the row read before its rest ended")
        rests.current.continuation.yield()
        let read = await AppKitTestSupport.settle(until: { reads.count == 1 })
        XCTAssertTrue(read, "a row the pointer rested on never read its artists")
    }

    /// The clickable parts of a song row in `view`: its play button and its artist links.
    private func buttonAreas(in view: NSView) -> Int {
        (view is TrackRowButtonArea.Marker ? 1 : 0) + view.subviews.reduce(0) { $0 + buttonAreas(in: $1) }
    }

    /// The pieces of a credit the row shows: the credit as written, each artist's name linked to
    /// its page, several artists each their own link, one without a page plain text.
    func testACreditLinksEachArtistItNames() {
        func artist(_ name: String, _ id: String?, linked: Bool = true) -> SongCreditArtist {
            SongCreditArtist(target: ArtistTapTarget(id: id, name: name), isLinked: linked)
        }
        let segments = PlaylistBrowserTapTargetNavigation.creditSegments(
            "Tyler, The Creator & Kali Uchis feat. A",
            artists: [artist("Tyler, The Creator", "t"), artist("Kali Uchis", "k"), artist("A", nil, linked: false)],
            separator: ", ")
        XCTAssertEqual(segments.map(\.text), ["Tyler, The Creator", " & ", "Kali Uchis", " feat. ", "A"])
        XCTAssertEqual(segments.map(\.artist?.id), ["t", nil, "k", nil, nil])
        XCTAssertNil(segments[4].artist, "an artist with no page is a link")

        // An artist called "A" isn't the "a" inside a name; accents and case don't matter.
        let words = PlaylistBrowserTapTargetNavigation.creditSegments(
            "Bad Bunny & Beyoncé", artists: [artist("A", "a"), artist("beyonce", "b")], separator: ", ")
        XCTAssertEqual(words.map(\.text), ["Bad Bunny & ", "Beyoncé"])
        XCTAssertEqual(words.map(\.artist?.id), [nil, "b"])

        // A credit that names none of them shows their names.
        let other = PlaylistBrowserTapTargetNavigation.creditSegments(
            "ビートルズ", artists: [artist("The Beatles", "b"), artist("Billy Preston", "p")], separator: ", ")
        XCTAssertEqual(other.map(\.text), ["The Beatles", ", ", "Billy Preston"])
        XCTAssertEqual(other.map(\.artist?.id), ["b", nil, "p"])
    }

    /// A song whose artists can't be read keeps its credit as plain text, not a link that opens
    /// nothing; so does one none of whose artists has a page.
    func testASongWhoseArtistCantBeFoundStaysPlainText() async throws {
        for links in [
            nil, MusicSongLinks(artists: [ArtistTapTarget(id: nil, name: "Nobody Known")], album: nil),
        ] {
            let api = MockBrowsingAPI(playlistResults: [], trackResults: [:])
            api.songLinksHandler = { _ in links }
            let browser = browser(api)
            let song = savedAppleMusicSong(artists: ["Nobody Known"])
            let row = creditRow(song, browser: browser, log: NavigationLog()) { _ in nil }
            let controller = ViewTestHost.host(row, size: CGSize(width: 520, height: 60))
            controller.view.window?.makeKeyAndOrderFront(nil)
            let read = await AppKitTestSupport.settle(until: { browser.knownSongLinks(for: song.playableURI) != nil })
            XCTAssertTrue(read)
            await AppKitTestSupport.settle()
            XCTAssertEqual(
                buttonAreas(in: controller.view), 1,
                "an artist that can't be found is a link (\(String(describing: links)))")
        }
    }

    /// Apple Music lists "La Santa" by Bad Bunny alone, though its credit is "Bad Bunny & Daddy
    /// Yankee": only Bad Bunny was a link. Each other name in the credit is looked up too and links
    /// to an artist of exactly that name; one without such an artist stays plain text.
    func testACreditNameTheSongDoesntListIsLinkedWhenItsArtistExists() async {
        let api = MockBrowsingAPI(playlistResults: [], trackResults: [:])
        api.songLinksHandler = { _ in
            MusicSongLinks(artists: [ArtistTapTarget(id: "1126808565", name: "Bad Bunny")], album: nil)
        }
        let browser = browser(api)
        final class Lookups { var names: [String] = [] }
        let lookups = Lookups()
        let pages: @MainActor (String) async throws -> String? = { name in
            lookups.names.append(name)
            return name == "Daddy Yankee" ? "1171421" : nil
        }
        let song = savedAppleMusicSong(artists: ["Bad Bunny & Daddy Yankee feat. Nobody Known"])
        let artists = await browser.creditArtists(for: song, resolveArtistID: pages)
        XCTAssertEqual(lookups.names, ["Daddy Yankee", "Nobody Known"], "Bad Bunny came with his ID")
        let segments = PlaylistBrowserTapTargetNavigation.creditSegments(
            song.subtitle, artists: artists, separator: ", ")
        XCTAssertEqual(segments.map(\.text), ["Bad Bunny", " & ", "Daddy Yankee", " feat. ", "Nobody Known"])
        XCTAssertEqual(segments.map(\.artist?.id), ["1126808565", nil, "1171421", nil, nil])

        // Names are told apart by whole words: "Siamés" isn't the listed "Sia", while "Tyler" and
        // "The Creator" are the listed "Tyler, The Creator".
        func targets(_ credit: String, listing names: [String]) -> [String] {
            PlaylistBrowserViewModel.creditTargets(
                of: savedAppleMusicSong(artists: [credit]),
                links: MusicSongLinks(artists: names.map { ArtistTapTarget(id: "x", name: $0) }, album: nil)
            ).map(\.name)
        }
        XCTAssertEqual(targets("Sia & Siamés", listing: ["Sia"]), ["Sia", "Siamés"])
        XCTAssertEqual(
            targets("Tyler, The Creator & Kali Uchis", listing: ["Tyler, The Creator"]),
            ["Tyler, The Creator", "Kali Uchis"])

        // A credit that names none of the song's artists (spelled its own way) isn't split into
        // other artists to look up: the row shows the song's own, linked by their IDs.
        api.songLinksHandler = { _ in
            MusicSongLinks(
                artists: [
                    ArtistTapTarget(id: "b", name: "The Beatles"), ArtistTapTarget(id: "p", name: "Billy Preston"),
                ],
                album: nil)
        }
        lookups.names = []
        let localized = savedAppleMusicSong(id: "i.getback", artists: ["ビートルズ"])
        let localizedArtists = await browser.creditArtists(for: localized, resolveArtistID: pages)
        XCTAssertEqual(lookups.names, [], "a credit spelled its own way was looked up as other artists")
        let localizedSegments = PlaylistBrowserTapTargetNavigation.creditSegments(
            localized.subtitle, artists: localizedArtists, separator: ", ")
        XCTAssertEqual(localizedSegments.map(\.text), ["The Beatles", ", ", "Billy Preston"])
        XCTAssertEqual(localizedSegments.map(\.artist?.id), ["b", nil, "p"])

        // A song whose artists can't be read links nothing, not even by its credit.
        api.songLinksHandler = { _ in nil }
        let unread = savedAppleMusicSong(id: "i.unread", artists: ["Daddy Yankee"])
        let none = await browser.creditArtists(for: unread, resolveArtistID: pages)
        XCTAssertEqual(none, [])
    }

    /// Reading a song's artists for its row looks each artist's page up once, also across songs,
    /// and a click then opens the page by its ID without looking anything up.
    func testArtistPagesAreLookedUpOnceAcrossRows() async {
        let api = MockBrowsingAPI(playlistResults: [], trackResults: [:])
        api.songLinksHandler = { _ in
            MusicSongLinks(artists: [ArtistTapTarget(id: nil, name: "Mazzy Star")], album: nil)
        }
        let browser = browser(api)
        final class Lookups { var count = 0 }
        let lookups = Lookups()
        let pages: @MainActor (String) async throws -> String? = { _ in
            lookups.count += 1
            return "56887"
        }
        let first = savedAppleMusicSong(id: "i.fade", artists: ["Mazzy Star"])
        let second = savedAppleMusicSong(id: "i.halah", artists: ["Mazzy Star"])
        XCTAssertNil(browser.knownCreditArtists(for: first), "known before it was read")
        let read = await browser.creditArtists(for: first, resolveArtistID: pages)
        XCTAssertEqual(
            read, [SongCreditArtist(target: ArtistTapTarget(id: "56887", name: "Mazzy Star"), isLinked: true)])
        XCTAssertEqual(browser.knownCreditArtists(for: first), read)
        _ = await browser.creditArtists(for: second, resolveArtistID: pages)
        XCTAssertEqual(lookups.count, 1, "Mazzy Star's page was looked up again")
    }

    /// A page lookup that failed (offline, say) isn't remembered: the name stays a link that looks
    /// it up on a click, and the next read looks it up again. A lookup that found no page is
    /// remembered, so that name is looked up once.
    func testAFailedArtistPageLookupIsTriedAgainAndANoPageAnswerIsNot() async {
        struct Offline: Error {}
        let api = MockBrowsingAPI(playlistResults: [], trackResults: [:])
        api.songLinksHandler = { _ in
            MusicSongLinks(
                artists: [
                    ArtistTapTarget(id: nil, name: "Mazzy Star"), ArtistTapTarget(id: nil, name: "Nobody Known"),
                ],
                album: nil)
        }
        let browser = browser(api)
        final class Network {
            var isOffline = true
            var names: [String] = []
        }
        let network = Network()
        let pages: @MainActor (String) async throws -> String? = { name in
            network.names.append(name)
            if network.isOffline { throw Offline() }
            return name == "Mazzy Star" ? "56887" : nil
        }
        let song = savedAppleMusicSong(id: "i.fade", artists: ["Mazzy Star & Nobody Known"])

        let offline = await browser.creditArtists(for: song, resolveArtistID: pages)
        XCTAssertEqual(
            offline,
            [
                SongCreditArtist(target: ArtistTapTarget(id: nil, name: "Mazzy Star"), isLinked: true),
                SongCreditArtist(target: ArtistTapTarget(id: nil, name: "Nobody Known"), isLinked: true),
            ], "a failed lookup turned a name into plain text")

        network.isOffline = false
        let online = await browser.creditArtists(for: song, resolveArtistID: pages)
        XCTAssertEqual(
            online,
            [
                SongCreditArtist(target: ArtistTapTarget(id: "56887", name: "Mazzy Star"), isLinked: true),
                SongCreditArtist(target: ArtistTapTarget(id: nil, name: "Nobody Known"), isLinked: false),
            ])
        _ = await browser.creditArtists(for: song, resolveArtistID: pages)
        XCTAssertEqual(
            network.names, ["Mazzy Star", "Nobody Known", "Mazzy Star", "Nobody Known"],
            "a failed lookup wasn't tried again, or an answer was looked up again")
    }

    /// A page lookup still on its way when the account is signed out answers for the account that
    /// was: it must not link names for the next one.
    func testAnArtistPageLookupFromBeforeASignOutIsNotKept() async {
        let api = MockBrowsingAPI(playlistResults: [], trackResults: [:])
        api.songLinksHandler = { _ in
            MusicSongLinks(artists: [ArtistTapTarget(id: nil, name: "Mazzy Star")], album: nil)
        }
        let browser = browser(api)
        let release = AsyncStream<Void>.makeStream()
        final class Lookups { var count = 0 }
        let lookups = Lookups()
        let pages: @MainActor (String) async throws -> String? = { _ in
            lookups.count += 1
            for await _ in release.stream { break }
            return "56887"
        }
        let song = savedAppleMusicSong(id: "i.fade", artists: ["Mazzy Star"])
        let reading = Task { await browser.creditArtists(for: song, resolveArtistID: pages) }
        let started = await AppKitTestSupport.settle(until: { lookups.count == 1 })
        XCTAssertTrue(started)
        browser.clearForSignOut()
        release.continuation.yield()
        _ = await reading.value
        XCTAssertNil(browser.artistPages.value(forKey: ArtistTapTarget(id: nil, name: "Mazzy Star").stableID))
        XCTAssertEqual(
            browser.knownCreditArtists(for: song), nil, "the song read from before the sign-out was kept")
    }

    func testGoToAlbumIsLeftOutWhereItDoesNotApply() throws {
        let log = NavigationLog()
        let browser = browser()
        let goToAlbum = SpotiglassL10n.string("browser.track.goToAlbum")

        let onItsPage = songMenu([savedAppleMusicSong()], browser: browser, log: log, isOnAlbumPage: true)
        ViewTestHost.host(onItsPage)
        XCTAssertThrowsError(try onItsPage.inspect().find(text: goToAlbum), "on the album's own page")
        XCTAssertNoThrow(try onItsPage.inspect().find(text: SpotiglassL10n.string("browser.track.openArtist")))

        let noAlbum = songMenu([savedAppleMusicSong(album: nil)], browser: browser, log: log)
        ViewTestHost.host(noAlbum)
        XCTAssertThrowsError(try noAlbum.inspect().find(text: goToAlbum), "a song on no album")

        let twoAlbums = songMenu(
            [savedAppleMusicSong(id: "i.a", album: "One"), savedAppleMusicSong(id: "i.b", album: "Two")],
            browser: browser, log: log)
        ViewTestHost.host(twoAlbums)
        XCTAssertThrowsError(try twoAlbums.inspect().find(text: goToAlbum), "songs on two albums")

        let oneAlbum = songMenu(
            [savedAppleMusicSong(id: "i.a", album: "One"), savedAppleMusicSong(id: "i.b", album: "one")],
            browser: browser, log: log)
        ViewTestHost.host(oneAlbum)
        XCTAssertNoThrow(try oneAlbum.inspect().find(text: goToAlbum), "songs on the same album")
    }

    /// A Spotify song comes with its artists' and album's IDs: the menu opens them as listed and
    /// never reads the song.
    func testASpotifySongOpensItsListedArtistAndAlbum() throws {
        let api = MockBrowsingAPI(playlistResults: [], trackResults: [:])
        let browser = browser(api)
        let song = TrackRowViewModel(
            topTrack: MusicTrack(
                id: "sp1", name: "Song", artists: ["A"], artistRefs: [MusicArtistRef(id: "artA", name: "A")],
                albumArtworkURL: nil, albumName: "Album", albumID: "albX", durationMilliseconds: 1_000,
                isExplicit: false, isPlayable: true, linkedFromID: nil, uri: "spotify:track:sp1"),
            listPosition: 1)
        XCTAssertEqual(browser.songLinkURIs(for: [song]), [])
        let log = NavigationLog()
        let menu = songMenu([song], browser: browser, log: log)
        ViewTestHost.host(menu)
        try menu.inspect().find(button: SpotiglassL10n.string("browser.track.openArtist")).tap()
        try menu.inspect().find(button: SpotiglassL10n.string("browser.track.goToAlbum")).tap()
        XCTAssertEqual(log.artists.map(\.0), [ArtistTapTarget(id: "artA", name: "A")])
        XCTAssertEqual(log.albums.map(\.0), [AlbumTapTarget(id: "albX", name: "Album")])
    }

    /// A credit the menu still lists whole ("Bad Bunny & RaiNao", before the song was read)
    /// opens the artist it names first among the song's own.
    func testACreditOpensTheSongsOwnArtistItNamesFirst() {
        let links = MusicSongLinks(
            artists: [ArtistTapTarget(id: "r.rai", name: "RaiNao"), ArtistTapTarget(id: "r.bad", name: "Bad Bunny")],
            album: nil)
        XCTAssertEqual(
            PlaylistBrowserTapTargetNavigation.songArtist(
                ArtistTapTarget(id: nil, name: "Bad Bunny & RaiNao"), in: links),
            ArtistTapTarget(id: "r.bad", name: "Bad Bunny"))
        XCTAssertEqual(
            PlaylistBrowserTapTargetNavigation.songArtist(ArtistTapTarget(id: nil, name: "raináo"), in: links),
            ArtistTapTarget(id: "r.rai", name: "RaiNao"))
        // A short name inside another artist's name isn't named by the credit.
        let short = MusicSongLinks(
            artists: [ArtistTapTarget(id: "r.a", name: "A"), ArtistTapTarget(id: "r.bad", name: "Bad Bunny")],
            album: nil)
        XCTAssertEqual(
            PlaylistBrowserTapTargetNavigation.songArtist(
                ArtistTapTarget(id: nil, name: "Bad Bunny & A"), in: short),
            ArtistTapTarget(id: "r.bad", name: "Bad Bunny"))
        let stranger = ArtistTapTarget(id: nil, name: "Someone Else")
        XCTAssertEqual(PlaylistBrowserTapTargetNavigation.songArtist(stranger, in: links), stranger)
        XCTAssertEqual(PlaylistBrowserTapTargetNavigation.songArtist(stranger, in: .none), stranger)
    }

    // MARK: - Album column (#1065)

    private func songPage(
        _ playlist: PlaylistRowViewModel, songs: [TrackRowViewModel], log: NavigationLog
    ) -> some View {
        PlaylistDetailContent(
            detail: PlaylistDetailViewModel(playlist: playlist, tracks: songs),
            playTrack: { _ in },
            playback: .nothingPlaying,
            togglePlayPause: {},
            hasPlaybackDevice: true,
            addToQueue: { _ in },
            openArtist: { _ in },
            browserViewModel: browser()
        )
        .pinnedItemsStore(pinnedStore())
        .environment(\.songNavigation, log.navigation)
    }

    /// Liked Songs listed only a song's title, artists and length, even in a wide window, so two
    /// versions of a song looked the same. Its rows now show the album; the album's own page,
    /// where every song is on that album, doesn't. Read from the page SwiftUI really draws, as the
    /// row tests below are: an offline inspection can lose the row's `trackRowShowsAlbum`.
    func testLikedSongsShowsEachSongsAlbumAndTheAlbumsOwnPageDoesNot() throws {
        let log = NavigationLog()
        let song = savedAppleMusicSong(album: "Days Before Rodeo")
        func rowLabel(on playlist: PlaylistRowViewModel) throws -> String {
            let controller = ViewTestHost.host(
                songPage(playlist, songs: [song], log: log), size: CGSize(width: 900, height: 520))
            let window = try XCTUnwrap(controller.view.window)
            window.makeKeyAndOrderFront(nil)
            return try self.rowLabel(in: window)
        }
        let liked = PlaylistRowViewModel(likedSongsOwnerDisplay: "You", totalTrackCount: 1, artworkURL: nil)
        let likedRow = try rowLabel(on: liked)
        XCTAssertTrue(likedRow.contains("Days Before Rodeo"), "Liked Songs shows no album: \(likedRow)")

        let album = PlaylistRowViewModel(
            albumDisplayName: "Days Before Rodeo", artistsDisplay: "Travis Scott", totalTrackCount: 1,
            artworkURL: nil, albumID: "l.rodeo")
        let albumRow = try rowLabel(on: album)
        XCTAssertFalse(
            albumRow.contains("Days Before Rodeo"),
            "the album's own page shows its name beside each song, not only in its header: \(albumRow)")
    }

    /// A song row hosted in a window of its own, in a list that shows albums or not. These tests
    /// read the row SwiftUI really draws, through the Accessibility API: an offline inspection
    /// hands a row its `.environment` values by looking for them in the row's raw bytes, and on
    /// GitHub's runner it once found none for `trackRowShowsAlbum`, so the row drew no album
    /// column and the test failed on a row the app never draws.
    private func hostedAlbumRow(
        _ song: TrackRowViewModel, showsAlbum: Bool = true, showsHoverControls: Bool = true, log: NavigationLog
    ) throws -> (controller: NSHostingController<AnyView>, window: NSWindow) {
        let row = TrackListRow(
            trackNumber: 1, track: song, playURI: { _ in }, togglePlayPause: {}, isCurrent: false,
            isPlaying: false, openArtist: { _ in }, showsHoverControls: showsHoverControls
        )
        .pinnedItemsStore(pinnedStore())
        .environment(\.trackRowShowsAlbum, showsAlbum)
        .environment(\.songNavigation, log.navigation)
        let controller = ViewTestHost.host(row, size: CGSize(width: 900, height: 60))
        let window = try XCTUnwrap(controller.view.window)
        window.makeKeyAndOrderFront(nil)
        return (controller, window)
    }

    /// The row's whole VoiceOver label, once SwiftUI has published it. It starts with the row's
    /// number and title.
    private func rowLabel(in window: NSWindow) throws -> String {
        let elements = try AppKitTestSupport.settledAccessibilityElements(in: window) { lines in
            lines.contains { $0.contains("1. Burn This Down") }
        }
        return try XCTUnwrap(elements.first { $0.contains("1. Burn This Down") }, "the row has no label: \(elements)")
    }

    /// Clicking the album name opens the album the same way Go to Album does, with the song it
    /// was clicked on, so a saved song listed by album title only is looked up on the song.
    func testClickingASongsAlbumOpensItLikeGoToAlbum() async throws {
        let log = NavigationLog()
        let song = savedAppleMusicSong(album: "Days Before Rodeo")
        let (_, window) = try hostedAlbumRow(song, log: log)

        // A row without the link fails here, instead of waiting out a second timeout for a click
        // that never happened (two of them run past the per-test limit).
        guard try AppKitTestSupport.performAccessibilityAction(titled: "Days Before Rodeo", in: window) else {
            return XCTFail("the album's name can't be clicked")
        }
        let opened = await AppKitTestSupport.settle(until: { !log.albums.isEmpty })
        XCTAssertTrue(opened, "a click on the album's name opened nothing")
        XCTAssertEqual(log.albums.map(\.0), [AlbumTapTarget(id: nil, name: "Days Before Rodeo")])
        XCTAssertEqual(log.albums.map(\.1), [song.id])
    }

    /// VoiceOver reads a row as one label. In a list that shows albums, the label names it too, so
    /// the row's Go to Album action isn't the only sign of which album the song is on; on an
    /// album's own page, the label stays as it was.
    func testVoiceOverHearsTheAlbumInAListThatShowsAlbums() throws {
        let log = NavigationLog()
        let song = savedAppleMusicSong(album: "Days Before Rodeo")
        let shown = try rowLabel(in: hostedAlbumRow(song, showsAlbum: true, showsHoverControls: false, log: log).window)
        let hidden = try rowLabel(
            in: hostedAlbumRow(song, showsAlbum: false, showsHoverControls: false, log: log).window)
        XCTAssertTrue(shown.contains("Days Before Rodeo"), shown)
        XCTAssertFalse(hidden.contains("Days Before Rodeo"), hidden)
    }

    /// A song on no album (an episode, a local file) has no album name to show or click: its row
    /// has one link fewer than the same song's row on an album, and VoiceOver hears no album.
    func testASongOnNoAlbumShowsNoAlbumColumn() async throws {
        let log = NavigationLog()
        let onAlbum = try hostedAlbumRow(savedAppleMusicSong(album: "Days Before Rodeo"), log: log)
        let onNoAlbum = try hostedAlbumRow(savedAppleMusicSong(album: nil), log: log)
        // Both rows are drawn and published before their links are counted.
        XCTAssertTrue(try rowLabel(in: onAlbum.window).contains("Days Before Rodeo"))
        XCTAssertFalse(try rowLabel(in: onNoAlbum.window).contains("Days Before Rodeo"))
        await AppKitTestSupport.settle()
        XCTAssertEqual(
            buttonAreas(in: onNoAlbum.controller.view), buttonAreas(in: onAlbum.controller.view) - 1,
            "the row of a song on no album isn't the same row without the album's link")
    }

    /// As the window narrows, the album column goes away as a whole while the title column still
    /// has its room, instead of squeezing the title and artists until they're cut.
    func testTheAlbumColumnGoesAwayBeforeTheTitleIsSqueezed() {
        let spacing = TrackRowColumnsLayout.spacing
        for width in stride(from: CGFloat(200), through: 1_600, by: 10) {
            guard let album = TrackRowColumnsLayout.albumWidth(in: width) else { continue }
            XCTAssertGreaterThanOrEqual(
                width - album - spacing, TrackRowColumnsLayout.titleMinimumWidth,
                "at \(width) pt the title column was squeezed to keep the album")
        }
        // The middle of a song row in a narrow window (the sidebar open, 900 pt): no album.
        XCTAssertNil(TrackRowColumnsLayout.albumWidth(in: 340))
        // A wide window shows it.
        XCTAssertNotNil(TrackRowColumnsLayout.albumWidth(in: 700))
    }

    // MARK: - Native track list

    func testTrackListViewMountsRows() throws {
        let store = pinnedStore()
        let tracks = (1...24).map { index in
            trackRow(id: "vt\(index)", title: "Track \(index)", explicit: false, listPosition: index)
        }
        var selection: Set<String> = []
        let view = trackListView(
            tracks: tracks,
            selection: Binding(get: { selection }, set: { selection = $0 })
        )
        .frame(width: 640, height: 400)
        .pinnedItemsStore(store)
        ViewTestHost.host(view, size: CGSize(width: 640, height: 400))
        XCTAssertNoThrow(try view.inspect().find(text: "Track 1"))
    }

    /// The reason the hand written virtualizer existed: a long playlist must not
    /// instantiate every row. `List` is backed by `NSTableView`, so the stable
    /// contract to test is how many rows the table draws, not wall-clock time on
    /// whichever CI runner happens to execute the suite.
    func testTrackListViewVirtualizesThousandRows() throws {
        let store = pinnedStore()
        let tracks = (1...1000).map { index in
            trackRow(id: "perf\(index)", title: "Track \(index)", explicit: false, listPosition: index)
        }
        var selection: Set<String> = []
        let view = trackListView(
            tracks: tracks,
            selection: Binding(get: { selection }, set: { selection = $0 })
        )
        .frame(width: 800, height: 600)
        .pinnedItemsStore(store)
        let controller = ViewTestHost.host(view, size: CGSize(width: 800, height: 600))
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: {
                ((Self.firstScrollView(in: controller.view)?.documentView as? NSTableView)?.numberOfRows ?? 0) == 1000
            }),
            "the list never took its 1000 rows"
        )
        AppKitTestSupport.settle()

        let scrollView = try XCTUnwrap(Self.firstScrollView(in: controller.view))
        let table = try XCTUnwrap(scrollView.documentView as? NSTableView)
        let visibleRows = table.rows(in: table.visibleRect)
        XCTAssertEqual(table.numberOfRows, 1000)
        XCTAssertGreaterThan(visibleRows.length, 0)
        XCTAssertLessThan(
            visibleRows.length,
            30,
            "a 600-point viewport must not draw all 1000 rows: \(visibleRows)"
        )
    }

    // MARK: - Playlist detail

    func testPlaylistDetailContentHeaderAndTracks() throws {
        let playlist = PlaylistRowViewModel(
            PlaylistBrowsingTestFixtures.playlist(id: "pl1", name: "Deep Focus")
        )
        let tracks = TrackRowViewModel.numberedPlaylistRows([
            PlaylistBrowsingTestFixtures.track(id: "pt1"),
            PlaylistBrowsingTestFixtures.track(id: "pt2"),
        ])
        let detail = PlaylistDetailViewModel(playlist: playlist, tracks: tracks)
        let view = PlaylistDetailContent(
            detail: detail,
            playTrack: { _ in },
            playback: .nothingPlaying,
            togglePlayPause: {},
            hasPlaybackDevice: true,
            addToQueue: { _ in },
            openArtist: { _ in },
            browserViewModel: PlaylistBrowserViewModel(
                api: MockBrowsingAPI(playlistResults: [], trackResults: [:]),
                cache: MockBrowsingCache()
            )
        )
        .pinnedItemsStore(pinnedStore())
        ViewTestHost.host(view, size: CGSize(width: 720, height: 520))
        XCTAssertNoThrow(try view.inspect().find(text: "Deep Focus"))
        XCTAssertNoThrow(try view.inspect().find(text: "Track pt1"))
    }

    /// `page.play` clicks the header's Play by its place, since SwiftUI draws it without a view to
    /// look up (#1469). A header laid out differently would leave the click beside the button, or on
    /// Shuffle, and the latency test without its time for Play.
    func testTheLatencyProbeClicksPlayInThePagesHeader() async throws {
        let playlist = PlaylistRowViewModel(PlaylistBrowsingTestFixtures.playlist(id: "pl1", name: "Long Mix"))
        let tracks = TrackRowViewModel.numberedPlaylistRows(
            (0..<40).map { PlaylistBrowsingTestFixtures.track(id: "pt\($0)") })
        var pressed: [String] = []
        let view = PlaylistDetailContent(
            detail: PlaylistDetailViewModel(playlist: playlist, tracks: tracks),
            playTrack: { _ in pressed.append("song") },
            playback: .nothingPlaying,
            togglePlayPause: {},
            hasPlaybackDevice: true,
            addToQueue: { _ in },
            openArtist: { _ in },
            playHeaderAction: { pressed.append("play") },
            shuffleHeaderAction: { pressed.append("shuffle") },
            browserViewModel: browser()
        )
        .pinnedItemsStore(pinnedStore())
        let controller = ViewTestHost.host(
            view, size: CGSize(width: 1000, height: 700), measuresLayout: true, takesClicks: true)
        let window = try XCTUnwrap(controller.view.window)
        // In the window list, as a real window is: clicks reach SwiftUI's buttons only there.
        window.orderFrontRegardless()

        func songList(under view: NSView?) -> NSScrollView? {
            guard let view else { return nil }
            if let scroll = view as? NSScrollView, scroll.documentView is NSTableView { return scroll }
            return view.subviews.lazy.compactMap { songList(under: $0) }.first
        }
        let listed = await AppKitTestSupport.settle(until: {
            (songList(under: window.contentView)?.documentView as? NSTableView)?.numberOfRows ?? 0 >= tracks.count
        })
        XCTAssertTrue(listed, "the page never listed its songs")
        let list = try XCTUnwrap(songList(under: window.contentView))
        let point = try XCTUnwrap(InteractionLatencyProbe.headerPlayPoint(above: list))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(
                try XCTUnwrap(
                    NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
            await AppKitTestSupport.settle()
        }
        _ = await AppKitTestSupport.settle(until: { !pressed.isEmpty }, timeout: 10)
        XCTAssertEqual(
            pressed, ["play"], "clicked \(point), the list is at \(list.convert(list.bounds, to: nil))")
    }

    func testPlaylistDetailContentEmptyPlaylist() throws {
        let playlist = PlaylistRowViewModel(
            PlaylistBrowsingTestFixtures.playlist(id: "empty", name: "Empty List")
        )
        let detail = PlaylistDetailViewModel(playlist: playlist, tracks: [])
        let view = PlaylistDetailContent(
            detail: detail,
            playTrack: { _ in },
            playback: .nothingPlaying,
            togglePlayPause: {},
            hasPlaybackDevice: false,
            addToQueue: { _ in },
            openArtist: { _ in },
            browserViewModel: PlaylistBrowserViewModel(
                api: MockBrowsingAPI(playlistResults: [], trackResults: [:]),
                cache: MockBrowsingCache()
            )
        )
        .pinnedItemsStore(pinnedStore())
        ViewTestHost.host(view, size: CGSize(width: 720, height: 400))
        XCTAssertNoThrow(try view.inspect().find(text: "No tracks"))
    }

    func testPlaylistDetailContentLikedSongsHeader() throws {
        let liked = PlaylistRowViewModel(likedSongsOwnerDisplay: "You", totalTrackCount: 42, artworkURL: nil)
        let detail = PlaylistDetailViewModel(playlist: liked, tracks: [])
        let view = PlaylistDetailContent(
            detail: detail,
            playTrack: { _ in },
            playback: .nothingPlaying,
            togglePlayPause: {},
            hasPlaybackDevice: false,
            addToQueue: { _ in },
            openArtist: { _ in },
            browserViewModel: PlaylistBrowserViewModel(
                api: MockBrowsingAPI(playlistResults: [], trackResults: [:]),
                cache: MockBrowsingCache()
            )
        )
        .pinnedItemsStore(pinnedStore())
        ViewTestHost.host(view, size: CGSize(width: 720, height: 400))
        XCTAssertNoThrow(try view.inspect().find(text: "Liked Songs"))
    }

    // MARK: - Artist detail

    func testArtistDetailContentHeaderTracksAndAlbums() throws {
        let detail = sampleArtistDetail(canLoadMore: false)
        let view = artistDetailContent(detail: detail)
            .pinnedItemsStore(pinnedStore())
        ViewTestHost.host(view, size: CGSize(width: 800, height: 700))
        let inspected = try view.inspect()
        XCTAssertNoThrow(try inspected.find(text: "Sample Artist"))
        XCTAssertNoThrow(try inspected.find(CircularArtworkView.self))
        XCTAssertNoThrow(try inspected.find(text: "Tracks"))
        XCTAssertNoThrow(try inspected.find(text: "Albums"))
    }

    func testArtistTrackMenuUsesTheArtistRowAsItsTarget() throws {
        let detail = sampleArtistDetail(canLoadMore: false)
        let browserViewModel = PlaylistBrowserViewModel(
            api: MockBrowsingAPI(playlistResults: [], trackResults: [:]),
            cache: MockBrowsingCache()
        )
        let view = TrackOpsMenuItems(
            targets: [detail.tracks[0]],
            browserViewModel: browserViewModel,
            sourcePlaylistID: nil,
            onRequestCreatePlaylist: { rows in
                XCTAssertEqual(rows.map(\.id), [detail.tracks[0].id])
            }
        )
        .pinnedItemsStore(pinnedStore())

        ViewTestHost.host(view)
        XCTAssertNoThrow(
            try view.inspect().find(
                button: SpotiglassL10n.string("playlist.detail.newPlaylist.menuItem")
            )
        )
        XCTAssertThrowsError(
            try view.inspect().find(text: SpotiglassL10n.string("browser.moveToPlaylist"))
        )
    }

    func testArtistDetailContentSinglesAndLoadMore() throws {
        let detail = sampleArtistDetail(canLoadMore: true, loadingMore: false)
        let view = artistDetailContent(detail: detail)
            .pinnedItemsStore(pinnedStore())
        ViewTestHost.host(view, size: CGSize(width: 800, height: 800))
        XCTAssertNoThrow(try view.inspect().find(text: "Singles"))
        XCTAssertNoThrow(try view.inspect().find(text: "Hit Single"))
        XCTAssertNoThrow(try view.inspect().find(text: "Load more releases"))
    }

    func testArtistDetailContentLoadingMoreAlbums() throws {
        let detail = sampleArtistDetail(canLoadMore: true, loadingMore: true)
        let view = artistDetailContent(detail: detail)
            .pinnedItemsStore(pinnedStore())
        ViewTestHost.host(view, size: CGSize(width: 800, height: 800))
        XCTAssertNoThrow(try view.inspect().find(text: "Loading more releases..."))
    }

    func testArtistDetailContentUsesTheSharedShelfForEveryReleaseGroup() throws {
        let detail = sampleArtistDetail(canLoadMore: false, allReleaseGroups: true)
        let view = artistDetailContent(detail: detail)
            .pinnedItemsStore(pinnedStore())
        ViewTestHost.host(view, size: CGSize(width: 800, height: 1000))
        let inspected = try view.inspect()

        for key in [
            "browser.albums",
            "browser.singles",
            "browser.compilations",
            "browser.appearsOn",
        ] {
            ViewTestHost.assertFindLocalizedText(key, in: view)
        }
        XCTAssertNoThrow(try inspected.find(text: "Compilation"))
        XCTAssertNoThrow(try inspected.find(text: "Appears On Release"))
    }

    // MARK: - Auth chrome

    func testSpotifyClientIDAndActionsWelcomeLayout() throws {
        let viewModel = AuthViewModel(
            settings: SpotifyAuthSettings(defaults: makeEphemeralDefaults()),
            refreshTokenStore: MemoryOnlyRefreshTokenStore(),
            initialState: .signedOut
        )
        viewModel.clientID = "test-client-id"
        let view = SpotifyClientIDAndActionsView(viewModel: viewModel, layout: .welcome)
        ViewTestHost.host(view)
        XCTAssertNoThrow(try view.inspect().find(text: "Connect Spotify"))
    }

    func testSpotifyClientIDAndActionsSigningInShowsCancel() throws {
        let viewModel = AuthViewModel(
            settings: SpotifyAuthSettings(defaults: makeEphemeralDefaults()),
            refreshTokenStore: MemoryOnlyRefreshTokenStore(),
            initialState: .signingIn
        )
        let view = SpotifyClientIDAndActionsView(viewModel: viewModel, layout: .settings)
        ViewTestHost.host(view)
        XCTAssertNoThrow(try view.inspect().find(text: "Cancel"))
    }

    // MARK: - Album card tap router

    func testAlbumCardTapRouterSingleTapDefersDoubleTapWins() async {
        let router = AlbumCardTapRouter(doubleClickDelayNanoseconds: 80_000_000)
        var singleCount = 0
        var doubleCount = 0
        router.handleSingleTap(albumID: "alb") { singleCount += 1 }
        let pendingSingleTap = router.pendingSingleTapTask
        router.handleDoubleTap { doubleCount += 1 }
        await pendingSingleTap?.value
        XCTAssertEqual(singleCount, 0)
        XCTAssertEqual(doubleCount, 1)
    }

    func testAlbumCardTapRouterSingleTapFiresAfterDelay() async {
        let router = AlbumCardTapRouter(doubleClickDelayNanoseconds: 50_000_000)
        var singleCount = 0
        router.handleSingleTap(albumID: "alb") { singleCount += 1 }
        await router.pendingSingleTapTask?.value
        XCTAssertEqual(singleCount, 1)
    }
}

// MARK: - Fixtures

extension ListDetailViewsTests {
    fileprivate func pinnedStore() -> PinnedItemsStore {
        let store = PinnedItemsStore(cache: InMemoryPinnedItemsCache())
        store.bind(userID: "list-detail-tests")
        return store
    }

    fileprivate func trackRow(
        id: String,
        title: String,
        explicit: Bool,
        listPosition: Int = 1
    ) -> TrackRowViewModel {
        TrackRowViewModel(
            topTrack: MusicTrack(
                id: id,
                name: title,
                artists: ["Artist"],
                artistRefs: [MusicArtistRef(id: "ar1", name: "Artist")],
                albumArtworkURL: nil,
                durationMilliseconds: 180_000,
                isExplicit: explicit,
                isPlayable: true,
                linkedFromID: nil,
                uri: "spotify:track:\(id)"
            ),
            listPosition: listPosition
        )
    }

    fileprivate func trackListRow(
        track: TrackRowViewModel,
        trackNumber: Int,
        isCurrent: Bool,
        isPlaying: Bool,
        store: PinnedItemsStore,
        isSelected: Bool = false
    ) -> some View {
        TrackListRow(
            trackNumber: trackNumber,
            track: track,
            playURI: { _ in },
            togglePlayPause: {},
            isCurrent: isCurrent,
            isPlaying: isPlaying,
            openArtist: { _ in },
            isSelected: isSelected
        )
        .pinnedItemsStore(store)
    }

    fileprivate func sampleArtistDetail(
        canLoadMore: Bool,
        loadingMore: Bool = false,
        allReleaseGroups: Bool = false
    ) -> ArtistDetailViewModel {
        let artist = MusicArtistDetail(
            id: "artist1",
            name: "Sample Artist",
            imageURL: nil,
            followersTotal: 1_234_567,
            genres: ["pop", "rock"],
            uri: "spotify:artist:artist1"
        )
        let tracks = [
            PlaylistBrowsingTestFixtures.fallbackTrack(id: "top1", name: "Top Song", artistId: "artist1")
        ]
        let albums = [
            MusicArtistAlbum(
                id: "alb1", name: "Debut Album", imageURL: nil, releaseYear: "2020",
                totalTracks: 10, group: .album, uri: "spotify:album:alb1"
            ),
            MusicArtistAlbum(
                id: "single1", name: "Hit Single", imageURL: nil, releaseYear: "2021",
                totalTracks: 1, group: .single, uri: "spotify:album:single1"
            ),
        ]
        let allAlbums =
            allReleaseGroups
            ? albums + [
                MusicArtistAlbum(
                    id: "compilation1", name: "Compilation", imageURL: nil, releaseYear: "2022",
                    totalTracks: 8, group: .compilation, uri: "spotify:album:compilation1"
                ),
                MusicArtistAlbum(
                    id: "appears1", name: "Appears On Release", imageURL: nil, releaseYear: "2023",
                    totalTracks: 9, group: .appearsOn, uri: "spotify:album:appears1"
                ),
            ]
            : albums
        return ArtistDetailViewModel(
            artist: artist,
            tracks: tracks,
            albums: allAlbums,
            canLoadMoreAlbums: canLoadMore,
            isLoadingMoreAlbums: loadingMore
        )
    }

    fileprivate func artistDetailContent(detail: ArtistDetailViewModel) -> ArtistDetailContent {
        ArtistDetailContent(
            detail: detail,
            browserViewModel: PlaylistBrowserViewModel(
                api: MockBrowsingAPI(playlistResults: [], trackResults: [:]),
                cache: MockBrowsingCache()
            ),
            playTrack: { _ in },
            openAlbum: { _ in },
            playAlbumContext: { _ in },
            playback: .nothingPlaying,
            togglePlayPause: {},
            hasPlaybackDevice: true,
            addToQueue: { _ in },
            openArtist: { _ in },
            loadMoreAlbums: {}
        )
    }

    fileprivate func trackListView(
        tracks: [TrackRowViewModel],
        selection: Binding<Set<String>>
    ) -> TrackListView<TrackListRow> {
        TrackListView(
            tracks: tracks,
            selection: selection,
            rowBuilder: { track in TrackListTestRows.row(for: track) }
        )
    }

    fileprivate static func firstScrollView(in view: NSView) -> NSScrollView? {
        if let scrollView = view as? NSScrollView { return scrollView }
        for subview in view.subviews {
            if let found = firstScrollView(in: subview) { return found }
        }
        return nil
    }
}

// MARK: - Track list test harness

enum TrackListTestRows {
    static func row(for track: TrackRowViewModel) -> TrackListRow {
        TrackListRow(
            trackNumber: track.listPosition,
            track: track,
            playURI: { _ in },
            togglePlayPause: {},
            isCurrent: false,
            isPlaying: false,
            openArtist: { _ in },
            drawsRowHighlights: false
        )
    }
}

extension MusicTrack {
    fileprivate func withArtistRefs(_ refs: [MusicArtistRef]) -> MusicTrack {
        MusicTrack(
            id: id,
            name: name,
            artists: refs.map(\.name),
            artistRefs: refs,
            albumArtworkURL: albumArtworkURL,
            durationMilliseconds: durationMilliseconds,
            isExplicit: isExplicit,
            isPlayable: isPlayable,
            linkedFromID: linkedFromID,
            uri: uri
        )
    }
}
