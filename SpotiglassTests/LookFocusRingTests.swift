import AppKit
import SwiftUI
import XCTest

@testable import Spotiglass

/// With a look of your own, the keyboard focus ring of the app's own controls (the equalizer's
/// band faders, Edit Look's handles) takes the look's accent instead of macOS blue (#1220). These
/// put a focusable control into a real window, give it the keyboard the way a Tab or a click does,
/// and read back what the window draws around it.
@MainActor
final class LookFocusRingTests: XCTestCase {
    private let sunset = AppLook(colors: [LookColor(hue: 0.11, reach: 0.75), LookColor(hue: 0.92, reach: 0.6)])

    @MainActor
    private final class Model: ObservableObject {
        @Published var look: AppLook?
        @Published var focused = 0
        @Published var appearsActive = true
        /// Painted in the window's top left corner, to compare the ring with what the same color
        /// looks like drawn over the same black.
        @Published var reference: NSColor = .clear
        /// Whether the song row holds the keyboard, as the row itself sees it.
        @Published var rowHasKeyboard = false
        /// Where each scrolled song row sits in the window, by its position in the list.
        var rowFrames: [Int: CGRect] = [:]
    }

    /// Two faders side by side, as the equalizer's bands sit; `model.focused` picks the one with the
    /// keyboard (0 is none).
    private struct Faders: View {
        @ObservedObject var model: Model

        var body: some View {
            HStack(spacing: Self.gap) {
                Fader(index: 1, model: model)
                Fader(index: 2, model: model)
            }
            .padding(Self.margin)
            .background(Color.black)
            .overlay(alignment: .topLeading) {
                Rectangle().fill(Color(nsColor: model.reference)).frame(width: Self.swatch, height: Self.swatch)
            }
            .environment(\.waxCustomLook, model.look)
            .environment(\.appearsActive, model.appearsActive)
        }

        static let width: CGFloat = 28
        static let height: CGFloat = 120
        static let gap: CGFloat = 36
        static let margin: CGFloat = 20
        static let swatch: CGFloat = 10
    }

    private struct Fader: View {
        let index: Int
        @ObservedObject var model: Model
        @FocusState private var hasKeyboard: Bool

        var body: some View {
            Color.black
                .frame(width: Faders.width, height: Faders.height)
                .focusable(withLookRing: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .focused($hasKeyboard)
                .onChange(of: model.focused, initial: true) { _, focused in hasKeyboard = focused == index }
        }
    }

    private var window: NSWindow?

    override func tearDown() {
        window?.orderOut(nil)
        window = nil
        super.tearDown()
    }

    private func show(_ model: Model, appearance: NSAppearance.Name) -> NSView {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 180), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        let host = NSHostingView(rootView: Faders(model: model))
        window.contentView = host
        window.orderFront(nil)
        self.window = window
        return host
    }

