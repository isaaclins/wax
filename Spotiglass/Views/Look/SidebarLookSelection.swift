import AppKit
import SwiftUI

// MARK: - The sidebars' selected row in a look of your own (#1216)

/// What the selected row of a sidebar looks like in a look of your own. macOS paints a sidebar's
/// selection in the system accent itself, and `.tint` doesn't reach it, so with a look the list's
/// own highlight is switched off and this one is drawn in its place (``SidebarLookSelection``).
enum SidebarLookSelectionPaint {
    /// Where the selection stands, as macOS tells its highlights apart.
    enum State: Equatable {
        /// The list has the keyboard in the key window: the full accent, the label picked by it.
        case focused
        /// The key window's keyboard is elsewhere (the song list, the search field): a soft wash
        /// of the accent behind the row's usual label, where macOS shows its soft gray.
        case unfocused
        /// The window is in the background: gray, as every other accent there.
        case inactive
    }

    static func state(windowIsKey: Bool, listHasKeyboard: Bool) -> State {
        guard windowIsKey else { return .inactive }
        return listHasKeyboard ? .focused : .unfocused
    }

    /// How much of the accent the soft wash of an unfocused selection takes: as strong as the
    /// gray macOS paints there, so the row stands out as much as with the Wax look.
    static let unfocusedAccentOpacity: CGFloat = 0.28

    /// The highlight's fill for `state`, resolved for each light or dark as AppKit draws it.
    static func fill(_ look: AppLook, state: State) -> NSColor {
        switch state {
        case .focused:
            LookAccentCache.shared.accents(look).accent
        case .unfocused:
            LookAccentCache.shared.accents(look).accent
                .withAlphaComponent(unfocusedAccentOpacity)
        case .inactive:
            .unemphasizedSelectedContentBackgroundColor
        }
    }

    /// `color` pinned down as it looks in `appearance`, the window's: the highlight's fill is
    /// worked out once per change, not on every draw.
    static func resolved(_ color: NSColor, in appearance: NSAppearance) -> NSColor {
        var pinned = color
        appearance.performAsCurrentDrawingAppearance {
            pinned = color.usingColorSpace(.sRGB) ?? color
        }
        return pinned
    }
}

// MARK: - The row's label on the highlight

extension EnvironmentValues {
    /// The label color of a sidebar row that sits on the look's full accent; nil anywhere else.
    /// Icons drawn in the accent themselves (the now-playing waveform) take it instead, so they
    /// don't vanish into the highlight (#1216).
    @Entry var sidebarLabelOnAccent: Color? = nil
}

/// Which row of a sidebar sits on the look's full accent: the selected one while the list has the
/// keyboard in the key window, nil otherwise or with the Wax look. ``SidebarLookSelection`` sets it,
/// as it is the one that knows (#1216).
@MainActor
final class SidebarLookHighlight: ObservableObject {
    @Published var row: AnyHashable?
    /// The sidebar that last said which row it is, so one going away clears `row` only while no
    /// sidebar in its place has said so since, even the same row (#1249).
    weak var setBy: AnyObject?

    init() {}

    /// For rows outside a sidebar that has one: never highlighted.
    static let none = SidebarLookHighlight()
}

extension EnvironmentValues {
    /// The sidebar's ``SidebarLookHighlight``, for its rows.
    @Entry var sidebarLookHighlight: SidebarLookHighlight? = nil
}

/// A sidebar row's text and icons on the look's highlight (#1216). The list draws a selected row
/// that has the keyboard with white `.primary` and `.secondary` text, and tells the row's content
/// nothing about it: fine on the system blue, unreadable on the light accent a look has in dark
/// mode. There the row takes the label picked by the accent's luminance, as the app's other accent
/// fills do (``SpotiglassDesign/onAccent(appearsActive:look:)``); a color set on the row wins over
/// the list's white. With the Wax look, or on a row that isn't highlighted, it changes nothing.
struct SidebarRowLabelOnLook: ViewModifier {
    let tag: AnyHashable
    @Environment(\.sidebarLookHighlight) private var highlight

    func body(content: Content) -> some View {
        content.modifier(Label(tag: tag, highlight: highlight ?? .none))
    }

    private struct Label: ViewModifier {
        let tag: AnyHashable
        @ObservedObject var highlight: SidebarLookHighlight
        @Environment(\.waxCustomLook) private var look

        func body(content: Content) -> some View {
            let label = look.flatMap { look in
                highlight.row == tag ? SpotiglassDesign.onAccent(appearsActive: true, look: look) : nil
            }
            // One shape whatever the state, so a row keeps its own state (a rename, a hover) when
            // it is highlighted.
            content
                .foregroundStyle(label.map(AnyShapeStyle.init) ?? AnyShapeStyle(.foreground))
                .environment(\.sidebarLabelOnAccent, label)
        }
    }
}

extension View {
    /// See ``SidebarRowLabelOnLook``. `tag` is the row's tag in the list.
    func sidebarRowLabelOnLook<Tag: Hashable>(tag: Tag) -> some View {
        modifier(SidebarRowLabelOnLook(tag: AnyHashable(tag)))
    }
}

