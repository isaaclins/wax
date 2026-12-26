import AppKit
import Combine
import SwiftUI

/// Native track collection used by playlist-like detail surfaces.
///
/// `List` on macOS is backed by `NSTableView`, so it virtualizes rows itself:
/// only the rows inside the clip view plus a small reuse margin are ever
/// realized, which is the property the previous hand written virtualizer
/// existed to provide. Handing the job back to the framework also brings the
/// table behaviors the custom scroll view had to fake or go without: click to
/// select, shift-click to extend a range, command-click to toggle, selection
/// that de-emphasizes when the window stops being key, arrow key navigation,
/// and a focus ring on the row a context menu was opened on.
///
/// Optional header and footer content lets a detail surface keep its metadata
/// and release shelves in the same native collection instead of nesting a
/// selectable table inside another scroll view.
struct TrackListView<Row: View>: View {
    let tracks: [TrackRowViewModel]
    /// The browser view model's selection set as the page handed it in, which stays the source
    /// of truth every context menu action reads, and how to change it. It isn't kept as a
    /// `Binding`: a binding into a view model tells
    /// SwiftUI it changed every time SwiftUI looks, and on macOS 26 opening or closing the queue
    /// makes SwiftUI look at this view, so the list ran every row it holds with each press
    /// though nothing in them changed (#751). The page builds this view again when it changes.
    private let selection: Set<String>
    /// The page's selection binding, handed to the list in the body: it reads the selection live,
    /// so a click the table makes is read back before the page has built this view again. It is
    /// kept inside a closure on purpose: kept as a `Binding` it would bring #751 back.
    private let liveSelection: () -> Binding<Set<String>>
    /// Builds a row from its track. A row isn't built again when its selection changes: only its
    /// ``TrackRowSelectionLook`` runs again, for the rows a click selects or leaves (#689, #837).
    let rowBuilder: (TrackRowViewModel) -> Row
    /// Optional content rendered above the track rows in the native list.
    let headerContent: AnyView?
    /// Optional content rendered below the track rows in the native list.
    let footerContent: AnyView?
    /// Plays the selected rows. Arrow keys already moved the selection, but
    /// nothing consumed Return, so a keyboard user could highlight a track and
    /// never start it (#122).
    var playSelection: ((Set<String>) -> Void)? = nil
    /// Drag-to-reorder (#543): the table's own move, with its insertion line and the selected
    /// rows moving together. `nil` offers no reordering at all (Liked Songs, albums, other
    /// people's playlists). Rows stay draggable to the sidebar either way. What the page does
    /// with a drop, `nil` when it does nothing with it (#1127).
    var moveRows: ((IndexSet, Int) -> TrackListRowsEdit?)? = nil
    /// What the Delete key does with the selected rows: the page's Remove (#1066). `nil` leaves
    /// Delete doing nothing, as on an album or in Search. The flag is ⌘Delete, which removes
    /// without the question plain Delete asks first, as in the Music app (#1092). Returns what the
    /// page does with those songs, `nil` when nothing (#1127).
    var deleteSelection: ((Set<String>, _ withoutAsking: Bool) -> TrackListRowsEdit?)? = nil
    /// Double-click and the right-click menu of the rows (#689). `nil` offers neither.
    var rowActions: TrackListRowActions? = nil
    /// Everything the rows are built from besides their own track and selection: the list they
    /// belong to and what the row builder's closures read. While it stays the same, a row whose
    /// track and selection didn't change keeps the row it has instead of being built again.
    /// `nil` builds every row again on each update of the list.
    ///
    /// The Mac `List` runs the body of every row it was given, on screen or not, each time this
    /// view updates: the first scroll, a click that selects, any change in the browser. On a
    /// 2,000-song playlist that was 2,000 rows per click and a first scroll frame of over 200 ms
    /// (#655).
    var rowContentKey: AnyHashable? = nil
    /// Songs listed under the footer, each a row of the list (#887). The list selects them like its
    /// own songs (a click, the arrow keys), but they aren't in `tracks`: their rows keep their own
    /// double-click and menu.
    var trailingSection: TrackListTrailingSection<Row>? = nil
    /// Scrolls to a row on request (Go to Current Song, #1062). `nil` never scrolls by itself.
    var reveal: TrackListReveal? = nil
    /// Whether a song can be dragged out of the list: onto a sidebar playlist to add it (#1058), or
    /// onto the sidebar to pin it (#1081). See ``TrackListRowDrag``.
    var draggableRows = false
    /// `false` while `tracks` is only the start of the list: ⌘A then selects nothing, as "all" would
    /// leave out the songs still to come.
    var tracksAreComplete = true

    init(
        tracks: [TrackRowViewModel],
        selection: Binding<Set<String>>,
        rowBuilder: @escaping (TrackRowViewModel) -> Row,
        playSelection: ((Set<String>) -> Void)? = nil,
        moveRows: ((IndexSet, Int) -> TrackListRowsEdit?)? = nil,
        deleteSelection: ((Set<String>, _ withoutAsking: Bool) -> TrackListRowsEdit?)? = nil,
        rowActions: TrackListRowActions? = nil,
        rowContentKey: AnyHashable? = nil,
        headerContent: AnyView? = nil,
        footerContent: AnyView? = nil,
        trailingSection: TrackListTrailingSection<Row>? = nil,
        reveal: TrackListReveal? = nil,
        draggableRows: Bool = false,
        tracksAreComplete: Bool = true
    ) {
        self.tracks = tracks
        self.selection = selection.wrappedValue
        liveSelection = { selection }
        self.rowBuilder = rowBuilder
        self.headerContent = headerContent
        self.footerContent = footerContent
        self.playSelection = playSelection
        self.moveRows = moveRows
        self.deleteSelection = deleteSelection
        self.rowActions = rowActions
        self.rowContentKey = rowContentKey
        self.trailingSection = trailingSection
        self.reveal = reveal
        self.draggableRows = draggableRows
        self.tracksAreComplete = tracksAreComplete
    }

    /// A reference type rather than state: the counter moves on as the body runs, and the rows
    /// report as they come on screen and leave; keeping either in view state would run the body
    /// again for it. Nobody observes them.
    @State private var realizedRows = TrackListRealizedRows()
    /// Tells the trailing section's rows when its songs changed.
    @State private var trailingGeneration = TrackListTracksGeneration()
    /// The selection as the rows read it. A row's selection look follows it by itself, so a click
    /// runs again only the looks of the rows it selects or leaves, not the list of all of them
    /// (#689), nor those rows themselves (#837).
    @State private var selectionFeed = TrackListSelectionFeed()
    /// A click selects a row but left the table without keyboard focus, so the selection stayed
    /// grey (the inactive look) and the arrow keys, Delete and ⌘A never reached the table (#628).
    /// The list selects through its own click recognizer, which doesn't focus the table, even
    /// with no gesture on the rows. A new selection focuses it, from AppKit: SwiftUI's focus state
    /// still said "focused" after the keyboard had gone elsewhere through AppKit, and then the
    /// table never got it back (#689). Holding no SwiftUI focus state also keeps the keyboard's
    /// moves in the window (the lyrics taking it and giving it back) from running this view (#674).
    @State private var tableFocus = TrackListTableFocus()

