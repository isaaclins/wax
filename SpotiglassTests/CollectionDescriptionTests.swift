import SwiftUI
import ViewInspector
import XCTest

@testable import Spotiglass

/// A playlist's description and an album's notes in the page's header (#1178).
final class CollectionDescriptionTextTests: XCTestCase {
    /// Spotify sends descriptions as HTML: links to other playlists and escaped characters, as in
    /// its own editorial playlists.
    func testSpotifysHTMLReadsAsPlainText() {
        let raw =
            "Chill beats to study to. Also try <a href=\"spotify:playlist:37i9dQZF1DX8Uebhn9wzrS\">Chill Lofi Study Beats</a> &amp; "
            + "<a href=spotify:playlist:37i9dQZF1DWWQRwui0ExPn>Lo-Fi Beats</a>. It&#x27;s &quot;the&quot; one &#8212; enjoy."
        XCTAssertEqual(
            CollectionDescriptionText.plain(raw),
            "Chill beats to study to. Also try Chill Lofi Study Beats & Lo-Fi Beats. It's \"the\" one \u{2014} enjoy."
        )
    }

    /// Text the owner typed that only looks like a tag stays: it arrives escaped.
    func testEscapedBracketsStayAsTyped() {
        XCTAssertEqual(CollectionDescriptionText.plain("songs i &lt;3 &amp;&amp; more"), "songs i <3 && more")
        XCTAssertEqual(CollectionDescriptionText.plain("R&B, no entity & still fine"), "R&B, no entity & still fine")
        XCTAssertEqual(CollectionDescriptionText.plain("&bogus; stays"), "&bogus; stays")
    }

    /// Apple Music sends what the user typed in Music unescaped: brackets that aren't a tag stay.
    func testUnescapedBracketsThatArentTagsStay() {
        XCTAssertEqual(CollectionDescriptionText.plain("songs i <3 > the rest"), "songs i <3 > the rest")
        XCTAssertEqual(CollectionDescriptionText.plain("1 < 2 and 3 > 2"), "1 < 2 and 3 > 2")
        XCTAssertEqual(CollectionDescriptionText.plain("<< mixtape >>"), "<< mixtape >>")
    }

    /// Apple's notes break their paragraphs with tags; the breaks stay, the tags go.
    func testNotesKeepTheirParagraphs() {
        let raw = "<i>Migration</i> is Bonobo's sixth album.<br /><br />  It was written   on tour.<br><br><br>Fin."
        XCTAssertEqual(
            CollectionDescriptionText.plain(raw),
            "Migration is Bonobo's sixth album.\n\nIt was written on tour.\n\nFin.")
    }

    /// A playlist without a description looks as before: no text, so no empty line.
    func testBlankIsNone() {
        XCTAssertNil(CollectionDescriptionText.plain(nil))
        XCTAssertNil(CollectionDescriptionText.plain(""))
        XCTAssertNil(CollectionDescriptionText.plain("   \n "))
        XCTAssertNil(CollectionDescriptionText.plain("<a href=\"x\"></a>&nbsp;"))
    }

    /// Accents, umlauts and symbols written as named entities read as their characters, as in
    /// the playlists of a French or German curator.
    func testNamedEntitiesBeyondTheBasicOnesRead() {
        XCTAssertEqual(
            CollectionDescriptionText.plain(
                "Caf&eacute; &bull; Gr&uuml;ezi &Ouml;sterreich &copy; 2026 &frac12; &euro;5"),
            "Caf\u{E9} \u{2022} Gr\u{FC}ezi \u{D6}sterreich \u{A9} 2026 \u{BD} \u{20AC}5")
        XCTAssertEqual(CollectionDescriptionText.plain("&Eacute;t&eacute; &AMP; &yuml;"), "\u{C9}t\u{E9} & \u{FF}")
    }
}