    /// Runs the main run loop until `condition` holds, for 5 s at most. The window draws when
    /// SwiftUI gets to it, so each test waits for what it checks instead of for a fixed time,
    /// which a loaded machine can overrun.
    private func waitUntil(_ what: String, line: UInt = #line, _ condition: () throws -> Bool) rethrows {
        let deadline = Date().addingTimeInterval(5)
        while try !condition() {
            guard Date() < deadline else { return XCTFail("never happened: \(what)", line: line) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    private func pixel(at point: CGPoint, in view: NSView) throws -> NSColor {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw XCTSkip("can't draw the window")
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        let color = try XCTUnwrap(rep.colorAt(x: Int(point.x * scale), y: Int(point.y * scale)))
        return try XCTUnwrap(color.usingColorSpace(.sRGB))
    }

    /// The color the window draws in the middle of the ring's left edge around fader `index`.
    private func ringPixel(of index: Int, in view: NSView) throws -> NSColor {
        let faderLeft = Faders.margin + CGFloat(index - 1) * (Faders.width + Faders.gap)
        // Halfway through the ring's width, outside the fader's frame.
        let x = faderLeft - LookFocusRing<Rectangle>.outset + LookFocusRing<Rectangle>.lineWidth / 2
        return try pixel(at: CGPoint(x: x, y: view.bounds.height / 2), in: view)
    }

    /// The reference color in the top left corner, as the window draws it over black.
    private func referencePixel(in view: NSView) throws -> NSColor {
        try pixel(at: CGPoint(x: Faders.swatch / 2, y: Faders.swatch / 2), in: view)
    }

    /// The look's accent, as see-through as the system's focus ring: what the ring should be,
    /// worked out here from the pieces rather than from the ring's own style.
    private func expectedRing(_ look: AppLook) -> NSColor {
        let system = NSColor.keyboardFocusIndicatorColor
        let accent = LookPaint.dynamicAccent(look)
        return NSColor(name: nil) { appearance in
            var resolved = accent
            appearance.performAsCurrentDrawingAppearance {
                let alpha = system.usingColorSpace(.sRGB)!.alphaComponent
                resolved = accent.usingColorSpace(.sRGB)!.withAlphaComponent(alpha)
            }
            return resolved
        }
    }

    private func assertSame(_ a: NSColor, _ b: NSColor, _ message: String, line: UInt = #line) {
        let a = a.usingColorSpace(.sRGB)!
        let b = b.usingColorSpace(.sRGB)!
        let distance = max(
            abs(a.redComponent - b.redComponent), abs(a.greenComponent - b.greenComponent),
            abs(a.blueComponent - b.blueComponent))
        XCTAssertLessThan(distance, 0.04, "\(message): drew \(a), expected \(b)", line: line)
    }

    private func isBlack(_ color: NSColor) -> Bool {
        max(color.redComponent, color.greenComponent, color.blueComponent) < 0.02
    }

    func testTheFocusedFaderRingsInTheLooksAccentInLightAndDark() throws {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let model = Model()
            model.look = sunset
            model.focused = 1
            model.reference = expectedRing(sunset)
            let view = show(model, appearance: appearance)
            try waitUntil("a ring around the first fader") { !isBlack(try ringPixel(of: 1, in: view)) }
            assertSame(
                try ringPixel(of: 1, in: view), try referencePixel(in: view),
                "\(appearance.rawValue): ring in the look's accent")
            XCTAssertTrue(isBlack(try ringPixel(of: 2, in: view)), "the fader without the keyboard has no ring")
            window?.orderOut(nil)
        }
    }

    func testTheRingIsNotTheSystemBlueWithALook() throws {
        let model = Model()
        model.look = sunset
        model.focused = 1
        let view = show(model, appearance: .darkAqua)
        try waitUntil("a ring around the first fader") { !isBlack(try ringPixel(of: 1, in: view)) }
        let drawn = try ringPixel(of: 1, in: view)
        // macOS blue is all blue; the Sunset accent is orange.
        XCTAssertGreaterThan(drawn.redComponent, drawn.blueComponent, "ring is \(drawn), still the system blue")
    }

    func testTheRingMovesWithTheKeyboard() throws {
        let model = Model()
        model.look = sunset
        model.focused = 1
        let view = show(model, appearance: .darkAqua)
        try waitUntil("a ring around the first fader") { !isBlack(try ringPixel(of: 1, in: view)) }
        model.focused = 2
        try waitUntil("the ring on the second fader") { !isBlack(try ringPixel(of: 2, in: view)) }
        XCTAssertTrue(isBlack(try ringPixel(of: 1, in: view)), "the ring left the first fader")
    }

    func testTheRingIsGoneWhileTheWindowIsInTheBackground() throws {
        // macOS draws no focus ring in a window in the background; with a look there's none either.
        let model = Model()
        model.look = sunset
        model.focused = 1
        let view = show(model, appearance: .darkAqua)
        try waitUntil("a ring around the first fader") { !isBlack(try ringPixel(of: 1, in: view)) }
        model.appearsActive = false
        try waitUntil("the ring gone in the background") { isBlack(try ringPixel(of: 1, in: view)) }
        model.appearsActive = true
        try waitUntil("the ring back in front") { !isBlack(try ringPixel(of: 1, in: view)) }
    }

    func testTheWaxLookDrawsNoRingOfItsOwn() throws {
        // With the Wax look macOS draws its own ring as before; nothing of ours is drawn on top.
        // Starts with a look, so the check below can't pass before the window has drawn at all.
        let model = Model()
        model.look = sunset
        model.focused = 1
        let view = show(model, appearance: .darkAqua)
        try waitUntil("our ring with a look") { !isBlack(try ringPixel(of: 1, in: view)) }
        model.look = nil
        try waitUntil("our ring gone with the Wax look") { isBlack(try ringPixel(of: 1, in: view)) }
        XCTAssertEqual(
            SpotiglassDesign.focusRingNSColor(appearsActive: true, look: nil), .keyboardFocusIndicatorColor,
            "Edit Look's own rings keep the system's ring color with the Wax look")
    }

    func testTheRingIsAsSeeThroughAsTheSystemRing() {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
                let ring = SpotiglassDesign.focusRingNSColor(appearsActive: true, look: sunset).usingColorSpace(.sRGB)!
                let system = NSColor.keyboardFocusIndicatorColor.usingColorSpace(.sRGB)!
                XCTAssertEqual(ring.alphaComponent, system.alphaComponent, accuracy: 0.01)
            }
        }
    }