    var body: some View {
        #if DEBUG
            let _ = ViewBodyTally.record("TrackListView")
        #endif
        let tracksGeneration = realizedRows.generation(of: tracks)
        let _ = selectionFeed.store(selection)
        // The table's double-click, from AppKit. SwiftUI's own (the primary action of
        // `contextMenu(forSelectionType:)`) held every mouse-down back until the mouse-up and then
        // handed the table both at once: the table waited for a mouse-up that had already come,
        // and the next click only ended that wait instead of selecting its row (#689).
        let _ = tableFocus.setDoubleClick(doubleClickAction)
        let _ = tableFocus.setRowOfTrack(rowOfTrack)
        let _ = tableFocus.setEdits(
            delete: deleteSelection, move: moveRows, rowsAboveTracks: headerContent == nil ? 0 : 1)
        // Read by the rows as they come on screen: a row that stays as it was keeps the one it
        // was built with, so it reads this one instead of a copy of its own.
        let _ = realizedRows.setPrepareMenus(rowActions?.prepareMenus)
        List(selection: liveSelection()) {
            if let headerContent {
                headerContent
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
            }

            // Its own view, so an update of this one that leaves the rows as they were (the
            // table runs it on about every frame of a scroll) doesn't walk all of them.
            TrackListRows(
                tracks: tracks,
                tracksGeneration: tracksGeneration,
                rowGenerations: realizedRows.tracksGeneration,
                selectionFeed: selectionFeed,
                rowContentKey: rowContentKey,
                rowBuilder: rowBuilder,
                moveRows: moveRows == nil ? nil : { [tableFocus] in tableFocus.move($0, to: $1) },
                draggableRows: draggableRows,
                realizedRows: realizedRows
            )

            if let footerContent {
                footerContent
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
            }

            if let trailingSection {
                trailingSection.header
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                TrackListTrailingRows(
                    section: trailingSection,
                    tracksGeneration: trailingGeneration.generation(of: trailingSection.tracks),
                    rowGenerations: trailingGeneration,
                    selectionFeed: selectionFeed
                )
                if let footer = trailingSection.footer {
                    footer
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                }
            }
        }
        .listStyle(.inset)
        // On the window's glass (#976).
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, TrackListRow.listRowHeight)
        .background(TrackListTableFocus.Probe(focus: tableFocus))
        // VoiceOver's show-menu on a song row opens the table's menu for it (#729): the row has no
        // menu of its own any more. The same object for the list's whole life, so the rows that
        // read it don't run again for it.
        .environment(\.trackListTableMenus, rowActions == nil ? nil : tableFocus)
        // A playlist tile or album card in the header opens its own menu, not one the table
        // picks from the row (#1055).
        .environment(\.collectionMenusInNativeTable, true)
        .onChange(of: selection) {
            if !selection.isEmpty { tableFocus.focusTable() }
            selectionFeed.announce()
        }
        // A request made before this list was on screen (another page was) waits for it. It is
        // made as the page's songs change, before this list shows them: a list still showing the
        // last page's songs leaves it for the one that shows the new songs, as this list once its
        // songs change, or the new list a new sort makes as it appears.
        .onAppear { revealRequestedRow() }
        .onChange(of: tracksGeneration) { revealRequestedRow() }
        .onReceive(reveal?.requested.eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()) {
            revealRequestedRow()
        }
        // The table's own menu, not each row's: a row's menu was built on every mouse-down to
        // find out whether the row wanted the click (#689).
        .modifier(TrackListRowActionsModifier(tracks: tracks, selection: liveSelection, actions: rowActions))
        .onKeyPress(.return) {
            guard let playSelection, !selection.isEmpty else { return .ignored }
            playSelection(selection)
            return .handled
        }
        // Delete removes the selected songs, as in the queue (#1066). Only while the list has the
        // keyboard: a text field keeps its Delete. Read live, like the menu, so a selection the
        // table just made is the one removed.
        .onDeleteCommand(
            perform: deleteSelection == nil
                ? nil : { [tableFocus] in tableFocus.delete(liveSelection().wrappedValue, withoutAsking: false) }
        )
        .background(
            TrackListSelectionShortcuts(
                tracks: tracks,
                tracksAreComplete: tracksAreComplete,
                liveSelection: liveSelection,
                shownSelection: selection,
                selectionFeed: selectionFeed,
                // A row of the table is a song only once the rows above the songs are known:
                // with a header and a footer they aren't, and the table keeps its own ⌘A and
                // shift-click (artist pages, whose top tracks are few).
                rowsAboveTracks: headerContent == nil
                    ? .noRows : footerContent == nil && trailingSection == nil ? .allOtherRows : nil,
                // ⌘Delete removes the selected songs without the question, as in the Music app
                // (#1092). The list's own key handling never sees it: ⌘ keys go to the menus.
                deleteSelection: deleteSelection == nil
                    ? nil : { [tableFocus] in tableFocus.delete($0, withoutAsking: $1) }
            ))
    }

    private func revealRequestedRow() {
        let tracks = tracks
        guard let id = reveal?.take(where: { id in tracks.contains { $0.id == id } }) else { return }
        tableFocus.reveal(trackID: id)
    }

    /// The table's row of the song with an id: the header, when there is one, is the first row.
    private var rowOfTrack: (String) -> Int? {
        let tracks = tracks
        let rowsAbove = headerContent == nil ? 0 : 1
        return { id in tracks.firstIndex { $0.id == id }.map { $0 + rowsAbove } }
    }

    /// What a double-click on a selected row does: plays (or pauses) the first selected song.
    private var doubleClickAction: (() -> Void)? {
        guard let rowActions else { return nil }
        let tracks = tracks
        let selectionFeed = selectionFeed
        return {
            guard let first = tracks.first(where: { selectionFeed.isSelected($0.id) }) else { return }
            rowActions.activate(first)
        }
    }

}

/// What a page does with a Delete or a drop on the songs of a ``TrackListView`` (#1127).
struct TrackListRowsEdit {
    /// Whether `apply` changes the page's songs before it returns: the list then shows the change
    /// a frame ahead. False when it asks first or waits for the service.
    var showsAtOnce: Bool
    /// For a Delete: the songs `apply` takes out, when they may be fewer than those selected (a
    /// local file or an episode stays). `nil` when it takes out all of them.
    var leavingIDs: Set<String>? = nil
    let apply: () -> Void
}

/// Gives the table of a ``TrackListView`` the keyboard (#628, #689), and its double-click.
@MainActor
final class TrackListTableFocus {
    private weak var probe: NSView?
    private weak var table: NSTableView?
    /// Runs on a double-click on a selected row.
    private(set) var onDoubleClick: (() -> Void)?
    private var monitor: Any?
    /// The mouse-down last taken for a double-click. AppKit can hand a held-back mouse-down to
    /// the monitor a second time, and a second run would pause what the first one played.
    private var lastDoubleClick: TimeInterval?

    /// Where a song is in the table, handed in as the list's body runs.
    private var rowOfTrack: ((String) -> Int?)?
    private var deleteEdit: ((Set<String>, Bool) -> TrackListRowsEdit?)?
    private var moveEdit: ((IndexSet, Int) -> TrackListRowsEdit?)?
    /// The rows the list has above its songs: its header, when it has one.
    private(set) var rowsAboveTracks = 0

    func setRowOfTrack(_ rowOfTrack: @escaping (String) -> Int?) {
        self.rowOfTrack = rowOfTrack
    }

    /// How ``showMenu(forTrackID:)`` opens the menu. A test looks at the menu instead: an open menu
    /// runs its own loop until someone closes it.
    static var popUpMenu: (NSMenu, NSEvent, NSView) -> Void = { NSMenu.popUpContextMenu($0, with: $1, for: $2) }

    /// Opens the table's menu for the song with `id`, as a right-click on its row does: VoiceOver's
    /// show-menu on the row (#729).
    func showMenu(forTrackID id: String) {
        guard let table = currentTable(), let row = rowOfTrack?(id) else { return }
        Self.showMenu(ofRow: row, in: table)
    }

    /// The same for a row of any list with one menu for its rows (the sidebar's, #675).
    static func showMenu(ofRow row: Int, in table: NSTableView) {
        guard let window = table.window, row >= 0, row < table.numberOfRows else { return }
        table.scrollRowToVisible(row)
        let rect = table.rect(ofRow: row)
        let point = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        guard
            let event = NSEvent.mouseEvent(
                with: .rightMouseDown, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1),
            // Asked of the table itself: outside a real click, SwiftUI's hit testing answered with
            // the window's whole content, which has no menu.
            let menu = table.menu(for: event)
        else { return }
        popUpMenu(menu, event, table)
    }

