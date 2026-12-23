import AppKit
import SwiftUI

/// Selection for track rows stacked outside a `List` (search results), so they
/// select like every table in the app (#628): click selects one row, shift-click extends the
/// range from the last clicked row, command-click adds or removes one row, ⌘A selects all, the
/// arrow keys move the selection (with shift they extend it). The right-click menu then acts on
/// the selection when the clicked row is part of it.
struct TrackStackSelection: Equatable {
    private(set) var ids: Set<String> = []
    /// The row a shift-click extends from: the last row clicked without shift.
    private(set) var anchor: String?
    /// The row the arrow keys move from: the last row clicked or reached with an arrow key.
    private(set) var cursor: String?
    /// Counts the listener's own selection changes (click, ⌘A, arrow keys), so only those give
    /// the stack keyboard focus: new search results that drop rows mustn't take it from the
    /// search field while the listener types.
    private(set) var listenerChanges = 0

    /// What a click on `id` does, in `order` (the rows as listed).
    mutating func click(_ id: String, in order: [String], modifiers: NSEvent.ModifierFlags) {
        listenerChanges &+= 1
        if modifiers.contains(.shift), let anchor,
            let from = order.firstIndex(of: anchor), let to = order.firstIndex(of: id)
        {
            let range = order[min(from, to)...max(from, to)]
            ids = modifiers.contains(.command) ? ids.union(range) : Set(range)
            cursor = id
            return
        }
        if modifiers.contains(.command) {
            if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
        } else {
            ids = [id]
        }
        anchor = id
        cursor = id
    }

    /// ⌘A: every listed row.
    mutating func selectAll(in order: [String]) {
        listenerChanges &+= 1
        ids = Set(order)
        anchor = order.first
        cursor = order.last
    }

    /// An arrow key: the row `step` places from the cursor alone, or with `extending` (shift)
    /// the range from the anchor to it. Without a cursor the first or last row.
    mutating func move(_ step: Int, in order: [String], extending: Bool) {
        guard !order.isEmpty else { return }
        listenerChanges &+= 1
        let from = cursor.flatMap(order.firstIndex(of:))
        let to = from.map { min(max($0 + step, 0), order.count - 1) } ?? (step > 0 ? 0 : order.count - 1)
        let id = order[to]
        if extending, let anchor, let start = order.firstIndex(of: anchor) {
            ids = Set(order[min(start, to)...max(start, to)])
        } else {
            ids = [id]
            anchor = id
        }
        cursor = id
    }

    /// After an add stopped part way (#711): only `rows`, the ones whose songs didn't go in, stay
    /// selected, so adding the selection again finishes it. Only when the listener hasn't changed
    /// the selection since `listenerChanges` was `since` (the menu opened) and every one of them
    /// is still listed and selected; returns whether it narrowed. Not a listener's change, so it
    /// doesn't take keyboard focus.
    mutating func narrow(to rows: [String], since: Int) -> Bool {
        guard listenerChanges == since, !rows.isEmpty, rows.allSatisfy(ids.contains) else { return false }
        ids = Set(rows)
        anchor = rows.first
        cursor = rows.last
        return true
    }

    /// Drops rows that are no longer listed (new results).
    mutating func keep(only order: [String]) {
        ids.formIntersection(order)
        if let anchor, !order.contains(anchor) { self.anchor = nil }
        if let cursor, !order.contains(cursor) { self.cursor = nil }
    }

    func contains(_ id: String) -> Bool { ids.contains(id) }

    /// The rows a right-click on `track` acts on: the selection in list order when the row is
    /// part of a selection of several, else the row alone.
    func menuTargets(for track: TrackRowViewModel, in tracks: [TrackRowViewModel]) -> [TrackRowViewModel] {
        guard ids.count > 1, ids.contains(track.id) else { return [track] }
        return tracks.filter { ids.contains($0.id) }
    }
}

