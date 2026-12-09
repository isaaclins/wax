import AppKit
import Combine
import SwiftUI

/// The small lyrics window that pops out of the lyrics view and can stay above every other app
/// (#439). It is one SwiftUI `Window` scene, so opening it again brings the same window forward
/// instead of making a second one, and closing it only closes the window: playback is app-scoped.
@MainActor
enum LyricsPopOutWindow {
    static let sceneID = "lyrics-popout"
    /// Size and position are remembered under this name, the way AppKit remembers any window.
    static let frameAutosaveName = "Spotiglass Lyrics Pop-Out"
    /// The unit tests run inside the app and AppKit saves frames in the app's real preferences,
    /// so test windows never save or restore one: they can't move or resize the real pop-out.
    static let savesFrame = !AppMetadata.isRunningUnitTests
    /// Whether the window stays above other apps. On by default: that is what it is for.
    static let pinnedStorageKey = "lyrics.popOut.pinned"
    static let isPinnedByDefault = true
    /// Clear room around the glass for its shadow, which the app draws itself (#993): the window
    /// draws none of its own. More below than above, where the shadow falls.
    nonisolated static let shadowRoom = NSEdgeInsets(
        top: SpotiglassDesign.Layout.lyricsPopOutShadowRoomTop,
        left: SpotiglassDesign.Layout.lyricsPopOutShadowRoomSide,
        bottom: SpotiglassDesign.Layout.lyricsPopOutShadowRoomBottom,
        right: SpotiglassDesign.Layout.lyricsPopOutShadowRoomSide
    )
    /// The window's one size: room for the biggest glass and its shadow. The glass hangs from the
    /// top and grows and shrinks inside it, so a new size never resizes the window: a resized
    /// window gets a new backing, and the frame that waited for it missed a refresh (#993).
    /// Clicks on the clear room below a smaller glass reach the window behind it.
    static let roomSize = CGSize(
        width: LyricsPopOutSize.width + shadowRoom.left + shadowRoom.right,
        height: LyricsPopOutSize.lyrics.glassSize.height + shadowRoom.top + shadowRoom.bottom
    )
    static let defaultSize = roomSize

    /// The live pop-out window, so key handling can tell it apart from the main windows.
    private static weak var window: NSWindow?

    static func isPopOut(_ candidate: NSWindow?) -> Bool {
        guard let candidate, let window else { return false }
        return candidate === window
    }

    /// Called once the content is in its window: names it for frame saving and restores the
    /// saved frame before it first shows.
    static func adopt(_ newWindow: NSWindow) {
        guard window !== newWindow else { return }
        let previous = window
        window = newWindow
        GlassUnderMenuBar.install
        newWindow.isMovableByWindowBackground = true
        styleAsWidget(newWindow)
        guard savesFrame else { return }
        // AppKit lets one window at a time save under a name: a window that replaces an earlier
        // one still alive takes the name over, or it would silently stop saving its frame.
        previous?.setFrameAutosaveName("")
        newWindow.setFrameUsingName(frameAutosaveName)
        newWindow.setFrameAutosaveName(frameAutosaveName)
    }

