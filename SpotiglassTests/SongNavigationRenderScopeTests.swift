import AppKit
import SwiftUI
import XCTest

@testable import Spotiglass

/// A redraw of the browser for something its song rows don't show leaves the rows alone (#1094).
/// Every song row reads the browser's ``SongNavigation`` (its artist links, its menu), and the
/// browser handed down a new one, a struct of closures that can't be compared, on every redraw: so
/// each redraw counted as a change of it and ran every row on screen that reads it again. This
/// replays such a redraw on the real browser window with a playlist of songs listed by their
/// credit text only (as Apple Music lists them, so each row's artists read the navigation) and
/// counts what ran.
@MainActor
final class SongNavigationRenderScopeTests: XCTestCase {
    override func tearDown() {
        ViewBodyTally.counts = nil
        ViewTestHost.tearDownAll()
        super.tearDown()
    }

    private static let trackIDs = (1...20).map { "t\($0)" }

    /// Redraws whatever it holds when told to, the way a window redraws the browser for a change
    /// of its own: a new browser value, the same browser.
    private final class Redraw: ObservableObject {
        @Published var count = 0
    }

    private struct RedrawingHost<Content: View>: View {
        @ObservedObject var redraw: Redraw
        let content: () -> Content

        var body: some View {
            let _ = redraw.count
            content()
        }
    }

    /// The real browser window with a 20-song playlist open, each song listed without its
    /// artists' IDs.
    private func hostBrowser() async throws -> Redraw {
        let tracks = Self.trackIDs.map(PlaylistBrowsingTestFixtures.track(id:))
        let api = MockBrowsingAPI(
            playlistResults: [.success([PlaylistBrowsingTestFixtures.playlist(id: "p1", name: "Focus")])],
            trackResults: ["p1": [.success(tracks)]]
        )
        let browserVM = PlaylistBrowserViewModel(api: api, cache: MockBrowsingCache())
        await browserVM.load()
        await browserVM.selectPlaylist(id: "p1")
        let rows = PlaylistBrowsingTestFixtures.playlistTracks(browserVM.detailState)
        XCTAssertEqual(rows.count, tracks.count)
        XCTAssertTrue(rows.allSatisfy(\.artistRefs.isEmpty), "the rows link their artists from the navigation")

        let store = PinnedItemsStore(cache: InMemoryPinnedItemsCache())
        store.bind(userID: "u1")
        let playbackHost = SpotiglassPlaybackHost.standIn()
        let palette = CommandPaletteManager()
        let catalog = MockBrowsingAPI(playlistResults: [], trackResults: [:])
        let lyrics = LyricsOverlayController()
        let settings = try ViewTestHost.makeSettingsStore()
        let redraw = Redraw()
        let view = RedrawingHost(redraw: redraw) {
            PlaylistBrowserView(
                viewModel: browserVM,
                playbackHost: playbackHost,
                catalogProvider: catalog,
                commandPaletteManager: palette,
                signOut: {}
            )
            .pinnedItemsStore(store)
            .environmentObject(lyrics)
            .environmentObject(settings)
        }
        let controller = ViewTestHost.host(view, size: CGSize(width: 1_600, height: 1_400))
        await AppKitTestSupport.settle()
        // The browser starts at a width of zero and collapses the sidebar; a widening brings it
        // back, as it does when a real window opens.
        controller.view.window?.setContentSize(NSSize(width: 1_700, height: 1_400))
        await AppKitTestSupport.settle()
        return redraw
    }

    /// Redraws the browser and returns which counted bodies ran because of it: it waits until the
    /// browser ran again, then until everything that queued has run, so a row that runs late
    /// still counts.
    private func bodiesAfterRedrawing(_ redraw: Redraw, line: UInt = #line) async -> [String: Int] {
        ViewBodyTally.counts = [:]
        redraw.count += 1
        let rendered = await AppKitTestSupport.settle(until: { ViewBodyTally.counts?["PlaylistBrowserView"] != nil })
        XCTAssertTrue(rendered, "the browser didn't redraw", line: line)
        await AppKitTestSupport.settle()
        defer { ViewBodyTally.counts = nil }
        return ViewBodyTally.counts ?? [:]
    }

    func testRedrawingTheBrowserRunsNoSongRowAgain() async throws {
        let redraw = try await hostBrowser()
        // The rows are on screen and read the navigation: else there's nothing to count.
        ViewBodyTally.counts = [:]
        redraw.count += 1
        _ = await AppKitTestSupport.settle(until: { ViewBodyTally.counts?["PlaylistBrowserView"] != nil })
        await AppKitTestSupport.settle()
        ViewBodyTally.counts = nil

        for round in 1...3 {
            let counts = await bodiesAfterRedrawing(redraw)
            let rows = counts.keys.filter {
                $0.hasPrefix("SongCreditLinks:") || $0.hasPrefix("TrackListRow:") || $0.hasPrefix("TrackOpsMenuItems:")
            }
            XCTAssertEqual(rows.sorted(), [], "song rows that ran again on redraw \(round)")
        }
    }

    /// The counter above counts something: the rows' artist links are on screen and do run.
    func testTheRowsArtistLinksAreCounted() async throws {
        ViewBodyTally.counts = [:]
        _ = try await hostBrowser()
        let counts = ViewBodyTally.counts ?? [:]
        ViewBodyTally.counts = nil
        for id in Self.trackIDs.prefix(5) {
            XCTAssertNotNil(counts["SongCreditLinks:\(id)"], "row \(id)'s artists never showed")
        }
    }
}
