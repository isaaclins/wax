import XCTest

@testable import Spotiglass

/// An album page's artist name was plain text: clicking "Bonobo" under *Migration* stayed on the
/// album (#1061). The page is opened with its artist line as text only, so its header has to find
/// the artists' IDs on the album's own songs.
@MainActor
final class AlbumHeaderArtistLinksTests: XCTestCase {
    private func track(_ id: String, artists: [String], refs: [MusicArtistRef]) -> MusicTrack {
        MusicTrack(
            id: id, name: "Song \(id)", artists: artists, artistRefs: refs, albumArtworkURL: nil,
            durationMilliseconds: 180_000, isExplicit: false, isPlayable: true, linkedFromID: nil,
            uri: "spotify:track:\(id)")
    }

    private let bonobo = MusicArtistRef(id: "bonobo", name: "Bonobo")

    /// The case from the issue: *Migration* opened from a pin or Home, its line just "Bonobo".
    func testOpeningAnAlbumByItsArtistLineLinksTheArtistInTheHeader() async throws {
        let api = MockBrowsingAPI(
            playlistResults: [.success([])], trackResults: [:],
            albumTracksHandler: { _, _, _ in
                [self.track("t1", artists: ["Bonobo"], refs: [self.bonobo])]
            }
        )
        let viewModel = PlaylistBrowserViewModel(api: api, cache: DisabledBrowsingCache())
        await viewModel.selectAlbum(
            id: "migration", displayTitle: "Migration", displaySubtitle: "Bonobo", artworkURL: nil)

        guard case .loaded(.playlist(let detail)) = viewModel.detailState else {
            return XCTFail("Expected the album, got \(viewModel.detailState)")
        }
        XCTAssertEqual(detail.playlist.albumArtistCredits, [.link(bonobo)])
        // The count after the name is the same text as before.
        XCTAssertEqual(detail.playlist.localizedTrackCountText(), SpotiglassL10n.format("browser.trackCount", Int64(1)))
    }

    func testEveryArtistOfAnAlbumWithSeveralIsALinkInTheLinesOrder() {
        let a = MusicArtistRef(id: "a", name: "Disclosure")
        let b = MusicArtistRef(id: "b", name: "Sam Smith")
        let feat = MusicArtistRef(id: "c", name: "Guest")
        let tracks = [
            track("1", artists: ["Disclosure", "Sam Smith", "Guest"], refs: [a, b, feat]),
            track("2", artists: ["Disclosure", "Sam Smith"], refs: [a, b]),
        ]
        XCTAssertEqual(
            AlbumLine.artistCredits(for: "Disclosure, Sam Smith", tracks: tracks), [.link(a), .link(b)])
    }

    /// No song credited exactly like the album: each name on the line is looked for among all of
    /// the songs' artists, and one that isn't there stays text.
    func testANameNoSongCreditsStaysTextNextToTheLinkedOnes() {
        let a = MusicArtistRef(id: "a", name: "Disclosure")
        let tracks = [track("1", artists: ["Disclosure", "Guest"], refs: [a, MusicArtistRef(id: "g", name: "Guest")])]
        XCTAssertEqual(
            AlbumLine.artistCredits(for: "Disclosure, Sam Smith", tracks: tracks), [.link(a), .name("Sam Smith")])
    }

    /// Apple Music names an album's artists in one string and lists them apart by ID.
    func testAppleMusicsOneStringLineLinksEachArtist() {
        let a = MusicArtistRef(id: "1", name: "Simon")
        let b = MusicArtistRef(id: "2", name: "Garfunkel")
        let tracks = [track("1", artists: ["Simon & Garfunkel"], refs: [a, b])]
        XCTAssertEqual(AlbumLine.artistCredits(for: "Simon & Garfunkel", tracks: tracks), [.link(a), .link(b)])
    }

    func testVariousArtistsAndAnUnfoundArtistStayPlainText() {
        let tracks = [
            track("1", artists: ["Bonobo"], refs: [bonobo]),
            track("2", artists: ["Four Tet"], refs: [MusicArtistRef(id: "ft", name: "Four Tet")]),
        ]
        XCTAssertEqual(AlbumLine.artistCredits(for: "Various Artists", tracks: tracks), [])
        // A song without IDs (a local file) gives nothing to link.
        XCTAssertEqual(
            AlbumLine.artistCredits(for: "Someone", tracks: [track("3", artists: ["Someone"], refs: [])]), [])
    }

    func testAPinsYearlessMarkerOrABlankLineIsNoArtist() {
        let tracks = [track("1", artists: ["Album"], refs: [MusicArtistRef(id: "x", name: "Album")])]
        XCTAssertEqual(AlbumLine.artistCredits(for: AlbumLine.yearlessMarker, tracks: tracks), [])
        XCTAssertEqual(AlbumLine.artistCredits(for: "  ", tracks: tracks), [])
    }

    /// The text after the artists comes from the line's own format, so it reads " • 12 tracks".
    func testTheCountAfterTheLinksKeepsTheLinesSeparator() {
        let line = AlbumHeaderArtistLine(
            credits: [.link(bonobo)], trackCountText: "12 tracks", locale: Locale(identifier: "en"),
            openArtist: { _ in })
        XCTAssertEqual(line.countSuffix, " • 12 tracks")
        let noCount = AlbumHeaderArtistLine(
            credits: [.link(bonobo)], trackCountText: "", locale: Locale(identifier: "en"), openArtist: { _ in })
        XCTAssertEqual(noCount.countSuffix, "")
    }
}