final class SpotifyPlaylistDescriptionTests: XCTestCase {
    func testReadsOnlyTheDescriptionField() async throws {
        let httpClient = QueueHTTPClient([
            .json(#"{"description": "Neon, highways &amp; 2 a.m."}"#)
        ])
        let client = SpotifyAPIClient(
            tokenProvider: StaticSpotifyAccessTokenProvider(token: "token"), httpClient: httpClient)

        let description = try await client.playlistDescription(playlistID: "playlist-1")

        XCTAssertEqual(description, "Neon, highways &amp; 2 a.m.")
        let url = try XCTUnwrap(httpClient.requests.first?.url)
        XCTAssertEqual(url.path, "/v1/playlists/playlist-1")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, "description")
    }

    /// Spotify lists each playlist with its description, so its page needs no request of its own.
    func testThePlaylistListCarriesTheDescription() async throws {
        let httpClient = QueueHTTPClient([
            .json(
                #"{"limit":50,"offset":0,"total":2,"items":[{"id":"a","name":"Deep Focus","description":"Long builds &amp; no words.","owner":{"id":"me"},"images":[],"items":{"total":3},"snapshot_id":"s"},{"id":"b","name":"Gym","description":"","owner":{"id":"me"},"images":[],"items":{"total":1},"snapshot_id":"s"}]}"#
            )
        ])
        let client = SpotifyAPIClient(
            tokenProvider: StaticSpotifyAccessTokenProvider(token: "token"), httpClient: httpClient)

        let playlists = try await client.currentUserPlaylists()

        XCTAssertEqual(playlists.map(\.description), ["Long builds &amp; no words.", ""])
    }

