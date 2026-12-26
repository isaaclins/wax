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
    /// The window's one size: room for the biggest and widest glass and its shadow. The glass hangs
    /// from the top left and grows and shrinks inside it, taller or shorter (#993) and wider or
    /// narrower (#1131), so neither resizes the window: a resized window gets a new backing, and
    /// the frame that waited for it missed a refresh. Clicks on the clear room beside and below a
    /// smaller glass reach the window behind it.
    nonisolated static let roomSize = CGSize(
        width: roomWidth(forGlassWidth: LyricsPopOutSize.maxWidth),
        height: LyricsPopOutSize.lyrics.glassSize.height + shadowRoom.top + shadowRoom.bottom
    )
    static let defaultSize = roomSize

    nonisolated static func roomWidth(forGlassWidth width: CGFloat) -> CGFloat {
        width + shadowRoom.left + shadowRoom.right
    }

    /// The live pop-out window, so key handling can tell it apart from the main windows.
    private static weak var window: NSWindow?

    static func isPopOut(_ candidate: NSWindow?) -> Bool {
        guard let candidate, let window else { return false }
        return candidate === window
    }

    /// Closed, the window only hides and keeps its content (#1418). SwiftUI takes the content out of a
    /// window that closes, and putting it back took about 18 ms on each opening, with the lyrics a frame
    /// or two behind. The tests close their windows for real; a test of this turns it on.
    static var hidesWhenClosed = !AppMetadata.isRunningUnitTests

    /// Hides `window`, the pop-out, in place of closing it. A new lyrics list is built right after, so
    /// the next opening doesn't wait for it.
    private static func hide(_ window: NSWindow) {
        window.orderOut(nil)
        guard LyricsPopOutOpening.shared.isOpen else { return }
        LyricsPopOutOpening.shared.isOpen = false
        MainRunLoop.afterThisFrame { [weak window] in
            // Nothing lays out a window that is off the screen.
            window?.contentView?.layoutSubtreeIfNeeded()
        }
    }

    /// Shows the pop-out again if it is closed and still there; `false` when there is none to show.
    static func reopen() -> Bool {
        guard let window, !LyricsPopOutOpening.shared.isOpen else { return false }
        // First, so the lyrics are on the current line in the window's first frame.
        LyricsPopOutOpening.shared.isOpen = true
        window.orderFront(nil)
        // The keyboard comes right after that frame: taking it from the main window draws that whole
        // window again as an inactive one, 30-50 ms that held up the pop-out's first frame.
        MainRunLoop.afterThisFrame { [weak window] in
            if LyricsPopOutOpening.shared.isOpen { window?.makeKey() }
        }
        return true
    }

    /// Follows the window onto the screen: the Window menu's own Lyrics item is SwiftUI's and shows the
    /// window without ``reopen()``.
    private static var shown: NSKeyValueObservation?

    private static func followShowing(of window: NSWindow) {
        shown = window.observe(\.isVisible) { window, _ in
            guard Thread.isMainThread else { return }
            MainActor.assumeIsolated {
                guard window.isVisible, isPopOut(window), !LyricsPopOutOpening.shared.isOpen else { return }
                LyricsPopOutOpening.shared.isOpen = true
            }
        }
    }

    static func close() {
        window?.close()
    }

    /// Every way to close the pop-out (⌘W, its menu, the app itself) ends in the window's `close()`.
    /// The window is SwiftUI's, so that is replaced once for its class; every other window closes as
    /// before.
    private enum HidesWhenClosed {
        typealias Close = @convention(c) (NSWindow, Selector) -> Void
        static var installedFor: Set<ObjectIdentifier> = []

        static func install(for window: NSWindow) {
            let selector = #selector(NSWindow.close)
            // Not `object_getClass`, which can be the stand-in key-value observing puts in.
            let windowClass: AnyClass = window.classForCoder
            guard let method = class_getInstanceMethod(windowClass, selector),
                installedFor.insert(ObjectIdentifier(windowClass)).inserted
            else { return }
            let original = unsafeBitCast(method_getImplementation(method), to: Close.self)
            let replacement: @convention(block) (NSWindow) -> Void = { window in
                let hides =
                    Thread.isMainThread
                    && MainActor.assumeIsolated {
                        guard LyricsPopOutWindow.hidesWhenClosed, LyricsPopOutWindow.isPopOut(window) else {
                            return false
                        }
                        LyricsPopOutWindow.hide(window)
                        return true
                    }
                if !hides { original(window, selector) }
            }
            // On the window's class alone: `NSWindow`'s own stays as it is.
            class_replaceMethod(
                windowClass, selector, imp_implementationWithBlock(replacement), method_getTypeEncoding(method))
        }
    }

    /// Called once the content is in its window: names it for frame saving and restores the
    /// saved frame before it first shows.
    static func adopt(_ newWindow: NSWindow) {
        guard window !== newWindow else { return }
        let previous = window
        window = newWindow
        if !LyricsPopOutOpening.shared.isOpen { LyricsPopOutOpening.shared.isOpen = true }
        HidesWhenClosed.install(for: newWindow)
        followShowing(of: newWindow)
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
    /// behind the rounded glass. AppKit's own resizing would grab the window's edges out in the
    /// clear room and stretch the window's height: the glass's own edges resize it instead
    /// (``LyricsPopOutResizeHandles``, #1131). ⌘W still closes it.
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
        keepOutOfWindowLists(window)
    }

    /// A player floating on the desktop, not a window to switch to (#1201). Window switchers that
    /// list windows (AltTab and the like) take only standard windows and dialogs, so the pop-out
    /// tells Accessibility it is a floating window, as a palette or an inspector does: they then
    /// leave it out, pinned or not, at every size. It also stays out of the Window menu and the
    /// Dock's window list. The app itself stays a regular app, so the Dock and ⌘Tab still reach
    /// Wax with only the pop-out open.
    static func keepOutOfWindowLists(_ window: NSWindow) {
        window.setAccessibilitySubrole(.floatingWindow)
        window.isExcludedFromWindowsMenu = true
    }

    /// The tests host the content in windows of their own size; only the real pop-out is placed
    /// by its chosen size. A test that checks that placing turns it on.
    static var followsChosenSize = !AppMetadata.isRunningUnitTests

    /// Where the glass of `size`, at the width you left it at, is in a window whose content has
    /// `bounds` (origin bottom left).
    static func glassRect(for size: LyricsPopOutSize, in bounds: NSRect) -> NSRect {
        glassRect(for: size, width: LyricsPopOutSizeStore.shared.width, in: bounds)
    }

    /// Where the glass of `size` and `width` is in a window whose content has `bounds` (origin
    /// bottom left): hanging from the top left, past the room for its shadow.
    nonisolated static func glassRect(for size: LyricsPopOutSize, width: CGFloat, in bounds: NSRect) -> NSRect {
        let height = size.glassSize.height
        return NSRect(
            x: bounds.minX + shadowRoom.left,
            y: bounds.maxY - shadowRoom.top - height,
            width: width,
            height: height
        )
    }

    /// Where the window goes for `size`: the glass's top edge stays where it is, so it grows and
    /// shrinks downward like a drawer, and the window moves (never resizes) only as far as it must
    /// to keep the whole glass on the screen. A `current` frame of another size is a glass from
    /// before the window had room around it (a saved frame): its glass stays where it was. One of
    /// the right height but another width is a room from before the glass could get wider
    /// (#1131): it gets the room for the widest glass, its glass staying where it was.
    static func frame(for size: LyricsPopOutSize, from current: NSRect, within visible: NSRect?) -> NSRect {
        let room =
            current.height == roomSize.height
            ? NSRect(origin: current.origin, size: roomSize)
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

    /// While the glass's top edge is dragged to a new size, which places the window itself so the
    /// bottom edge stays (#1131): growing downward from its top, as a new size otherwise does,
    /// would first move a glass low on the screen up, and then the drag would slide it back.
    static var isPlacedByEdgeDrag = false

    /// Puts `window` where the glass of `size` fits. Only a window from before #993 changes size
    /// here; after that the window only moves, which costs no new backing.
    static func place(_ window: NSWindow, for size: LyricsPopOutSize) {
        guard !isPlacedByEdgeDrag else { return }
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

    /// Where the window goes and which size and width the glass takes when its `edges` are dragged
    /// `drag` (screen points, y up) from a window at `start` showing `size` at `width` (#1131). A side follows the
    /// pointer, between the smallest and the biggest width, and the opposite side stays put. The
    /// top or the bottom picks the size whose height is closest to where the pointer took that
    /// edge, so a drag steps through slim, medium and lyrics as the swipe does; the opposite edge
    /// stays put. A drag that moves neither keeps the glass's top where it is.
    nonisolated static func resized(
        _ start: NSRect, showing size: LyricsPopOutSize, width startWidth: CGFloat,
        edges: LyricsPopOutResizeEdges, by drag: CGVector
    ) -> (frame: NSRect, size: LyricsPopOutSize, width: CGFloat) {
        let glass = glassRect(for: size, width: startWidth, in: start)
        var width = glass.width
        var minX = glass.minX
        if edges.contains(.right) {
            width = LyricsPopOutSize.clampedWidth(glass.width + drag.dx)
        } else if edges.contains(.left) {
            width = LyricsPopOutSize.clampedWidth(glass.width - drag.dx)
            minX = glass.maxX - width
        }
        var next = size
        var top = glass.maxY
        if edges.contains(.bottom) {
            next = .closest(toHeight: glass.height - drag.dy)
        } else if edges.contains(.top) {
            next = .closest(toHeight: glass.height + drag.dy)
            top = glass.minY + next.glassSize.height
        }
        // The window keeps its size (#993); only its place changes, with the glass's left or top.
        let frame = NSRect(
            x: minX - shadowRoom.left,
            y: top + shadowRoom.top - start.height,
            width: start.width,
            height: start.height
        )
        return (frame, next, width)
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

/// Whether the pop-out is open. Closed it keeps its views (#1418), and nothing in them runs meanwhile:
/// the lyrics follow no song and load nothing, and the waveform stands still.
@MainActor
final class LyricsPopOutOpening: ObservableObject {
    static let shared = LyricsPopOutOpening()
    @Published fileprivate(set) var isOpen = true
}

/// The pop-out's three sizes (#977), switched with a two-finger swipe (down grows it, up shrinks
/// it), by dragging the glass's top or bottom edge (#1131) or from its menu.
enum LyricsPopOutSize: String, CaseIterable, Equatable {
    /// Cover, title and artist (or the line being sung), Play/Pause and Next.
    case slim
    /// Adds the progress bar and the whole row of controls.
    case medium
    /// The medium size with the lyrics between the title and the controls.
    case lyrics

    /// The width it first opens at. Dragging a side makes it wider or narrower, between these.
    static let width = SpotiglassDesign.Layout.lyricsPopOutWidth
    static let minWidth = SpotiglassDesign.Layout.lyricsPopOutMinWidth
    static let maxWidth = SpotiglassDesign.Layout.lyricsPopOutMaxWidth

    nonisolated static func clampedWidth(_ width: CGFloat) -> CGFloat {
        min(max(width, minWidth), maxWidth)
    }

    /// The size whose height is closest to `height`: where a drag of the top or bottom edge lands.
    static func closest(toHeight height: CGFloat) -> LyricsPopOutSize {
        allCases.min { abs($0.glassSize.height - height) < abs($1.glassSize.height - height) } ?? .lyrics
    }

    /// Its glass at the first width; its height is the same at every width.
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
    nonisolated static let resizeDuration: TimeInterval = 0.34
    /// Fast at first, settling softly: the control points of a cubic Bézier from (0, 0) to (1, 1).
    nonisolated static let resizeCurve = (x1: 0.32, y1: 0.72, x2: 0.0, y2: 1.0)
    static let resizeAnimation = Animation.timingCurve(
        resizeCurve.x1, resizeCurve.y1, resizeCurve.x2, resizeCurve.y2, duration: resizeDuration)

    /// How far the resize animation has got `time` (0...1) into it, as the curve runs it: the
    /// window's move with a new size from the top edge follows the glass with it (#1131).
    nonisolated static func resizeProgress(at time: Double) -> Double {
        let time = min(max(time, 0), 1)
        let curve = resizeCurve
        func point(_ s: Double, _ a: Double, _ b: Double) -> Double {
            3 * (1 - s) * (1 - s) * s * a + 3 * (1 - s) * s * s * b + s * s * s
        }
        // x grows with s on this curve: halve the range until s gives `time`.
        var low = 0.0
        var high = 1.0
        for _ in 0..<40 {
            let middle = (low + high) / 2
            if point(middle, curve.x1, curve.x2) < time { low = middle } else { high = middle }
        }
        return point((low + high) / 2, curve.y1, curve.y2)
    }
    static let storageKey = "lyrics.popOut.size"
    static let widthStorageKey = "lyrics.popOut.width"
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

    /// The glass's width, which dragging a side sets (#1131), between the smallest and the
    /// biggest. The window keeps one width; the glass is as wide as this inside it.
    var width: CGFloat {
        get { storedWidth }
        set {
            let clamped = LyricsPopOutSize.clampedWidth(newValue)
            guard clamped != storedWidth else { return }
            storedWidth = clamped
            objectWillChange.send()
            defaults?.set(Double(clamped), forKey: LyricsPopOutSize.widthStorageKey)
        }
    }
    private var storedWidth: CGFloat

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
        storedWidth = LyricsPopOutSize.clampedWidth(
            (defaults?.object(forKey: LyricsPopOutSize.widthStorageKey) as? Double).map { CGFloat($0) }
                ?? LyricsPopOutSize.width)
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
    @MainActor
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

/// The edges of the glass a pointer at some point would drag (#1131): a band along each edge,
/// mostly inside the glass, as a Mac window's edges take a drag. Near a corner it takes both edges.
struct LyricsPopOutResizeEdges: OptionSet, Hashable {
    let rawValue: Int

    static let left = Self(rawValue: 1 << 0)
    static let right = Self(rawValue: 1 << 1)
    static let top = Self(rawValue: 1 << 2)
    static let bottom = Self(rawValue: 1 << 3)

    /// How far outside and inside the glass's edge the band reaches. Outside it only takes a press
    /// where the shadow is dark enough for the window to get it: beside the glass the faint shadow
    /// lets presses through to the window behind, so the band reaches well inside, short of the
    /// controls.
    static let outsideReach: CGFloat = 6
    static let insideReach: CGFloat = 8
    /// How far along an edge from a corner it still takes the corner's other edge too.
    static let cornerReach: CGFloat = 16

    /// The edges at `point`, in the same coordinates as `glass`.
    static func at(_ point: NSPoint, glass: NSRect) -> Self {
        guard !glass.isEmpty,
            glass.insetBy(dx: -outsideReach, dy: -outsideReach).contains(point),
            !glass.insetBy(dx: insideReach, dy: insideReach).contains(point)
        else { return [] }
        let nearLeft = point.x < glass.minX + cornerReach
        let nearRight = point.x > glass.maxX - cornerReach
        let nearBottom = point.y < glass.minY + cornerReach
        let nearTop = point.y > glass.maxY - cornerReach
        let onSide = point.x < glass.minX + insideReach || point.x > glass.maxX - insideReach
        let onEnd = point.y < glass.minY + insideReach || point.y > glass.maxY - insideReach
        var edges: Self = []
        if (onSide || nearTop || nearBottom) && nearLeft { edges.insert(.left) }
        if (onSide || nearTop || nearBottom) && nearRight { edges.insert(.right) }
        if (onEnd || nearLeft || nearRight) && nearBottom { edges.insert(.bottom) }
        if (onEnd || nearLeft || nearRight) && nearTop { edges.insert(.top) }
        return edges
    }

    /// The pointer a Mac window shows over the same edges.
    var cursor: NSCursor {
        let position: NSCursor.FrameResizePosition =
            switch (contains(.top), contains(.bottom), contains(.left), contains(.right)) {
            case (true, _, true, _): .topLeft
            case (true, _, _, true): .topRight
            case (_, true, true, _): .bottomLeft
            case (_, true, _, true): .bottomRight
            case (true, _, _, _): .top
            case (_, true, _, _): .bottom
            case (_, _, true, _): .left
            default: .right
            }
        return NSCursor.frameResize(position: position, directions: .all)
    }
}

/// Where the pop-out's window is on its way up or down with new sizes from the glass's top edge
/// (#1131): one part per size step, each running the glass's resize curve from when it was asked
/// for, added up as SwiftUI adds up the glass's own height animations.
struct LyricsPopOutVerticalMove {
    private let from: CGFloat
    private var steps: [(by: CGFloat, startedAt: CFTimeInterval)] = []

    init(from: CGFloat) {
        self.from = from
    }

    /// Where the window ends up once every step has run.
    var end: CGFloat { from + steps.reduce(0) { $0 + $1.by } }

    /// Heads for `target` from where the steps so far end, starting `now`.
    mutating func add(to target: CGFloat, at now: CFTimeInterval) {
        guard target != end else { return }
        steps.append((target - end, now))
    }

    func y(at time: CFTimeInterval) -> CGFloat {
        steps.reduce(from) { y, step in
            y + step.by * LyricsPopOutSize.resizeProgress(at: (time - step.startedAt) / LyricsPopOutSize.resizeDuration)
        }
    }

    func hasEnded(at time: CFTimeInterval) -> Bool {
        steps.allSatisfy { time - $0.startedAt >= LyricsPopOutSize.resizeDuration }
    }
}

/// Takes drags on the glass's edges and corners and resizes the pop-out with them (#1131), with a
/// mouse as with a trackpad. It watches the window's presses before any view gets them: the top
/// edge lies under the hidden title bar's strip, which takes presses there itself, and the glass's
/// own drag would move the window along with the resize. A press on an edge's band
/// (``LyricsPopOutResizeEdges``) and the drag that follows go to the resize alone; every other
/// press goes on to the glass. The view lies over the whole window and shows the resize pointer
/// over the edges; it takes no clicks itself.
struct LyricsPopOutResizeHandles: NSViewRepresentable {
    func makeNSView(context: Context) -> HandleView {
        HandleView()
    }

    func updateNSView(_ nsView: HandleView, context: Context) {}

    static func dismantleNSView(_ nsView: HandleView, coordinator: ()) {
        nsView.stopWatching()
    }

    final class HandleView: NSView {
        private var drag:
            (frame: NSRect, size: LyricsPopOutSize, width: CGFloat, pointer: NSPoint, edges: LyricsPopOutResizeEdges)?
        /// Where the drag puts the window and how wide the glass, not shown yet: at most one width
        /// a display refresh, so the pop-out is laid out once a frame however fast the pointer
        /// reports (a trackpad 120 times a second).
        private var pending: (origin: NSPoint, width: CGFloat, edges: LyricsPopOutResizeEdges)?
        private var shownThisRefresh = false
        /// The window's move up or down with new sizes from the top edge, so the bottom edge stays.
        /// Stepped every refresh on the glass's own curve from the same moment, rather than handed
        /// to a window animation: a side dragged meanwhile (a top corner) then moves the window
        /// sideways at once without cutting the move short or easing the side along. One part per
        /// size step, added up, as SwiftUI adds up the glass's height animations: two quick steps,
        /// or a step and back, keep the window with the glass.
        private var verticalMove: LyricsPopOutVerticalMove?
        private var refresh: CADisplayLink?
        private var refreshTimer: Timer?
        /// Reduce Motion: the window goes to its new place at once, as the glass takes its new size.
        /// The system's setting; tests set either.
        static var reducesMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        private var tracking: NSTrackingArea?
        private var monitor: Any?
        private var showsResizePointer = false

        /// The edges under `event`, measured in the window (origin bottom left), whose content the
        /// glass is laid out in, not in this view: an overlay SwiftUI may not have laid out yet when
        /// the first press comes, which then missed the edges and moved the window instead.
        func edges(of event: NSEvent) -> LyricsPopOutResizeEdges {
            guard let content = window?.contentView else { return [] }
            return LyricsPopOutResizeEdges.at(
                event.locationInWindow,
                glass: LyricsPopOutWindow.glassRect(
                    for: LyricsPopOutSizeStore.shared.size, in: NSRect(origin: .zero, size: content.bounds.size)))
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { stopWatching() } else { startWatching() }
        }

        private func startWatching() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) {
                [weak self] event in
                guard let self else { return event }
                return MainActor.assumeIsolated { self.handle(event) } ? nil : event
            }
        }

        func stopWatching() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            drag = nil
            pending = nil
            verticalMove = nil
            settle()
            refresh?.invalidate()
            refresh = nil
        }

        /// True when `event` belonged to a resize and nothing else should get it.
        func handle(_ event: NSEvent) -> Bool {
            guard let window, event.window === window else { return false }
            switch event.type {
            case .leftMouseDown:
                let edges = edges(of: event)
                guard !edges.isEmpty else { return false }
                edges.cursor.set()
                let sizes = LyricsPopOutSizeStore.shared
                drag = (window.frame, sizes.size, sizes.width, Self.screenPoint(of: event), edges)
                startRefresh()
                return true
            case .leftMouseDragged:
                guard let drag else { return false }
                let pointer = Self.screenPoint(of: event)
                resize(window, by: CGVector(dx: pointer.x - drag.pointer.x, dy: pointer.y - drag.pointer.y))
                return true
            case .leftMouseUp:
                guard drag != nil else { return false }
                drag = nil
                showPending()
                settle()
                showPointer(for: event)
                return true
            default:
                return false
            }
        }

        /// Where the pointer was on the screen, y up. Not from its place in the window: the window
        /// moves under it while the left or top edge is dragged.
        static func screenPoint(of event: NSEvent) -> NSPoint {
            if let location = event.cgEvent?.location, let screen = NSScreen.screens.first {
                return NSPoint(x: location.x, y: screen.frame.maxY - location.y)
            }
            return event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            // Always, not only while the app is in front: the pinned pop-out usually floats over
            // another app, and its edges show the resize pointer there too.
            let area = NSTrackingArea(
                rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited],
                owner: self, userInfo: nil)
            addTrackingArea(area)
            tracking = area
        }

        override func mouseMoved(with event: NSEvent) {
            guard drag == nil else { return }
            showPointer(for: event)
        }

        override func mouseExited(with event: NSEvent) {
            guard drag == nil, showsResizePointer else { return }
            NSCursor.arrow.set()
            showsResizePointer = false
        }

        private func showPointer(for event: NSEvent) {
            let edges = edges(of: event)
            if !edges.isEmpty {
                edges.cursor.set()
                showsResizePointer = true
            } else if showsResizePointer {
                NSCursor.arrow.set()
                showsResizePointer = false
            }
        }

        /// Takes the drag `delta` from where it began. A side makes the glass wider or narrower with
        /// the pointer inside the window, which only moves when the left side is dragged, and never
        /// resizes: a resized window gets a new backing, and its frames took 25-50 ms. A new height
        /// goes through the sizes as a swipe does: the glass grows or shrinks in its usual
        /// animation, and from the top edge the window moves with it so the bottom edge stays.
        private func resize(_ window: NSWindow, by delta: CGVector) {
            guard let drag else { return }
            let sizes = LyricsPopOutSizeStore.shared
            var (frame, next, width) = LyricsPopOutWindow.resized(
                drag.frame, showing: drag.size, width: drag.width, edges: drag.edges, by: delta)
            if let visible = window.screen?.visibleFrame {
                let glassTop = frame.maxY - LyricsPopOutWindow.shadowRoom.top
                if glassTop > visible.maxY { frame.origin.y -= glassTop - visible.maxY }
            }
            if next != sizes.size {
                let fromTop = drag.edges.contains(.top)
                // The window is placed here, from the bottom edge up, not as a new size otherwise
                // places it (down from its top): until the move ends (``settle()``).
                if fromTop { LyricsPopOutWindow.isPlacedByEdgeDrag = true }
                sizes.size = next
                if fromTop {
                    if Self.reducesMotion() {
                        window.setFrameOrigin(NSPoint(x: window.frame.minX, y: frame.minY))
                    } else {
                        var move = verticalMove ?? LyricsPopOutVerticalMove(from: window.frame.minY)
                        move.add(to: frame.minY, at: CACurrentMediaTime())
                        verticalMove = move
                    }
                }
            }
            pending = (frame.origin, width, drag.edges)
            if !shownThisRefresh { showPending() }
            startRefresh()
        }

        /// Shows the width and the window's place the drag last asked for. Only a dragged left side
        /// or top edge moves the window: from the others it stays where a new size placed it (up,
        /// to keep a growing glass on the screen), and while it moves with a new size, its height
        /// on the screen is the move's.
        private func showPending() {
            guard let window, let pending else { return }
            self.pending = nil
            shownThisRefresh = true
            LyricsPopOutSizeStore.shared.width = pending.width
            var origin = window.frame.origin
            if pending.edges.contains(.left) { origin.x = pending.origin.x }
            if pending.edges.contains(.top), verticalMove == nil { origin.y = pending.origin.y }
            if origin != window.frame.origin { window.setFrameOrigin(origin) }
        }

        /// Runs the refreshes from the press on, so the first move doesn't wait for them to start. The
        /// display link stays made, paused, for the next drag.
        private func startRefresh() {
            guard refreshTimer == nil, let window else { return }
            if let refresh {
                refresh.isPaused = false
            } else if window.screen != nil {
                let link = displayLink(target: self, selector: #selector(refreshed(_:)))
                link.add(to: .main, forMode: .common)
                refresh = link
            } else {
                // A window on no display gets no refreshes: it steps at a display's pace instead.
                let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.step(showingAt: CACurrentMediaTime()) }
                }
                RunLoop.main.add(timer, forMode: .common)
                refreshTimer = timer
            }
        }

        @objc private func refreshed(_ link: CADisplayLink) {
            step(showingAt: max(link.targetTimestamp, CACurrentMediaTime()))
        }

        /// One refresh, for the frame that shows at `shows`.
        private func step(showingAt shows: CFTimeInterval) {
            shownThisRefresh = false
            showPending()
            if let move = verticalMove, let window {
                window.setFrameOrigin(NSPoint(x: window.frame.minX, y: move.y(at: shows)))
                if move.hasEnded(at: shows) { verticalMove = nil }
            }
            settle()
        }

        /// Once the drag is over and the window has stopped: no more refreshes, and new sizes place
        /// the window again.
        private func settle() {
            guard drag == nil, verticalMove == nil, pending == nil else { return }
            refresh?.isPaused = true
            refreshTimer?.invalidate()
            refreshTimer = nil
            shownThisRefresh = false
            LyricsPopOutWindow.isPlacedByEdgeDrag = false
        }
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
        keymapStore.commandBindings(for: event, context: .signedIn)
            .map(\.command)
            .first(where: LyricsPopOutWindow.keyCommandIDs.contains)
    }
}