    /// Scrolls the song with `id` to the middle of the list and gives the table the keyboard
    /// (#1062). The page that holds it may still be on its way: until the table has the row
    /// (about half a second at most), it tries again each frame.
    func reveal(trackID id: String, attemptsLeft: Int = 30) {
        guard let table = currentTable(), let row = rowOfTrack?(id), row < table.numberOfRows,
            let clip = table.enclosingScrollView?.contentView
        else {
            guard attemptsLeft > 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in
                self?.reveal(trackID: id, attemptsLeft: attemptsLeft - 1)
            }
            return
        }
        let rowRect = table.convert(table.rect(ofRow: row), to: clip)
        var bounds = clip.bounds
        bounds.origin.y = rowRect.midY - bounds.height / 2
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        table.enclosingScrollView?.reflectScrolledClipView(clip)
        focusTable()
    }

    /// What the page does with a Delete and a drop, and how many rows the list has above its
    /// songs (its header), handed in as the list's body runs.
    func setEdits(
        delete: ((Set<String>, Bool) -> TrackListRowsEdit?)?, move: ((IndexSet, Int) -> TrackListRowsEdit?)?,
        rowsAboveTracks: Int
    ) {
        deleteEdit = delete
        moveEdit = move
        self.rowsAboveTracks = rowsAboveTracks
        Self.all.add(self)
    }

    /// Takes the songs with `ids` out, as the page does with Delete, ⌘Delete with `withoutAsking`.
    ///
    /// The page's songs changing costs SwiftUI's list a walk through all of them: Delete on one song
    /// of 1,000 took 60-85 ms to show (#1127). When the page takes them out at once, the table
    /// hides their rows itself first, in this frame, and the page's change follows in the next,
    /// which shows them again in the same pass so the two land in one frame.
    func delete(_ ids: Set<String>, withoutAsking: Bool) {
        guard !ids.isEmpty, let edit = deleteEdit?(ids, withoutAsking) else { return }
        guard !waitsForShownEdit(edit) else { return }
        guard edit.showsAtOnce, let table = currentTable(), let rowOfTrack else { return edit.apply() }
        // Only the songs that leave: a selected song the page keeps would come back a frame later.
        let leaving = edit.leavingIDs.map { ids.intersection($0) } ?? ids
        let rows = IndexSet(leaving.compactMap { rowOfTrack($0) }.filter { $0 < table.numberOfRows })
        guard let closed = Self.closeUp(rows, in: table) else { return edit.apply() }
        handToPageNextFrame(edit, after: closed.undo)
    }

    /// Edits that came while the table shows one a frame ahead of the page: they go to the page
    /// after it. Delete pressed again in that frame (key repeat) found the song's row hidden and
    /// changed the page at once, and putting the first one's rows back then left the rows under it
    /// a row out of place for several frames.
    private var editsAfterShownEdit: [() -> Void]?

    /// Queues `edit` behind the one the table shows ahead, if there is one.
    private func waitsForShownEdit(_ edit: TrackListRowsEdit) -> Bool {
        guard editsAfterShownEdit != nil else { return false }
        editsAfterShownEdit?.append(edit.apply)
        return true
    }

    /// Puts the table's rows back with `undo` and hands `edit` to the page, in the pass after this
    /// frame, then any edit that came meanwhile.
    private func handToPageNextFrame(_ edit: TrackListRowsEdit, after undo: @escaping () -> Void) {
        editsAfterShownEdit = []
        MainRunLoop.afterThisFrame { [weak self] in
            undo()
            edit.apply()
            let waiting = self?.editsAfterShownEdit ?? []
            self?.editsAfterShownEdit = nil
            for apply in waiting { apply() }
        }
    }

    /// The rows' views hidden and the row views under them moved up over the gap, as the table
    /// shows the rows once they are gone, without touching the table's rows: hiding a row in the
    /// table built the rows that come up from below in the same frame, 8 ms each (#1127). The
    /// space they would fill at the bottom stays empty for that frame. `nil` when a row isn't on
    /// screen, which leaves it all to the page.
    static func closeUp(_ rows: IndexSet, in table: NSTableView) -> ClosedUpRows? {
        guard !rows.isEmpty else { return nil }
        var hidden: [NSView] = []
        for row in rows {
            guard let view = table.rowView(atRow: row, makeIfNecessary: false), !view.isHidden else { return nil }
            hidden.append(view)
        }
        var moved: [(view: NSView, frame: NSRect)] = []
        table.enumerateAvailableRowViews { view, row in
            guard !rows.contains(row) else { return }
            let gap = rows.filteredIndexSet { $0 < row }.reduce(CGFloat(0)) { $0 + table.rect(ofRow: $1).height }
            guard gap > 0 else { return }
            moved.append((view, view.frame))
            view.setFrameOrigin(NSPoint(x: view.frame.minX, y: view.frame.minY - gap))
        }
        for view in hidden { view.isHidden = true }
        return ClosedUpRows(hidden: hidden, moved: moved)
    }

    /// Row views ``closeUp(_:in:)`` changed, and how to put them back.
    struct ClosedUpRows {
        let hidden: [NSView]
        let moved: [(view: NSView, frame: NSRect)]

        func undo() {
            for view in hidden { view.isHidden = false }
            for (view, frame) in moved where view.frame.origin != frame.origin { view.frame = frame }
        }
    }

    /// Moves the songs at `source` (places among the songs) to before the song at `destination`,
    /// as the list's drop does (#543). Like ``delete(_:withoutAsking:)``, the table moves the rows
    /// itself first when the page shows the new order at once, and moves them back in the pass
    /// that hands the page its new order (#1127). Only rows it has on screen: a row it would have
    /// to build for the move would be built from the order the page still has.
    func move(_ source: IndexSet, to destination: Int) {
        guard let edit = moveEdit?(source, destination), !waitsForShownEdit(edit) else { return }
        guard edit.showsAtOnce, let table = currentTable(),
            let moves = Self.rowMoves(of: source, to: destination, above: rowsAboveTracks, shownIn: table)
        else { return edit.apply() }
        Self.perform(moves, in: table)
        handToPageNextFrame(edit) { [weak table] in
            if let table { Self.perform(moves.reversed().map { (from: $0.to, to: $0.from) }, in: table) }
        }
    }

    /// The table's row moves that show a drop of the songs at `source` before `destination`,
    /// `nil` unless every row from the first to the last it moves is on screen.
    static func rowMoves(of source: IndexSet, to destination: Int, above: Int, shownIn table: NSTableView)
        -> [(from: Int, to: Int)]?
    {
        let shown = table.rows(in: table.visibleRect)
        return rowMoves(
            of: source, to: destination, above: above,
            onScreen: shown.location..<(shown.location + shown.length))
    }

    static func rowMoves(of source: IndexSet, to destination: Int, above: Int, onScreen: Range<Int>)
        -> [(from: Int, to: Int)]?
    {
        guard let first = source.first, let last = source.last, destination >= 0 else { return nil }
        let low = min(first, destination)
        let high = max(last, destination - 1)
        guard onScreen.contains(low + above), onScreen.contains(high + above) else { return nil }
        var target = Array(low...high)
        target.move(fromOffsets: IndexSet(source.map { $0 - low }), toOffset: destination - low)
        var now = Array(low...high)
        var moves: [(from: Int, to: Int)] = []
        for (place, song) in target.enumerated() where now[place] != song {
            guard let from = now.firstIndex(of: song) else { return nil }
            now.insert(now.remove(at: from), at: place)
            moves.append((from: from + low + above, to: place + low + above))
        }
        return moves.isEmpty ? nil : moves
    }

    private static func perform(_ moves: [(from: Int, to: Int)], in table: NSTableView) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            table.beginUpdates()
            for move in moves { table.moveRow(at: move.from, to: move.to) }
            table.endUpdates()
        }
    }

    /// The list's object for `table`, for the latency probe's drop (#1127).
    static func owning(_ table: NSTableView) -> TrackListTableFocus? {
        all.allObjects.first { $0.currentTable() === table }
    }

    private static let all = NSHashTable<TrackListTableFocus>.weakObjects()

    /// What a double-click on a selected row does, handed in as the list's body runs.
    func setDoubleClick(_ action: (() -> Void)?) {
        onDoubleClick = action
    }

    /// Makes the list's table the first responder unless it already is.
    func focusTable() {
        guard let window = probe?.window else { return }
        if let table, table.window === window {
            if window.firstResponder !== table { window.makeFirstResponder(table) }
            return
        }
        guard let found = findTable() else { return }
        table = found
        if window.firstResponder !== found { window.makeFirstResponder(found) }
    }

    /// Gives the keyboard up if the list's table has it.
    func leaveTable() {
        guard let table = currentTable(), let window = table.window, window.firstResponder === table else { return }
        window.makeFirstResponder(nil)
    }

    /// Nothing selected and scrolled to the top, as a list just built. Told to the table itself:
    /// SwiftUI leaves a row it has scrolled away selected there, and an arrow key would go on from it.
    func startOver() {
        guard let table = currentTable() else { return }
        table.deselectAll(nil)
        table.scrollRowToVisible(0)
    }

    /// Watches the window's mouse-downs for a click on the table (the keyboard) and a double-click
    /// (playing the row), and leaves each one to the table as it is.
    func watchDoubleClicks() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            self?.handleMouseDown(event)
            return event
        }
    }

    func stopWatching() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// The list's table in the probe's window, looked up again when the list moved.
    private func currentTable() -> NSTableView? {
        guard let window = probe?.window else { return nil }
        if table?.window !== window { table = findTable() }
        return table
    }

    private func handleMouseDown(_ event: NSEvent) {
        guard let window = probe?.window, event.window === window,
            let table = currentTable(),
            // On the table itself, not on something over it (a banner, a toast) that covers a row.
            let hit = ClickedView.under(event), hit.isDescendant(of: table)
        else { return }
        // A click on a row that was selected already changes no selection, so nothing else gives
        // the table the keyboard back when it went elsewhere.
        if window.firstResponder !== table {
            DispatchQueue.main.async { [weak self] in self?.focusTable() }
        }
        guard event.clickCount == 2,
            event.modifierFlags.isDisjoint(with: [.command, .shift]),
            let onDoubleClick,
            event.timestamp != lastDoubleClick
        else { return }
        let point = table.convert(event.locationInWindow, from: nil)
        let row = table.row(at: point)
        // The first click of the two selected the row; the list's header and footer can't be.
        guard row >= 0, table.visibleRect.contains(point), table.selectedRowIndexes.contains(row) else { return }
        lastDoubleClick = event.timestamp
        onDoubleClick()
    }

    private func findTable() -> NSTableView? {
        probe.flatMap(Self.table(around:))
    }

    /// A list's table: the nearest one around `probe` (a view in the list's background) whose
    /// scroll view covers the probe's middle. The sidebar's list is a table too, further away.
    static func table(around probe: NSView) -> NSTableView? {
        let frame = probe.convert(probe.bounds, to: nil)
        let middle = NSPoint(x: frame.midX, y: frame.midY)
        var ancestor = probe.superview
        while let current = ancestor {
            var stack: [NSView] = [current]
            while let view = stack.popLast() {
                if let table = view as? NSTableView, let scroll = table.enclosingScrollView,
                    scroll.convert(scroll.bounds, to: nil).contains(middle)
                {
                    return table
                }
                stack.append(contentsOf: view.subviews)
            }
            ancestor = current.superview
        }
        return nil
    }

    /// An empty view behind the list, so the list's table can be found from it.
    struct Probe: NSViewRepresentable {
        let focus: TrackListTableFocus

        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            focus.probe = view
            focus.watchDoubleClicks()
            return view
        }

        func updateNSView(_ nsView: NSView, context: Context) {
            focus.probe = nsView
        }

        func makeCoordinator() -> TrackListTableFocus {
            focus
        }

        static func dismantleNSView(_ nsView: NSView, coordinator: TrackListTableFocus) {
            coordinator.stopWatching()
        }
    }
}

