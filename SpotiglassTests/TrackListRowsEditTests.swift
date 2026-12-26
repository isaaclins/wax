import AppKit
import SwiftUI
import ViewInspector
import XCTest

@testable import Spotiglass

/// Delete and a drop in a long list (#1127). The page's songs changing makes SwiftUI's list walk
/// all of them: Delete on one song of a 1,000-song playlist took 60-85 ms to show, a drop about
/// 70 ms. The table now hides (or moves) the rows itself in the frame of the input, and the
/// page's change follows in the next; and a change of the songs builds again only the rows whose
/// own song changed.
@MainActor
final class TrackListRowsEditTests: XCTestCase {
    override func tearDown() {
        ViewTestHost.tearDownAll()
        #if DEBUG
            ViewBodyTally.counts = nil
        #endif
        super.tearDown()
    }

    // MARK: - The page's songs

    private final class Page: ObservableObject {
        @Published var tracks: [TrackRowViewModel]
        @Published var selection: Set<String> = []
        @Published var showsList = true
        var showsAtOnce = true
        /// `false`: only the first songs of the list are read so far.
        var tracksAreComplete = true
        /// Songs a Delete keeps, as a playlist keeps a local file or an episode.
        var kept: Set<String> = []
        var deletes: [Set<String>] = []
        var moves: [(source: IndexSet, destination: Int)] = []

        init(count: Int, idPrefix: String = "t") {
            tracks = TrackRowViewModel.numberedTopTracks(
                (0..<count).map {
                    PlaylistBrowsingTestFixtures.fallbackTrack(
                        id: "\(idPrefix)\($0)", name: "Track \($0)", artistId: "a")
                })
        }

        func delete(_ ids: Set<String>) -> TrackListRowsEdit {
            let leaving = ids.subtracting(kept)
            return TrackListRowsEdit(showsAtOnce: showsAtOnce, leavingIDs: kept.isEmpty ? nil : leaving) { [self] in
                deletes.append(leaving)
                selection = []
                tracks.removeAll { leaving.contains($0.id) }
            }
        }

        func move(_ source: IndexSet, to destination: Int) -> TrackListRowsEdit {
            TrackListRowsEdit(showsAtOnce: showsAtOnce) { [self] in
                moves.append((source, destination))
                tracks.move(fromOffsets: source, toOffset: destination)
            }
        }
    }

    private struct PageView: View {
        @ObservedObject var page: Page

        var body: some View {
            if page.showsList {
                list
            }
        }

        private var list: some View {
            TrackListView(
                tracks: page.tracks,
                selection: $page.selection,
                rowBuilder: { row in
                    TrackListRow(
                        trackNumber: row.listPosition, track: row, playURI: { _ in }, togglePlayPause: {},
                        isCurrent: false, isPlaying: false, openArtist: { _ in },
                        drawsRowHighlights: false, handlesClicks: false
                    )
                },
                moveRows: { page.move($0, to: $1) },
                deleteSelection: { ids, _ in page.delete(ids) },
                rowContentKey: AnyHashable("list"),
                headerContent: AnyView(Text("Header").frame(height: 40)),
                tracksAreComplete: page.tracksAreComplete
            )
        }
    }