    /// A piece of glass on the desktop (#977): no window buttons, no title bar, no system background
    /// behind the rounded glass, and no free resizing: it has three sizes, picked with a two-finger
    /// swipe or its menu. ⌘W still closes it.
    static func styleAsWidget(_ window: NSWindow) {
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isOpaque = false
        window.backgroundColor = .clear
        // Its own shadow would outline the whole window around a smaller glass, rim and all; the
        // glass draws its own.
        window.hasShadow = false
        window.styleMask.remove(.resizable)
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = true
        }
    }

    /// The tests host the content in windows of their own size; only the real pop-out is placed
    /// by its chosen size. A test that checks that placing turns it on.
    static var followsChosenSize = !AppMetadata.isRunningUnitTests

    /// Where the glass of `size` is in a window whose content has `bounds` (origin bottom left).
    nonisolated static func glassRect(for size: LyricsPopOutSize, in bounds: NSRect) -> NSRect {
        let glass = size.glassSize
        return NSRect(
            x: bounds.minX + shadowRoom.left,
            y: bounds.maxY - shadowRoom.top - glass.height,
            width: glass.width,
            height: glass.height
        )
    }

    /// Where the window goes for `size`: the glass's top edge stays where it is, so it grows and
    /// shrinks downward like a drawer, and the window moves (never resizes) only as far as it must
    /// to keep the whole glass on the screen. A `current` frame of another size is a glass from
    /// before the window had room around it (a saved frame): its glass stays where it was.
    static func frame(for size: LyricsPopOutSize, from current: NSRect, within visible: NSRect?) -> NSRect {
        let room =
            current.size == roomSize
            ? current
            : NSRect(
                x: current.minX - shadowRoom.left,
                y: current.maxY + shadowRoom.top - roomSize.height,
                width: roomSize.width,
                height: roomSize.height
            )
        var frame = room
        if let visible {
            let glass = glassRect(for: size, in: room)
            if glass.minY < visible.minY { frame.origin.y += visible.minY - glass.minY }
            if glass.maxY > visible.maxY { frame.origin.y -= glass.maxY - visible.maxY }
            if glass.maxX > visible.maxX { frame.origin.x -= glass.maxX - visible.maxX }
            if glass.minX < visible.minX { frame.origin.x += visible.minX - glass.minX }
        }
        return frame
    }

    /// Where AppKit lets the pop-out go when it would keep `rect` on `screen` with `constrain`, its
    /// own rule for windows (#1045). That rule keeps a window's top edge under the menu bar, also
    /// when the app moves it, which left the clear room above the glass between the glass and the
    /// menu bar. The rule is applied to the glass's top instead: the room above it may go under
    /// the menu bar, which draws over it, and the glass parks flush under the menu bar as it did
    /// when the window was the glass.
    nonisolated static func constrained(
        _ rect: NSRect, on screen: NSScreen?, by constrain: (NSRect, NSScreen?) -> NSRect
    ) -> NSRect {
        constrain(rect.offsetBy(dx: 0, dy: -shadowRoom.top), screen).offsetBy(dx: 0, dy: shadowRoom.top)
    }

    /// Routes AppKit's frame rule for the pop-out through ``constrained(_:on:by:)``. The window is
    /// SwiftUI's, so the rule is replaced for every window once, and every other window still gets
    /// AppKit's own.
    private enum GlassUnderMenuBar {
        typealias Constrain = @convention(c) (NSWindow, Selector, NSRect, NSScreen?) -> NSRect

        static let install: Void = {
            let selector = #selector(NSWindow.constrainFrameRect(_:to:))
            guard let method = class_getInstanceMethod(NSWindow.self, selector) else { return }
            let appKit = unsafeBitCast(method_getImplementation(method), to: Constrain.self)
            let replacement: @convention(block) (NSWindow, NSRect, NSScreen?) -> NSRect = { window, rect, screen in
                // Every window comes through here: one off the main thread is never the pop-out.
                let isPopOut = Thread.isMainThread && MainActor.assumeIsolated { LyricsPopOutWindow.isPopOut(window) }
                guard isPopOut else { return appKit(window, selector, rect, screen) }
                return LyricsPopOutWindow.constrained(rect, on: screen) { appKit(window, selector, $0, $1) }
            }
            method_setImplementation(method, imp_implementationWithBlock(replacement))
        }()
    }

    /// Puts `window` where the glass of `size` fits. Only a window from before #993 changes size
    /// here; after that the window only moves, which costs no new backing.
    static func place(_ window: NSWindow, for size: LyricsPopOutSize) {
        let frame = frame(for: size, from: window.frame, within: window.screen?.visibleFrame)
        guard frame != window.frame else { return }
        window.setFrame(frame, display: true)
    }

    /// Where the window and the pointer were when the drag began, and where in the window it
    /// began. A drag that starts at the same point in the window as the last one (which may have
    /// been cancelled, never ending) keeps that start: the pointer is then as far from the window's
    /// origin as it was, so the window still follows it.
    private static var dragStart: (origin: NSPoint, pointer: NSPoint, at: CGPoint)?

    /// Dragging the glass moves the window with the pointer. SwiftUI's window drag held the
    /// window's top 17 pt under the menu bar, and with the clear room above the glass that kept
    /// the glass 41 pt short of it (#993). Moved by the app, the glass goes up to the menu bar
    /// (``constrained(_:on:by:)``, #1045).
    static var drag: some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                guard let window else { return }
                follow(
                    window, pointer: NSEvent.mouseLocation, translation: value.translation, from: value.startLocation)
            }
            .onEnded { value in
                if let window {
                    follow(
                        window, pointer: NSEvent.mouseLocation, translation: value.translation,
                        from: value.startLocation)
                }
                endDrag()
            }
    }

    /// Moves `window` with a drag that began at `start` (in the window) and has gone `translation`
    /// (y-down) with the pointer now at `pointer` (on the screen, y-up).
    static func follow(_ window: NSWindow, pointer: NSPoint, translation: CGSize, from start: CGPoint) {
        if dragStart?.at != start {
            // The first change comes after the pointer moved a little, before the window did: the
            // drag began that far back.
            dragStart = (
                window.frame.origin,
                NSPoint(x: pointer.x - translation.width, y: pointer.y + translation.height),
                start
            )
        }
        guard let began = dragStart else { return }
        window.setFrameOrigin(
            NSPoint(x: began.origin.x + pointer.x - began.pointer.x, y: began.origin.y + pointer.y - began.pointer.y))
    }

    static func endDrag() {
        dragStart = nil
    }

    /// Menu commands that act right where you are when the pop-out has focus: they control the
    /// music it shows. Every other menu command belongs to a main window, so that window comes
    /// forward first instead of changing out of sight behind the pop-out.
    static let commandIDsRunInPlace: Set<String> = [
        CommandPaletteCommandID.togglePlayback,
        CommandPaletteCommandID.nextTrack,
        CommandPaletteCommandID.previousTrack,
        CommandPaletteCommandID.cycleRepeat,
        CommandPaletteCommandID.seekForward,
        CommandPaletteCommandID.seekBackward,
        CommandPaletteCommandID.volumeUp,
        CommandPaletteCommandID.volumeDown,
        CommandPaletteCommandID.popOutLyrics,
    ]

    /// Popping out from a main window moves the lyrics: that window's lyrics view closes. Asked
    /// for again while the pop-out itself is in front, it only brings the pop-out forward and
    /// leaves the lyrics view in the window behind it alone.
    static func popOutClosesLyricsView(keyWindow: NSWindow?) -> Bool {
        !isPopOut(keyWindow)
    }

    /// Whether a menu command chosen while the pop-out has focus first needs a main window in front.
    static func bringsMainWindowForward(for commandID: String, keyWindow: NSWindow?) -> Bool {
        isPopOut(keyWindow) && !commandIDsRunInPlace.contains(commandID)
    }

    /// The keys the pop-out answers itself (Play/Pause, Next, Previous, as bound in Settings ›
    /// Keyboard). It needs no main window for them: they work with every main window closed.
    static let keyCommandIDs: Set<String> = [
        CommandPaletteCommandID.togglePlayback,
        CommandPaletteCommandID.nextTrack,
        CommandPaletteCommandID.previousTrack,
    ]

    /// Pinned, the window floats above other apps' windows. It can also sit over Spotiglass's own
    /// full-screen window. It does not follow you onto another app's full-screen Space: tried with
    /// `.canJoinAllSpaces` too, a regular app window stays on its own desktop. Unpinned, it is an
    /// ordinary window again.
    static let pinnedCollectionBehavior: NSWindow.CollectionBehavior = [.fullScreenAuxiliary]

    static func apply(isPinned: Bool, to window: NSWindow) {
        window.level = isPinned ? .floating : .normal
        if isPinned {
            window.collectionBehavior.insert(pinnedCollectionBehavior)
        } else {
            window.collectionBehavior.remove(pinnedCollectionBehavior)
        }
    }
}