    func testInABackgroundWindowEditLooksRingsAreTheGrayedAccent() {
        // Edit Look's rings gray out with the other accents while the window is in the background.
        let live = LookPaint.dynamicAccent(sunset)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
                let ring = SpotiglassDesign.focusRingNSColor(appearsActive: false, look: sunset)
                    .usingColorSpace(.sRGB)!
                let gray = SpotiglassDesign.subduedForInactiveWindow(live).usingColorSpace(.sRGB)!
                let alpha = NSColor.keyboardFocusIndicatorColor.usingColorSpace(.sRGB)!.alphaComponent
                XCTAssertEqual(ring.redComponent, gray.redComponent, accuracy: 0.01, "\(appearance)")
                XCTAssertEqual(ring.greenComponent, gray.greenComponent, accuracy: 0.01, "\(appearance)")
                XCTAssertEqual(ring.blueComponent, gray.blueComponent, accuracy: 0.01, "\(appearance)")
                XCTAssertEqual(ring.alphaComponent, alpha, accuracy: 0.01, "\(appearance)")
            }
        }
    }

    func testTheSameLookHandsBackTheSameRingColor() {
        // A ring color built anew on every redraw reads as a change to SwiftUI (#1205).
        for active in [true, false] {
            XCTAssertTrue(
                SpotiglassDesign.focusRingNSColor(appearsActive: active, look: sunset)
                    === SpotiglassDesign.focusRingNSColor(appearsActive: active, look: sunset))
        }
    }

    // MARK: - Song rows in search results (#1224)

    /// A real song row of search results, which takes the keyboard itself (Full Keyboard Access
    /// moves onto it with Tab), on black; `model.focused == 1` gives it the keyboard.
    private struct SearchRow: View {
        @ObservedObject var model: Model
        @FocusState private var hasKeyboard: Bool
        let store: PinnedItemsStore
        /// Puts the row into the keyboard handling of search results' stack, as the app does.
        var inResultsStack = false
        /// Puts the row into a scroll view as wide as the row, as search results do.
        var inScrollView = false
        @State private var selection = TrackStackSelection()

        static let track = TrackRowViewModel(
            topTrack: PlaylistBrowsingTestFixtures.fallbackTrack(id: "r1", name: "Row", artistId: "a1"),
            listPosition: 1)

        var body: some View {
            TrackStackRow(trackID: Self.track.id, activate: { false }) {
                TrackListRow(
                    trackNumber: 1, track: Self.track, playURI: { _ in }, togglePlayPause: {},
                    isCurrent: false, isPlaying: false, openArtist: { _ in }
                )
            }
            .pinnedItemsStore(store)
            .focused($hasKeyboard)
            .onChange(of: model.focused, initial: true) { _, focused in hasKeyboard = focused == 1 }
            .onChange(of: hasKeyboard) { _, has in model.rowHasKeyboard = has }
            .modifier(ResultsStack(isOn: inResultsStack, selection: $selection))
            .modifier(ResultsScroll(isOn: inScrollView))
            .frame(width: Self.width)
            .padding(Self.margin)
            .background(Color.black)
            .overlay(alignment: .topLeading) {
                Rectangle().fill(Color(nsColor: model.reference)).frame(width: Faders.swatch, height: Faders.swatch)
            }
            .environment(\.waxCustomLook, model.look)
            .environment(\.appearsActive, model.appearsActive)
        }

        static let width: CGFloat = 400
        static let margin: CGFloat = 20
    }

    private struct ResultsStack: ViewModifier {
        let isOn: Bool
        @Binding var selection: TrackStackSelection

        func body(content: Content) -> some View {
            if isOn {
                content.trackStackKeyboard(order: [SearchRow.track.id], selection: $selection) { _ in }
            } else {
                content
            }
        }
    }

    private struct ResultsScroll: ViewModifier {
        let isOn: Bool

        func body(content: Content) -> some View {
            if isOn {
                LookRingRoomScrollView { content }
            } else {
                content
            }
        }
    }

    private func showRow(
        _ model: Model, appearance: NSAppearance.Name, inResultsStack: Bool = false, inScrollView: Bool = false
    ) -> NSView {
        let store = PinnedItemsStore(cache: InMemoryPinnedItemsCache())
        store.bind(userID: "look-focus-ring-tests")
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: SearchRow.width + 2 * SearchRow.margin, height: 100),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        let host = NSHostingView(
            rootView: SearchRow(model: model, store: store, inResultsStack: inResultsStack, inScrollView: inScrollView))
        window.contentView = host
        window.orderFront(nil)
        self.window = window
        return host
    }

    /// The middle of the ring's left edge around the row, outside the row's frame.
    private func rowRingPixel(in view: NSView) throws -> NSColor {
        let x = SearchRow.margin - LookFocusRing<Rectangle>.outset + LookFocusRing<Rectangle>.lineWidth / 2
        return try pixel(at: CGPoint(x: x, y: view.bounds.height / 2), in: view)
    }

    func testAFocusedSearchRowRingsInTheLooksAccentInLightAndDark() throws {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let model = Model()
            model.look = sunset
            model.focused = 1
            model.reference = expectedRing(sunset)
            let view = showRow(model, appearance: appearance)
            try waitUntil("a ring around the row") { !isBlack(try rowRingPixel(in: view)) }
            let drawn = try rowRingPixel(in: view)
            assertSame(drawn, try referencePixel(in: view), "\(appearance.rawValue): row ring in the look's accent")
            // macOS blue is all blue; the Sunset accent is orange.
            XCTAssertGreaterThan(drawn.redComponent, drawn.blueComponent, "row ring is \(drawn), still the system blue")
            window?.orderOut(nil)
        }
    }

    func testASearchRowRingFollowsTheKeyboardAndTheWindowAtOnce() throws {
        let model = Model()
        model.look = sunset
        model.focused = 1
        let view = showRow(model, appearance: .darkAqua)
        try waitUntil("the ring when the row has the keyboard") { !isBlack(try rowRingPixel(in: view)) }
        model.focused = 0
        try waitUntil("the ring gone when the row loses the keyboard") { isBlack(try rowRingPixel(in: view)) }
        model.focused = 1
        try waitUntil("the ring back when the row gets the keyboard again") { !isBlack(try rowRingPixel(in: view)) }
        model.appearsActive = false
        try waitUntil("the ring gone in the background") { isBlack(try rowRingPixel(in: view)) }
        model.appearsActive = true
        try waitUntil("the ring back in front") { !isBlack(try rowRingPixel(in: view)) }
    }

    func testASearchRowDrawsNoRingOfItsOwnWithTheWaxLook() throws {
        let model = Model()
        model.look = sunset
        model.focused = 1
        let view = showRow(model, appearance: .darkAqua)
        try waitUntil("our ring with a look") { !isBlack(try rowRingPixel(in: view)) }
        model.look = nil
        try waitUntil("our ring gone with the Wax look") { isBlack(try rowRingPixel(in: view)) }
    }

    func testASongRowInSearchResultsRingsInTheLooksAccent() throws {
        // Search results' stack switches off its own ring around all the rows; that turned off the
        // ring of the row with the keyboard too, so Tab through the results showed none (#1227).
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let model = Model()
            model.look = sunset
            model.focused = 1
            model.reference = expectedRing(sunset)
            let view = showRow(model, appearance: appearance, inResultsStack: true)
            try waitUntil("a ring around the row in search results") { !isBlack(try rowRingPixel(in: view)) }
            assertSame(
                try rowRingPixel(in: view), try referencePixel(in: view),
                "\(appearance.rawValue): row ring in search results in the look's accent")
            window?.orderOut(nil)
        }
    }

    func testASongRowRingInSearchResultsFollowsTheKeyboardAndTheWindowAtOnce() throws {
        let model = Model()
        model.look = sunset
        model.focused = 1
        let view = showRow(model, appearance: .darkAqua, inResultsStack: true)
        try waitUntil("the ring when the row has the keyboard") { !isBlack(try rowRingPixel(in: view)) }
        model.focused = 0
        try waitUntil("the ring gone when the row loses the keyboard") { isBlack(try rowRingPixel(in: view)) }
        model.focused = 1
        try waitUntil("the ring back when the row gets the keyboard again") { !isBlack(try rowRingPixel(in: view)) }
        model.appearsActive = false
        try waitUntil("the ring gone in the background") { isBlack(try rowRingPixel(in: view)) }
    }

    func testASongRowRingInSearchResultsKeepsItsSidesInTheScrollView() throws {
        // The ring stands out of the row, and search results' scroll view is as wide as the row:
        // without room at its sides it cut the ring's left and right edges off (#1227).
        let model = Model()
        model.look = sunset
        model.focused = 1
        model.reference = expectedRing(sunset)
        let view = showRow(model, appearance: .darkAqua, inResultsStack: true, inScrollView: true)
        try waitUntil("the ring's left edge beside the row") { !isBlack(try rowRingPixel(in: view)) }
        assertSame(
            try rowRingPixel(in: view), try referencePixel(in: view), "the ring's left edge in the look's accent")
    }

    /// Three song rows in a scroll view too short for them, as search results' scroll view, scrolled
    /// to its top or its end; `model.focused` picks the row with the keyboard (1 is the first, 3 the
    /// last).
    private struct ScrolledRows: View {
        @ObservedObject var model: Model
        let store: PinnedItemsStore
        let anchor: UnitPoint
        /// A plain scroll view instead of search results' one with room for the ring, as before #1227.
        var plain = false

        static let tracks = (1...3).map { index in
            TrackRowViewModel(
                topTrack: PlaylistBrowsingTestFixtures.fallbackTrack(
                    id: "r\(index)", name: "Row \(index)", artistId: "a1"),
                listPosition: index)
        }

        var body: some View {
            Group {
                if plain {
                    ScrollView { rows }
                } else {
                    LookRingRoomScrollView { rows }
                }
            }
            .defaultScrollAnchor(anchor)
            .pinnedItemsStore(store)
            .frame(width: SearchRow.width, height: Self.height)
            .padding(SearchRow.margin)
            .background(Color.black)
            .overlay(alignment: .topLeading) {
                Rectangle().fill(Color(nsColor: model.reference)).frame(width: Faders.swatch, height: Faders.swatch)
            }
            .environment(\.waxCustomLook, model.look)
            .environment(\.appearsActive, model.appearsActive)
        }

        private var rows: some View {
            VStack(spacing: 0) {
                ForEach(Self.tracks) { track in
                    ScrolledRow(track: track, model: model)
                }
            }
        }

        /// Shorter than the three rows together, so only part of them is in view.
        static let height: CGFloat = 90
    }

    private struct ScrolledRow: View {
        let track: TrackRowViewModel
        @ObservedObject var model: Model
        @FocusState private var hasKeyboard: Bool

        var body: some View {
            TrackStackRow(trackID: track.id, activate: { false }) {
                TrackListRow(
                    trackNumber: track.listPosition, track: track, playURI: { _ in }, togglePlayPause: {},
                    isCurrent: false, isPlaying: false, openArtist: { _ in }
                )
            }
            .focused($hasKeyboard)
            .onChange(of: model.focused, initial: true) { _, focused in
                hasKeyboard = focused == track.listPosition
            }
            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .global)
            } action: { frame in
                model.rowFrames[track.listPosition] = frame
            }
        }
    }

    private func showScrolledRows(
        _ model: Model, appearance: NSAppearance.Name, anchor: UnitPoint, plain: Bool = false
    ) -> NSView {
        let store = PinnedItemsStore(cache: InMemoryPinnedItemsCache())
        store.bind(userID: "look-focus-ring-tests")
        let window = NSWindow(
            contentRect: NSRect(
                x: 0, y: 0, width: SearchRow.width + 2 * SearchRow.margin,
                height: ScrolledRows.height + 2 * SearchRow.margin),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        let host = NSHostingView(rootView: ScrolledRows(model: model, store: store, anchor: anchor, plain: plain))
        window.contentView = host
        window.orderFront(nil)
        self.window = window
        return host
    }

    /// The middle of the ring's top edge, just above the scroll view, around a row at its top.
    private func topRingPixel(in view: NSView) throws -> NSColor {
        let y = SearchRow.margin - LookFocusRing<Rectangle>.outset + LookFocusRing<Rectangle>.lineWidth / 2
        return try pixel(at: CGPoint(x: view.bounds.width / 2, y: y), in: view)
    }

    /// The middle of the ring's bottom edge, just below the scroll view, around a row at its end.
    private func bottomRingPixel(in view: NSView) throws -> NSColor {
        let y =
            SearchRow.margin + ScrolledRows.height + LookFocusRing<Rectangle>.outset
            - LookFocusRing<Rectangle>.lineWidth / 2
        return try pixel(at: CGPoint(x: view.bounds.width / 2, y: y), in: view)
    }

    func testASongRowAtTheTopOrEndOfSearchResultsKeepsItsWholeRing() throws {
        // A scroll view cuts off what reaches past its top and bottom too: the first row with the
        // results at their top lost the ring's top edge, and the last row with the results
        // scrolled to their end lost its bottom edge (#1304).
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            for (focused, anchor, edge) in [(1, UnitPoint.top, "top"), (3, UnitPoint.bottom, "bottom")] {
                let model = Model()
                model.look = sunset
                model.reference = expectedRing(sunset)
                let view = showScrolledRows(model, appearance: appearance, anchor: anchor)
                // The keyboard comes to the row once the results are on screen, as a Tab brings it.
                waitUntil("all three rows laid out") { model.rowFrames.count == ScrolledRows.tracks.count }
                model.focused = focused
                let ringPixel = edge == "top" ? topRingPixel : bottomRingPixel
                try waitUntil("\(appearance.rawValue): the ring's \(edge) edge") { !isBlack(try ringPixel(view)) }
                assertSame(
                    try ringPixel(view), try referencePixel(in: view),
                    "\(appearance.rawValue): the ring's \(edge) edge in the look's accent")
                window?.orderOut(nil)
            }
        }
    }

    func testTheRoomForTheRingMovesNoRowAtTheTopOrEndOfSearchResults() throws {
        // The room at the top and bottom must not move anything on the page: at the results' top
        // and at their end, every row sits exactly where it sits in a plain scroll view (#1304).
        for anchor in [UnitPoint.top, .bottom] {
            var framesByScrollView: [Bool: [Int: CGRect]] = [:]
            for plain in [true, false] {
                let model = Model()
                model.look = sunset
                _ = showScrolledRows(model, appearance: .darkAqua, anchor: anchor, plain: plain)
                waitUntil("all three rows laid out") { model.rowFrames.count == ScrolledRows.tracks.count }
                framesByScrollView[plain] = model.rowFrames
                window?.orderOut(nil)
            }
            XCTAssertEqual(
                framesByScrollView[false], framesByScrollView[true],
                "rows moved at the results' \(anchor == .top ? "top" : "end")")
        }
    }

    func testARingScrolledPartlyOutOfSearchResultsStaysCutOffPastItsRoom() throws {
        // The room past the results' edges is the ring's outset and no more: a row with the
        // keyboard scrolled partly above the results took its whole ring along over the filters.
        let model = Model()
        model.look = sunset
        let view = showScrolledRows(model, appearance: .darkAqua, anchor: .bottom)
        waitUntil("all three rows laid out") { model.rowFrames.count == ScrolledRows.tracks.count }
        // Scrolled to the end, the second row reaches above the results' top edge.
        model.focused = 2
        let x = SearchRow.margin - LookFocusRing<Rectangle>.outset + LookFocusRing<Rectangle>.lineWidth / 2
        let insideRoom = CGPoint(x: x, y: SearchRow.margin + 20)
        try waitUntil("the ring's left edge beside the row") { !isBlack(try pixel(at: insideRoom, in: view)) }
        let pastRoom = CGPoint(x: x, y: SearchRow.margin - 2 * LookFocusRing<Rectangle>.outset)
        XCTAssertTrue(isBlack(try pixel(at: pastRoom, in: view)), "the ring shows above the results past its room")
    }

    func testSearchResultsShowNothingButTheRingPastTheirEdges() throws {
        // The room for the ring is only around the ring: the rest of the results stays cut off at
        // the scroll view's edges, or a sliver of the row or heading scrolling away showed in the
        // gap under the filters (#1304).
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 130), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(
            rootView: LookRingRoomScrollView { Color.white.frame(height: 400) }
                .defaultScrollAnchor(.center)
                .frame(width: 160, height: 90)
                .padding(20)
                .background(Color.black))
        window.contentView = host
        window.orderFront(nil)
        self.window = window
        let inside = CGPoint(x: 100, y: 65)
        try waitUntil("the content in the scroll view") { !isBlack(try pixel(at: inside, in: host)) }
        let outset = LookFocusRing<Rectangle>.outset
        for (edge, point) in [
            ("top", CGPoint(x: 100, y: 20 - outset / 2)), ("bottom", CGPoint(x: 100, y: 110 + outset / 2)),
            ("left", CGPoint(x: 20 - outset / 2, y: 65)), ("right", CGPoint(x: 180 + outset / 2, y: 65)),
        ] {
            XCTAssertTrue(isBlack(try pixel(at: point, in: host)), "the content shows past the \(edge) edge")
        }
    }

    /// A control as wide as search results' scroll view, painted past its own edges where macOS draws
    /// its ring, which the window's pixels can't show.
    private struct ControlWithRingSpace: View {
        @ObservedObject var model: Model
        @FocusState private var hasKeyboard: Bool

        var body: some View {
            LookRingRoomScrollView {
                Color.white
                    .frame(height: 40)
                    .padding(-LookFocusRing<Rectangle>.outset)
                    .focusable(withLookRing: Rectangle())
                    .focused($hasKeyboard)
                    .onChange(of: model.focused) { _, focused in hasKeyboard = focused == 1 }
            }
            .frame(width: 160, height: 90)
            .padding(20)
            .background(Color.black)
            .environment(\.waxCustomLook, model.look)
            .environment(\.appearsActive, model.appearsActive)
        }
    }

    func testMacOSsRingHasRoomAtTheEdgesOfSearchResultsWithTheWaxLook() throws {
        // The scroll view only made room for the look's own ring, and cut the sides and the top off
        // macOS's ring with the Wax look (#1320).
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 130), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let model = Model()
        let host = NSHostingView(rootView: ControlWithRingSpace(model: model))
        window.contentView = host
        window.orderFront(nil)
        self.window = window
        try waitUntil("the control in the scroll view") { !isBlack(try pixel(at: CGPoint(x: 100, y: 40), in: host)) }
        let outset = LookFocusRing<Rectangle>.outset
        let edges = [
            ("left", CGPoint(x: 20 - outset / 2, y: 40)), ("right", CGPoint(x: 180 + outset / 2, y: 40)),
            ("top", CGPoint(x: 100, y: 20 - outset / 2)),
        ]
        for (edge, point) in edges {
            XCTAssertTrue(isBlack(try pixel(at: point, in: host)), "room at the \(edge) without a ring")
        }
        model.focused = 1
        for (edge, point) in edges {
            try waitUntil("room for the ring at the \(edge)") { !isBlack(try pixel(at: point, in: host)) }
        }
        model.focused = 0
        for (edge, point) in edges {
            try waitUntil("no more room at the \(edge)") { isBlack(try pixel(at: point, in: host)) }
        }
    }

    /// A focusable row inside search results' real keyboard handling; reports whether focus effects
    /// are on inside the row, which is what decides whether macOS draws its ring there.
    private struct RowInResultsStack: View {
        let look: AppLook?
        let report: (Bool) -> Void
        @State private var selection = TrackStackSelection()

        var body: some View {
            EffectProbe(report: report)
                .frame(width: 40, height: 40)
                .focusable(withLookRing: Rectangle())
                .trackStackKeyboard(order: ["r1"], selection: $selection) { _ in }
                .environment(\.waxCustomLook, look)
        }
    }

    func testRowsInSearchResultsKeepMacOSsRingWithTheWaxLook() throws {
        // With the Wax look the row's ring is macOS's own, which the window's pixels can't show; so
        // this reads the setting it goes by inside the stack, for both looks (#1227).
        for look in [nil, sunset] {
            var enabled: Bool?
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 80, height: 80), styleMask: [.titled], backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: RowInResultsStack(look: look) { enabled = $0 })
            window.orderFront(nil)
            self.window = window
            waitUntil("the row drew") { enabled != nil }
            XCTAssertEqual(
                enabled, look == nil, "focus effects inside the stack's rows, look: \(String(describing: look))")
            window.orderOut(nil)
        }
    }

    /// A focusable control inside a container that switched focus effects off for everything
    /// it holds; reports whether focus effects are on inside the control, which is what
    /// decides whether macOS draws its own ring there.
    private struct ControlInQuietContainer: View {
        let look: AppLook?
        let report: (Bool) -> Void

        var body: some View {
            EffectProbe(report: report)
                .frame(width: 40, height: 40)
                .focusable(withLookRing: Rectangle())
                .focusEffectDisabled()
                .environment(\.waxCustomLook, look)
        }
    }

    private struct EffectProbe: View {
        let report: (Bool) -> Void
        @Environment(\.isFocusEffectEnabled) private var isFocusEffectEnabled

        var body: some View {
            Color.black.onChange(of: isFocusEffectEnabled, initial: true) { _, enabled in report(enabled) }
        }
    }

    func testTheWaxLookDoesNotTurnTheSystemRingBackOnInsideAQuietContainer() throws {
        // With the Wax look the control leaves the system's ring to macOS; inside a container
        // that switched focus effects off it must stay off, as with a plain `.focusable()` (#1224). The window's
        // pixels can't show macOS's own ring, so this reads the setting it goes by.
        for look in [nil, sunset] {
            var enabled: Bool?
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 80, height: 80), styleMask: [.titled], backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: ControlInQuietContainer(look: look) { enabled = $0 })
            window.orderFront(nil)
            self.window = window
            waitUntil("the control drew") { enabled != nil }
            XCTAssertEqual(enabled, false, "focus effects back on inside the stack, look: \(String(describing: look))")
            window.orderOut(nil)
        }
    }
}