    private func show(_ page: Page) throws -> (table: NSTableView, window: NSWindow) {
        let pins = PinnedItemsStore(cache: InMemoryPinnedItemsCache())
        pins.bind(userID: "rows-edit-tests")
        let controller = ViewTestHost.host(
            PageView(page: page).pinnedItemsStore(pins), size: CGSize(width: 700, height: 500), takesClicks: true)
        let window = try XCTUnwrap(controller.view.window)
        window.setContentSize(NSSize(width: 700, height: 500))
        window.orderFrontRegardless()
        var found: NSTableView?
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: {
                found = Self.firstTableView(in: controller.view)
                return found.map { $0.numberOfRows > page.tracks.count && $0.visibleRect.height > 0 } ?? false
            }), "the table never showed the songs")
        return (try XCTUnwrap(found), window)
    }

    private static func firstTableView(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        for subview in view.subviews {
            if let found = firstTableView(in: subview) { return found }
        }
        return nil
    }

    /// What the list's Delete runs with the selected songs. The key itself reaches SwiftUI's
    /// delete command only in the running app (the latency probe presses it there, #1127).
    private func pressDelete(on table: NSTableView, page: Page) throws {
        let list = try XCTUnwrap(TrackListTableFocus.owning(table), "the list's table has no list")
        list.delete(page.selection, withoutAsking: false)
    }

    /// Records `state` after each frame Core Animation commits on the main run loop, until stopped:
    /// what that frame showed. It runs in the same place as the list's work for the next frame
    /// (`MainRunLoop.afterThisFrame`), and before it, since it was added first.
    private final class FrameRecorder<State> {
        private(set) var frames: [State] = []
        private var observer: CFRunLoopObserver?

        init(_ state: @escaping () -> State) {
            observer = CFRunLoopObserverCreateWithHandler(
                kCFAllocatorDefault, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue, true,
                2_000_001
            ) { [weak self] _, _ in self?.frames.append(state()) }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }

        func stop() {
            if let observer { CFRunLoopObserverInvalidate(observer) }
            observer = nil
        }
    }

    private func select(row: Int, of table: NSTableView, page: Page, window: NSWindow) {
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: { page.selection.count == 1 && window.firstResponder === table }),
            "no song got selected")
    }

    // MARK: - Selecting

    /// ⌘A took 42-63 ms to show in a 1,000-song playlist: SwiftUI's list walks every row when the
    /// page's selection changes, in the frame that shows it (#1405). The rows on screen are drawn
    /// selected in the frame of the key, the page gets the selection after that frame, and no frame
    /// in between takes it back.
    func testSelectAllShowsInTheFrameOfTheKeyAndReachesThePageInTheNext() async throws {
        let page = Page(count: 300)
        let (table, window) = try show(page)
        await AppKitTestSupport.settle()
        select(row: 5, of: table, page: page, window: window)
        await AppKitTestSupport.settle()
        let all = Set(page.tracks.map(\.id))
        let recorder = FrameRecorder { (drawn: Self.songsDrawnSelected(table), page: page.selection.count) }
        defer { recorder.stop() }
        drawSelectionBlue(in: table)
        ViewBodyTally.counts = [:]

        XCTAssertTrue(selectAll(in: table), "the list left ⌘A to the table")

        XCTAssertEqual(Self.songsDrawnSelected(table), true, "a song on screen wasn't drawn selected at once")
        XCTAssertEqual(page.selection, ["t4"], "the page's selection changed in the frame of ⌘A")
        XCTAssertEqual(table.rowView(atRow: 1, makeIfNecessary: false)?.interiorBackgroundStyle, .emphasized)
        // The rail and the tint follow in the same frame, in one run for each row: as two views,
        // every row on screen ran two (#1417).
        var looksInFirstFrame: [String: Int]?
        MainRunLoop.afterThisFrame { looksInFirstFrame = ViewBodyTally.counts }
        let done = await AppKitTestSupport.settle(until: { page.selection == all })
        XCTAssertTrue(done, "the page never got the selection")
        await AppKitTestSupport.settle()
        XCTAssertFalse(recorder.frames.isEmpty)
        XCTAssertTrue(
            recorder.frames.allSatisfy(\.drawn), "a frame showed a song not selected: \(recorder.frames)")
        XCTAssertEqual(recorder.frames.first?.page, 1, "the first frame waited for the page: \(recorder.frames)")
        let looks = (looksInFirstFrame ?? [:]).filter { $0.key.hasPrefix("TrackRowSelectionLook:") }
        let songs = Self.rowsDrawnSelected(table).map { "TrackRowSelectionLook:t\($0 - 1):selected" }
        XCTAssertGreaterThan(songs.count, 5)
        XCTAssertEqual(
            songs.filter { looks[$0] != 1 }, [],
            "rows whose selection look didn't run once in the frame of ⌘A: \(looks)")
        XCTAssertNil(looks.keys.first { $0.hasSuffix(":not selected") }, "a row looked not selected: \(looks)")
    }

    /// The rows' texts are coloured over their letters (`trackRowTextColor`): they look as
    /// `.foregroundStyle` drew them, light and dark, and are white on the blue.
    func testRowTextsHaveTheColoursTheTextStylesHave() throws {
        for scheme in [ColorScheme.light, .dark] {
            for prominence in [BackgroundProminence.standard, .increased] {
                for (color, style) in [(Color.primary, HierarchicalShapeStyle.primary), (.secondary, .secondary)] {
                    // A bar of full blocks: only the colour counts, not the edges of letters.
                    let bar = "\u{2588}\u{2588}\u{2588}"
                    let text = Text(verbatim: bar).font(.system(size: 30))
                    let row = try middle(of: text.trackRowTextColor(color, of: bar, in: scheme), scheme, prominence)
                    let plain = try middle(of: text.foregroundStyle(style), scheme, prominence)
                    let what = "\(color), \(scheme), \(prominence)"
                    XCTAssertEqual(row.white, plain.white, accuracy: 0.03, what)
                    XCTAssertEqual(row.alpha, plain.alpha, accuracy: 0.03, what)
                    if prominence == .increased { XCTAssertGreaterThan(row.white, 0.95, what) }
                }
            }
        }
    }

    /// White letters made brighter still lose the grey of `.secondary` on screen: the artist and
    /// album of every row would be as white as its title. A picture drawn offscreen doesn't show it.
    func testRowTextsAreNotBrightenedInDarkMode() throws {
        for (scheme, expected) in [(ColorScheme.light, 1.0), (.dark, 0)] {
            let text = Text(verbatim: "Artist").trackRowTextColor(.secondary, of: "Artist", in: scheme)
            XCTAssertEqual(try text.inspect().find(text: "Artist").brightness(), expected, "\(scheme)")
        }
    }

    /// Emoji keep their own colours: painted over like letters, a red heart in a title was solid black.
    func testEmojiInRowTextsKeepTheirColours() throws {
        // A red square; a heart that is a picture only through the character after it; a flag.
        for emoji in ["\u{1F7E5}", "\u{2764}\u{FE0F}", "\u{1F1E8}\u{1F1ED}"] {
            for scheme in [ColorScheme.light, .dark] {
                for prominence in [BackgroundProminence.standard, .increased] {
                    for (color, style) in [(Color.primary, HierarchicalShapeStyle.primary), (.secondary, .secondary)] {
                        let text = Text(verbatim: emoji).font(.system(size: 30))
                        let row = try pixels(
                            of: text.trackRowTextColor(color, of: emoji, in: scheme), scheme, prominence)
                        let plain = try pixels(of: text.foregroundStyle(style), scheme, prominence)
                        XCTAssertEqual(row, plain, "\(emoji), \(color), \(scheme), \(prominence)")
                    }
                }
            }
        }
    }

    private func pixels(
        of view: some View, _ scheme: ColorScheme, _ prominence: BackgroundProminence
    ) throws -> Data {
        let renderer = ImageRenderer(
            content: view.environment(\.backgroundProminence, prominence).environment(\.colorScheme, scheme))
        return try XCTUnwrap(XCTUnwrap(renderer.cgImage).dataProvider?.data as Data?)
    }

    private func middle(
        of view: some View, _ scheme: ColorScheme, _ prominence: BackgroundProminence
    ) throws -> (white: CGFloat, alpha: CGFloat) {
        let renderer = ImageRenderer(
            content: view.environment(\.backgroundProminence, prominence).environment(\.colorScheme, scheme))
        let image = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
        let color = try XCTUnwrap(
            image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        return (color.redComponent, color.alphaComponent)
    }

    /// ⌘A went over 50 ms on a busy Mac because SwiftUI drew every text of the rows on screen again
    /// for the blue (#1417). The rows' texts only change colour: turning 60 of them blue takes well
    /// under the work of texts that are drawn in their colour. Counted in instructions, which another
    /// app's work doesn't change, against plain texts in the same run.
    func testTurningRowTextsBlueDoesNotDrawThemAgain() async throws {
        let rows = try await instructionsToTurnBlue { text, scheme in
            text.trackRowTextColor(.secondary, of: "Artist of song", in: scheme)
        }
        let plain = try await instructionsToTurnBlue { text, _ in text.foregroundStyle(.secondary) }
        XCTAssertLessThan(rows, plain * 0.7, "the rows' texts took \(rows) million instructions, plain ones \(plain)")
    }

    private final class Blue: ObservableObject {
        @Published var isOn = false
    }

    private struct TextsOnBlue<Styled: View>: View {
        @ObservedObject var blue: Blue
        let styled: (Text, ColorScheme) -> Styled
        @Environment(\.colorScheme) private var colorScheme

        var body: some View {
            VStack(spacing: 0) {
                ForEach(0..<60, id: \.self) { styled(Text(verbatim: "Artist of song \($0)"), colorScheme) }
            }
            .environment(\.backgroundProminence, blue.isOn ? .increased : .standard)
        }
    }

    /// The fewest instructions, in millions, that a change to blue took in several tries.
    private func instructionsToTurnBlue<Styled: View>(
        _ styled: @escaping (Text, ColorScheme) -> Styled
    ) async throws -> Double {
        let blue = Blue()
        let controller = ViewTestHost.host(
            TextsOnBlue(blue: blue, styled: styled), size: CGSize(width: 400, height: 1200))
        try XCTUnwrap(controller.view.window).orderFrontRegardless()
        await AppKitTestSupport.settle()
        var fewest = Double.infinity
        for _ in 0..<8 {
            let before = Self.instructions()
            blue.isOn = true
            controller.view.layoutSubtreeIfNeeded()
            controller.view.displayIfNeeded()
            CATransaction.flush()
            fewest = min(fewest, Self.instructions() - before)
            await AppKitTestSupport.settle()
            blue.isOn = false
            await AppKitTestSupport.settle()
        }
        return fewest
    }

    private static func instructions() -> Double {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        XCTAssertEqual(result, 0, "macOS didn't say how much work the process did")
        return Double(info.ri_instructions) / 1_000_000
    }

    /// A shift-click into a list without the keyboard that takes rows out of the range: those hear
    /// of it in the same frame. They were grey before and are never drawn blue, so nothing else
    /// tells them, and they would keep the tint of a grey selection for a frame (#1417).
    func testAShiftClickThatShrinksTheRangeLeavesNoRowLookingSelected() async throws {
        let page = Page(count: 300)
        let (table, window) = try show(page)
        await AppKitTestSupport.settle()
        select(row: 3, of: table, page: page, window: window)
        await AppKitTestSupport.settle()
        try shiftClick(row: 7, of: table, in: window)
        await AppKitTestSupport.settle()
        XCTAssertEqual(page.selection.count, 5)
        // The rows were grey until now, and the click gives the list the keyboard.
        drawSelectionBlue(in: table)
        ViewBodyTally.counts = [:]
        var looksInFirstFrame: [String: Int]?
        MainRunLoop.afterThisFrame { looksInFirstFrame = ViewBodyTally.counts }

        try shiftClick(row: 5, of: table, in: window)
        XCTAssertEqual(table.rowView(atRow: 5, makeIfNecessary: false)?.interiorBackgroundStyle, .emphasized)
        await AppKitTestSupport.settle()

        XCTAssertEqual(page.selection, ["t2", "t3", "t4"])
        let looks = try XCTUnwrap(looksInFirstFrame)
        for song in ["t5", "t6"] {
            XCTAssertNotNil(looks["TrackRowSelectionLook:\(song):not selected"], "\(song) didn't hear of it: \(looks)")
        }
    }

    /// The same for a shift-click (#1417): its first frame draws the range selected, no row outside
    /// it, and the page gets the range after that frame.
    func testAShiftClickShowsItsRangeInTheFrameOfTheClickAndReachesThePageInTheNext() async throws {
        let page = Page(count: 300)
        let (table, window) = try show(page)
        await AppKitTestSupport.settle()
        select(row: 3, of: table, page: page, window: window)
        await AppKitTestSupport.settle()
        let range = Set(page.tracks[2...6].map(\.id))
        let recorder = FrameRecorder { (drawn: Self.rowsDrawnSelected(table), page: page.selection.count) }
        defer { recorder.stop() }

        try shiftClick(row: 7, of: table, in: window)

        XCTAssertEqual(Self.rowsDrawnSelected(table), Array(3...7), "the range wasn't drawn selected at once")
        XCTAssertEqual(page.selection, ["t2"], "the page's selection changed in the frame of the click")
        let done = await AppKitTestSupport.settle(until: { page.selection == range })
        XCTAssertTrue(done, "the page never got the range: \(page.selection.sorted())")
        await AppKitTestSupport.settle()
        XCTAssertEqual(recorder.frames.first?.page, 1, "the first frame waited for the page: \(recorder.frames)")
        XCTAssertTrue(
            recorder.frames.allSatisfy { $0.drawn == Array(3...7) },
            "a frame showed another range: \(recorder.frames)")
    }

    /// "All" of a list that is still being read would leave out the songs to come: ⌘A selects
    /// nothing, and doesn't fall through to the table's own, until every song is there.
    func testSelectAllWaitsForEverySongOfTheList() async throws {
        let page = Page(count: 50)
        page.tracksAreComplete = false
        let (table, window) = try show(page)
        await AppKitTestSupport.settle()
        select(row: 5, of: table, page: page, window: window)
        await AppKitTestSupport.settle()

        XCTAssertTrue(selectAll(in: table), "the list left ⌘A to the table")
        await AppKitTestSupport.settle()
        XCTAssertEqual(page.selection, ["t4"], "⌘A took the first songs for all of them")

        page.tracksAreComplete = true
        page.tracks = Page(count: 300).tracks
        await AppKitTestSupport.settle()
        XCTAssertTrue(selectAll(in: table), "the list left ⌘A to the table")
        let done = await AppKitTestSupport.settle(until: { page.selection.count == 300 })
        XCTAssertTrue(done, "⌘A selected \(page.selection.count) of 300 songs")
    }

    /// The page changing its selection in the frame a new one is shown ahead (a page opened from
    /// code): the page's stays, and the rows go back to it.
    func testAPageThatChangesItsSelectionInThatFrameKeepsItsOwn() async throws {
        let page = Page(count: 300)
        let (table, window) = try show(page)
        await AppKitTestSupport.settle()
        select(row: 5, of: table, page: page, window: window)
        await AppKitTestSupport.settle()

        XCTAssertTrue(selectAll(in: table), "the list left ⌘A to the table")
        page.selection = ["t2"]
        await AppKitTestSupport.settle()

        XCTAssertEqual(page.selection, ["t2"])
        XCTAssertEqual(table.selectedRowIndexes, IndexSet(integer: 3))
        var drawn: [Int] = []
        table.enumerateAvailableRowViews { view, row in if view.isSelected { drawn.append(row) } }
        XCTAssertEqual(drawn, [3], "rows stayed drawn selected that aren't")
    }

    /// Another page's songs coming in that frame with nothing selected before or after: comparing
    /// the page's selection alone can't tell, and the songs of the page left behind would end up
    /// selected on the new one.
    func testSongsOfAPageLeftInThatFrameArentSelectedOnTheNextOne() async throws {
        let page = Page(count: 300)
        let (table, _) = try show(page)
        await AppKitTestSupport.settle()

        XCTAssertTrue(selectAll(in: table), "the list left ⌘A to the table")
        page.tracks = Page(count: 40, idPrefix: "u").tracks
        await AppKitTestSupport.settle()

        XCTAssertEqual(page.selection, [], "the next page got the songs of the one left behind")
        var drawn: [Int] = []
        table.enumerateAvailableRowViews { view, row in if view.isSelected { drawn.append(row) } }
        XCTAssertEqual(drawn, [], "rows stayed drawn selected that aren't")
    }

    /// The same, when the list itself goes away with its page.
    func testAListThatGoesAwayInThatFrameSelectsNothing() async throws {
        let page = Page(count: 300)
        let (table, _) = try show(page)
        await AppKitTestSupport.settle()

        XCTAssertTrue(selectAll(in: table), "the list left ⌘A to the table")
        page.showsList = false
        await AppKitTestSupport.settle()

        XCTAssertEqual(page.selection, [], "a list that is gone still changed the page's selection")
    }

    /// ⌘Delete that was waiting behind ⌘A comes before that frame is done, and takes out the songs
    /// that look selected, not the one selected before.
    func testCommandDeleteRightAfterSelectAllTakesEverySong() async throws {
        let page = Page(count: 300)
        let (table, window) = try show(page)
        await AppKitTestSupport.settle()
        select(row: 5, of: table, page: page, window: window)
        await AppKitTestSupport.settle()
        let all = Set(page.tracks.map(\.id))

        for (key, code) in [("a", UInt16(0)), ("\u{7F}", 51)] {
            NSApp.sendEvent(
                try XCTUnwrap(
                    NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: .command,
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false,
                        keyCode: code)))
            if code == 0 {
                XCTAssertEqual(page.selection, ["t4"], "⌘A didn't leave the page for after the frame")
            }
        }
        await AppKitTestSupport.settle(until: { !page.deletes.isEmpty })

        XCTAssertEqual(page.deletes, [all])
    }

    /// ⌘A as the key and Edit > Select All run it.
    private func selectAll(in table: NSTableView) -> Bool {
        TrackListSelectAllCommand.lists.allObjects.contains { $0.selectAll(in: table) }
    }

    /// Draws selected rows blue, as the table does while the list has the keyboard in the active app.
    /// The app running the tests isn't active, and its tables draw them grey.
    private func drawSelectionBlue(in table: NSTableView) {
        table.enumerateAvailableRowViews { view, _ in view.isEmphasized = true }
    }

    /// A shift-click on the title of the song in `row`, clear of its cover and play button.
    private func shiftClick(row: Int, of table: NSTableView, in window: NSWindow) throws {
        let rect = table.rect(ofRow: row)
        let point = table.convert(NSPoint(x: rect.minX + rect.width * 0.4, y: rect.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.sendEvent(
                try XCTUnwrap(
                    NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: .shift,
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
        }
    }

    /// The rows on screen drawn selected, from the top.
    private static func rowsDrawnSelected(_ table: NSTableView) -> [Int] {
        guard let shown = Range(table.rows(in: table.visibleRect)) else { return [] }
        return shown.filter { table.rowView(atRow: $0, makeIfNecessary: false)?.isSelected == true }
    }

    /// Whether every song on screen, and not the header, is drawn selected, as one block.
    private static func songsDrawnSelected(_ table: NSTableView) -> Bool {
        let shown = table.rows(in: table.visibleRect)
        return shown.length > 1
            && (shown.location..<(shown.location + shown.length)).allSatisfy {
                // Joined to the selected song above it too, or each is drawn as a block of its own.
                guard let view = table.rowView(atRow: $0, makeIfNecessary: false) else { return false }
                return view.isSelected == ($0 > 0) && view.isPreviousRowSelected == ($0 > 1)
            }
    }

    // MARK: - Delete

    /// The report: Delete on a song of a 1,000-song playlist showed after 60-85 ms, SwiftUI's list
    /// walking every song in the frame that took one out. The row is gone from the table in the
    /// frame of the key, before the page's songs change; the page takes the song out in the next
    /// frame, where the table shows the row again so both land together.
    func testDeleteHidesTheRowInTheFrameOfTheKeyAndThePageTakesItOutInTheNext() async throws {
        let page = Page(count: 300)
        let (table, window) = try show(page)
        await AppKitTestSupport.settle()
        // The header is the table's first row: song 4 is its fifth.
        select(row: 5, of: table, page: page, window: window)
        let rows = table.numberOfRows
        let deleted = try XCTUnwrap(table.rowView(atRow: 5, makeIfNecessary: false))
        let below = try XCTUnwrap(table.rowView(atRow: 6, makeIfNecessary: false))
        let top = deleted.frame.minY
        let recorder = FrameRecorder {
            (rows: table.numberOfRows, closedUp: deleted.isHidden && below.frame.minY == top)
        }
        defer { recorder.stop() }

        try pressDelete(on: table, page: page)

        XCTAssertTrue(deleted.isHidden, "the song's row stayed in the frame of Delete")
        XCTAssertEqual(below.frame.minY, top, "the rows under it didn't move up in the frame of Delete")
        XCTAssertEqual(table.numberOfRows, rows, "the table's rows changed in the frame of Delete")
        XCTAssertEqual(page.deletes, [], "the page's songs changed in the frame of Delete")
        let done = await AppKitTestSupport.settle(until: {
            page.deletes == [["t4"]] && table.numberOfRows == rows - 1
        })
        XCTAssertTrue(done, "the page never took the song out")
        XCTAssertFalse(page.tracks.contains { $0.id == "t4" })
        await AppKitTestSupport.settle()
        XCTAssertFalse(deleted.isHidden, "the row's view stayed hidden for the table to use again")
        // Every frame showed the song gone: closed up while the table still had its row, then
        // taken out of the table.
        XCTAssertEqual(recorder.frames.first?.closedUp, true, "the first frame didn't show the song gone")
        let shownAgain = recorder.frames.first { $0.rows == rows && !$0.closedUp }
        XCTAssertNil(shownAgain, "a frame showed the song again before the page took it out: \(recorder.frames)")
    }

    /// A Delete the page doesn't make at once (Liked Songs asks first, a refused one shows a
    /// message) hides nothing: the row would come back a frame later.
    func testADeleteThatDoesNotTakeTheSongOutAtOnceHidesNothing() async throws {
        let page = Page(count: 300)
        page.showsAtOnce = false
        let (table, window) = try show(page)
        await AppKitTestSupport.settle()
        select(row: 5, of: table, page: page, window: window)

        try pressDelete(on: table, page: page)

        XCTAssertEqual(page.deletes, [["t4"]], "the page's Delete didn't run with the key")
        XCTAssertFalse(
            table.rowView(atRow: 5, makeIfNecessary: false)?.isHidden ?? false,
            "a row was hidden for a Delete the page doesn't show at once")
    }

    /// A selection with a song the page keeps (a local file, an episode): only the songs that
    /// leave are hidden. Hiding every selected row showed the kept one gone for a frame, then back.
    func testDeleteOfASelectionWithASongThePageKeepsHidesOnlyTheSongsThatLeave() async throws {
        let page = Page(count: 300)
        page.kept = ["t5"]
        let (table, window) = try show(page)
        await AppKitTestSupport.settle()
        select(row: 5, of: table, page: page, window: window)
        table.selectRowIndexes(IndexSet(integer: 6), byExtendingSelection: true)
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: { page.selection == ["t4", "t5"] }), "no two songs selected")
        let deleted = try XCTUnwrap(table.rowView(atRow: 5, makeIfNecessary: false))
        let kept = try XCTUnwrap(table.rowView(atRow: 6, makeIfNecessary: false))
        let top = deleted.frame.minY
        let recorder = FrameRecorder { kept.isHidden }
        defer { recorder.stop() }

        try pressDelete(on: table, page: page)

        XCTAssertTrue(deleted.isHidden, "the song that leaves stayed in the frame of Delete")
        XCTAssertFalse(kept.isHidden, "the song the page keeps was hidden in the frame of Delete")
        XCTAssertEqual(kept.frame.minY, top, "the kept song didn't move up into the gap")
        let done = await AppKitTestSupport.settle(until: { page.deletes == [["t4"]] })
        XCTAssertTrue(done, "the page never took the song out")
        XCTAssertTrue(page.tracks.contains { $0.id == "t5" })
        XCTAssertFalse(recorder.frames.contains(true), "a frame showed the kept song gone: \(recorder.frames)")
    }

    /// Delete pressed again before the list showed the first one's rows again (key repeat): the
    /// song's row is hidden already, so the second goes to the page at once. The rows the first
    /// moved up must land where the table has them after that, not a row below.
    func testDeleteRepeatedBeforeTheRowsAreBackLeavesEveryRowInPlace() async throws {
        let page = Page(count: 300)
        let (table, window) = try show(page)
        await AppKitTestSupport.settle()
        select(row: 5, of: table, page: page, window: window)
        let deleted = try XCTUnwrap(table.rowView(atRow: 5, makeIfNecessary: false))
        // Rows out of place, once the list showed the song's row again for the page's change.
        func rowsOutOfPlace() -> [Int]? {
            guard !deleted.isHidden else { return nil }
            var outOfPlace: [Int] = []
            table.enumerateAvailableRowViews { view, row in
                if !view.isHidden, view.frame.minY != table.rect(ofRow: row).minY { outOfPlace.append(row) }
            }
            return outOfPlace
        }
        let recorder = FrameRecorder { rowsOutOfPlace() }
        defer { recorder.stop() }

        try pressDelete(on: table, page: page)
        try pressDelete(on: table, page: page)

        let done = await AppKitTestSupport.settle(until: { page.deletes.count == 2 })
        XCTAssertTrue(done, "the page never took the song out: \(page.deletes)")
        await AppKitTestSupport.settle()
        XCTAssertEqual(page.tracks.prefix(5).map(\.id), ["t0", "t1", "t2", "t3", "t5"])
        let shown = recorder.frames.compactMap { $0 }
        XCTAssertFalse(shown.isEmpty)
        XCTAssertTrue(shown.allSatisfy(\.isEmpty), "rows out of place in a frame: \(recorder.frames)")
    }

    // MARK: - A drop

    /// A drop moves the rows in the table in its own frame, and the page's new order lands in the
    /// next. The table is left with the page's order and no row of its own out of place.
    func testADropMovesTheRowsInTheTableFirstAndThePageOrdersThemInTheNext() async throws {
        let page = Page(count: 300)
        let (table, _) = try show(page)
        await AppKitTestSupport.settle()
        let list = try XCTUnwrap(TrackListTableFocus.owning(table), "the list's table has no list")
        XCTAssertEqual(list.rowsAboveTracks, 1)
        let dragged = try XCTUnwrap(table.rowView(atRow: 4, makeIfNecessary: false))
        let recorder = FrameRecorder { table.rowView(atRow: 2, makeIfNecessary: false) === dragged }
        defer { recorder.stop() }

        // Song 3 dropped before song 1.
        list.move(IndexSet(integer: 3), to: 1)

        XCTAssertTrue(table.rowView(atRow: 2, makeIfNecessary: false) === dragged, "the row didn't move at once")
        XCTAssertTrue(page.moves.isEmpty, "the page's songs changed in the frame of the drop")
        let done = await AppKitTestSupport.settle(until: { page.moves.count == 1 })
        XCTAssertTrue(done, "the page never got the drop")
        XCTAssertEqual(page.tracks.prefix(4).map(\.id), ["t0", "t3", "t1", "t2"])
        await AppKitTestSupport.settle()
        XCTAssertTrue(
            table.rowView(atRow: 2, makeIfNecessary: false) === dragged,
            "the table's row isn't where the page put the song")
        XCTAssertEqual(table.numberOfRows, page.tracks.count + 1)
        // Every frame from the drop on showed the song at its new place.
        XCTAssertFalse(recorder.frames.isEmpty)
        XCTAssertTrue(
            recorder.frames.allSatisfy { $0 }, "a frame showed the song back at its old place: \(recorder.frames)")
    }

    /// A drop that reaches rows the table hasn't built goes to the page as it is: a row built for
    /// the move would be built from the order the page still has.
    func testADropReachingPastTheScreenGoesStraightToThePage() async throws {
        let page = Page(count: 300)
        let (table, _) = try show(page)
        await AppKitTestSupport.settle()
        let list = try XCTUnwrap(TrackListTableFocus.owning(table))

        list.move(IndexSet(integer: 250), to: 1)

        XCTAssertEqual(page.moves.count, 1, "the page didn't get the drop at once")
        XCTAssertEqual(page.tracks[1].id, "t250")
    }

    /// The table's moves for a drop, played on an array the way the table moves its rows, give the
    /// page's order, and played back undo it.
    func testTheTablesMovesForADropGiveThePagesOrder() {
        func check(
            _ source: [Int], to destination: Int, above: Int, line: UInt = #line
        ) {
            let count = 12
            var songs = Array(0..<count)
            songs.move(fromOffsets: IndexSet(source), toOffset: destination)
            guard
                let moves = TrackListTableFocus.rowMoves(
                    of: IndexSet(source), to: destination, above: above, onScreen: 0..<(count + above))
            else { return XCTFail("no moves", line: line) }
            var rows = Array(repeating: -1, count: above) + Array(0..<count)
            for move in moves { rows.insert(rows.remove(at: move.from), at: move.to) }
            XCTAssertEqual(Array(rows.dropFirst(above)), songs, "moves \(moves)", line: line)
            for move in moves.reversed() { rows.insert(rows.remove(at: move.to), at: move.from) }
            XCTAssertEqual(Array(rows.dropFirst(above)), Array(0..<count), line: line)
        }
        check([3], to: 1, above: 0)
        check([3], to: 1, above: 1)
        check([1], to: 5, above: 1)
        check([1, 3], to: 0, above: 1)
        check([2, 3, 7], to: 10, above: 0)
        check([0], to: 12, above: 1)

        // Nothing moves, or a row the table hasn't built.
        XCTAssertNil(TrackListTableFocus.rowMoves(of: IndexSet(integer: 3), to: 3, above: 1, onScreen: 0..<20))
        XCTAssertNil(TrackListTableFocus.rowMoves(of: IndexSet(integer: 3), to: 4, above: 1, onScreen: 0..<20))
        XCTAssertNil(TrackListTableFocus.rowMoves(of: IndexSet(integer: 30), to: 2, above: 1, onScreen: 0..<20))
        XCTAssertNil(TrackListTableFocus.rowMoves(of: IndexSet(integer: 3), to: 30, above: 1, onScreen: 0..<20))
    }

    // MARK: - Rows built again

    /// The list's songs changing built every row again: each row's key carried the list's
    /// counter, so taking one song out of 300 ran all of their bodies. Only a row whose own song
    /// changed is built again now.
    func testTakingASongOutBuildsAgainOnlyTheRowsWhoseSongChanged() async throws {
        #if DEBUG
            let page = Page(count: 300)
            _ = try show(page)
            await AppKitTestSupport.settle()
            ViewBodyTally.counts = [:]

            page.tracks.remove(at: 4)
            await AppKitTestSupport.settle()

            let built = (ViewBodyTally.counts ?? [:]).filter { $0.key.hasPrefix("TrackListRow:") }
            // The row that comes on screen at the bottom is new to the table.
            XCTAssertLessThanOrEqual(built.count, 2, "rows built again: \(built.keys.sorted())")

            // Renumbered rows did change: those are built again, and only those.
            ViewBodyTally.counts = [:]
            page.tracks = page.tracks.enumerated().map { $0.element.at(listPosition: $0.offset + 1) }
            await AppKitTestSupport.settle()
            let renumbered = (ViewBodyTally.counts ?? [:]).keys.filter { $0.hasPrefix("TrackListRow:") }
            XCTAssertFalse(renumbered.isEmpty, "renumbered rows kept their old numbers")
            XCTAssertFalse(renumbered.contains("TrackListRow:t0"), "a row whose number stayed was built again")
        #endif
    }

    func testOnlyRowsWhoseSongChangedGetANewCount() {
        let counter = TrackListTracksGeneration()
        let page = Page(count: 5)
        let first = counter.generation(of: page.tracks)
        XCTAssertEqual(page.tracks.map { counter.rowGeneration(of: $0.id) }, Array(repeating: first, count: 5))

        var next = page.tracks
        next.remove(at: 1)
        next[2] = next[2].at(listPosition: 9)
        let second = counter.generation(of: next)
        XCTAssertNotEqual(second, first)
        XCTAssertEqual(next.map { counter.rowGeneration(of: $0.id) }, [first, first, second, first])
        XCTAssertEqual(counter.generation(of: next), second, "the same songs moved the counter on")
    }
}