/// The pop-out's three sizes (#977), switched with a two-finger swipe (down grows it, up shrinks
/// it) or from its menu.
enum LyricsPopOutSize: String, CaseIterable, Equatable {
    /// Cover, title and artist (or the line being sung), Play/Pause and Next.
    case slim
    /// Adds the progress bar and the whole row of controls.
    case medium
    /// The medium size with the lyrics between the title and the controls.
    case lyrics

    static let width = SpotiglassDesign.Layout.lyricsPopOutWidth

    var glassSize: CGSize {
        switch self {
        case .slim: CGSize(width: Self.width, height: SpotiglassDesign.Layout.lyricsPopOutSlimHeight)
        case .medium: CGSize(width: Self.width, height: SpotiglassDesign.Layout.lyricsPopOutMediumHeight)
        case .lyrics: CGSize(width: Self.width, height: SpotiglassDesign.Layout.lyricsPopOutLyricsHeight)
        }
    }

    /// One size bigger or smaller; the ends stay where they are.
    func stepped(grow: Bool) -> LyricsPopOutSize {
        let all = Self.allCases
        guard let index = all.firstIndex(of: self) else { return self }
        let next = grow ? all.index(after: index) : all.index(before: index)
        return all.indices.contains(next) ? all[next] : self
    }