extension View {
    /// Makes a stacked track row selectable through `selection`; the double click that plays
    /// stays the row's own.
    func trackStackSelectable(
        _ id: String,
        in order: [String],
        selection: Binding<TrackStackSelection>
    ) -> some View {
        // The id lets the arrow keys scroll a row they reach into view.
        self.id(id).simultaneousGesture(
            TapGesture().onEnded {
                selection.wrappedValue.click(id, in: order, modifiers: NSEvent.modifierFlags)
            }
        )
    }

    /// The keys of a selectable stack of track rows: ⌘A, the arrow keys and Return (plays the
    /// first selected row), like a table. A new selection gives the stack keyboard focus, as a
    /// click on a table row does.
    func trackStackKeyboard(
        order: [String],
        selection: Binding<TrackStackSelection>,
        play: @escaping (String) -> Void
    ) -> some View {
        modifier(TrackStackKeyboard(order: order, selection: selection, play: play))
    }
}

extension EnvironmentValues {
    /// Scrolls the stack a track row sits in (``View/trackStackKeyboard(order:selection:play:)``).
    @Entry fileprivate var trackStackScrollProxy: ScrollViewProxy? = nil
}

/// A track row's place in a stack outside a `List` (search results), which takes the keyboard for
/// it. Every row's place is always there, at the height all track rows have, so Tab goes through
/// all of them in order (#1337); the row itself is built only near the visible part of the scroll
/// view. In a lazy stack Tab passed over the rows that didn't exist yet, and SwiftUI took the
/// keyboard back from a row the stack had only just built.
struct TrackStackRow<Row: View>: View {
    let trackID: String
    /// Return on the row; returns whether it was activated.
    let activate: () -> Bool
    @ViewBuilder let row: () -> Row
    @State private var isNearView = false

    /// How far outside the visible part a row is built already, so that scrolling doesn't uncover
    /// an empty place.
    private static var margin: CGFloat { 2 * TrackListRow.listRowHeight }

    private var ringShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: SpotiglassDesign.cornerS, style: .continuous)
    }

    var body: some View {
        ZStack {
            Color.clear
            if isNearView { row() }
        }
        .frame(height: TrackListRow.listRowHeight)
        .onGeometryChange(for: Bool.self) { place in
            guard let visible = place.bounds(of: .scrollView(axis: .vertical)) else { return true }
            return visible.minY < place.size.height + Self.margin && visible.maxY > -Self.margin
        } action: {
            isNearView = $0
        }
        .background { TrackStackFocusScroll(trackID: trackID) }
        // macOS's ring (Wax look) follows the row's rounded highlight, not its square bounds.
        .contentShape(.focusEffect, ringShape)
        // With a look of your own the ring takes the look's accent instead of macOS blue,
        // in the shape of the row's own highlight (#1224), also inside search results'
        // stack (#1227).
        .focusable(withLookRing: ringShape)
        // Return activates the focused row. Space is deliberately left alone: it
        // is the global play/pause binding, and swallowing it here would change
        // what that key does depending on which row happens to hold focus.
        .onKeyPress(.return) { activate() ? .handled : .ignored }
        // The place with the keyboard and the row in it are one element for VoiceOver.
        .accessibilityElement(children: .combine)
        .accessibilityHidden(!isNearView)
    }
}

/// The places of a stack's track rows (``TrackStackRow``), for a stack with `sectionTitleSpacing`
/// between its rows. The first ones are there at once and the rest follow in the next frames: a
/// place is light, but 300 of them at once made Search open in over 70 ms instead of 15 (#1337).
struct TrackStackRows<Row: View>: View {
    let tracks: [TrackRowViewModel]
    /// Lets the places so far come on screen before the next ones are added. SwiftUI starts a task
    /// before it draws, so without a wait they would all be in the first frame again.
    // try?: it throws only when cancelled, which the task checks for itself.
    var nextFrame: @MainActor () async -> Void = { try? await Task.sleep(for: .milliseconds(16)) }
    @ViewBuilder let row: (TrackRowViewModel) -> Row
    @State private var placedCount = Self.step

    /// As many songs as a search first finds, and more than fit in a window.
    static var step: Int { 30 }