/// Draws a sidebar list's selected row in the look's accent while a look of your own is worn
/// (#1216). Put it behind the `List` (like ``TrackListTableFocus/Probe``): it finds the list's
/// table, switches its rows' own highlight off and puts a highlight into the selected row
/// instead, below the row's content. The table keeps its selection, so the keyboard, VoiceOver and
/// clicks work as before. With the Wax look it does nothing at all and the list stays as macOS
/// draws it.
struct SidebarLookSelection: NSViewRepresentable {
    let look: AppLook?
    /// The list's selection. A selection set from code (a page opened from the palette, Home or
    /// Search) posts no table notification and its key-value observing is silent too, so the
    /// highlight follows the selection the list is given.
    let selection: AnyHashable?
    /// Told which row sits on the full accent, for the rows' labels.
    let highlight: SidebarLookHighlight

    func makeNSView(context: Context) -> SidebarLookSelectionAnchor {
        let anchor = SidebarLookSelectionAnchor()
        anchor.look = look
        anchor.selection = selection
        anchor.rowHighlight = highlight
        return anchor
    }

    func updateNSView(_ nsView: SidebarLookSelectionAnchor, context: Context) {
        nsView.rowHighlight = highlight
        nsView.look = look
        nsView.selection = selection
    }

    static func dismantleNSView(_ nsView: SidebarLookSelectionAnchor, coordinator: ()) {
        nsView.dismantle()
    }
}

/// The AppKit side of ``SidebarLookSelection``.
final class SidebarLookSelectionAnchor: NSView {
    /// The list's selection as SwiftUI has it: a new one moves the highlight once the list has
    /// selected its row.
    var selection: AnyHashable? {
        didSet {
            guard selection != oldValue else { return }
            scheduleRefresh()
        }
    }

    var look: AppLook? {
        didSet {
            guard look != oldValue else { return }
            // At once, so no frame shows the old highlight, and again once the list has updated
            // with it (the list may set its own highlight style again in the same update). This
            // runs inside SwiftUI's update, where the rows' highlight may not change: the
            // scheduled refresh tells them.
            withoutTellingRows { refresh() }
            scheduleRefresh()
        }
    }