    var titleKey: String {
        switch self {
        case .slim: "lyrics.popOut.size.slim"
        case .medium: "lyrics.popOut.size.medium"
        case .lyrics: "lyrics.popOut.size.lyrics"
        }
    }

    /// How long the glass takes to grow or shrink; the content fades in step with it.
    static let resizeDuration: TimeInterval = 0.34
    /// Fast at first, settling softly.
    static let resizeAnimation = Animation.timingCurve(0.32, 0.72, 0, 1, duration: resizeDuration)
    static let storageKey = "lyrics.popOut.size"
}

/// The size you picked for the pop-out, remembered between launches (in memory only under the
/// unit tests, which share the app's defaults).
@MainActor
final class LyricsPopOutSizeStore: ObservableObject {
    static let shared = LyricsPopOutSizeStore(defaults: AppMetadata.isRunningUnitTests ? nil : .standard)

    private let defaults: UserDefaults?
    private var stored: LyricsPopOutSize
    /// Sends a new size before anyone else hears of it, SwiftUI included, so the window can make
    /// room first (#983).
    let willChange = PassthroughSubject<LyricsPopOutSize, Never>()
    /// Sent once the new size is stored, not before as `@Published` does. SwiftUI can redraw right
    /// inside that notice (a window just opened did, and so did a layout forced while the window
    /// made room): it then drew the old size, counted itself up to date and never drew the new one.
    let objectWillChange = ObservableObjectPublisher()

    var size: LyricsPopOutSize {
        get { stored }
        set {
            guard newValue != stored else { return }
            willChange.send(newValue)
            stored = newValue
            objectWillChange.send()
            defaults?.set(newValue.rawValue, forKey: LyricsPopOutSize.storageKey)
        }
    }

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        stored =
            defaults?.string(forKey: LyricsPopOutSize.storageKey).flatMap(LyricsPopOutSize.init(rawValue:)) ?? .lyrics
    }
}

/// Turns a two-finger swipe on the trackpad into one size step: down grows the glass, up shrinks
/// it, one step per swipe however far it goes. A mouse wheel and the swipe's coasting after the
/// fingers lift don't count.
struct LyricsPopOutSwipe {
    /// Finger travel, in points, before a swipe counts.
    static let threshold: CGFloat = 18

    private var travel: CGFloat = 0
    private(set) var isTracking = false
    private var hasStepped = false

    /// `fingersDown`: how far the fingers moved down in this event (negative: up).
    /// Returns true to grow, false to shrink, nil while nothing is decided.
    mutating func handle(phase: NSEvent.Phase, fingersDown: CGFloat, sideways: CGFloat) -> Bool? {
        if phase.contains(.began) || phase.contains(.mayBegin) {
            travel = 0
            hasStepped = false
            isTracking = true
        }
        guard isTracking else { return nil }
        if phase.contains(.ended) || phase.contains(.cancelled) {
            isTracking = false
            return nil
        }
        guard !hasStepped, abs(fingersDown) >= abs(sideways) else { return nil }
        travel += fingersDown
        guard abs(travel) >= Self.threshold else { return nil }
        hasStepped = true
        return travel > 0
    }

    /// Where the fingers went in `event`, whichever way the trackpad scrolls (natural or not).
    static func fingersDown(_ event: NSEvent) -> CGFloat {
        event.isDirectionInvertedFromDevice ? event.scrollingDeltaY : -event.scrollingDeltaY
    }

