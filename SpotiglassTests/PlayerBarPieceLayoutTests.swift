import AppKit
import SwiftUI
import XCTest

@testable import Spotiglass

/// The player bar's pieces that lay themselves out, each on its own (#1025): the title row, the
/// artist line and the volume slot. #348 shipped because nothing checked a piece alone: the title
/// and the artist line collapsed to zero width at some widths, and a measurement written back into
/// state the body read laid the bar out over and over. Each test sweeps the widths the bar can
/// offer a piece and checks that the piece keeps room for what it shows and settles: laid out at
/// the size it asked for, it asks for the same size again, and its body stops running.
@MainActor
final class PlayerBarPieceLayoutTests: XCTestCase {
    override func tearDown() {
        ViewBodyTally.counts = nil
        ViewTestHost.tearDownAll()
        super.tearDown()
    }

    private static let longTitle = "Delilah (pull me out of this) - Live at the Royal Albert Hall"
    private static let widths = Array(stride(from: CGFloat(24), through: 640, by: 16))

    // MARK: Title row

    func testTheTitleRowKeepsTheTitleAndSettlesAtEveryWidth() async throws {
        let wholeTitle = NSHostingView(rootView: Text(Self.longTitle).font(.headline).lineLimit(1)).fittingSize.width
        for showsBadge in [false, true] {
            let frames = PieceFrames()
            let row = TitleRowProbe(title: Self.longTitle, showsBadge: showsBadge, frames: frames)
            try await sweep(row, tallied: "TitleRowProbe", label: showsBadge ? "paused" : "playing") {
                width, size, label in
                let title = frames.width("title")
                XCTAssertGreaterThan(title, 1, "the title collapsed, \(label)")
                XCTAssertLessThanOrEqual(title, width + 0.5, "the title ran past the row, \(label)")
                XCTAssertLessThanOrEqual(
                    size.width, width + 0.5, "the row asked for more than it was offered, \(label)")
                let badge = frames.width("badge")
                guard showsBadge, badge > 0 else { return }
                // Paused only shows once the title keeps its floor beside it, or shows whole (#496).
                XCTAssertGreaterThanOrEqual(
                    title, min(PlaybackTransportLayoutPolicy.titleBesidePausedMinimumWidth, wholeTitle) - 0.5,
                    "Paused took the title's room, \(label)")
                let badgeMaxX = try XCTUnwrap(frames.byName["badge"]).maxX
                let rowMinX = try XCTUnwrap(frames.byName["row"]).minX
                XCTAssertLessThanOrEqual(badgeMaxX - rowMinX, width + 0.5, "Paused ran past the row, \(label)")
            }
        }
    }

    /// A short title stays whole and Paused follows it at every width it fits.
    func testTheTitleRowGivesAShortTitleItsWholeWidth() async throws {
        let frames = PieceFrames()
        let whole = NSHostingView(rootView: Text("Intro").font(.headline).lineLimit(1)).fittingSize.width
        let row = TitleRowProbe(title: "Intro", showsBadge: true, frames: frames)
        try await sweep(row, tallied: "TitleRowProbe", label: "short") { width, _, label in
            guard width >= whole else { return }
            XCTAssertEqual(frames.width("title"), whole, accuracy: 0.5, "a short title was cut, \(label)")
        }
    }

    // MARK: Artist line

    func testTheArtistLineKeepsItsRoomAndStopsLayingItselfOut() async throws {
        let targets = ["M83", "Susanne Sundfør", "Big Black Delta", "Kate Havnevik", "Zola Jesus"].map {
            ArtistTapTarget(id: $0, name: $0)
        }
        let frames = PieceFrames()
        let line = ArtistLineProbe(targets: targets, frames: frames)
        try await sweep(line, tallied: "PlaybackArtistLine", label: "artists") { width, size, label in
            XCTAssertEqual(frames.width("line"), width, accuracy: 0.5, "the artist line didn't take its room, \(label)")
            XCTAssertGreaterThan(size.height, 1, "the artist line collapsed to no height, \(label)")
        }
    }

    // MARK: Volume