/// Looks up what the menu of a row in a plain SwiftUI list shows (whether the song is in Liked
/// Songs) once it comes on screen, before a right-click opens it, as ``TrackListView`` does for
/// its table (#728). A menu is built when it opens, and an answer that arrives after that
/// doesn't reach it.
struct PreparesTrackMenu: ViewModifier {
    /// The row's song. A queue row is named by its place, so when another album starts the row
    /// stays on screen with a new song in it; that song is looked up too.
    let uri: String?
    /// Made only when the row comes on or goes off screen or gets a new song, not each time the
    /// list draws: the queue would otherwise build a row for each of its songs on every update.
    let track: () -> TrackRowViewModel
    let rowsOnScreen: TrackListRealizedRows
    let prepareMenus: (@MainActor ([TrackRowViewModel]) -> Void)?

    func body(content: Content) -> some View {
        content
            .onAppear { rowsOnScreen.setRow(track(), onScreen: true, prepareMenus: prepareMenus) }
            .onDisappear { rowsOnScreen.setRow(track(), onScreen: false, prepareMenus: prepareMenus) }
            .onChange(of: uri) { rowsOnScreen.setRow(track(), onScreen: true, prepareMenus: prepareMenus) }
    }
}

/// The rows the table currently has realized, for their menus (#689). A table only realizes
/// what it draws, so this stays about a viewport deep however long the playlist is.
@MainActor
final class TrackListRealizedRows {
    var rowsOnScreen: [String: TrackRowViewModel] = [:]
    /// Whether the rows on screen are about to be handed to the menu preparation.
    var isPreparingMenus = false

    /// The list's songs and which of them changed, for the rows' keys.
    let tracksGeneration = TrackListTracksGeneration()

    /// Notes `track` coming on or off screen. When one came, hands the rows on screen to
    /// `prepareMenus` once per turn of the run loop, so a scroll that brings many rows at once
    /// asks once (#689). The queue and the search results use it too (#728).
    func setRow(
        _ track: TrackRowViewModel, onScreen: Bool, prepareMenus: (@MainActor ([TrackRowViewModel]) -> Void)?
    ) {
        guard onScreen else {
            rowsOnScreen[track.id] = nil
            return
        }
        rowsOnScreen[track.id] = track
        guard let prepareMenus, !isPreparingMenus else { return }
        isPreparingMenus = true
        DispatchQueue.main.async { [self] in
            isPreparingMenus = false
            prepareMenus(Array(rowsOnScreen.values))
        }
    }

    /// The counter for the list's songs, moved on if they are new.
    func generation(of tracks: [TrackRowViewModel]) -> Int {
        tracksGeneration.generation(of: tracks)
    }

    /// What a ``TrackListView`` hands the rows on screen to, set as its body runs.
    private var prepareMenus: (@MainActor ([TrackRowViewModel]) -> Void)?

    func setPrepareMenus(_ prepareMenus: (@MainActor ([TrackRowViewModel]) -> Void)?) {
        self.prepareMenus = prepareMenus
    }

    /// Notes a row of the ``TrackListView`` coming on or off screen.
    func setListRow(_ track: TrackRowViewModel, onScreen: Bool) {
        setRow(track, onScreen: onScreen, prepareMenus: prepareMenus)
    }
}

/// A song's row of a ``TrackListView``: its content at the row's height, noting it on screen.
/// Equal while its own song and the list's ``TrackListView/rowContentKey`` stay the same, so an
/// update of the list's songs runs only the rows whose songs changed (#1127).
private struct TrackListRowCell<Row: View>: View, Equatable {
    let track: TrackRowViewModel
    let key: TrackListRowKey
    let rowBuilder: (TrackRowViewModel) -> Row
    let selectionFeed: TrackListSelectionFeed
    let realizedRows: TrackListRealizedRows

    var body: some View {
        HStack(spacing: 0) {
            TrackListRowSlot(key: key, track: track, content: rowBuilder)
                .equatable()
                // Not handed to the row builder: a row built again for each selection change ran
                // its whole body and laid out its text, and ↓ after a range changes nine of them
                // (#837). The row's selection look reads it here instead.
                .environment(\.trackListRowSelection, TrackListRowSelection(feed: selectionFeed, trackID: track.id))
        }
        .frame(height: TrackListRow.listRowHeight)
        // The table's realized rows, which run one row wide of the visible ones: their menus
        // get what they show from the network before one opens (#689).
        // onScrollVisibilityChange would be the precise answer but it never fires inside a
        // macOS List.
        .onAppear { realizedRows.setListRow(track, onScreen: true) }
        .onDisappear { realizedRows.setListRow(track, onScreen: false) }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.key.list != nil && lhs.key == rhs.key && lhs.selectionFeed === rhs.selectionFeed
            && lhs.realizedRows === rhs.realizedRows
    }
}

/// A counter that moves on when a list's rows change, so a row can tell they did without
/// comparing all of them, and for each song the count at which its own row last changed.
///
/// A row is built again only when its own song changed (#1127). With the list's counter in every
/// row's key, Delete on one song of a 1,000-song playlist built all 1,000 rows again in the frame
/// that took it out, and so did a drop that moved one (#543).
final class TrackListTracksGeneration {
    private var generation = 0
    private var lastTracks: [TrackRowViewModel] = []
    /// The counter at which each song's row last changed: it came into the list or its song did.
    private var rowGenerations: [String: Int] = [:]

    /// The counter for `tracks`, moved on if they are new.
    func generation(of tracks: [TrackRowViewModel]) -> Int {
        if tracks != lastTracks {
            generation &+= 1
            noteChangedRows(from: lastTracks, to: tracks)
            lastTracks = tracks
        }
        return generation
    }

    /// The counter at which the row of the song with `id` last changed. Within it, that id always
    /// has the same song.
    func rowGeneration(of id: String) -> Int {
        rowGenerations[id] ?? generation
    }

    private func noteChangedRows(from old: [TrackRowViewModel], to new: [TrackRowViewModel]) {
        var before: [String: TrackRowViewModel] = [:]
        before.reserveCapacity(old.count)
        for track in old { before[track.id] = track }
        var now: [String: Int] = [:]
        now.reserveCapacity(new.count)
        for track in new {
            let kept = before[track.id] == track ? rowGenerations[track.id] : nil
            now[track.id] = kept ?? generation
        }
        rowGenerations = now
    }
}

/// The selection of a ``TrackListView`` as its rows read it (#689). Each row listens for its own
/// part, so a click builds again the row it selects and the one it leaves. Handed to the rows
/// through the list's own view, every click built the list of all rows again, and the table then
/// went through all 2,000 of them.
@MainActor
final class TrackListSelectionFeed {
    private(set) var ids: Set<String> = []
    private let changes = PassthroughSubject<Set<String>, Never>()

    /// Keeps the selection the list was built with, so a row built now reads it.
    func store(_ selection: Set<String>) {
        ids = selection
    }

    /// Tells the rows built earlier that the selection changed.
    func announce() {
        changes.send(ids)
    }

    func isSelected(_ id: String) -> Bool {
        ids.contains(id)
    }

    func selectedChanges(of id: String) -> AnyPublisher<Bool, Never> {
        changes.map { $0.contains(id) }.eraseToAnyPublisher()
    }
}

