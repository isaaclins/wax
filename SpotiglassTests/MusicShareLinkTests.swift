import AppKit
import XCTest

@testable import Spotiglass

/// No menu had Share or Copy Link, so sending someone a song meant finding it again in the Music
/// or Spotify app (#1067). These replay that: songs, albums, playlists and artists, from either
/// service, get their public link; a selection copies one link per line; and what only lives in
/// the library says so instead of copying.
@MainActor
final class MusicShareLinkTests: XCTestCase {
    private var pasteboard: NSPasteboard!

    override func setUp() {
        super.setUp()
        pasteboard = NSPasteboard(name: NSPasteboard.Name("wax.tests.copyLink.\(UUID().uuidString)"))
    }

    override func tearDown() {
        pasteboard.releaseGlobally()
        super.tearDown()
    }

    private func link(
        _ uri: String?, catalog: [String: String] = [:], storefront: String = "ch"
    ) -> MusicShareLink? {
        MusicShareLink.forURI(uri, catalogID: { _, id in catalog[id] }, storefront: { storefront })
    }

    private func url(_ string: String) -> MusicShareLink {
        .link(URL(string: string)!)
    }

    // MARK: - Spotify

    func testSpotifyItemsLinkToOpenSpotify() {
        XCTAssertEqual(
            link("spotify:track:4uLU6hMCjMI75M1A2tKUQC"), url("https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC"))
        XCTAssertEqual(
            link("spotify:album:1A2GTWGtFfWp7KSQTwWOyo"), url("https://open.spotify.com/album/1A2GTWGtFfWp7KSQTwWOyo"))
        XCTAssertEqual(
            link("spotify:playlist:37i9dQZF1DXcBWIGoYBM5M"),
            url("https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M"))
        XCTAssertEqual(
            link("spotify:artist:0Y5tJX1MQlPlqiwlOH1tJY"), url("https://open.spotify.com/artist/0Y5tJX1MQlPlqiwlOH1tJY")
        )
        XCTAssertEqual(
            link("spotify:episode:512ojhOuo1ktJprKbVcKyQ"),
            url("https://open.spotify.com/episode/512ojhOuo1ktJprKbVcKyQ"))
        XCTAssertEqual(link(" spotify:user:someone:playlist:abc123 "), url("https://open.spotify.com/playlist/abc123"))
    }

    func testASpotifyLocalFileSaysItHasNoLinkAndLikedSongsHasNone() {
        XCTAssertEqual(link("spotify:local:Artist:Album:Song:180"), .libraryOnly)
        XCTAssertNil(link("spotify:user:someone:collection"))
        XCTAssertNil(link(nil))
        XCTAssertNil(link(""))
    }

    // MARK: - Apple Music

    func testAppleMusicCatalogItemsLinkToMusicAppleComInTheAccountsCountry() {
        XCTAssertEqual(link("applemusic:song:1440857781"), url("https://music.apple.com/ch/song/1440857781"))
        XCTAssertEqual(link("applemusic:album:1440857000"), url("https://music.apple.com/ch/album/1440857000"))
        XCTAssertEqual(
            link("applemusic:playlist:pl.f4d106fed2bd41149aaacabb233eb5eb"),
            url("https://music.apple.com/ch/playlist/pl.f4d106fed2bd41149aaacabb233eb5eb"))
        XCTAssertEqual(
            link("applemusic:artist:5468295", storefront: "us"), url("https://music.apple.com/us/artist/5468295"))
    }

    /// A playlist someone shared publicly, which I follow, has a dash in its ID: it still has a link.
    func testASharedAppleMusicPlaylistWithADashInItsIDHasALink() {
        XCTAssertEqual(
            link("applemusic:playlist:pl.u-8aAVZAXFrM2zXX"),
            url("https://music.apple.com/ch/playlist/pl.u-8aAVZAXFrM2zXX"))
        XCTAssertNil(link("applemusic:playlist:pl.bad/../id"))
    }

    func testASavedSongLinksToItsCatalogReleaseAndAnUploadSaysItHasNone() {
        XCTAssertEqual(
            link("applemusic:song:i.abc123", catalog: ["i.abc123": "1440857781"]),
            url("https://music.apple.com/ch/song/1440857781"))
        XCTAssertEqual(link("applemusic:song:i.upload"), .libraryOnly)
    }