    /// Where the rows read which of them sits on the full accent.
    var rowHighlight: SidebarLookHighlight?
    private weak var table: NSTableView?
    private let highlight = SidebarLookHighlightView()
    private var observers: [NSObjectProtocol] = []
    private var firstResponderWatch: NSKeyValueObservation?
    private var refreshScheduled = false
    /// Set while SwiftUI is updating the view: the rows' highlight is published only outside it.
    private var holdsRowHighlight = false

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Light or dark changed: the fill and the label are worked out again.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        scheduleRefresh()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            detach()
        } else {
            scheduleRefresh()
        }
    }

    /// A refresh once the current update is done, when the list has laid out its rows.
    func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshScheduled = false
                self.refresh()
            }
        }
    }

    /// A refresh once the current event or update is done but, unlike ``scheduleRefresh()``, in the
    /// same turn of the main loop, before its frame is drawn.
    private func refreshBeforeTheFrame() {
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated { self?.refresh() }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    /// Puts the highlight where the selection is now, in the color its state takes, or puts the
    /// list back as macOS draws it with the Wax look.
    func refresh() {
        guard let window else { return }
        if table?.window !== window { attach(to: TrackListTableFocus.table(around: self)) }
        guard let table else { return }
        guard let look else {
            restore()
            return
        }

        let row = table.selectedRow
        // A selected row on screen gets its view now if the table hasn't made it yet. One scrolled
        // away has none; scrolling it back in refreshes.
        let onScreen = row >= 0 && table.rows(in: table.visibleRect).contains(row)
        let selectedRowView = row >= 0 ? table.rowView(atRow: row, makeIfNecessary: onScreen) : nil
        // Each time: scrolling brings in rows with the table's own highlight.
        Self.setHighlightStyle(.none, ofRowsIn: table)
        guard let rowView = selectedRowView else {
            highlight.removeFromSuperview()
            setHighlightedRow(nil)
            return
        }
        let state = SidebarLookSelectionPaint.state(
            windowIsKey: window.isKeyWindow, listHasKeyboard: Self.hasKeyboard(table, in: window))
        setHighlightedRow(state == .focused ? selection : nil)
        if highlight.superview !== rowView {
            highlight.removeFromSuperview()
            highlight.frame = rowView.bounds
            highlight.autoresizingMask = [.width, .height]
            // Below the row's content, so the labels are drawn on top of it.
            rowView.addSubview(highlight, positioned: .below, relativeTo: nil)
        }
        highlight.onRemoved = { [weak self] in self?.scheduleRefresh() }
        highlight.fill = SidebarLookSelectionPaint.resolved(
            SidebarLookSelectionPaint.fill(look, state: state), in: window.effectiveAppearance)
    }

    /// Switches the highlight macOS draws in the table's rows off or on, row by row, those not
    /// selected too, so the next one to be selected never shows it. Not on the table: given a new
    /// style it reloads, selects the same rows again and posts that as a change, and the list
    /// answers by writing the selection it already has, which publishes inside SwiftUI's update
    /// (#1332).
    private static func setHighlightStyle(
        _ style: NSTableView.SelectionHighlightStyle, ofRowsIn table: NSTableView
    ) {
        table.enumerateAvailableRowViews { rowView, _ in
            if rowView.selectionHighlightStyle != style { rowView.selectionHighlightStyle = style }
        }
    }

    /// Runs `body` without telling the rows which one is on the full accent.
    func withoutTellingRows(_ body: () -> Void) {
        holdsRowHighlight = true
        defer { holdsRowHighlight = false }
        body()
    }

    private func setHighlightedRow(_ row: AnyHashable?) {
        guard !holdsRowHighlight, let rowHighlight else { return }
        rowHighlight.setBy = self
        guard rowHighlight.row != row else { return }
        rowHighlight.row = row
    }

    /// Whether the keyboard is in the list: the table or a view inside it (a row's text field
    /// while a playlist is renamed counts as the list's).
    static func hasKeyboard(_ table: NSTableView, in window: NSWindow) -> Bool {
        guard let responder = window.firstResponder as? NSView else { return false }
        return responder === table || responder.isDescendant(of: table)
    }

    private func attach(to newTable: NSTableView?) {
        restore()
        stopObserving()
        table = newTable
        guard let newTable, let window else { return }
        let center = NotificationCenter.default
        let refreshNow: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        // A sidebar list's table is an outline view, which posts these under names of its own.
        let isOutline = newTable is NSOutlineView
        let selectionIsChanging =
            isOutline ? NSOutlineView.selectionIsChangingNotification : NSTableView.selectionIsChangingNotification
        let selectionDidChange =
            isOutline ? NSOutlineView.selectionDidChangeNotification : NSTableView.selectionDidChangeNotification
        // A pressed row is selected at once, but that only counts as a change when the mouse comes
        // up. A row that joined the list since the last refresh (a new playlist) still has the
        // table's own highlight, and nothing announces it: it goes off before the press is drawn.
        observers.append(
            center.addObserver(
                forName: selectionIsChanging, object: newTable, queue: .main,
                using: { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, self.look != nil, let table = self.table else { return }
                        Self.setHighlightStyle(.none, ofRowsIn: table)
                    }
                }))
        // The highlight moves at once. The table can post this inside SwiftUI's update of the list
        // (a selection set from code, the selected playlist removed), where the rows' highlight may
        // not change, so the rows are told just after: for a click or a key, still before the
        // frame is drawn, so the label changes with the highlight.
        observers.append(
            center.addObserver(
                forName: selectionDidChange, object: newTable, queue: .main,
                using: { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.withoutTellingRows { self.refresh() }
                        self.refreshBeforeTheFrame()
                    }
                }))
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            observers.append(center.addObserver(forName: name, object: window, queue: .main, using: refreshNow))
        }
        // Scrolling can hand the selected row a new row view.
        if let clip = newTable.enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            observers.append(
                center.addObserver(
                    forName: NSView.boundsDidChangeNotification, object: clip, queue: .main,
                    using: { [weak self] _ in MainActor.assumeIsolated { self?.scheduleRefresh() } }))
        }
        // The keyboard moving into or out of the list switches the full accent and the soft one.
        firstResponderWatch = window.observe(\.firstResponder, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.scheduleRefresh() }
        }
    }

    private func stopObserving() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        firstResponderWatch = nil
    }

    /// The list back as macOS draws it.
    private func restore() {
        highlight.removeFromSuperview()
        setHighlightedRow(nil)
        if let table { Self.setHighlightStyle(table.selectionHighlightStyle, ofRowsIn: table) }
    }

    func detach() {
        restore()
        stopObserving()
        table = nil
    }

    /// The sidebar is going away (#1249). This runs inside SwiftUI's update, where the rows'
    /// highlight may not change, and so does the move out of the window that follows: the anchor
    /// lets go of the rows' highlight, so neither tells them, and clears it once, just after.
    func dismantle() {
        let rows = rowHighlight
        rowHighlight = nil
        detach()
        guard let rows, rows.row != nil else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                // Unless a sidebar shown in its place has said which row it is since.
                guard rows.row != nil, rows.setBy == nil || rows.setBy === self else { return }
                rows.row = nil
            }
        }
    }
}

/// The highlight itself: a rounded fill inset in the row, where macOS draws its own.
final class SidebarLookHighlightView: NSView {
    /// macOS 26's sidebar selection: inset from the row's sides, rounded.
    static let horizontalInset: CGFloat = 10
    static let cornerRadius: CGFloat = 6

    var fill: NSColor = .clear {
        didSet { if fill != oldValue { needsDisplay = true } }
    }
    var onRemoved: (() -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func isAccessibilityElement() -> Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // The list rebuilt or recycled the row it was in: put it back on the selected one.
        if window == nil { onRemoved?() }
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: Self.horizontalInset, dy: 0)
        guard rect.width > 0 else { return }
        fill.setFill()
        NSBezierPath(roundedRect: rect, xRadius: Self.cornerRadius, yRadius: Self.cornerRadius).fill()
    }
}