/// What double-clicking a row of a ``TrackListView`` and its right-click menu do (#689). The table
/// handles both for all of its rows.
struct TrackListRowActions {
    /// Whether the row plays, pauses or can't play: the menu's first item and the double-click.
    let invocation: (TrackRowViewModel) -> TrackRowPlaybackInvocation
    let playTrack: (TrackRowViewModel) -> Void
    let togglePlayPause: () -> Void
    /// The rest of the menu, for the rows it acts on in list order: the selection when the
    /// right-click was on a selected row, else that row.
    let menuItems: ([TrackRowViewModel]) -> AnyView
    /// Fetches what the menus of these rows, the ones on screen, show from the network, such as
    /// whether a song is in Liked Songs. Called as new rows come on screen: a menu is built when
    /// it opens, and an answer that arrives after that doesn't reach the open menu (#689).
    var prepareMenus: (@MainActor ([TrackRowViewModel]) -> Void)? = nil

    /// The rows a right-click menu acts on, in list order. SwiftUI hands the menu only the
    /// selected rows the table has on screen, so a selection that reaches past the screen came to
    /// the menu cut down to them, and "Add to playlist" added 14 of 150 songs (#902). When the
    /// row clicked is part of the selection, the menu acts on the whole selection.
    static func menuTargets(
        handed ids: Set<String>, selection: Set<String>, tracks: [TrackRowViewModel]
    ) -> [TrackRowViewModel] {
        let acted = !ids.isEmpty && ids.isSubset(of: selection) ? selection : ids
        return tracks.filter { acted.contains($0.id) }
    }

    func activate(_ track: TrackRowViewModel) {
        TrackListRow.perform(invocation(track), playURI: { _ in playTrack(track) }, togglePlayPause: togglePlayPause)
    }
}

/// Puts ``TrackListRowActions`` on the table.
private struct TrackListRowActionsModifier: ViewModifier {
    let tracks: [TrackRowViewModel]
    /// The page's selection, read when a menu opens.
    let selection: () -> Binding<Set<String>>
    let actions: TrackListRowActions?

    func body(content: Content) -> some View {
        if let actions {
            content.contextMenu(forSelectionType: String.self) { ids in
                menu(for: ids, actions: actions)
            }
        } else {
            content
        }
    }

    @ViewBuilder
    private func menu(for ids: Set<String>, actions: TrackListRowActions) -> some View {
        let targets = TrackListRowActions.menuTargets(
            handed: ids, selection: selection().wrappedValue, tracks: tracks)
        if let first = targets.first {
            TrackRowMenuContent(
                invocation: actions.invocation(first),
                activate: { actions.activate(first) },
                items: { actions.menuItems(targets) }
            )
        }
    }
}

/// The track rows of ``TrackListView``. Built again only when the rows or the list's
/// ``TrackListView/rowContentKey`` changed, and then each row only when its own
/// ``TrackListRowKey`` did (#655). A change of the selection doesn't build them again (#689).
private struct TrackListRows<Row: View>: View, Equatable {
    let tracks: [TrackRowViewModel]
    let tracksGeneration: Int
    /// Which songs changed at `tracksGeneration`: only their rows are built again.
    let rowGenerations: TrackListTracksGeneration
    let selectionFeed: TrackListSelectionFeed
    let rowContentKey: AnyHashable?
    let rowBuilder: (TrackRowViewModel) -> Row
    let moveRows: ((IndexSet, Int) -> Void)?
    let draggableRows: Bool
    let realizedRows: TrackListRealizedRows

    var body: some View {
        #if DEBUG
            let _ = ViewBodyTally.record("TrackListRows")
        #endif
        ForEach(tracks) { track in
            // One view per song, whatever the row builder returns: a builder's view
            // isn't known to be one view, so on every play / pause the table walked
            // every song of the list to collect the rows' ids, 20 ms with 2,543 songs (#645).
            // Compared as a whole: when the songs change, a row whose own song didn't stops
            // there, instead of running its frame, insets, drag, tag and appearance actions
            // again, for each of a 1,000-song playlist's rows in the frame of a Delete (#1127).
            TrackListRowCell(
                track: track,
                key: TrackListRowKey(
                    trackID: track.id, tracks: rowGenerations.rowGeneration(of: track.id), list: rowContentKey),
                rowBuilder: rowBuilder,
                selectionFeed: selectionFeed,
                realizedRows: realizedRows
            )
            .equatable()
            // The list reads these from the row it was handed, not from inside the row's view.
            // With the list's own inset the row's edge lands on the page margin, under the
            // header's artwork and titles.
            .listRowInsets(
                EdgeInsets(
                    top: 0,
                    leading: SpotiglassDesign.Layout.insetListContentInset,
                    bottom: 0,
                    trailing: SpotiglassDesign.Layout.insetListContentInset
                )
            )
            .modifier(TrackListRowDrag(track: track, isOn: draggableRows))
            .tag(track.id)
        }
        .onMove(perform: moveRows)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rowContentKey != nil
            && lhs.rowContentKey == rhs.rowContentKey
            && lhs.tracksGeneration == rhs.tracksGeneration
            && (lhs.moveRows == nil) == (rhs.moveRows == nil)
            && lhs.draggableRows == rhs.draggableRows
    }
}

/// Songs a ``TrackListView`` lists under its footer: a title row, a row per song and an optional
/// row after them (#887). An artist page's "In your library" songs sat in the footer, one
/// block the list laid out and drew again as a whole, all of its songs at once; as rows of the
/// list only the ones on screen are built.
struct TrackListTrailingSection<Row: View> {
    /// The row above the songs.
    let header: AnyView
    let tracks: [TrackRowViewModel]
    let rowBuilder: (TrackRowViewModel) -> Row
    /// Everything the rows are built from besides their own track, like
    /// ``TrackListView/rowContentKey``: while it stays the same, a row whose song didn't change
    /// keeps the row it has.
    let rowContentKey: AnyHashable
    /// The row under the songs, if any.
    var footer: AnyView? = nil
    /// Whether its songs can be dragged out of the list, like ``TrackListView/draggableRows``.
    var draggableRows = false
}

/// The songs of a ``TrackListTrailingSection``, a row of the list each. The `ForEach` over the
/// songs tags each row with its song's id, so the list's selection takes them. A row shows whether
/// it is selected as the table's rows do, from the list's selection, so a click doesn't build it
/// again.
private struct TrackListTrailingRows<Row: View>: View, Equatable {
    let section: TrackListTrailingSection<Row>
    let tracksGeneration: Int
    let rowGenerations: TrackListTracksGeneration
    let selectionFeed: TrackListSelectionFeed

    var body: some View {
        ForEach(section.tracks) { track in
            HStack(spacing: 0) {
                TrackListRowSlot(
                    key: TrackListRowKey(
                        trackID: track.id, tracks: rowGenerations.rowGeneration(of: track.id),
                        list: section.rowContentKey),
                    track: track,
                    content: section.rowBuilder
                )
                .equatable()
                .environment(\.trackListRowSelection, TrackListRowSelection(feed: selectionFeed, trackID: track.id))
            }
            .frame(height: TrackListRow.listRowHeight)
            .listRowInsets(
                EdgeInsets(
                    top: 0,
                    leading: SpotiglassDesign.Layout.insetListContentInset,
                    bottom: 0,
                    trailing: SpotiglassDesign.Layout.insetListContentInset
                )
            )
            .modifier(TrackListRowDrag(track: track, isOn: section.draggableRows))
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.section.rowContentKey == rhs.section.rowContentKey && lhs.tracksGeneration == rhs.tracksGeneration
            && lhs.section.draggableRows == rhs.section.draggableRows
    }

}

/// A song dragged out of a ``TrackListView``: onto a sidebar playlist to add it (#1058), onto the
/// sidebar to pin it (#1081). It sits on the list's row itself, not inside the row's content, so the
/// table runs the drag: it takes every selected row along, and its own reorder (#543) keeps working.
///
/// Inside the content it was a drag of SwiftUI's own, next to the table's. The table got the
/// mouse-down only once SwiftUI's drag had begun, waited in it for the mouse to move or come up,
/// and SwiftUI's drag ran and dropped inside that wait. The drop took the mouse-up, so the table
/// went on waiting: the next press didn't start a new drag but ended that one, dragging or
/// range-selecting from the row of the last drag (#1134).
struct TrackListRowDrag: ViewModifier {
    let track: TrackRowViewModel
    let isOn: Bool

    func body(content: Content) -> some View {
        if isOn, let pinned = track.pinnedTrackItem() {
            content
                .draggable(PinnedItemTransfer(item: pinned)) {
                    PinnedItemDragPill(item: pinned)
                }
        } else {
            content
        }
    }
}

/// What a row of ``TrackListView`` is built from (#655). The row's id stands for its track:
/// `tracks` is the list's counter at which this row's song last changed, and within it the id
/// always has the same song (#1127). Comparing the whole track of every row on each update cost
/// more than the rows it saved. Whether the row
/// is selected isn't part of it: the row's ``TrackRowSelectionLook`` follows that (#837).
struct TrackListRowKey: Equatable {
    var trackID: String
    var tracks: Int
    var list: AnyHashable?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.trackID == rhs.trackID
            && lhs.tracks == rhs.tracks
            && lhs.list == rhs.list
    }
}

