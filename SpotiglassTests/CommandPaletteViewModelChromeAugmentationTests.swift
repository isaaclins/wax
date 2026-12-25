import XCTest

@testable import Spotiglass

@MainActor
final class CommandPaletteViewModelChromeAugmentationTests: XCTestCase {
    func testAugmentationShouldFetchWhenQueryMatchesArtistName() {
        XCTAssertTrue(
            SpotifyPaletteSearchAugmentation.shouldFetchArtistScopedTracks(
                trimmedUserQuery: "kanye", topArtistName: "Kanye West", primaryTrackCount: 0)
        )
        XCTAssertTrue(
            SpotifyPaletteSearchAugmentation.shouldFetchArtistScopedTracks(
                trimmedUserQuery: "kanye west", topArtistName: "Kanye West", primaryTrackCount: 0)
        )
        XCTAssertFalse(
            SpotifyPaletteSearchAugmentation.shouldFetchArtistScopedTracks(
                trimmedUserQuery: "love", topArtistName: "The Beatles", primaryTrackCount: 0)
        )
        XCTAssertFalse(
            SpotifyPaletteSearchAugmentation.shouldFetchArtistScopedTracks(
                trimmedUserQuery: "kanye", topArtistName: "Kanye West", primaryTrackCount: 6)
        )
    }

    func testAugmentationMergeTracksDedupesById() {
        let a = MusicTrack(
            id: "t1",
            name: "A",
            artists: ["X"],
            albumArtworkURL: nil,
            durationMilliseconds: 1,
            isExplicit: false,
            isPlayable: true,
            linkedFromID: nil,
            uri: "spotify:track:t1"
        )
        let b = MusicTrack(
            id: "t2",
            name: "B",
            artists: ["Y"],
            albumArtworkURL: nil,
            durationMilliseconds: 1,
            isExplicit: false,
            isPlayable: true,
            linkedFromID: nil,
            uri: "spotify:track:t2"
        )
        let dup = MusicTrack(
            id: "t1",
            name: "A2",
            artists: ["X"],
            albumArtworkURL: nil,
            durationMilliseconds: 1,
            isExplicit: false,
            isPlayable: true,
            linkedFromID: nil,
            uri: "spotify:track:t1"
        )
        let merged = SpotifyPaletteSearchAugmentation.mergeTracksPreservingOrder(primary: [a], extra: [b, dup])
        XCTAssertEqual(merged.map(\.id), ["t1", "t2"])
    }
}
