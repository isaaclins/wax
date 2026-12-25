import ViewInspector
import XCTest

@testable import Spotiglass

@MainActor
final class PlaylistListRowViewTests: XCTestCase {
    override func tearDown() {
        ViewTestHost.tearDownAll()
        super.tearDown()
    }

    func testPlaylistRowShowsTitle() throws {
        let row = PlaylistRowViewModel(
            MusicPlaylistSummary(
                id: "pl", name: "Focus",
                ownerID: "test-owner", ownerName: "Me",
                imageURL: nil, trackCount: 4, snapshotID: "snap"
            )
        )
        let view = PlaylistListRow(playlist: row)
        ViewTestHost.host(view)
        XCTAssertNoThrow(try view.inspect().find(text: "Focus"))
    }

    func testLikedSongsRowUsesHeartIcon() throws {
        let row = PlaylistRowViewModel(likedSongsOwnerDisplay: "Me", totalTrackCount: 10, artworkURL: nil)
        let view = PlaylistListRow(playlist: row)
        ViewTestHost.host(view)
        let symbols = try view.inspect().findAll(ViewType.Image.self).compactMap { try? $0.actualImage().name() }
        XCTAssertTrue(symbols.contains("heart.fill"), "no heart among \(symbols)")
    }
}