/// One row of ``TrackListView``, built again only when its ``TrackListRowKey`` changes. A list
/// without a ``TrackListView/rowContentKey`` builds it every time.
private struct TrackListRowSlot<Row: View>: View, Equatable {
    let key: TrackListRowKey
    let track: TrackRowViewModel
    let content: (TrackRowViewModel) -> Row

    var body: some View {
        content(track)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.key.list != nil && lhs.key == rhs.key
    }
}

/// Shows `content` with a binding to the detail selection, and runs it again when the
/// selection changes (#655). The binding is to the selection itself: one through the browser
/// view model's property counted as changed every time the table read it, so the table's view
/// ran again on every frame of a scroll.
struct DetailTrackSelectionReader<Content: View>: View {
    @ObservedObject var selection: DetailTrackSelection
    @ViewBuilder let content: (Binding<Set<String>>) -> Content

    var body: some View {
        content($selection.ids)
    }
}

/// Marks a button inside a track row (an artist's name, the play button) for
/// ``TrackListSelectionShortcuts``, which catches shift-clicks on the table before the table and
/// its rows see them. A SwiftUI button in a row is no view AppKit can find at the click, so the
/// button carries this one behind it, which takes no clicks itself (#719).
struct TrackRowButtonArea: NSViewRepresentable {
    final class Marker: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> NSView { Marker() }

    func updateNSView(_ nsView: NSView, context: Context) {}

    /// Whether `point` (in the window) is on a marked button of the table's `row`.
    static func contains(_ point: NSPoint, inRow row: Int, of table: NSTableView) -> Bool {
        guard row >= 0, let rowView = table.rowView(atRow: row, makeIfNecessary: false) else { return false }
        return contains(point, in: rowView)
    }

    private static func contains(_ point: NSPoint, in view: NSView) -> Bool {
        if view is Marker, !view.isHiddenOrHasHiddenAncestor {
            return view.convert(view.bounds, to: nil).contains(point)
        }
        return view.subviews.contains { contains(point, in: $0) }
    }
}

extension View {
    /// See ``TrackRowButtonArea``.
    func trackRowButtonArea() -> some View {
        background(TrackRowButtonArea())
    }
}

/// ⌘A and shift-click on the track table, done in code instead of by the table (#694).
///
/// SwiftUI builds the row of every song a selection made by the table adds, on screen or not:
/// on the table's selection change it asks each newly selected row how it selects, and that
/// makes the row's view. ⌘A on a 2,000-song playlist built all 2,000 rows and froze the window
/// for seconds; a shift-click over 30 songs took over 100 ms. The same selection set through the
/// binding doesn't ask the rows. So these two are caught before the table sees them and the
/// selection is set here: ⌘A selects every song, a shift-click the songs from the last song
/// clicked without shift to the clicked one, keeping songs picked with ⌘-click before, as the
/// table does. A plain click and a ⌘-click are left to the table:
/// they add one row at most. Edit > Select All is no key press: the menu sends the table
/// `selectAll:`, which ``TrackListSelectAllCommand`` hands here.
struct TrackListSelectionShortcuts: NSViewRepresentable {
    /// Where the songs start among the table's rows.
    enum RowsAboveTracks {
        /// The songs are the table's first rows.
        case noRows
        /// Every row that isn't a song is above the songs (a header and no footer).
        case allOtherRows
    }

    let tracks: [TrackRowViewModel]
    /// ``TrackListView/tracksAreComplete``.
    let tracksAreComplete: Bool
    /// The page's selection binding, kept in a closure like ``TrackListView``'s so it doesn't
    /// bring #751 back.
    let liveSelection: () -> Binding<Set<String>>
    var selection: Set<String> {
        get { liveSelection().wrappedValue }
        nonmutating set { liveSelection().wrappedValue = newValue }
    }
    /// The selection as the page last handed it in: a change that isn't the last click's own
    /// (an arrow key) moves where the next shift-click starts.
    let shownSelection: Set<String>
    /// The selection as the list's rows draw it.
    let selectionFeed: TrackListSelectionFeed
    /// `nil` when the songs' rows aren't known: the table then keeps ⌘A and shift-click.
    let rowsAboveTracks: RowsAboveTracks?
    /// The list's Delete (#1066), run by ⌘Delete with `withoutAsking` (#1092). `nil` where
    /// Delete does nothing: ⌘Delete then does nothing either.
    var deleteSelection: ((Set<String>, _ withoutAsking: Bool) -> Void)? = nil

    /// Delete with ⌘ alone: ⇧⌘Delete and ⌥⌘Delete stay with whatever else wants them.
    static func isCommandDelete(_ event: NSEvent) -> Bool {
        let keys = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        return event.type == .keyDown && keys == .command && event.keyCode == 51
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = Marker()
        view.coordinator = context.coordinator
        context.coordinator.marker = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.shortcuts = self
        // A disabled list (the lyrics cover the page) takes no clicks or keys.
        context.coordinator.isEnabled = context.environment.isEnabled
        context.coordinator.selectionChanged(to: shownSelection)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    /// Sits behind the list, over the same area, so the table under it is the one to act on.
    final class Marker: NSView {
        weak var coordinator: Coordinator?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { coordinator?.stop() } else { coordinator?.start() }
        }
    }

    @MainActor
    final class Coordinator {
        var shortcuts: TrackListSelectionShortcuts?
        var isEnabled = true
        weak var marker: NSView?
        private var monitor: Any?
        private var menuObserver: (any NSObjectProtocol)?
        /// The window whose next mouse-up belongs to a shift-click handled here.
        private weak var swallowsMouseUpIn: NSWindow?
        /// Where a shift-click starts and what it keeps.
        private(set) var shiftClick = TrackListShiftClick()
        private var lastSelection: Set<String> = []

        func selectionChanged(to selection: Set<String>) {
            guard selection != lastSelection else { return }
            lastSelection = selection
            shiftClick.selectionChanged(to: selection)
        }