    static func fingersSideways(_ event: NSEvent) -> CGFloat {
        abs(event.scrollingDeltaX)
    }
}

/// Hands the hosting `NSWindow` to ``LyricsPopOutWindow``, keeps its level in step with the pin
/// and its place in step with the chosen size, and turns two-finger swipes on it into size steps.
struct LyricsPopOutWindowConfigurator: NSViewRepresentable {
    let isPinned: Bool
    let size: LyricsPopOutSize
    /// A swipe asked for one size bigger (true) or smaller (false).
    let onSwipe: (Bool) -> Void

    func makeNSView(context: Context) -> ProbeView {
        ProbeView(isPinned: isPinned, size: size, onSwipe: onSwipe)
    }

    func updateNSView(_ nsView: ProbeView, context: Context) {
        nsView.onSwipe = onSwipe
        nsView.isPinned = isPinned
        nsView.size = size
    }

    static func dismantleNSView(_ nsView: ProbeView, coordinator: ()) {
        nsView.stopSwipes()
    }

    final class ProbeView: NSView {
        var isPinned: Bool {
            didSet { if isPinned != oldValue { applyPin() } }
        }
        var size: LyricsPopOutSize {
            didSet { if size != oldValue { applySize() } }
        }
        var onSwipe: (Bool) -> Void
        private var swipe = LyricsPopOutSwipe()
        private var monitor: Any?
        private var sizeChanges: AnyCancellable?

        init(isPinned: Bool, size: LyricsPopOutSize, onSwipe: @escaping (Bool) -> Void) {
            self.isPinned = isPinned
            self.size = size
            self.onSwipe = onSwipe
            super.init(frame: .zero)
            // Told before the view hears of it: a bigger glass that would run off the bottom of
            // the screen gets the window moved up first, so it grows from where it will stay.
            sizeChanges = LyricsPopOutSizeStore.shared.willChange
                .sink { [weak self] next in
                    MainActor.assumeIsolated { self?.place(for: next) }
                }
        }

        private func place(for next: LyricsPopOutSize) {
            guard let window, LyricsPopOutWindow.followsChosenSize else { return }
            LyricsPopOutWindow.place(window, for: next)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else {
                stopSwipes()
                return
            }
            LyricsPopOutWindow.adopt(window)
            applyPin()
            applySize()
            startSwipes()
        }

        private func applyPin() {
            guard let window else { return }
            LyricsPopOutWindow.apply(isPinned: isPinned, to: window)
        }

        private func applySize() {
            place(for: size)
        }

        private func startSwipes() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self else { return event }
                return MainActor.assumeIsolated { self.handleScroll(event) } ? nil : event
            }
        }

        func stopSwipes() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        /// True when the scroll was a size swipe and nothing else should get it.
        func handleScroll(_ event: NSEvent) -> Bool {
            guard event.window === window, event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else {
                return false
            }
            return handleSwipe(
                phase: event.phase,
                fingersDown: LyricsPopOutSwipe.fingersDown(event),
                sideways: LyricsPopOutSwipe.fingersSideways(event),
                at: event.locationInWindow
            )
        }

        /// One trackpad scroll event of a swipe at `point` (window coordinates); the latency probe
        /// hands its swipe in here.
        func handleSwipe(phase: NSEvent.Phase, fingersDown: CGFloat, sideways: CGFloat, at point: NSPoint) -> Bool {
            guard let window else { return false }
            let begins = phase.contains(.began) || phase.contains(.mayBegin)
            // With the lyrics showing, a swipe that starts on them scrolls them instead.
            if begins, !swipe.isTracking,
                !LyricsPopOutSwipeArea.resizes(size: size, at: point, in: window.contentView?.bounds ?? .zero)
            {
                return false
            }
            guard swipe.isTracking || begins else { return false }
            if let grow = swipe.handle(phase: phase, fingersDown: fingersDown, sideways: sideways) {
                onSwipe(grow)
            }
            return true
        }
    }
}

