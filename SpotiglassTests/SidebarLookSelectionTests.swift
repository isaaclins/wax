import AppKit
import SwiftUI
import XCTest

@testable import Spotiglass

/// With a look of your own, the sidebars' selected row takes the look's accent instead of the
/// system's blue (#1216). These run a real sidebar `List` in a window, as both sidebars are built.
@MainActor
final class SidebarLookSelectionTests: XCTestCase {
    private let sunset = AppLook(colors: [LookColor(hue: 0.11, reach: 0.75), LookColor(hue: 0.92, reach: 0.6)])

    /// What the window shows: the selection and the look can change from the test.
    @MainActor
    private final class Model: ObservableObject {
        @Published var selection: String? = "b"
        @Published var look: AppLook?
        @Published var showsSidebar = true
        @Published var rows = ["a", "b", "c"]
        let highlight: SidebarLookHighlight

        /// `highlight`: another sidebar's, for one shown in its place.
        init(highlight: SidebarLookHighlight? = nil) {
            self.highlight = highlight ?? SidebarLookHighlight()
        }
    }

    /// Stands in for the key window: a test window is never key.
    private final class KeyWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }

    private struct Sidebar: View {
        @ObservedObject var model: Model

        var body: some View {
            if model.showsSidebar {
                List(selection: $model.selection) {
                    // The rows read the highlight, as in both sidebars, so SwiftUI notices a change
                    // to it published inside its update.
                    ForEach(model.rows, id: \.self) { Text($0).sidebarRowLabelOnLook(tag: $0).tag($0) }
                }
                .listStyle(.sidebar)
                .environment(\.sidebarLookHighlight, model.highlight)
                .environment(\.waxCustomLook, model.look)
                .background(
                    SidebarLookSelection(look: model.look, selection: model.selection, highlight: model.highlight))
            } else {
                Color.clear
            }
        }
    }

    private var windows: [NSWindow] = []

    override func tearDown() {
        for window in windows { window.orderOut(nil) }
        windows = []
        super.tearDown()
    }

    private func show(_ model: Model, appearance: NSAppearance.Name = .aqua, key: Bool = false) -> NSWindow {
        let frame = NSRect(x: 0, y: 0, width: 240, height: 200)
        let window =
            key
            ? KeyWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
            : NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = NSHostingView(rootView: Sidebar(model: model))
        window.orderFront(nil)
        windows.append(window)
        waitUntil("the list shows its selected row") {
            (try? self.table(in: window)).map {
                $0.selectedRow >= 0 && $0.rowView(atRow: $0.selectedRow, makeIfNecessary: false) != nil
            } ?? false
        }
        return window
    }

    /// Runs the main loop until `condition` holds: on the list's own signals, however busy the
    /// Mac is, not after a fixed time (`RunLoop.run(until:)` returns early after any event).
    private func waitUntil(_ what: String, timeout: TimeInterval = 10, _ condition: @escaping () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        XCTAssertTrue(condition(), "timed out: \(what)")
    }

    /// Runs the main loop until every block queued on the main queue so far has run (the main
    /// queue runs them in order): a signal, not a fixed time.
    private func runWhatIsQueued() {
        let ran = expectation(description: "the main queue has run what was queued before")
        DispatchQueue.main.async { ran.fulfill() }
        wait(for: [ran], timeout: 10)
    }

    private func table(in window: NSWindow) throws -> NSTableView {
        var stack: [NSView] = window.contentView.map { [$0] } ?? []
        while let view = stack.popLast() {
            if let table = view as? NSTableView { return table }
            stack.append(contentsOf: view.subviews)
        }
        throw XCTSkip("no table behind the sidebar list")
    }

    /// The look's highlight when there is exactly one and it sits in the selected row.
    private func highlight(in table: NSTableView) -> SidebarLookHighlightView? {
        let found = highlights(in: table)
        guard found.count == 1, found[0].row == table.selectedRow else { return nil }
        return found[0].view
    }

    private func highlights(in table: NSTableView) -> [(row: Int, view: SidebarLookHighlightView)] {
        (0..<table.numberOfRows).flatMap { row -> [(row: Int, view: SidebarLookHighlightView)] in
            guard let rowView = table.rowView(atRow: row, makeIfNecessary: false) else { return [] }
            return rowView.subviews.compactMap { $0 as? SidebarLookHighlightView }.map { (row, $0) }
        }
    }

    /// The highlight styles macOS draws the table's rows with, each once.
    private func rowStyles(in table: NSTableView) -> Set<NSTableView.SelectionHighlightStyle> {
        var styles: Set<NSTableView.SelectionHighlightStyle> = []
        table.enumerateAvailableRowViews { rowView, _ in styles.insert(rowView.selectionHighlightStyle) }
        return styles
    }

    private func srgb(_ color: NSColor) -> [CGFloat] {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        return [rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent]
    }

    // MARK: Done means 2: the Wax look stays exactly as macOS draws it

    func testWithTheWaxLookTheListKeepsTheSystemHighlight() throws {
        let model = Model()
        let window = show(model)
        let table = try table(in: window)
        let systemStyle = table.selectionHighlightStyle

        XCTAssertNotEqual(systemStyle, .none, "the sidebar list draws its own highlight")
        XCTAssertTrue(highlights(in: table).isEmpty)
    }

    // MARK: Done means 1: a look of your own paints the selection in its accent

    func testALookReplacesTheSystemBlueWithItsAccentAndTheWaxLookBringsItBack() throws {
        let model = Model()
        let window = show(model)
        let table = try table(in: window)
        let systemStyle = table.selectionHighlightStyle

        model.look = sunset
        waitUntil("the look's highlight is in the selected row") { self.highlight(in: table) != nil }
        XCTAssertEqual(rowStyles(in: table), [.none], "the system's blue highlight is off")
        let drawn = try XCTUnwrap(highlight(in: table), "the selected row has the look's highlight")
        // The window isn't key in a test run, so it is the background window's gray.
        XCTAssertEqual(
            srgb(drawn.fill),
            srgb(
                SidebarLookSelectionPaint.resolved(
                    SidebarLookSelectionPaint.fill(sunset, state: .inactive), in: window.effectiveAppearance)))

        // A new selection moves it along.
        model.selection = "c"
        waitUntil("the highlight moves to the new selection") {
            table.selectedRow == 2 && self.highlight(in: table) != nil
        }

        model.look = nil
        waitUntil("the Wax look puts the system highlight back") {
            self.rowStyles(in: table) == [systemStyle] && self.highlights(in: table).isEmpty
        }
        XCTAssertEqual(table.selectionHighlightStyle, systemStyle, "the table's own style was never touched")
        XCTAssertNil(highlight(in: table))
    }

    func testTheFocusedFillIsTheLooksAccentTheUnfocusedASoftWashAndTheBackgroundWindowGray() {
        let light = NSAppearance(named: .aqua)!
        let accent = LookAccentCache.shared.accents(sunset).accent
        let focused = SidebarLookSelectionPaint.resolved(
            SidebarLookSelectionPaint.fill(sunset, state: .focused), in: light)
        let unfocused = SidebarLookSelectionPaint.resolved(
            SidebarLookSelectionPaint.fill(sunset, state: .unfocused), in: light)
        let inactive = SidebarLookSelectionPaint.resolved(
            SidebarLookSelectionPaint.fill(sunset, state: .inactive), in: light)

        XCTAssertEqual(srgb(focused), srgb(SidebarLookSelectionPaint.resolved(accent, in: light)))
        XCTAssertEqual(srgb(unfocused)[0..<3], srgb(focused)[0..<3], "the same hue, softer")
        XCTAssertEqual(srgb(unfocused)[3], SidebarLookSelectionPaint.unfocusedAccentOpacity, accuracy: 0.001)
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 0
        (inactive.usingColorSpace(.sRGB) ?? inactive).getHue(
            &hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        XCTAssertLessThan(saturation, 0.05, "a background window's selection is gray")
    }

    func testTheStateFollowsTheKeyWindowAndTheKeyboard() {
        XCTAssertEqual(SidebarLookSelectionPaint.state(windowIsKey: true, listHasKeyboard: true), .focused)
        XCTAssertEqual(SidebarLookSelectionPaint.state(windowIsKey: true, listHasKeyboard: false), .unfocused)
        XCTAssertEqual(SidebarLookSelectionPaint.state(windowIsKey: false, listHasKeyboard: true), .inactive)
        XCTAssertEqual(SidebarLookSelectionPaint.state(windowIsKey: false, listHasKeyboard: false), .inactive)
    }

    // MARK: Done means 3: the label is picked by the accent's luminance

    private struct Probe: View {
        let onRead: (Color?) -> Void
        @Environment(\.sidebarLabelOnAccent) private var label

        var body: some View {
            let _ = onRead(label)
            Color.clear.frame(width: 10, height: 10)
        }
    }

    /// The label a row tagged `tag` takes when the sidebar highlights `highlighted`.
    private func label(look: AppLook?, highlighted: String?, tag: String = "b", scheme: ColorScheme) -> Color? {
        var seen: Color?
        let highlight = SidebarLookHighlight()
        highlight.row = highlighted.map(AnyHashable.init)
        let view = Probe { seen = $0 }
            .sidebarRowLabelOnLook(tag: tag)
            .environment(\.sidebarLookHighlight, highlight)
            .environment(\.waxCustomLook, look)
            .environment(\.colorScheme, scheme)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 10, height: 10)
        host.layoutSubtreeIfNeeded()
        return seen
    }

    private func isWhite(_ color: Color, scheme: ColorScheme) -> Bool {
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        return color.resolve(in: environment).red > 0.5
    }

    func testOnTheFullAccentTheLabelIsPickedByTheAccentsLuminance() throws {
        for (scheme, name) in [(ColorScheme.light, NSAppearance.Name.aqua), (.dark, .darkAqua)] {
            let label = try XCTUnwrap(
                label(look: sunset, highlighted: "b", scheme: scheme), "\(scheme): the highlighted row takes a label")
            let fill = SidebarLookSelectionPaint.resolved(
                SidebarLookSelectionPaint.fill(sunset, state: .focused), in: NSAppearance(named: name)!)
            let wantsWhite =
                SpotiglassDesign.contrastingLabel(on: fill, threshold: SpotiglassDesign.lookLabelThreshold) == .white
            XCTAssertEqual(isWhite(label, scheme: scheme), wantsWhite, "\(scheme)")
        }
        // The look's accent is light in dark mode: a black label there, where the list puts white.
        XCTAssertFalse(isWhite(try XCTUnwrap(label(look: sunset, highlighted: "b", scheme: .dark)), scheme: .dark))
    }

    func testOtherRowsAndTheWaxLookKeepTheirLabels() {
        XCTAssertNil(label(look: sunset, highlighted: "a", scheme: .dark), "another row is highlighted")
        XCTAssertNil(label(look: sunset, highlighted: nil, scheme: .dark), "nothing on the full accent")
        XCTAssertNil(label(look: nil, highlighted: "b", scheme: .dark), "the Wax look keeps the system's labels")
    }

    /// The sidebar tells its rows which one is on the full accent only while the list has the
    /// keyboard in the key window; a test window is never key, so here it says none.
    func testABackgroundWindowHighlightsNoRowsLabel() throws {
        let model = Model()
        model.look = sunset
        let window = show(model)
        let table = try table(in: window)
        waitUntil("the look's highlight is in the selected row") { self.highlight(in: table) != nil }
        XCTAssertNil(model.highlight.row)
    }

    // MARK: #1332: showing a sidebar with a look on publishes nothing

    /// Switching the table's own highlight off made the list write the selection it already had
    /// into its binding, inside SwiftUI's update.
    func testShowingASidebarWithALookPublishesNothing() throws {
        let model = Model()
        model.look = sunset
        var published = 0
        let watches = [model.objectWillChange, model.highlight.objectWillChange].map { $0.sink { published += 1 } }
        defer { for watch in watches { watch.cancel() } }

        let window = show(model)
        let table = try table(in: window)
        waitUntil("the look's highlight is in the selected row") { self.highlight(in: table) != nil }
        runWhatIsQueued()
        XCTAssertEqual(rowStyles(in: table), [.none], "the system's highlight is off")
        XCTAssertEqual(published, 0, "nothing is selected by showing the sidebar, so nothing is published")
    }

    /// Changing the look under a shown sidebar switches the rows' own highlight off and on again,
    /// and leaves the selection alone.
    func testChangingTheLookOfAShownSidebarDoesntWriteItsSelection() throws {
        let model = Model()
        let window = show(model)
        let table = try table(in: window)
        let systemStyle = table.selectionHighlightStyle
        var written: [String?] = []
        let watch = model.$selection.dropFirst().sink { written.append($0) }
        defer { watch.cancel() }

        for look in [sunset, nil, sunset] {
            model.look = look
            waitUntil("the rows' own highlight follows the look") {
                self.rowStyles(in: table) == [look == nil ? systemStyle : .none]
            }
            runWhatIsQueued()
        }
        XCTAssertEqual(written, [], "the look changed, not the selection")
    }

    /// The rows' own highlight is off row by row, so a newly selected row has to get the look's in
    /// the same pass of the list, before anything is drawn.
    func testTheHighlightMovesWithTheSelectionBeforeAnythingIsDrawn() throws {
        let model = Model()
        model.look = sunset
        let window = show(model)
        let table = try table(in: window)
        waitUntil("the look's highlight is in the selected row") { self.highlight(in: table) != nil }
        runWhatIsQueued()

        model.selection = "c"
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(table.selectedRow, 2, "the list selected the row")
        XCTAssertNotNil(highlight(in: table), "the highlight moved along at once")
        XCTAssertEqual(rowStyles(in: table), [.none])
    }

    /// The table recycles the views of rows scrolled away: none may come back with the other
    /// look's highlight style.
    func testRowsScrolledInFollowTheLook() throws {
        let model = Model()
        model.rows = (0..<200).map { "row \($0)" }
        model.selection = "row 1"
        model.look = sunset
        let window = show(model)
        let table = try table(in: window)
        let systemStyle = table.selectionHighlightStyle

        for look in [sunset, nil, sunset, nil] {
            model.look = look
            let style = look == nil ? systemStyle : .none
            waitUntil("the rows on screen follow the look") { self.rowStyles(in: table) == [style] }
            for row in [40, 120, 199, 60, 0] {
                table.scrollRowToVisible(row)
                window.displayIfNeeded()
                runWhatIsQueued()
                XCTAssertNotNil(table.rowView(atRow: row, makeIfNecessary: false), "row \(row) is on screen")
                XCTAssertEqual(rowStyles(in: table), [style], "scrolled to row \(row)")
            }
        }
    }

    /// A row that joined a shown list (a new playlist) comes with the table's own highlight, and
    /// nothing says so. Pressed, it selects at once but the selection only counts as changed when
    /// the mouse comes up: it may not show the system blue until then.
    func testARowAddedToAShownListIsNeverBlueWhilePressed() throws {
        try XCTSkipIf(
            ProcessInfo.processInfo.environment["WAX_POSTED_CLICKS_DONT_SELECT"] == "1",
            "posted clicks don't select rows here, see LongListScrollCostTests")
        let model = Model()
        model.look = sunset
        let window = show(model, key: true)
        let table = try table(in: window)
        // The list already has the keyboard, so the press doesn't move it, which would refresh too.
        XCTAssertTrue(window.makeFirstResponder(table))
        waitUntil("the look's highlight is in the selected row") { self.highlight(in: table) != nil }
        model.rows.append("new")
        waitUntil("the list shows its new row") {
            table.numberOfRows == 4 && table.rowView(atRow: 3, makeIfNecessary: false) != nil
        }
        runWhatIsQueued()

        let rect = table.rect(ofRow: 3)
        let point = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(
                NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                    pressure: type == .leftMouseDown ? 1 : 0))
        }
        let up = try mouse(.leftMouseUp)
        var pressed: (row: Int, styles: Set<NSTableView.SelectionHighlightStyle>)?
        // Runs while the table follows the mouse, and only then lets go.
        let whilePressed = Timer(timeInterval: 0.02, repeats: true) { _ in
            MainActor.assumeIsolated {
                if pressed == nil { pressed = (table.selectedRow, self.rowStyles(in: table)) }
                NSApp.postEvent(up, atStart: false)
            }
        }
        RunLoop.main.add(whilePressed, forMode: .eventTracking)
        table.mouseDown(with: try mouse(.leftMouseDown))
        whilePressed.invalidate()

        XCTAssertEqual(pressed?.row, 3, "the new row is selected while it is pressed")
        XCTAssertEqual(pressed?.styles, [.none], "and doesn't show the system blue")
    }

    // MARK: #1249: a sidebar going away clears its rows' highlight once, after SwiftUI's update

    func testDismantlingASidebarClearsTheRowsHighlightOnceOutsideTheUpdate() throws {
        let model = Model()
        model.look = sunset
        let window = show(model)
        let table = try table(in: window)
        waitUntil("the look's highlight is in the selected row") { self.highlight(in: table) != nil }
        // Let the scheduled refreshes run, then stand in for the key window, where the selected
        // row sits on the full accent (a test window is never key).
        runWhatIsQueued()
        model.highlight.row = "b"

        var insideUpdate = false
        var publishedInsideUpdate = 0
        var published = 0
        let watch = model.highlight.objectWillChange.sink {
            published += 1
            if insideUpdate { publishedInsideUpdate += 1 }
        }
        defer { watch.cancel() }

        // The sidebar goes away, as when Settings closes: SwiftUI dismantles the anchor and takes
        // it out of the window in this one update.
        insideUpdate = true
        model.showsSidebar = false
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        insideUpdate = false
        XCTAssertNil(table.window, "the sidebar is gone")
        XCTAssertEqual(publishedInsideUpdate, 0, "nothing is published inside SwiftUI's update")

        waitUntil("the rows' highlight is cleared") { model.highlight.row == nil }
        runWhatIsQueued()
        XCTAssertEqual(published, 1, "the highlight is cleared once")
    }

    /// A sidebar shown in the place of one going away, sharing its rows' highlight, says which row
    /// is on the full accent before the one going away clears it, even the same row: it keeps it.
    func testASidebarGoingAwayLeavesTheHighlightASidebarInItsPlaceSet() throws {
        let model = Model()
        model.look = sunset
        let window = show(model)
        let table = try table(in: window)
        waitUntil("the look's highlight is in the selected row") { self.highlight(in: table) != nil }

        let replacement = Model(highlight: model.highlight)
        replacement.look = sunset
        let other = show(replacement, key: true)
        let otherTable = try self.table(in: other)
        other.makeFirstResponder(otherTable)
        waitUntil("the sidebar in its place puts its selected row on the full accent") {
            model.highlight.row == AnyHashable("b")
        }

        model.showsSidebar = false
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        XCTAssertNil(table.window, "the first sidebar is gone")
        runWhatIsQueued()
        XCTAssertEqual(model.highlight.row, AnyHashable("b"), "the sidebar in its place keeps its row")
    }
}
