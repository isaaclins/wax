import AppKit
import SwiftUI
import ViewInspector
import XCTest

@testable import Spotiglass

/// #1425: the palette's searching icon was the symbol's own effect, which SwiftUI drew again on every
/// refresh of the display, on the main thread, and a letter typed meanwhile showed later.
@MainActor
final class CommandPaletteSearchingIconTests: XCTestCase {
    private let size = CGSize(width: 700, height: 200)

    override func tearDown() {
        ViewTestHost.tearDownAll()
        super.tearDown()
    }

    func testTheIconMovesWithoutBeingDrawnAgainWhileASearchLoads() throws {
        let palette = searchingPalette()
        defer { palette.hide() }
        let results = CommandPaletteResultsBodyView(viewModel: palette, accessibilityReduceMotion: false)
        let window = try XCTUnwrap(ViewTestHost.host(results, size: size).view.window)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        let icon = try XCTUnwrap(icon(in: window.contentView))
        let drawing = try DrawingLayerCounter(window: window)
        defer { drawing.stop() }
        drawing.start(until: .infinity)

        // Lit, dim and lit again, for at least a second.
        var seen: [Bool] = []
        let end = CACurrentMediaTime() + 1
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: {
                let opacity = icon.layer?.presentation()?.opacity ?? 1
                if opacity > 0.8, seen.last != true { seen.append(true) }
                if opacity < 0.5, seen.last != false { seen.append(false) }
                return seen.count >= 3 && CACurrentMediaTime() > end
            }), "the icon didn't dim and light up again: \(seen)")
        XCTAssertTrue(palette.isLoading)
        XCTAssertLessThanOrEqual(drawing.most, 5, "something was drawn again and again: \(drawing.counts)")
    }

    /// The symbol's own effect, which is drawn on every refresh, shows that the counter counts.
    func testTheCounterSeesTheSymbolsOwnEffect() throws {
        let effect = CommandPaletteSearchingIcon.still
            .symbolEffect(.variableColor.iterative.reversing, options: .repeating)
            .environment(\._accessibilityReduceMotion, false)
        let window = try XCTUnwrap(ViewTestHost.host(effect, size: CGSize(width: 60, height: 60)).view.window)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        let drawing = try DrawingLayerCounter(window: window)
        defer { drawing.stop() }
        XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { drawing.most > 5 }), "the counter saw nothing drawn")
    }

    func testTheIconHoldsStillWithReduceMotion() throws {
        let palette = searchingPalette()
        defer { palette.hide() }
        let results = CommandPaletteResultsBodyView(viewModel: palette, accessibilityReduceMotion: true)
        let window = try XCTUnwrap(ViewTestHost.host(results, size: size).view.window)
        XCTAssertNil(icon(in: window.contentView))
        XCTAssertNoThrow(try results.inspect().find(CommandPaletteSearchingIcon.self))
    }

    /// Layers lose their animations with their window.
    func testTheIconMovesAgainInANewWindow() throws {
        let icon = CommandPaletteDimmingView(content: AnyView(CommandPaletteSearchingIcon.still))
        let window = OffscreenTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 60, height: 60), styleMask: [.borderless], backing: .buffered,
            defer: false)
        defer { AppKitTestSupport.closeWindowSafely(window) }
        window.contentView?.addSubview(icon)
        icon.removeFromSuperview()
        icon.layer?.removeAllAnimations()
        window.contentView?.addSubview(icon)
        XCTAssertEqual(icon.layer?.animation(forKey: CommandPaletteDimmingView.dimmingKey)?.repeatCount, .infinity)
    }

    /// Signed out there is no "Show all results" row, so the list is empty while a search loads.
    private func searchingPalette() -> CommandPaletteViewModel {
        let palette = CommandPaletteViewModel()
        palette.searchProvider = { _, _ in
            try await Task.sleep(for: .seconds(600))
            return CommandPaletteSearchResults()
        }
        palette.show()
        palette.query = "qk"
        palette.refresh()
        return palette
    }

    private func icon(in view: NSView?) -> CommandPaletteDimmingView? {
        guard let view else { return nil }
        return view as? CommandPaletteDimmingView ?? view.subviews.lazy.compactMap { self.icon(in: $0) }.first
    }
}