    var body: some View {
        ForEach(tracks.prefix(placedCount)) { row($0) }
        let left = tracks.count - placedCount
        if left > 0 {
            // As high as the places still to come, so nothing below them moves when they do.
            let spacing = SpotiglassDesign.Layout.sectionTitleSpacing
            Color.clear
                .frame(height: CGFloat(left) * (TrackListRow.listRowHeight + spacing) - spacing)
                .accessibilityHidden(true)
                .task(id: placedCount) {
                    await nextFrame()
                    if !Task.isCancelled { placedCount += Self.step }
                }
        }
    }
}

/// Scrolls a stacked track row wholly into view when Tab or Shift-Tab brings it the keyboard, as
/// the arrow keys do for the row they reach: SwiftUI moves the focus but leaves a row half out of
/// view where it is (#1320). Goes inside the focusable row, so it reads the focus from the
/// environment and only this view runs again when the focus moves.
struct TrackStackFocusScroll: View {
    let trackID: String
    @Environment(\.isFocused) private var isFocused
    @Environment(\.trackStackScrollProxy) private var proxy

    /// Where to scroll for the row with its focus ring around it.
    private var ringedRowID: String { "ringed \(trackID)" }

    var body: some View {
        Color.clear
            .id(ringedRowID)
            .padding(-LookFocusRing<Rectangle>.outset)
            .onChange(of: isFocused) {
                // A mouse press gives the row the keyboard for a moment too; scrolling then would
                // move the row away under a double-click.
                guard isFocused, !Self.isMouseClick(NSApp.currentEvent) else { return }
                // Without an anchor it scrolls only as far as needed, and not at all to a row in view.
                proxy?.scrollTo(ringedRowID)
            }
    }

    /// The press, or on a busy Mac already the release after it.
    static func isMouseClick(_ event: NSEvent?) -> Bool {
        switch event?.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp, .rightMouseUp, .otherMouseUp: true
        default: false
        }
    }
}

private struct TrackStackKeyboard: ViewModifier {
    let order: [String]
    @Binding var selection: TrackStackSelection
    let play: (String) -> Void
    @FocusState private var isFocused: Bool
    /// Whether focus effects are on where the stack sits, read outside its own
    /// `focusEffectDisabled`.
    @Environment(\.isFocusEffectEnabled) private var rowsShowFocusEffects

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content
                // The rows show their ring as they would outside the stack: macOS's with the Wax
                // look, the look's own otherwise (#1227). Only the stack's ring around all of them
                // stays off; `focusEffectDisabled` below would turn the rows' off too.
                .environment(\.isFocusEffectEnabled, rowsShowFocusEffects)
                .environment(\.trackStackScrollProxy, proxy)
                // Without an element of its own for the stack, VoiceOver isn't told which row in it has
                // the keyboard, only that the window has it.
                .accessibilityElement(children: .contain)
                // Edit as well as activate, so Edit > Select All (⌘A) reaches the stack.
                .focusable(interactions: [.activate, .edit])
                .focusEffectDisabled()
                .focused($isFocused)
                .onChange(of: selection.listenerChanges) {
                    if !selection.ids.isEmpty { isFocused = true }
                }
                .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                    selection.move(
                        press.key == .upArrow ? -1 : 1, in: order, extending: press.modifiers.contains(.shift))
                    if let cursor = selection.cursor { proxy.scrollTo(cursor) }
                    return .handled
                }
                // ⌘A: Edit > Select All sends selectAll: to the focused view; when the menu
                // doesn't take it, the key press itself arrives.
                .onCommand(#selector(NSText.selectAll(_:))) {
                    selection.selectAll(in: order)
                }
                .onKeyPress(.return) {
                    guard let first = order.first(where: selection.contains) else { return .ignored }
                    play(first)
                    return .handled
                }
                .onKeyPress(characters: ["a"]) { press in
                    guard press.modifiers == .command else { return .ignored }
                    selection.selectAll(in: order)
                    return .handled
                }
        }
    }
}