        func start() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [
                .keyDown, .leftMouseDown, .leftMouseUp, .rightMouseDown,
            ]) {
                [weak self] event in
                MainActor.assumeIsolated {
                    // Not `self?.handle(event) ?? event`: that hands on an event `handle` kept.
                    guard let self else { return event }
                    return self.handle(event)
                }
            }
            TrackListSelectAllCommand.lists.add(self)
            // Posted before the menu item's action goes out, so in time for the first one.
            menuObserver = NotificationCenter.default.addObserver(
                forName: NSMenu.willSendActionNotification, object: nil, queue: nil
            ) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self,
                        (note.userInfo?["MenuItem"] as? NSMenuItem)?.action == TrackListSelectAllCommand.action,
                        let table = self.marker?.window?.firstResponder as? NSTableView, self.isOurs(table)
                    else { return }
                    TrackListSelectAllCommand.catchCommand(of: table)
                }
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            if let menuObserver { NotificationCenter.default.removeObserver(menuObserver) }
            menuObserver = nil
            TrackListSelectAllCommand.lists.remove(self)
            // The page the selection was made on is gone, and with it what its rows showed.
            shownAhead = nil
        }

        /// A selection the rows show already and the page doesn't have yet, and the page's selection
        /// it replaces.
        private var shownAhead: (ids: Set<String>, replacing: Set<String>, table: NSTableView)?

        /// Selects the songs with `ids`: the rows on screen show it in this frame, and the page
        /// gets it right after (#1405).
        ///
        /// When the page's selection changes, SwiftUI's list walks all of its rows, on screen or
        /// not, before the frame that shows it. That frame only needs the few rows on screen, so
        /// they are drawn here, and the walk comes after it and finds them as they should be.
        private func select(_ ids: Set<String>, in table: NSTableView) {
            guard let shortcuts else { return }
            handShownSelectionToPage()
            shownAhead = (ids, shortcuts.selection, table)
            show(ids, in: table)
            MainRunLoop.afterThisFrame { [weak self] in self?.handShownSelectionToPage() }
        }

        /// Gives the page the selection its rows show already. The next key or click does it too:
        /// one that was waiting already comes before the frame is done, and Delete would then take
        /// out the songs selected before.
        private func handShownSelectionToPage() {
            guard let shown = shownAhead, let shortcuts else { return }
            shownAhead = nil
            let current = shortcuts.selection
            // The songs too: with nothing selected before and after, another page's selection looks
            // the same as this one's.
            if current == shown.replacing, shown.ids.isSubset(of: shortcuts.tracks.map(\.id)) {
                shortcuts.selection = shown.ids
            } else {
                // The page changed its selection or songs itself meanwhile (another page opened):
                // what it has stays.
                show(current, in: shown.table)
                shortcuts.selectionFeed.announce()
            }
        }

        /// Draws the songs with `ids` as selected in the rows the table has, and no others.
        private func show(_ ids: Set<String>, in table: NSTableView) {
            func isSelected(_ row: Int) -> Bool { trackID(atRow: row, of: table).map(ids.contains) ?? false }
            var allDrawnBlue = true
            table.enumerateAvailableRowViews { view, row in
                let selected = isSelected(row)
                if view.isSelected != selected { view.isSelected = selected }
                if selected, view.interiorBackgroundStyle != .emphasized { allDrawnBlue = false }
                // Selected rows next to each other are drawn as one block, with lines between them.
                let above = isSelected(row - 1)
                if view.isPreviousRowSelected != above { view.isPreviousRowSelected = above }
                let below = isSelected(row + 1)
                if view.isNextRowSelected != below { view.isNextRowSelected = below }
            }
            guard let feed = shortcuts?.selectionFeed else { return }
            let deselects = !feed.ids.isSubset(of: ids)
            feed.store(ids)
            // A row that turns blue, or stops being blue, runs its ``TrackRowSelectionLook`` for that
            // and reads the feed again there. Telling every row as well is work this frame can do
            // without (#1417); the page's own change tells them after it. Rows drawn grey, in a list
            // without the keyboard, only know from the feed, and so does one that was grey until now
            // and leaves the selection.
            if deselects || !allDrawnBlue { feed.announce() }
        }

        /// Selects every song, when `table` is this list's and takes input. `false` leaves it to
        /// the table. Selects nothing while more songs are on their way.
        func selectAll(in table: NSTableView) -> Bool {
            guard isEnabled, let shortcuts, shortcuts.rowsAboveTracks != nil,
                let window = marker?.window, table.window === window, isOurs(table)
            else { return false }
            guard shortcuts.tracksAreComplete else { return true }
            select(Set(shortcuts.tracks.map(\.id)), in: table)
            shiftClick.selectedAll(tracks: shortcuts.tracks)
            return true
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            // Not the mouse-up that ends the shift-click itself: it needs nothing from the page.
            if event.type != .leftMouseUp { handShownSelectionToPage() }
            guard isEnabled, let shortcuts, let window = marker?.window, event.window === window else { return event }
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            switch event.type {
            case .keyDown:
                guard let table = window.firstResponder as? NSTableView, isOurs(table) else { return event }
                if TrackListSelectionShortcuts.isCommandDelete(event), let delete = shortcuts.deleteSelection {
                    let selected = shortcuts.selection
                    guard !selected.isEmpty else { return event }
                    delete(selected, true)
                    return nil
                }
                guard shortcuts.rowsAboveTracks != nil else { return event }
                let keys = modifiers.subtracting([.capsLock, .numericPad, .function])
                if let down = TrackListSelectionShortcuts.arrowDirection(of: event), keys.isSubset(of: .shift) {
                    return arrow(down: down, extending: keys == .shift, in: table) ? nil : event
                }
                guard keys == .command, event.charactersIgnoringModifiers?.lowercased() == "a" else { return event }
                return selectAll(in: table) ? nil : event
            case .leftMouseUp:
                // The table selects on a mouse-up too: given the shift-click's, it made the
                // selection again itself and built the rows this is here to spare.
                guard swallowsMouseUpIn === window else { return event }
                swallowsMouseUpIn = nil
                return nil
            case .leftMouseDown:
                swallowsMouseUpIn = nil
                guard shortcuts.rowsAboveTracks != nil else { return event }
                // A control-click opens the row's menu: the table leaves the selection and the
                // song a shift-click starts from as they are.
                guard !modifiers.contains(.control), let table = table(clickedBy: event, in: window)
                else { return event }
                let row = table.row(at: table.convert(event.locationInWindow, from: nil))
                // A button inside the row (an artist's name, the play button) gets its click, shift
                // or not, and leaves the selection and where a shift-click starts as they are (#719).
                guard let id = trackID(atRow: row, of: table),
                    !TrackRowButtonArea.contains(event.locationInWindow, inRow: row, of: table)
                else { return event }
                guard modifiers.subtracting([.capsLock, .numericPad, .function]) == .shift, event.clickCount == 1 else {
                    // A plain click, a ⌘-click, a ⌘-shift-click or a double-click: the table's,
                    // as before. The next shift-click extends from here.
                    shiftClick.clicked(
                        id, command: modifiers.contains(.command), shift: modifiers.contains(.shift),
                        selection: shortcuts.selection
                    )
                    return event
                }
                // The table didn't get the click, so it takes the keyboard here, as a click gives it.
                if window.firstResponder !== table { window.makeFirstResponder(table) }
                select(
                    shiftClick.shiftClicked(
                        id, positions: TrackListSelectionShortcuts.positions(of: shortcuts.tracks),
                        tracks: shortcuts.tracks),
                    in: table)
                swallowsMouseUpIn = window
                return nil
            default:
                return event
            }
        }

        /// Up or down, with or without shift, after a selection set here (#718). The table never
        /// saw that selection: its own selected rows and the row its arrow keys go on from are
        /// still those of the last click it got, so it would go on from there. Once a click
        /// reaches the table again, the arrow keys are the table's again.
        private func arrow(down: Bool, extending: Bool, in table: NSTableView) -> Bool {
            // Most arrow presses are the table's: they don't pay for looking up every song.
            guard shiftClick.leadID != nil, let shortcuts, let rowsAbove = shortcuts.rowsAboveTracks,
                let moved = shiftClick.arrow(
                    down: down, extending: extending,
                    positions: TrackListSelectionShortcuts.positions(of: shortcuts.tracks), tracks: shortcuts.tracks
                )
            else { return false }
            shortcuts.selection = moved.selection
            if let row = TrackListSelectionShortcuts.row(
                ofTrackAt: moved.leadIndex, rowsAbove: rowsAbove, rowCount: table.numberOfRows,
                trackCount: shortcuts.tracks.count
            ) {
                table.scrollRowToVisible(row)
            }
            return true
        }

        /// The table this list is: the one whose scroll view covers the marker.
        private func isOurs(_ table: NSTableView) -> Bool {
            guard let marker, let scrollView = table.enclosingScrollView else { return false }
            let area = marker.convert(marker.bounds, to: nil)
            return scrollView.convert(scrollView.bounds, to: nil).contains(NSPoint(x: area.midX, y: area.midY))
        }

        /// This list's table, looked up once rather than on every click in the window.
        private weak var table: NSTableView?

        private func table(clickedBy event: NSEvent, in window: NSWindow) -> NSTableView? {
            if table.map({ $0.window !== window || !isOurs($0) }) ?? true {
                table = Self.tables(in: window.contentView).first(where: isOurs)
            }
            // Only a click the table itself gets: not one on the scroll bar or on something drawn
            // over the list, like a toast.
            guard let table, table.visibleRect.contains(table.convert(event.locationInWindow, from: nil)),
                ClickedView.under(event)?.isDescendant(of: table) == true
            else { return nil }
            return table
        }

        private static func tables(in view: NSView?) -> [NSTableView] {
            guard let view else { return [] }
            if let table = view as? NSTableView { return [table] }
            return view.subviews.flatMap { tables(in: $0) }
        }

        private func trackID(atRow row: Int, of table: NSTableView) -> String? {
            guard let shortcuts, let rowsAbove = shortcuts.rowsAboveTracks,
                let index = TrackListSelectionShortcuts.trackIndex(
                    atRow: row, rowsAbove: rowsAbove, rowCount: table.numberOfRows, trackCount: shortcuts.tracks.count
                )
            else { return nil }
            return shortcuts.tracks[index].id
        }
    }

    /// The song at a row of the table, or `nil` for a row that isn't one (the header above Home's
    /// top tracks, a footer below a playlist's songs).
    static func trackIndex(atRow row: Int, rowsAbove: RowsAboveTracks, rowCount: Int, trackCount: Int) -> Int? {
        let first = rowsAbove == .noRows ? 0 : rowCount - trackCount
        let index = row - first
        guard row >= 0, first >= 0, (0..<trackCount).contains(index) else { return nil }
        return index
    }

    /// The table's row of the song at `index`: ``trackIndex(atRow:rowsAbove:rowCount:trackCount:)`` the
    /// other way round.
    static func row(ofTrackAt index: Int, rowsAbove: RowsAboveTracks, rowCount: Int, trackCount: Int) -> Int? {
        let first = rowsAbove == .noRows ? 0 : rowCount - trackCount
        let row = first + index
        guard first >= 0, (0..<trackCount).contains(index), row < rowCount else { return nil }
        return row
    }

    /// `true` for the down arrow, `false` for the up arrow, `nil` for any other key.
    static func arrowDirection(of event: NSEvent) -> Bool? {
        guard event.type == .keyDown, let key = event.charactersIgnoringModifiers?.unicodeScalars.first else {
            return nil
        }
        switch Int(key.value) {
        case NSDownArrowFunctionKey: return true
        case NSUpArrowFunctionKey: return false
        default: return nil
        }
    }

    /// Each song's place in the list, worked out when a shift-click needs it.
    static func positions(of tracks: [TrackRowViewModel]) -> [String: Int] {
        Dictionary(tracks.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The songs from `anchor` to `id`, added to the songs of `base` still in
    /// the list (those picked with ⌘-click before). Without an anchor still in the list, the song
    /// alone.
    static func extend(
        to id: String, from anchor: String?, keeping base: Set<String> = [],
        positions: [String: Int], tracks: [TrackRowViewModel]
    ) -> Set<String> {
        guard let to = positions[id], let from = anchor.flatMap({ positions[$0] }),
            tracks.indices.contains(to), tracks.indices.contains(from)
        else { return [id] }
        return base.filter { positions[$0] != nil }.union(tracks[min(from, to)...max(from, to)].map(\.id))
    }
}

/// Edit > Select All on the track table (#694). The menu sends `selectAll:` to the view with the
/// keyboard, the list's own table, whose version of it builds every row. The table is SwiftUI's,
/// so its class can't be subclassed; its `selectAll:` is replaced by one that asks the track lists
/// first and runs the table's own for every other table (the sidebar, the queue).
@MainActor
enum TrackListSelectAllCommand {
    static let action = #selector(NSResponder.selectAll(_:))
    /// The track lists on screen.
    static let lists = NSHashTable<TrackListSelectionShortcuts.Coordinator>.weakObjects()
    private static var caught: Set<ObjectIdentifier> = []

    /// Replaces `selectAll:` on the class of `table`, once.
    static func catchCommand(of table: NSTableView) {
        guard let tableClass = object_getClass(table), caught.insert(ObjectIdentifier(tableClass)).inserted,
            let method = class_getInstanceMethod(tableClass, action)
        else { return }
        typealias SelectAll = @convention(c) (NSTableView, Selector, Any?) -> Void
        let tablesOwn = unsafeBitCast(method_getImplementation(method), to: SelectAll.self)
        let ours: @convention(block) (NSTableView, Any?) -> Void = { table, sender in
            let taken = MainActor.assumeIsolated { lists.allObjects.contains { $0.selectAll(in: table) } }
            if !taken { tablesOwn(table, action, sender) }
        }
        // On this class alone: a method it inherits stays as it is for other tables.
        class_replaceMethod(tableClass, action, imp_implementationWithBlock(ours), method_getTypeEncoding(method))
    }
}

/// Where a shift-click on the track table starts and what it keeps, the way the table itself
/// keeps them (#694): the song last clicked without shift, and the selection that click left.
/// So songs picked with ⌘-click stay, a second shift-click swaps only the range, and a selection
/// made since by ⌘A or shift-arrow is replaced by the range.
///
/// After a selection set here (a shift-click or ⌘A), it also keeps the song the arrow keys go on
/// from (#718), since the table never saw that selection.
struct TrackListShiftClick: Equatable {
    /// The song a shift-click extends from: the last one clicked without shift, or the song
    /// selected alone (an arrow key moves it).
    private(set) var anchorID: String?
    /// What a shift-click adds its range to.
    private(set) var base: Set<String> = []
    /// The song the arrow keys go on from while the selection is one set here: the song a
    /// shift-click clicked, the end shift-arrow moved, the song an arrow key selected. `nil` while
    /// the table's own selection is the shown one, and its arrow keys are right.
    private(set) var leadID: String?
    /// The selection last set here, to tell it from a change made elsewhere.
    private var selectionSetHere: Set<String>?
    /// Where shift-arrow extends from right after ⌘A: the first song, as with the table's own ⌘A,
    /// though a shift-click still extends from the song last clicked.
    private var arrowAnchorID: String?

    /// A click without shift on `id` (plain, ⌘ or ⌘-shift), which the table makes: the selection
    /// it leaves, worked out ahead, is what the next shift-clicks keep.
    mutating func clicked(_ id: String, command: Bool, shift: Bool, selection: Set<String>) {
        anchorID = id
        base = !command ? [id] : shift ? selection.union([id]) : selection.symmetricDifference([id])
        // The table selects this click itself, and its arrow keys go on from it.
        handBackToTable()
    }

    /// ⌘A: a shift-click after it selects the range alone, as the table's does. The arrow keys
    /// go on from the last song and shift-arrow extends from the first, as the table's do after
    /// its own ⌘A.
    mutating func selectedAll(tracks: [TrackRowViewModel]) {
        base = []
        leadID = tracks.last?.id
        arrowAnchorID = tracks.first?.id
        selectionSetHere = Set(tracks.map(\.id))
    }

    /// A song selected alone other than by the last click (an arrow key) is where the next
    /// shift-click starts. A change not made here (a song removed, the page's own code) hands the
    /// arrow keys back to the table.
    mutating func selectionChanged(to selection: Set<String>) {
        if selection != selectionSetHere { handBackToTable() }
        guard selection.count == 1, selection != base else { return }
        anchorID = selection.first
        base = selection
    }

    /// A shift-click on `id`: the selection it makes.
    mutating func shiftClicked(_ id: String, positions: [String: Int], tracks: [TrackRowViewModel]) -> Set<String> {
        guard let anchorID, positions[anchorID] != nil else {
            anchorID = id
            base = []
            return setHere([id], lead: id)
        }
        return setHere(
            TrackListSelectionShortcuts.extend(
                to: id, from: anchorID, keeping: base, positions: positions, tracks: tracks),
            lead: id)
    }

    /// Up or down (`extending` with shift) after a selection set here: the selection it makes and
    /// where the song it moved to is, the way a plain table moves from the song last clicked. Down
    /// selects the song below that one alone; shift-down moves that end of the range, so after a
    /// shift-click upwards it shrinks the range from the top. `nil` when the arrow keys are the
    /// table's.
    mutating func arrow(
        down: Bool, extending: Bool, positions: [String: Int], tracks: [TrackRowViewModel]
    ) -> (selection: Set<String>, leadIndex: Int)? {
        guard let leadID, let lead = positions[leadID], tracks.indices.contains(lead) else { return nil }
        let index = min(max(lead + (down ? 1 : -1), 0), tracks.count - 1)
        let id = tracks[index].id
        guard extending else {
            anchorID = id
            base = [id]
            return (setHere([id], lead: id), index)
        }
        let from = [arrowAnchorID, anchorID].compactMap { $0 }.first { positions[$0] != nil } ?? leadID
        anchorID = from
        return (
            setHere(
                TrackListSelectionShortcuts.extend(
                    to: id, from: from, keeping: base, positions: positions, tracks: tracks),
                lead: id),
            index
        )
    }

    private mutating func setHere(_ selection: Set<String>, lead: String) -> Set<String> {
        leadID = lead
        arrowAnchorID = nil
        selectionSetHere = selection
        return selection
    }

    private mutating func handBackToTable() {
        leadID = nil
        arrowAnchorID = nil
        selectionSetHere = nil
    }
}

/// The table whose menu a song row opens for VoiceOver's show-menu (#729), set by ``TrackListView``.
private struct TrackListTableMenusKey: EnvironmentKey {
    static let defaultValue: TrackListTableFocus? = nil
}

extension EnvironmentValues {
    var trackListTableMenus: TrackListTableFocus? {
        get { self[TrackListTableMenusKey.self] }
        set { self[TrackListTableMenusKey.self] = newValue }
    }
}

/// Where a row of a ``TrackListView`` reads whether it is selected (#837): the list's selection
/// feed and the row's song. The same for the row's whole life, so handing it in never runs the
/// row again; only the row's ``TrackRowSelectionLook`` follows the feed.
struct TrackListRowSelection: Equatable {
    let feed: TrackListSelectionFeed
    let trackID: String

    @MainActor var isSelected: Bool { feed.isSelected(trackID) }
    @MainActor var changes: AnyPublisher<Bool, Never> { feed.selectedChanges(of: trackID) }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.feed === rhs.feed && lhs.trackID == rhs.trackID
    }
}

private struct TrackListRowSelectionKey: EnvironmentKey {
    static let defaultValue: TrackListRowSelection? = nil
}

extension EnvironmentValues {
    /// Set on each row of a ``TrackListView``; `nil` for a row stacked outside one, which is told
    /// whether it is selected instead.
    var trackListRowSelection: TrackListRowSelection? {
        get { self[TrackListRowSelectionKey.self] }
        set { self[TrackListRowSelectionKey.self] = newValue }
    }
}

/// A row a ``TrackListView`` scrolls to (#1062). The request is kept until a list takes it: the
/// page holding the row may not be on screen yet when it is made.
@MainActor
final class TrackListReveal {
    private var pendingID: String?
    let requested = PassthroughSubject<Void, Never>()

    func request(_ id: String) {
        pendingID = id
        requested.send()
    }

    /// The row asked for, when `holdsRow` says this list has it; otherwise the request waits.
    func take(where holdsRow: (String) -> Bool) -> String? {
        guard let id = pendingID, holdsRow(id) else { return nil }
        pendingID = nil
        return id
    }
}