    /// A song in a library playlist or saved album is listed under the Music app's persistent ID
    /// alone, with no catalog ID. Most of them are catalog songs: once the library read that runs
    /// before the rows show has paired them with their release, they link to it. A song the
    /// library names no release for is an upload.
    func testAPlaylistRowListedByItsPersistentIDLinksToTheReleaseTheLibraryReadFound() async throws {
        let ratings = AppleMusicContentRatings.shared
        ratings.resetSharedStateForTesting()
        defer { ratings.resetSharedStateForTesting() }
        let library = [
            try AppleMusicFixtures.song(
                id: "i.1067001", title: "Harbour", catalogID: "1440857781", persistentID: "5106700000000000001"),
            try AppleMusicFixtures.song(id: "i.1067002", title: "Demo", persistentID: "5106700000000000002"),
        ]
        let rows = try ["5106700000000000001", "5106700000000000002"].map {
            try AppleMusicFixtures.song(id: $0, title: "Row", persistentID: $0)
        }
        await ratings.resolve(
            rows, lookup: { ids in Dictionary(uniqueKeysWithValues: ids.map { ($0, .init(isExplicit: false)) }) },
            library: { limit, offset in Array(library.dropFirst(offset).prefix(limit)) })

        XCTAssertEqual(
            MusicShareLink.forURI("applemusic:song:5106700000000000001", storefront: { "ch" }),
            url("https://music.apple.com/ch/song/1440857781"))
        XCTAssertEqual(
            MusicShareLink.forURI("applemusic:song:5106700000000000002", storefront: { "ch" }), .libraryOnly)
    }

    func testMyOwnAppleMusicPlaylistSaysItHasNoLink() {
        XCTAssertEqual(link("applemusic:playlist:p.AbCdEf"), .libraryOnly)
    }

    // MARK: - Tiles, rows and headers

    func testASpotifyPlaylistPinLinksToItsPlaylist() {
        let summary = MusicPlaylistSummary(
            id: "37i9dQZF1DXcBWIGoYBM5M", name: "Today's Top Hits", ownerID: "spotify", ownerName: "Spotify",
            imageURL: nil, trackCount: 50, snapshotID: "s")
        XCTAssertEqual(
            MusicShareLink.forPin(.playlist(summary), service: .spotify),
            url("https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M"))
    }

    /// A playlist pin writes `spotify:playlist:` even for an Apple Music playlist: the link must
    /// still be Apple Music's.
    func testAnAppleMusicPlaylistPinLinksToMusicAppleCom() {
        let catalog = MusicPlaylistSummary(
            id: "pl.f4d106fed2bd41149aaacabb233eb5eb", name: "Today's Hits", ownerID: "apple", ownerName: "Apple Music",
            imageURL: nil, trackCount: 50, snapshotID: "applemusic")
        XCTAssertEqual(
            MusicShareLink.forPin(.playlist(catalog), service: .appleMusic, storefront: { "ch" }),
            url("https://music.apple.com/ch/playlist/pl.f4d106fed2bd41149aaacabb233eb5eb"))
        let mine = MusicPlaylistSummary(
            id: "p.AbCdEf", name: "Road Trip", ownerID: AppleMusicBrowsingProvider.libraryUserID, ownerName: "You",
            imageURL: nil, trackCount: 12, snapshotID: "applemusic")
        XCTAssertEqual(MusicShareLink.forPin(.playlist(mine), service: .appleMusic), .libraryOnly)
    }

    func testASavedAlbumPinLinksToTheCatalogReleaseItIsKnownAs() {
        let pin = PinnedItem(
            id: PinnedItem.id(forKind: .album, spotifyID: "l.saved"), kind: .album, title: "Album", subtitle: "",
            artworkURL: nil, spotifyURI: nil, isStale: false, aliasIDs: ["album:1440857000"])
        XCTAssertEqual(
            MusicShareLink.forPin(pin, service: .appleMusic, catalogID: { _, _ in nil }, storefront: { "de" }),
            url("https://music.apple.com/de/album/1440857000"))
    }