/// Answers the pop-out's own transport keys and hands its lyrics the keys that scroll them (#1370):
/// its lyrics list never takes the keyboard. Main windows' key handling leaves the pop-out alone,
/// so these keys keep working when every main window is closed.
struct LyricsPopOutKeyMonitor: NSViewRepresentable {
    let keymapStore: CommandPaletteKeymapStore
    let player: PlaybackSessionViewModel
    let scrollKeys: PassthroughSubject<LyricsScrollKey, Never>

    func makeCoordinator() -> Coordinator {
        Coordinator(keymapStore: keymapStore, player: player, scrollKeys: scrollKeys)
    }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.start()
        return NSView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.keymapStore = keymapStore
        context.coordinator.player = player
        context.coordinator.scrollKeys = scrollKeys
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor
    final class Coordinator {
        var keymapStore: CommandPaletteKeymapStore
        var player: PlaybackSessionViewModel
        var scrollKeys: PassthroughSubject<LyricsScrollKey, Never>
        private var monitor: Any?

        init(
            keymapStore: CommandPaletteKeymapStore,
            player: PlaybackSessionViewModel,
            scrollKeys: PassthroughSubject<LyricsScrollKey, Never>
        ) {
            self.keymapStore = keymapStore
            self.player = player
            self.scrollKeys = scrollKeys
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
            guard event.type == .keyDown, LyricsPopOutWindow.isPopOut(event.window) else { return false }
            // First, so an arrow or page key you gave to Play/Pause, Next or Previous stays that.
            if let commandID = LyricsPopOutTransport.commandID(for: event, keymapStore: keymapStore) {
                guard !event.isARepeat, LyricsPopOutTransport.canRun(commandID, on: player) else { return false }
                LyricsPopOutTransport.run(commandID, on: player)
                return true
            }
            // The smaller sizes show no lyrics list.
            guard LyricsPopOutSizeStore.shared.size == .lyrics, let key = LyricsScrollKey(event) else { return false }
            scrollKeys.send(key)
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