    /// The volume shows the slider whenever it is offered `switchOverWidth` or more, never cut below
    /// the slider's floor, and the compact button below that. The arrangement relies on both when it
    /// measures the volume at `switchOverWidth` for its floor (#538).
    func testTheVolumeSwitchesAtItsOwnWidthAndTheSliderKeepsItsFloor() async throws {
        let playback = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: MockPlaybackAPI(), webCommander: MockWebPlaybackCommander()))
        playback.handle(.ready(deviceID: "device-1"))
        let switchOver = PlaybackTransportVolumeSlot<EmptyView, EmptyView>.switchOverWidth
        let compact = PlaybackTransportVolumeSlot<EmptyView, EmptyView>.compactWidth
        let floor = PlaybackTransportLayoutPolicy.volumeSliderWidths.minimum
        let control = PlaybackVolumeControl(viewModel: playback, volume: 0.5, isReady: true)
        var sawBoth = (slider: false, button: false)
        try await sweep(
            control, tallied: "PlaybackVolumeControl", label: "volume",
            widths: Self.widths + [switchOver - 1, switchOver]
        ) {
            width, size, label in
            if width >= switchOver {
                sawBoth.slider = true
                XCTAssertGreaterThan(size.width, floor, "the slider was cut below its floor, \(label)")
            } else {
                sawBoth.button = true
                XCTAssertEqual(size.width, compact, accuracy: 0.5, "not the volume button, \(label)")
            }
            XCTAssertGreaterThan(size.height, 1, "the volume collapsed to no height, \(label)")
        }
        XCTAssertTrue(sawBoth.slider && sawBoth.button, "the sweep never crossed the switch-over width")
    }

    // MARK: Helpers

    /// Lays `view` out at every bar width in `widths`, in one window resized each time, and runs
    /// `check` with the width, the size the view asked for at that width and a label. Before the
    /// check it asks for the size once more at the size it got, which has to come back the same,
    /// and makes sure the body stopped running once the layout settled.
    private func sweep<V: View>(
        _ view: V,
        tallied name: String,
        label: String,
        widths: [CGFloat] = PlayerBarPieceLayoutTests.widths,
        check: (_ width: CGFloat, _ size: CGSize, _ label: String) throws -> Void
    ) async throws {
        let measurer = NSHostingController(rootView: view)
        ViewBodyTally.counts = [:]
        try await withWindow(view, width: widths[0]) { window, _ in
            // The tally sees the piece, so a quiet tally below means its body didn't run.
            XCTAssertGreaterThan(ViewBodyTally.counts?[name] ?? 0, 0, "\(name) never counted its body")
            for width in widths {
                let label = "\(label) at \(Int(width)) pt"
                window.setContentSize(NSSize(width: width, height: 80))
                await AppKitTestSupport.settle()

                let size = measurer.sizeThatFits(in: CGSize(width: width, height: 10_000))
                let again = measurer.sizeThatFits(in: size)
                XCTAssertEqual(again.width, size.width, accuracy: 0.5, "the width didn't settle, \(label)")
                XCTAssertEqual(again.height, size.height, accuracy: 0.5, "the height didn't settle, \(label)")

                // Nothing changes from here: a body that still runs is laying itself out in a loop.
                ViewBodyTally.counts = [:]
                await AppKitTestSupport.settle(passes: 6)
                let runs = (ViewBodyTally.counts ?? [:]).values.reduce(0, +)
                ViewBodyTally.counts = nil
                XCTAssertEqual(runs, 0, "a body ran \(runs) times with nothing changing, \(label)")

                try check(width, size, label)
            }
        }
    }

    private func withWindow<V: View>(
        _ view: V,
        width: CGFloat,
        body: (_ window: NSWindow, _ label: String) async throws -> Void
    ) async throws {
        let window = OffscreenTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 80),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(maxWidth: .infinity, alignment: .leading))
        window.setContentSize(NSSize(width: width, height: 80))
        defer { AppKitTestSupport.closeWindowSafely(window) }
        window.title = "AXTestPlayerBarPiece-\(Int(width))"
        window.orderFrontRegardless()
        await AppKitTestSupport.settle()
        try await body(window, "\(Int(width)) pt")
    }
}

/// The bar's title row as `PlaybackControlsView` builds it, recording where its parts land.
private struct TitleRowProbe: View {
    let title: String
    let showsBadge: Bool
    let frames: PieceFrames

    var body: some View {
        #if DEBUG
            let _ = ViewBodyTally.record("TitleRowProbe")
        #endif
        PlaybackTitleRowLayout(
            showsBadge: showsBadge,
            spacing: SpotiglassDesign.spacingXS,
            titleMinimumBesideBadge: PlaybackTransportLayoutPolicy.titleBesidePausedMinimumWidth
        ) {
            Text(title)
                .font(.headline)
                .lineLimit(1)
                .recordFrame("title", in: frames)
            ViewThatFits(in: .horizontal) {
                Text(SpotiglassL10n.string("playback.paused.label"))
                    .font(.caption)
                    .lineLimit(1)
                    .fixedSize()
                    .recordFrame("badge", in: frames)
                Color.clear.frame(width: 0, height: 0)
            }
        }
        .recordFrame("row", in: frames)
    }
}

private struct ArtistLineProbe: View {
    let targets: [ArtistTapTarget]
    let frames: PieceFrames

    var body: some View {
        PlaybackArtistLine(targets: targets, resetID: "song-1", openArtist: { _ in })
            .recordFrame("line", in: frames)
    }
}

/// Where the parts of a piece ended up. The views write it from `onGeometryChange` and never read
/// it, so recording a frame can't run a body again.
@MainActor
private final class PieceFrames {
    var byName: [String: CGRect] = [:]

    func width(_ name: String) -> CGFloat { byName[name]?.width ?? 0 }
}

extension View {
    fileprivate func recordFrame(_ name: String, in frames: PieceFrames) -> some View {
        onGeometryChange(
            for: CGRect.self, of: { $0.frame(in: .global) }, action: { frames.byName[name] = $0 })
    }
}