    /// Spotify answers a playlist without one with an empty string, or with null.
    func testNoDescriptionIsNone() async throws {
        let httpClient = QueueHTTPClient([.json(#"{"description": null}"#), .json(#"{"description": ""}"#)])
        let client = SpotifyAPIClient(
            tokenProvider: StaticSpotifyAccessTokenProvider(token: "token"), httpClient: httpClient)

        let first = try await client.playlistDescription(playlistID: "a")
        let second = try await client.playlistDescription(playlistID: "b")

        XCTAssertNil(CollectionDescriptionText.plain(first))
        XCTAssertNil(CollectionDescriptionText.plain(second))
    }
}

@MainActor
final class PlaylistPageDescriptionTests: XCTestCase {
    private func playlist(_ id: String) -> PlaylistRowViewModel {
        PlaylistRowViewModel(
            MusicPlaylistSummary(
                id: id, name: "Deep Focus", ownerID: "u", ownerName: "Isaac",
                imageURL: nil, trackCount: 3, snapshotID: "s1"))
    }

    private func album(_ id: String) -> PlaylistRowViewModel {
        PlaylistRowViewModel(
            albumDisplayName: "Migration", artistsDisplay: "Bonobo", totalTrackCount: 12, artworkURL: nil, albumID: id)
    }

    func testAPlaylistPageShowsItsDescriptionAsPlainText() async {
        let api = MockBrowsingAPI(playlistResults: [], trackResults: [:])
        api.descriptionHandler = { _ in "Long builds, no words. <a href=\"spotify:playlist:x\">More</a> &amp; less." }
        let viewModel = PlaylistBrowserViewModel(api: api, cache: MockBrowsingCache())

        await viewModel.loadDescription(for: playlist("deep-focus"))

        XCTAssertEqual(viewModel.collectionDescriptions.text(for: "deep-focus"), "Long builds, no words. More & less.")
    }

    func testAnAlbumPageShowsItsNotes() async {
        let api = MockBrowsingAPI(playlistResults: [], trackResults: [:])
        api.descriptionHandler = { $0 == "1225219991" ? "Bonobo's sixth album." : nil }
        let viewModel = PlaylistBrowserViewModel(api: api, cache: MockBrowsingCache())

        await viewModel.loadDescription(for: album("1225219991"))

        XCTAssertEqual(viewModel.collectionDescriptions.text(for: "1225219991"), "Bonobo's sixth album.")
    }

    /// Opening the page again shows the text from before at once, and the read that follows
    /// brings an edit made elsewhere; a description deleted elsewhere goes.
    func testReopeningReadsTheDescriptionAgain() async {
        let api = MockBrowsingAPI(playlistResults: [], trackResults: [:])
        var current: String? = "First words."
        api.descriptionHandler = { _ in current }
        let viewModel = PlaylistBrowserViewModel(api: api, cache: MockBrowsingCache())
        let page = playlist("deep-focus")

        await viewModel.loadDescription(for: page)
        current = "Edited in Spotify."
        await viewModel.loadDescription(for: page)
        XCTAssertEqual(viewModel.collectionDescriptions.text(for: "deep-focus"), "Edited in Spotify.")

        current = nil
        await viewModel.loadDescription(for: page)
        XCTAssertNil(viewModel.collectionDescriptions.text(for: "deep-focus"))
        XCTAssertEqual(api.descriptionReads, ["deep-focus", "deep-focus", "deep-focus"])
    }

    /// Offline, or the service answering an error: the page keeps what it showed.
    func testAFailedReadKeepsTheTextShown() async {
        struct Offline: Error {}
        let api = MockBrowsingAPI(playlistResults: [], trackResults: [:])
        var fails = false
        api.descriptionHandler = { _ in
            if fails { throw Offline() }
            return "Ship it before sunrise."
        }
        let viewModel = PlaylistBrowserViewModel(api: api, cache: MockBrowsingCache())
        let page = playlist("late-night")

        await viewModel.loadDescription(for: page)
        fails = true
        await viewModel.loadDescription(for: page)

        XCTAssertEqual(viewModel.collectionDescriptions.text(for: "late-night"), "Ship it before sunrise.")
    }

    /// Opened from the sidebar, Home or search, a Spotify playlist shows the description it was
    /// listed with and sends no request for it; one listed without any shows none.
    func testAListedDescriptionIsShownWithoutARequest() async throws {
        let api = MockBrowsingAPI(playlistResults: [], trackResults: [:])
        let viewModel = PlaylistBrowserViewModel(api: api, cache: MockBrowsingCache())
        let listed = PlaylistRowViewModel(
            MusicPlaylistSummary(
                id: "deep-focus", name: "Deep Focus", ownerID: "u", ownerName: "Isaac", imageURL: nil,
                trackCount: 3, snapshotID: "s1", description: "Long builds &amp; no words."))
        let listedWithout = PlaylistRowViewModel(
            MusicPlaylistSummary(
                id: "gym", name: "Gym", ownerID: "u", ownerName: "Isaac", imageURL: nil,
                trackCount: 3, snapshotID: "s1", description: ""))

        await viewModel.loadDescription(for: listed)
        await viewModel.loadDescription(for: listedWithout)

        XCTAssertEqual(viewModel.collectionDescriptions.text(for: "deep-focus"), "Long builds & no words.")
        XCTAssertNil(viewModel.collectionDescriptions.text(for: "gym"))
        XCTAssertEqual(api.descriptionReads, [])
    }

    /// #1183: a Spotify playlist's page is open while its description is edited, then deleted,
    /// in Spotify. Each refresh of the playlist list brings the new text, and the open page shows
    /// it without being opened again; a playlist no page showed gets nothing stored.
    func testAPlaylistListRefreshUpdatesTheOpenPage() async throws {
        func deepFocus(_ description: String) -> MusicPlaylistSummary {
            MusicPlaylistSummary(
                id: "deep-focus", name: "Deep Focus", ownerID: "u", ownerName: "Isaac", imageURL: nil,
                trackCount: 3, snapshotID: "s1", description: description)
        }
        let gym = MusicPlaylistSummary(
            id: "gym", name: "Gym", ownerID: "u", ownerName: "Isaac", imageURL: nil,
            trackCount: 3, snapshotID: "s1", description: "Push.")
        let api = MockBrowsingAPI(
            playlistResults: [
                .success([deepFocus("Long builds."), gym]),
                .success([deepFocus("Long builds &amp; no words."), gym]),
                .success([deepFocus(""), gym]),
            ],
            trackResults: [:])
        let viewModel = PlaylistBrowserViewModel(api: api, cache: MockBrowsingCache())
        await viewModel.load()
        // What the open page ran as it showed.
        let page = PlaylistRowViewModel(try XCTUnwrap(viewModel.playlistsByID["deep-focus"]))
        await viewModel.loadDescription(for: page)
        XCTAssertEqual(viewModel.collectionDescriptions.text(for: "deep-focus"), "Long builds.")

        await viewModel.refreshPlaylists()
        XCTAssertEqual(viewModel.collectionDescriptions.text(for: "deep-focus"), "Long builds & no words.")

        await viewModel.refreshPlaylists()
        XCTAssertNil(viewModel.collectionDescriptions.text(for: "deep-focus"), "deleted in Spotify")
        XCTAssertNil(viewModel.collectionDescriptions.text(for: "gym"), "no page showed it")
        XCTAssertEqual(api.descriptionReads, [])

        // Going back to the page as it was built before the refreshes shows the latest text.
        await viewModel.loadDescription(for: page)
        XCTAssertNil(viewModel.collectionDescriptions.text(for: "deep-focus"))
    }

    /// A description kept in the cache from before this existed is unknown, not none.
    func testACachedPlaylistFromBeforeHasNoListedDescription() throws {
        let old = #"{"id":"a","name":"Deep Focus","ownerID":"u","ownerName":"I","trackCount":3,"snapshotID":"s"}"#
        let summary = try JSONDecoder().decode(MusicPlaylistSummary.self, from: Data(old.utf8))
        XCTAssertNil(summary.description)
        let kept = try JSONDecoder().decode(
            MusicPlaylistSummary.self,
            from: try JSONEncoder().encode(summary.with(trackCount: 4).with(snapshotID: "t")))
        XCTAssertNil(kept.description)
        let listed = MusicPlaylistSummary(
            id: "a", name: "Deep Focus", ownerID: "u", ownerName: "I", imageURL: nil, trackCount: 3,
            snapshotID: "s", description: "Push.")
        XCTAssertEqual(
            try JSONDecoder().decode(MusicPlaylistSummary.self, from: try JSONEncoder().encode(listed.renamed("x")))
                .description,
            "Push.")
    }

    /// Liked Songs is the app's own list: nothing to read.
    func testLikedSongsReadsNoDescription() async {
        let api = MockBrowsingAPI(playlistResults: [], trackResults: [:])
        let viewModel = PlaylistBrowserViewModel(api: api, cache: MockBrowsingCache())

        await viewModel.loadDescription(
            for: PlaylistRowViewModel(likedSongsOwnerName: "Isaac", totalTrackCount: 3, artworkURL: nil))

        XCTAssertEqual(api.descriptionReads, [])
    }

    /// Another account's texts don't stay on after a sign-out.
    func testSigningOutForgetsTheTexts() async {
        let api = MockBrowsingAPI(playlistResults: [], trackResults: [:])
        api.descriptionHandler = { _ in "Push." }
        let viewModel = PlaylistBrowserViewModel(api: api, cache: MockBrowsingCache())
        await viewModel.loadDescription(for: playlist("gym"))

        viewModel.clearForSignOut()

        XCTAssertNil(viewModel.collectionDescriptions.text(for: "gym"))
    }
}

/// Pages that show no songs still show the playlist's description (#1178).
@MainActor
final class StatePageDescriptionTests: XCTestCase {
    override func tearDown() {
        ViewTestHost.tearDownAll()
        super.tearDown()
    }

    /// The report's other half: a playlist I follow in Spotify mode. Spotify won't list its songs
    /// (403), so the page is the locked one; the description came with the playlist list.
    func testAFollowedSpotifyPlaylistsLockedPageShowsItsDescription() async throws {
        let followed = MusicPlaylistSummary(
            id: "followed", name: "Someone Else's Mix", ownerID: "owner-id", ownerName: "Someone",
            imageURL: nil, trackCount: 30, snapshotID: "snap",
            description: "Late-night &amp; slow. <a href=\"spotify:user:someone\">Someone</a>'s picks.")
        let api = MockBrowsingAPI(
            playlistResults: [.success([followed])],
            trackResults: ["followed": [.failure(SpotifyAPIError.forbidden(message: "Forbidden", details: nil))]]
        )
        let viewModel = PlaylistBrowserViewModel(api: api, cache: MockBrowsingCache())
        await viewModel.load()
        await viewModel.selectPlaylist(id: "followed")
        guard case .error(let error) = viewModel.detailState, let locked = error.lockedPlaylist else {
            return XCTFail("Expected the locked page, got \(viewModel.detailState)")
        }

        // What the page runs as it shows.
        let row = PlaylistRowViewModel(try XCTUnwrap(viewModel.playlistsByID[locked.playlistID]))
        await viewModel.loadDescription(for: row)

        XCTAssertEqual(api.descriptionReads, [], "the playlist list gave it")
        let view = FollowedPlaylistLockedView(
            error: error, info: locked,
            playbackViewModel: PlaybackSessionViewModel(
                provider: SpotifyPlaybackProvider(playbackAPI: MockPlaybackAPI()), defaults: makeEphemeralDefaults()),
            descriptions: viewModel.collectionDescriptions)
        ViewTestHost.host(view)
        XCTAssertNoThrow(try view.inspect().find(text: "Late-night & slow. Someone's picks."))
    }

    /// The empty page shows the description of the empty playlist it's for, and an empty album
    /// opened from a playlist isn't that playlist: the sidebar stays on the playlist then.
    func testTheEmptyPageIsForTheEmptyPlaylistNotAnAlbumOpenedFromIt() async throws {
        let roadTrip = MusicPlaylistSummary(
            id: "road-trip", name: "Road Trip", ownerID: "u", ownerName: "Me", imageURL: nil, trackCount: 0,
            snapshotID: "snap", description: "Songs for the A1 to Geneva.")
        let api = MockBrowsingAPI(
            playlistResults: [.success([roadTrip])], trackResults: ["road-trip": [.success([])]],
            albumTracksHandler: { _, _, _ in [] })
        let viewModel = PlaylistBrowserViewModel(api: api, cache: MockBrowsingCache())
        await viewModel.load()

        await viewModel.selectSidebar(.playlist("road-trip"))
        guard case .empty(let playlistText) = viewModel.detailState else {
            return XCTFail("Expected the empty playlist's page, got \(viewModel.detailState)")
        }
        XCTAssertEqual(viewModel.playlistShownEmpty(playlistText)?.id, "road-trip")

        await viewModel.selectAlbum(
            id: "migration", displayTitle: "Migration", displaySubtitle: "Bonobo", artworkURL: nil)
        guard case .empty(let albumText) = viewModel.detailState else {
            return XCTFail("Expected the empty album's page, got \(viewModel.detailState)")
        }
        XCTAssertEqual(viewModel.sidebarSelection, .playlist("road-trip"), "the sidebar stays on the playlist")
        XCTAssertNil(viewModel.playlistShownEmpty(albumText))
    }

    /// An empty playlist's page says it's empty, with its description under that.
    func testAnEmptyPlaylistsPageShowsItsDescription() throws {
        let descriptions = CollectionDescriptions()
        descriptions.set("Songs for the A1 to Geneva.", for: "road-trip")
        let view = EmptyStateView(title: "No tracks", message: "This playlist is empty.") {
            DetailHeaderDescription(descriptions: descriptions, id: "road-trip", centered: true)
        }
        ViewTestHost.host(view)
        XCTAssertNoThrow(try view.inspect().find(text: "This playlist is empty."))
        XCTAssertNoThrow(try view.inspect().find(text: "Songs for the A1 to Geneva."))
    }
}