/// Where on the pop-out a two-finger swipe changes its size: anywhere on the glass, except on the
/// lyrics, where it scrolls them.
enum LyricsPopOutSwipeArea {
    /// `point` in window coordinates (origin bottom left) of a window with `bounds`. The glass
    /// hangs from the top of the window's room (``LyricsPopOutWindow/glassRect(for:in:)``).
    static func resizes(size: LyricsPopOutSize, at point: NSPoint, in bounds: NSRect) -> Bool {
        let glass = LyricsPopOutWindow.glassRect(for: size, in: bounds)
        guard glass.contains(point) else { return false }
        guard size == .lyrics else { return true }
        let fromTop = glass.maxY - point.y
        let fromBottom = point.y - glass.minY
        return fromTop <= SpotiglassDesign.Layout.lyricsPopOutHeaderHeight
            || fromBottom <= SpotiglassDesign.Layout.lyricsPopOutControlsHeight
    }
}

/// What the pop-out's Previous, Play/Pause and Next do and when they can, for its buttons, its keys
/// and the Dock menu (#1057) alike: the same rules as the player bar's.
@MainActor
enum LyricsPopOutTransport {
    static func canRun(_ commandID: String, on player: PlaybackSessionViewModel) -> Bool {
        switch commandID {
        case CommandPaletteCommandID.togglePlayback:
            player.isPlaybackToggleReady
        case CommandPaletteCommandID.previousTrack:
            player.connectionState.hasTrackToSkipFrom && !player.isSkipCommandPending
        case CommandPaletteCommandID.nextTrack:
            player.connectionState.hasTrackToSkipFrom
                && !player.isSkipCommandPending
                && !player.isNextCommandLockedOut
        default:
            false
        }
    }

    static func run(_ commandID: String, on player: PlaybackSessionViewModel) {
        guard canRun(commandID, on: player) else { return }
        switch commandID {
        case CommandPaletteCommandID.togglePlayback:
            player.requestTogglePlayPause()
        case CommandPaletteCommandID.previousTrack:
            Task { await player.previous() }
        case CommandPaletteCommandID.nextTrack:
            Task { await player.next() }
        default:
            break
        }
    }

    /// The pop-out command a key press in the pop-out stands for, if any.
    static func commandID(for event: NSEvent, keymapStore: CommandPaletteKeymapStore) -> String? {
        guard event.type == .keyDown, !event.isARepeat, LyricsPopOutWindow.isPopOut(event.window) else { return nil }
        return keymapStore.commandBindings(for: event, context: .signedIn)
            .map(\.command)
            .first(where: LyricsPopOutWindow.keyCommandIDs.contains)
    }
}

/// Answers the pop-out's own transport keys. Main windows' key handling leaves the pop-out alone,
/// so these keys keep working when every main window is closed.
struct LyricsPopOutKeyMonitor: NSViewRepresentable {
    let keymapStore: CommandPaletteKeymapStore
    let player: PlaybackSessionViewModel

    func makeCoordinator() -> Coordinator {
        Coordinator(keymapStore: keymapStore, player: player)
    }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.start()
        return NSView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.keymapStore = keymapStore
        context.coordinator.player = player
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor
    final class Coordinator {
        var keymapStore: CommandPaletteKeymapStore
        var player: PlaybackSessionViewModel
        private var monitor: Any?

        init(keymapStore: CommandPaletteKeymapStore, player: PlaybackSessionViewModel) {
            self.keymapStore = keymapStore
            self.player = player
        }

        func start() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return MainActor.assumeIsolated { self.handle(event) } ? nil : event
            }
        }

        func stop() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
            monitor = nil
        }

        /// True when the key was the pop-out's and it acted on it.
        func handle(_ event: NSEvent) -> Bool {
            guard let commandID = LyricsPopOutTransport.commandID(for: event, keymapStore: keymapStore),
                LyricsPopOutTransport.canRun(commandID, on: player)
            else { return false }
            LyricsPopOutTransport.run(commandID, on: player)
            return true
        }
    }
}

extension StoredFlag {
    /// Whether the pop-out lyrics window stays above other apps.
    static let lyricsPopOutPinned = StoredFlag.app(
        key: LyricsPopOutWindow.pinnedStorageKey,
        defaultValue: LyricsPopOutWindow.isPinnedByDefault
    )
}