    func testLikedSongsHasNoLink() {
        let pin = PinnedItem(
            id: PinnedItem.likedSongsID, kind: .likedSongs, title: "Liked Songs", subtitle: "", artworkURL: nil,
            spotifyURI: nil, isStale: false)
        XCTAssertNil(MusicShareLink.forPin(pin, service: .spotify))
    }

    // MARK: - Menus

    func testATileMenuHasCopyLinkBeforePinAndCopiesTheLink() {
        let link = url("https://open.spotify.com/album/1A2GTWGtFfWp7KSQTwWOyo")
        let album = PinnedItem(
            id: PinnedItem.id(forKind: .album, spotifyID: "1A2GTWGtFfWp7KSQTwWOyo"), kind: .album, title: "Album",
            subtitle: "", artworkURL: nil, spotifyURI: nil, isStale: false)
        let menu = CollectionMenu.menu(
            for: .album(album, artists: []), isPinned: false, canRename: false, canDelete: false, canPlay: true,
            link: link)
        XCTAssertEqual(menu.sections.suffix(2), [[.copyLink], [.pin]])
        XCTAssertEqual(menu.title(for: .copyLink, placement: .content), SpotiglassL10n.string("share.copyLink"))
        XCTAssertTrue(menu.isEnabled(.copyLink))
        XCTAssertTrue(menu.copyLink(to: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), "https://open.spotify.com/album/1A2GTWGtFfWp7KSQTwWOyo")
    }

    func testAPlaylistOnlyInMyLibraryGreysCopyLinkWithTheReason() {
        let menu = CollectionMenu.menu(
            for: .pinnable(
                PinnedItem(
                    id: "playlist:p.AbCdEf", kind: .playlist, title: "Road Trip", subtitle: "", artworkURL: nil,
                    spotifyURI: nil, isStale: false)),
            isPinned: true, canRename: false, canDelete: false, link: .libraryOnly)
        XCTAssertFalse(menu.isEnabled(.copyLink))
        XCTAssertEqual(
            menu.title(for: .copyLink, placement: .sidebar), SpotiglassL10n.string("share.copyLink.libraryOnly"))
        pasteboard.clearContents()
        pasteboard.setString("before", forType: .string)
        XCTAssertFalse(menu.copyLink(to: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), "before")

        let appKit = menu.appKitMenu(placement: .content) { _ in XCTFail("a greyed item never runs") }
        let item = appKit.items.first { $0.title == SpotiglassL10n.string("share.copyLink.libraryOnly") }
        XCTAssertNotNil(item)
        XCTAssertNil(item?.action)
    }

    func testAMenuWithoutALinkLeavesCopyLinkOut() {
        let menu = CollectionMenu.menu(
            for: .pinnable(
                PinnedItem(
                    id: PinnedItem.likedSongsID, kind: .likedSongs, title: "Liked Songs", subtitle: "",
                    artworkURL: nil, spotifyURI: nil, isStale: false)),
            isPinned: true, canRename: false, canDelete: false)
        XCTAssertFalse(menu.entries.contains(.copyLink))
    }

    func testSeveralSelectedSongsCopyOneLinkPerLineLeavingOutTheOnesWithoutOne() {
        let copied = SongsCopyLinkMenuItem.copy(
            ["spotify:track:aaa111", "spotify:local:x:y:z:1", nil, "spotify:track:bbb222"], to: pasteboard)
        XCTAssertTrue(copied)
        XCTAssertEqual(
            pasteboard.string(forType: .string),
            "https://open.spotify.com/track/aaa111\nhttps://open.spotify.com/track/bbb222")
    }

    func testASelectionWithNoLinkAtAllLeavesTheClipboardAlone() {
        pasteboard.clearContents()
        pasteboard.setString("before", forType: .string)
        XCTAssertFalse(SongsCopyLinkMenuItem.copy(["spotify:local:x:y:z:1", nil], to: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), "before")
    }

    func testTheAccountsStorefrontIsRemembered() {
        MusicShareLink.remember(storefront: "CH")
        XCTAssertEqual(MusicShareLink.storefront, "ch")
        MusicShareLink.remember(storefront: "nonsense")
        XCTAssertEqual(MusicShareLink.storefront, "ch")
    }
}
