import AppKit
import Combine
import SwiftUI

/// Hosts the lyrics surface in an AppKit responder parent. This keeps the overlay
/// owner in the focused responder's chain even when a SwiftUI child button or
/// scroll view takes keyboard focus.
struct LyricsOverlayFocusContainer<Content: View>: NSViewRepresentable {
    let content: Content
    let isActive: Bool
    let keymapStore: CommandPaletteKeymapStore?
    let keyboardFocus: LyricsKeyboardFocusProbe?
    /// Fires when the song or the play state changes; the closed lyrics leave the window then (#704).
    let songChanges: AnyPublisher<Void, Never>?
    /// Fades the built lyrics itself on ⌥⌘L, ahead of everything that follows them (#1289).
    let overlay: LyricsOverlayController?

    init(
        content: Content,
        isActive: Bool,
        keymapStore: CommandPaletteKeymapStore? = nil,
        keyboardFocus: LyricsKeyboardFocusProbe? = nil,
        songChanges: AnyPublisher<Void, Never>? = nil,
        overlay: LyricsOverlayController? = nil
    ) {
        self.content = content
        self.isActive = isActive
        self.keymapStore = keymapStore
        self.keyboardFocus = keyboardFocus
        self.songChanges = songChanges
        self.overlay = overlay
    }

    func makeNSView(context: Context) -> LyricsOverlayFocusContainerView<Content> {
        let view = LyricsOverlayFocusContainerView(
            content: content,
            isActive: isActive,
            keymapStore: keymapStore ?? CommandPaletteKeymapStore(),
            keyboardFocus: keyboardFocus
        )
        overlay?.stage = view
        if let songChanges { view.followSongChanges(songChanges) }
        return view
    }

    func updateNSView(_ nsView: LyricsOverlayFocusContainerView<Content>, context: Context) {
        overlay?.stage = nsView
        nsView.updateContent(content)
        // `isActive` is from when the layer last ran, which opening doesn't make it do (#1289).
        nsView.setActive(overlay?.isPresented ?? isActive)
    }

    static func dismantleNSView(
        _ nsView: LyricsOverlayFocusContainerView<Content>,
        coordinator: Coordinator
    ) {
        nsView.deactivate()
    }
}

private enum LyricsOverlayGlobalCommands {
    static let commandIDs: Set<String> = [
        CommandPaletteCommandID.toggleLyrics,
        CommandPaletteCommandID.popOutLyrics,
        CommandPaletteCommandID.togglePlayback,
        CommandPaletteCommandID.nextTrack,
        CommandPaletteCommandID.previousTrack,
        CommandPaletteCommandID.toggleQueue,
        CommandPaletteCommandID.toggleSidebar,
        // Closes the lyrics on its way to the song's list (#1062).
        CommandPaletteCommandID.goToCurrentSong,
        // The heart is in the bar under the lyrics too (#1064).
        CommandPaletteCommandID.toggleLikeCurrentSong,
        CommandPaletteCommandID.openPalette,
        CommandPaletteCommandID.openSettings,
        // Switching service is app-wide (`.always`) and clears the lyrics on its way (#399).
        CommandPaletteCommandID.switchToAppleMusic,
        CommandPaletteCommandID.switchToSpotify,
    ]
}

/// Tells the lyrics whether the user moved the keyboard out of them, so focus placed once the
/// lyrics finish loading doesn't pull it back from the sidebar or the queue (#438).
@MainActor
final class LyricsKeyboardFocusProbe {
    weak var container: (any LyricsKeyboardFocusOwner)?
    /// The scroll keys pressed while the keyboard is in the lyrics; the lyrics list follows them.
    let scrollKeys = PassthroughSubject<LyricsScrollKey, Never>()
    /// For lyrics without a probe: never sends.
    static let noScrollKeys = PassthroughSubject<LyricsScrollKey, Never>()

    var userMovedFocusAway: Bool {
        container?.keyboardFocusMovedAway ?? false
    }
}

/// The keys that scroll the lyrics (#1365).
enum LyricsScrollKey {
    case lineUp, lineDown, pageUp, pageDown, top, bottom

    /// `nil` for any other key, and with a modifier held: those are shortcuts.
    init?(_ event: NSEvent) {
        guard event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]) else { return nil }
        switch event.keyCode {
        case 126: self = .lineUp
        case 125: self = .lineDown
        case 116: self = .pageUp
        case 121: self = .pageDown
        case 115: self = .top
        case 119: self = .bottom
        default: return nil
        }
    }
}

@MainActor
protocol LyricsKeyboardFocusOwner: AnyObject {
    var keyboardFocusMovedAway: Bool { get }
}

private struct LyricsKeyboardFocusKey: EnvironmentKey {
    static var defaultValue: LyricsKeyboardFocusProbe? { nil }
}

extension EnvironmentValues {
    var lyricsKeyboardFocus: LyricsKeyboardFocusProbe? {
        get { self[LyricsKeyboardFocusKey.self] }
        set { self[LyricsKeyboardFocusKey.self] = newValue }
    }
}

/// The built lyrics, faded in or out by the controller before any view hears that they opened or
/// closed (#1289).
@MainActor
protocol LyricsFadingStage: AnyObject {
    var window: NSWindow? { get }
    /// Starts the fade; `false` when the lyrics aren't in a window to show it.
    func fade(shown: Bool) -> Bool
    /// The lyrics have opened or closed: they take the pointer or let go of it. The keyboard follows
    /// with ``takeKeyboard()`` and ``giveKeyboardBack()``.
    func setActive(_ active: Bool)
    /// Open, the lyrics take the keyboard, unless you moved it since they opened.
    func takeKeyboard()
    /// The page under the lyrics has gone off. If the keyboard was in it, the lyrics take it now.
    func takeKeyboardFromCoveredPage()
    /// Closed, the lyrics give the keyboard back to what had it before they opened.
    func giveKeyboardBack()
    /// Whether `event`, sent while the lyrics fade, needs what is there after the fade: the page, or
    /// the lyrics' own keys (#1363).
    func needsTheKeyboardMoved(_ event: NSEvent) -> Bool
}

/// Owns the keyboard focus while the lyrics overlay is presented and returns it
/// to the responder that was focused before the presentation opened.
@MainActor
final class LyricsOverlayFocusContainerView<Content: View>: NSView, FocusedKeyEventOwner, LyricsKeyboardFocusOwner,
    LyricsFadingStage
{
    private let hostingView: NSHostingView<Content>
    private let keymapStore: CommandPaletteKeymapStore
    private weak var keyboardFocus: LyricsKeyboardFocusProbe?
    private var overlayIsActive: Bool
    /// What the last fade went to. Ahead of ``overlayIsActive`` by a frame when the controller fades
    /// the lyrics (#1289).
    private var isShown: Bool
    private var capturedPreviousResponder = false
    private weak var previousWindow: NSWindow?
    /// What had the keyboard before the lyrics opened; nil when it was in them already.
    private var previousFocus: CommandPaletteFocusReturn?
    /// What had the keyboard when the lyrics left it there: the sidebar, or the page itself.
    private var focusLeftElsewhere: CommandPaletteFocusReturn?
    private var focusRequestScheduled = false
    /// Set once the keyboard is in the lyrics, so a later move elsewhere reads as the user's.
    private var didHoldKeyboardFocus = false
    private var isHideScheduled = false
    /// The lyrics have faded out and only wait for the keyboard to leave them.
    private var hidesOnceKeyboardIsBack = false
    private var songChangeSubscription: AnyCancellable?
    private var settleTimer: Timer?

    init(
        content: Content,
        isActive: Bool,
        keymapStore: CommandPaletteKeymapStore,
        keyboardFocus: LyricsKeyboardFocusProbe? = nil
    ) {
        hostingView = NSHostingView(rootView: content)
        self.keymapStore = keymapStore
        self.keyboardFocus = keyboardFocus
        overlayIsActive = isActive
        isShown = isActive
        super.init(frame: .zero)
        keyboardFocus?.container = self
        wantsLayer = true
        alphaValue = isActive ? 1 : 0
        isHidden = !isActive

        hostingView.translatesAutoresizingMaskIntoConstraints = false
        putLyricsBack()
    }

    convenience init(content: Content, isActive: Bool) {
        self.init(
            content: content,
            isActive: isActive,
            keymapStore: CommandPaletteKeymapStore()
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }

    /// Closing, the lyrics still show for the length of their fade, but the page has the pointer.
    override func hitTest(_ point: NSPoint) -> NSView? {
        overlayIsActive ? super.hitTest(point) : nil
    }

    /// Nor has VoiceOver anything to read in them any more. Both are this container's to say: set on the
    /// lyrics themselves, each went through every line of theirs in the fade's second frame (#1289).
    override func isAccessibilityHidden() -> Bool { !overlayIsActive }

    func updateContent(_ content: Content) {
        hostingView.rootView = content
    }

    func setActive(_ active: Bool) {
        show(active)
        guard overlayIsActive != active else { return }
        overlayIsActive = active
        if active { capturePreviousResponderIfNeeded() }
    }

    func takeKeyboard() {
        guard overlayIsActive, let window, !isInResponderChain(window.firstResponder) else { return }
        guard !keyboardFocusMovedAway else {
            focusLeftElsewhere = CommandPaletteFocusReturn(window: window)
            return
        }
        if window.makeFirstResponder(self) { didHoldKeyboardFocus = true }
    }

    /// With ⌥⌘L right behind ⌘F, Search puts the caret in its field only after the press that opened the
    /// lyrics again, which looks like a click elsewhere. Going off, the page drops the keyboard and the
    /// window itself has it; the sidebar and the queue stay on and keep it (#1393).
    func takeKeyboardFromCoveredPage() {
        guard let focus = focusLeftElsewhere else { return }
        focusLeftElsewhere = nil
        guard overlayIsActive, let window, window.firstResponder === window else { return }
        previousFocus = focus
        if window.makeFirstResponder(self) { didHoldKeyboardFocus = true }
    }

    func giveKeyboardBack() {
        guard !overlayIsActive, capturedPreviousResponder else { return }
        restorePreviousFocus()
        if hidesOnceKeyboardIsBack { isHidden = true }
        hidesOnceKeyboardIsBack = false
    }

    func needsTheKeyboardMoved(_ event: NSEvent) -> Bool {
        guard let window, event.window === window else { return false }
        // What is left of a scroll's momentum is the lyrics'.
        if event.type == .scrollWheel { return event.momentumPhase.isEmpty }
        // Playing, skipping or opening the lyrics again works the same wherever the keyboard is.
        return event.type != .keyDown || !matchesGlobalCommandBinding(event)
    }

    func fade(shown: Bool) -> Bool {
        guard window != nil else { return false }
        show(shown)
        return true
    }

    /// Fades the whole container as one layer. Core Animation plays the fade by itself, so the frame
    /// that starts it changes one number. SwiftUI's opacity on the lyrics inside took a pass over
    /// their whole view graph to start and another for each step of it (#1289).
    private func show(_ shown: Bool) {
        if shown {
            putLyricsBack()
            isHidden = false
            hidesOnceKeyboardIsBack = false
        }
        if shown != isShown {
            isShown = shown
            if shown { capturePreviousResponder() }
            let from = layer?.presentation()?.opacity ?? Float(alphaValue)
            alphaValue = shown ? 1 : 0
            let fade = CABasicAnimation(keyPath: #keyPath(CALayer.opacity))
            fade.fromValue = from
            fade.toValue = shown ? 1 : 0
            fade.duration = LyricsOverlayController.fadeSeconds
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer?.add(fade, forKey: "lyricsFade")
        }
        if !shown { hideOnceFadedOut() }
    }

    /// Closed, the container stays in the window (#674) but hidden, so it takes no clicks, keys
    /// or VoiceOver; after the lyrics' fade, which plays inside it.
    private func hideOnceFadedOut() {
        guard !isHidden, !isHideScheduled else { return }
        isHideScheduled = true
        let timer = Timer(timeInterval: Self.fadeOutSeconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isHideScheduled = false
                guard !self.isShown else { return }
                // Hidden with the keyboard still in it, AppKit would hand it to any other view: then
                // ``giveKeyboardBack()`` hides it. That can come later on a busy Mac, once the page is
                // on again to take it, and the lyrics are clear by now.
                self.hidesOnceKeyboardIsBack = !self.overlayIsActive && self.capturedPreviousResponder
                self.isHidden = !self.hidesOnceKeyboardIsBack
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    private static var fadeOutSeconds: TimeInterval { 0.3 }

    // MARK: Closed lyrics while songs change (#704)

    /// Closed, the lyrics stay built in the window so ⌥⌘L only shows them (#674). But hidden, they
    /// still follow the player: at the full window size every skip updated them (their cover, the
    /// song's details, Next in Queue) in the skip's own frame. With them not built at all, skips
    /// took 33-36 ms median against main's 39-41, measured, not traced (#704). So
    /// when the song or the play state changes while they are closed, they leave the window at
    /// once, before that frame is built, and come back once nothing has changed for
    /// ``settleSeconds``: catching up then happens in a quiet moment, and ⌥⌘L finds them in place.
    /// Opening sooner puts them back in its own frame.
    func followSongChanges(_ changes: AnyPublisher<Void, Never>) {
        songChangeSubscription = changes.sink { [weak self] in
            MainActor.assumeIsolated { self?.songDidChange() }
        }
    }

    /// How long songs must stay put before the closed lyrics come back. Longer than the gap
    /// between two skips of a held shortcut, so a run of them pays nothing; short enough that a
    /// ⌥⌘L a moment after a skip finds them back in place (at 2 s, opening often had to put them
    /// back in its own frame and took a few ms longer).
    static var settleSeconds: TimeInterval { 0.5 }

    /// Whether the lyrics' hosting view is in the window. Out of it, SwiftUI doesn't update or lay
    /// it out.
    var lyricsAreInWindow: Bool { hostingView.superview === self }

    /// Waits for the songs to settle; the tests run it themselves.
    var scheduleSettle: (TimeInterval, @escaping @MainActor () -> Void) -> Timer? = { seconds, work in
        let timer = Timer(timeInterval: seconds, repeats: false) { _ in
            MainActor.assumeIsolated { work() }
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    private func songDidChange() {
        // Open, or still fading out, the lyrics are on screen and follow the song.
        guard !overlayIsActive, isHidden else { return }
        if lyricsAreInWindow { hostingView.removeFromSuperview() }
        settleTimer?.invalidate()
        settleTimer = scheduleSettle(Self.settleSeconds) { [weak self] in
            self?.settleTimer = nil
            self?.putLyricsBack()
        }
    }

    private func putLyricsBack() {
        settleTimer?.invalidate()
        settleTimer = nil
        guard !lyricsAreInWindow else { return }
        addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    func deactivate() {
        guard overlayIsActive || capturedPreviousResponder else { return }
        overlayIsActive = false
        restorePreviousFocus()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard overlayIsActive else { return }
        capturePreviousResponderIfNeeded()
        requestFocusIfNeeded()
    }

    override func removeFromSuperview() {
        deactivate()
        super.removeFromSuperview()
    }

    /// Escape remains available to ``CommandPaletteManager``'s existing lyrics
    /// dismissal hook. Transport and global commands also stay with the app-wide
    /// keymap; only events with no matching command remain in the overlay chain.
    func ownsKeyEvent(_ event: NSEvent) -> Bool {
        guard overlayIsActive, event.keyCode != 53 else { return false }
        return !matchesGlobalCommandBinding(event)
    }

    /// The local monitor has yielded to this focused owner, so other keys stop here. Tab and
    /// Shift-Tab move on to the sidebar, the queue and the player bar, which stay usable next
    /// to the lyrics (#438); without a lyrics list (loading, instrumental, no lyrics) this
    /// container is all that has the keyboard.
    ///
    /// The scroll keys go to the lyrics list from here, whatever in the lyrics has the keyboard:
    /// SwiftUI doesn't scroll a focused `ScrollView` for them, and opened again while they were
    /// still fading out, the lyrics leave the keyboard on this container (#1365).
    override func keyDown(with event: NSEvent) {
        if let key = LyricsScrollKey(event) {
            keyboardFocus?.scrollKeys.send(key)
            return
        }
        guard event.keyCode == 48, let window else { return }
        if event.modifierFlags.contains(.shift) {
            window.selectPreviousKeyView(self)
        } else {
            window.selectNextKeyView(self)
        }
    }

    /// AppKit offers key equivalents to every view in the window, not only the focused one,
    /// and before the menu bar. The lyrics only claim plain keys, and only while the keyboard
    /// is in them: with focus in the sidebar or the queue, shortcuts work as on every other
    /// screen, and ⌘ shortcuts always reach the menu bar, so Repeat (⌥⌘R, now only in the
    /// player bar), Shuffle and seeking work with the lyrics open (#438). Menu commands that
    /// act on the page under the lyrics are dimmed while they are open.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard hasKeyboardFocus,
            !event.modifierFlags.contains(.command),
            ownsKeyEvent(event)
        else {
            return super.performKeyEquivalent(with: event)
        }
        // AppKit can offer the arrow and page keys here first, and claiming one ends it.
        if let key = LyricsScrollKey(event) { keyboardFocus?.scrollKeys.send(key) }
        return true
    }

    /// Whether the keyboard is in the lyrics: this container or a view inside it.
    var hasKeyboardFocus: Bool {
        guard let window else { return false }
        return isInResponderChain(window.firstResponder)
    }

    var keyboardFocusMovedAway: Bool {
        if hasKeyboardFocus {
            didHoldKeyboardFocus = true
            return false
        }
        // Opening, they take it once they have faded in. A click in the sidebar before that counts too;
        // the window itself has it when the view that had it is gone.
        guard capturedPreviousResponder, let current = window?.firstResponder else { return didHoldKeyboardFocus }
        return didHoldKeyboardFocus || (previousFocus?.isInPlace != true && current !== window)
    }

    private func matchesGlobalCommandBinding(_ event: NSEvent) -> Bool {
        if CommandPaletteSidebarShortcut.isSystemChord(event) { return true }
        return
            keymapStore
            .commandBindings(for: event, context: .signedIn)
            .contains { LyricsOverlayGlobalCommands.commandIDs.contains($0.command) }
    }

    private func capturePreviousResponderIfNeeded() {
        if !capturedPreviousResponder { capturePreviousResponder() }
    }

    /// Opened again before their closing fade gave the keyboard back, the lyrics still hold what had it
    /// before they opened the first time. If it has moved since, to the page that closed them or the
    /// sidebar, that is where they take it from now, and not a move made while they are open (#1393).
    private func capturePreviousResponder() {
        guard let window else { return }
        let holdsEarlierOne = capturedPreviousResponder
        capturedPreviousResponder = true
        previousWindow = window
        focusLeftElsewhere = nil
        didHoldKeyboardFocus = hasKeyboardFocus
        guard !didHoldKeyboardFocus else { return }
        // The window itself has the keyboard when the view that had it is gone.
        if holdsEarlierOne, window.firstResponder === window { return }
        previousFocus = CommandPaletteFocusReturn(window: window)
    }

    private func requestFocusIfNeeded() {
        guard overlayIsActive,
            let window,
            !isInResponderChain(window.firstResponder),
            !focusRequestScheduled
        else { return }

        // Right after the frame that shows the lyrics, not in it: moving the keyboard updates the
        // focus of every view in the window, and that held back the lyrics' first frame (#674).
        focusRequestScheduled = true
        AfterThisFrame.run { [weak self, weak window] in
            guard let self else { return }
            self.focusRequestScheduled = false
            guard self.overlayIsActive,
                let window,
                self.window === window,
                !self.isInResponderChain(window.firstResponder)
            else { return }
            if window.makeFirstResponder(self) {
                self.didHoldKeyboardFocus = true
                return
            }
            // SwiftUI can leave the old responder in place until the next run-loop turn.
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, self.overlayIsActive, let window, self.window === window,
                    !self.isInResponderChain(window.firstResponder)
                else { return }
                if window.makeFirstResponder(self) { self.didHoldKeyboardFocus = true }
            }
        }
    }

    private func restorePreviousFocus() {
        let window = previousWindow
        let focus = previousFocus
        previousWindow = nil
        previousFocus = nil
        focusLeftElsewhere = nil
        capturedPreviousResponder = false
        didHoldKeyboardFocus = false

        guard let window else { return }
        // The sidebar, the queue and the player bar stay usable next to the lyrics (#438). When
        // the keyboard already moved there (a click on a sidebar row that also closed the
        // lyrics, Escape from the queue), it stays where the user put it.
        if let current = window.firstResponder, current !== window, !isInResponderChain(current) {
            return
        }
        if let focus, let responder = focus.responder, isResponderInWindow(responder, window) {
            focus.restore()
        } else {
            _ = window.makeFirstResponder(nil)
        }
    }

    private func isResponderInWindow(_ responder: NSResponder, _ window: NSWindow) -> Bool {
        if let view = responder as? NSView {
            return view.window === window
        }
        var current: NSResponder? = responder
        var visited = Set<ObjectIdentifier>()
        while let candidate = current {
            guard visited.insert(ObjectIdentifier(candidate)).inserted else { break }
            if candidate === window { return true }
            current = candidate.nextResponder
        }
        return false
    }

    private func isInResponderChain(_ responder: NSResponder?) -> Bool {
        var current = responder
        var visited = Set<ObjectIdentifier>()
        while let candidate = current {
            guard visited.insert(ObjectIdentifier(candidate)).inserted else { break }
            if candidate === self { return true }
            current = candidate.nextResponder
        }
        return false
    }
}

/// Whether the lyrics are open, published on its own: only what looks different with them open
/// observes it. When the whole browser observed it, each ⌥⌘L ran the browser's body again, with
/// the sidebar, the page under the lyrics and every song row on screen, about 140 ms where the
/// budget is 50 ms (#674).
@MainActor
final class LyricsPresentationState: ObservableObject {
    @Published fileprivate(set) var isPresented = false
    /// Whether that changed right after the frame that shows the lyrics, not in it (#1289).
    fileprivate(set) var followsItsFrame = false
}

/// Runs `work` right after a frame is committed (``MainRunLoop/afterThisFrame(_:)``), one piece of
/// work per frame, in the order they were asked for: opening the lyrics leaves the toolbar, the
/// keyboard and the lyrics following the song for after its first frame, and run together they
/// made the next frame about 37 ms, so the lyrics' fade skipped two steps (#752). Each of them
/// fits in a frame on its own. Two short frames in one display refresh add up as well, and a piece's
/// frame can run into the next refresh, so pieces are two refreshes apart (#1289).
@MainActor
enum AfterThisFrame {
    private static var queue: [@MainActor () -> Void] = []
    /// Counts ``discardPendingWorkForTesting()`` calls: a frame wait set up before the last one
    /// finds a different number when it fires and runs nothing.
    private static var generation = 0
    /// When the last piece ran.
    private static var lastRanAt = -Double.infinity

    /// `ahead` puts `work` before the pieces already waiting.
    static func run(ahead: Bool = false, _ work: @escaping @MainActor () -> Void) {
        queue.insert(work, at: ahead ? 0 : queue.count)
        guard queue.count == 1 else { return }
        runNext()
    }

    /// Drops the work still waiting for a frame. The queue lives as long as the process, and a
    /// unit test that opens or closes the lyrics leaves pieces in it that wait for frames that
    /// never come; the next test's work then waited behind them, one piece per frame, and its
    /// checks ran before it did (#953). The test bundle calls this before each test.
    // periphery:ignore - only the test bundle calls it, and the scan doesn't build the tests.
    static func discardPendingWorkForTesting() {
        queue.removeAll()
        generation += 1
        lastRanAt = -Double.infinity
    }

    /// Runs the next piece after this frame, or after the first frame two display refreshes from the
    /// last piece.
    private static func runNext() {
        let refresh = 1 / Double(max(NSScreen.main?.maximumFramesPerSecond ?? 60, 1))
        let wait = lastRanAt + 2 * refresh - CACurrentMediaTime()
        guard wait > 0 else { return runNextAfterThisFrame() }
        let scheduledIn = generation
        let timer = Timer(timeInterval: wait, repeats: false) { _ in
            MainActor.assumeIsolated {
                if scheduledIn == generation { runNextAfterThisFrame() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    private static func runNextAfterThisFrame() {
        let scheduledIn = generation
        MainRunLoop.afterThisFrame {
            guard scheduledIn == generation else { return }
            let work = queue.removeFirst()
            lastRanAt = CACurrentMediaTime()
            if !queue.isEmpty { runNext() }
            work()
        }
    }
}

/// Owns immersive lyrics presentation and holds references to the main-window playback session
/// so ``ImmersiveLyricsView`` can be hosted above ``NavigationSplitView`` (full-window compositing).
/// It publishes nothing itself, so the browser that holds it doesn't render again when the lyrics
/// open or close (#674); ``presentation`` is what to observe.
@MainActor
final class LyricsOverlayController: ObservableObject {
    /// Builds the lyrics, hidden, a second after the window shows, so even the first ⌥⌘L only
    /// shows them (#674). The app's window turns it on; a controller made without it builds them
    /// on the first open, which is all a view test that never opens them needs.
    let buildsLyricsAhead: Bool

    init(buildsLyricsAhead: Bool = false) {
        self.buildsLyricsAhead = buildsLyricsAhead
    }

    /// The lyrics themselves: their views follow right after the frame that answers ⌥⌘L.
    let presentation = LyricsPresentationState()
    /// The player bar's Lyrics buttons follow in a frame of their own while the lyrics fade (#674,
    /// #752).
    let chromePresentation = LyricsPresentationState()
    /// Whether the page under the lyrics is off for the keyboard and the pointer. Switching that
    /// reaches every view of the page, and moving the keyboard every view of the window, 10-16 ms
    /// each: both wait until the fade has played. The first key, click or scroll that needs them
    /// before that gets them at once (``moveTheKeyboard(for:)``, #1363).
    let coverPresentation = LyricsPresentationState()
    /// The same for VoiceOver, once the fade has played either way: together with the keyboard it was a
    /// pass of about 15 ms over the page in the closing fade (#1289).
    let voiceOverPresentation = LyricsPresentationState()
    /// The toolbar's items (Close Lyrics and Pop Out for Refresh, Back and Disconnect, #438) and
    /// the window's name swap once the fade has played: the window's toolbar laying out its items
    /// again takes about 20 ms, which made the fade skip a step (#752). The name is in the
    /// toolbar too: changing it, and whether it shows (Home shows none), laid the toolbar out
    /// again during the fade (#933). They swap at once, as a Mac toolbar does: an animation of
    /// their own would be cut short by the cover and the menus after them.
    let toolbarPresentation = LyricsPresentationState()
    /// What the menu bar reads (Show/Hide Lyrics, the items dimmed while they are open, #438)
    /// follows last, once the fade has played: the app's scenes and the menu bar rebuilding took
    /// two frames of 20-35 ms each (#752).
    let menuPresentation = LyricsPresentationState()
    /// How long the lyrics take to fade in or out.
    static let fadeSeconds = 0.22
    private var afterFade: Timer?
    /// Counts toggles, so a toggle before the fade's first frame starts only its own wait.
    private var fadeGeneration = 0

    /// Whether what changes while the lyrics fade has caught up with them opening or closing.
    var duringFadeIsSettled: Bool {
        chromePresentation.isPresented == isPresented
    }

    /// Opening and closing animate: the lyrics fade in over the page, and out to show it again.
    var isPresented: Bool {
        get { fadingTo ?? presentation.isPresented }
        set {
            guard newValue != isPresented else { return }
            guard let stage, stage.fade(shown: newValue) else {
                presentation.followsItsFrame = false
                present(newValue)
                return
            }
            fadingTo = newValue
            waitForInput()
            AfterThisFrame.run(ahead: true) { [weak self] in
                // Toggled again before the frame, the last one counts.
                guard let self, let shown = fadingTo else { return }
                presentation.followsItsFrame = true
                present(shown)
            }
        }
    }

    /// The built lyrics (#1289). ⌥⌘L's own frame only starts their fade, one layer's opacity;
    /// ``presentation`` follows right after that frame. The page under the lyrics, the lyrics' own
    /// views and the keyboard all follow that, about 15 ms of work in which nothing more could be
    /// seen: the fade begins at nothing.
    weak var stage: (any LyricsFadingStage)?
    /// Where the lyrics fade to while ``presentation`` hasn't followed yet.
    private var fadingTo: Bool?

    private func present(_ presented: Bool) {
        fadingTo = nil
        // Toggled twice within one frame, the views have nothing to hear. The keyboard and the page may
        // have moved in between all the same: ⌘F closes the lyrics and puts Search on at once (#1393).
        if presented != presentation.isPresented {
            withAnimation(.easeOut(duration: Self.fadeSeconds)) { presentation.isPresented = presented }
        }
        stage?.setActive(presented)
        scheduleFollowUps()
    }

    /// Watches for a key, click or scroll while the lyrics fade.
    private(set) var inputMonitor: Any?

    private func waitForInput() {
        guard inputMonitor == nil else { return }
        inputMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        ) { [weak self] event in
            MainActor.assumeIsolated { self?.moveTheKeyboard(for: event) ?? false } ? nil : event
        }
    }

    private func stopWaitingForInput() {
        if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
        inputMonitor = nil
    }

    /// The keyboard moves ahead of its turn when `event` needs it: into the opening lyrics for a key,
    /// back to the page, which is on again, for a key, click or scroll while they close. The event is
    /// sent once more after that, so everything that listens for it (the list's ⌘A) meets it as if the
    /// keyboard had been there all along.
    private func moveTheKeyboard(for event: NSEvent) -> Bool {
        let opening = isPresented
        // The opening lyrics have the pointer from the start.
        guard let stage, event.type == .keyDown || !opening, stage.needsTheKeyboardMoved(event) else { return false }
        stopWaitingForInput()
        // In the fade's first frame the views haven't heard of it yet.
        if let fadingTo { present(fadingTo) }
        if opening {
            stage.takeKeyboard()
        } else {
            coverPresentation.isPresented = false
            // The page's views take it in now, not in the next frame: the event would find them off.
            stage.window?.contentView?.layoutSubtreeIfNeeded()
            stage.giveKeyboardBack()
        }
        NSApp.postEvent(event, atStart: true)
        return true
    }

    /// Everything that frames the lyrics follows them in the frames after, one piece per frame
    /// (``AfterThisFrame``), so no frame of the fade takes longer than the display's refresh.
    private func scheduleFollowUps() {
        // Animated as before #752: the bar's Lyrics buttons change their tint with the fade.
        follow(chromePresentation, animated: true)
        afterFade?.invalidate()
        afterFade = nil
        fadeGeneration += 1
        let generation = fadeGeneration
        // The fade starts with the frame that shows the lyrics, 30-40 ms after the press: counted
        // from the press, the toolbar swapped during the fade's last two frames.
        MainRunLoop.afterThisFrame { [weak self] in
            guard let self, fadeGeneration == generation else { return }
            afterFade = scheduleAfterFade(Self.fadeSeconds) { [weak self] in
                guard let self else { return }
                afterFade = nil
                // Only for this toggle: if the lyrics toggle again before these frames,
                // its own fade is playing and its own wait brings them up to date.
                // First what you use next. Opening, the keyboard is in the lyrics before the
                // page that had it goes off.
                keyboardFollows(onlyFor: generation)
                follow(toolbarPresentation, onlyFor: generation)
                follow(coverPresentation, onlyFor: generation)
                follow(voiceOverPresentation, onlyFor: generation)
                follow(menuPresentation, onlyFor: generation)
                AfterThisFrame.run { [weak self] in
                    guard let self, generation == fadeGeneration, isPresented else { return }
                    stage?.takeKeyboardFromCoveredPage()
                }
            }
        }
    }

    /// Waits for the fade to play; the tests end it themselves.
    var scheduleAfterFade: (TimeInterval, @escaping @MainActor () -> Void) -> Timer? = { seconds, work in
        let timer = Timer(timeInterval: seconds, repeats: false) { _ in
            MainActor.assumeIsolated { work() }
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    /// The keyboard moves into the lyrics, or back to the page once that is on again.
    private func keyboardFollows(onlyFor generation: Int) {
        if !isPresented { follow(coverPresentation, onlyFor: generation) }
        AfterThisFrame.run { [weak self] in
            guard let self, generation == fadeGeneration else { return }
            stopWaitingForInput()
            if isPresented { stage?.takeKeyboard() } else { stage?.giveKeyboardBack() }
        }
    }

    /// Brings `state` up to date with the lyrics right after the next frame that can take it;
    /// with `generation`, only if the lyrics haven't toggled again since.
    private func follow(_ state: LyricsPresentationState, animated: Bool = false, onlyFor generation: Int? = nil) {
        AfterThisFrame.run { [weak self] in
            guard let self, generation.map({ $0 == self.fadeGeneration }) ?? true else { return }
            let presented = presentation.isPresented
            guard state.isPresented != presented else { return }
            if animated {
                withAnimation(.easeOut(duration: Self.fadeSeconds)) { state.isPresented = presented }
            } else {
                state.isPresented = presented
            }
        }
    }

    private(set) var playbackViewModel: PlaybackSessionViewModel?
    private(set) var queueViewModel: QueueViewModel?
    private(set) var lyricsModel: ImmersiveLyricsViewModel?
    private(set) var navigateToArtist: ((ArtistTapTarget) -> Void)?
    private(set) var navigateToAlbum: ((AlbumTapTarget, String, URL?) -> Void)?

    func attach(
        playback: PlaybackSessionViewModel,
        queue: QueueViewModel,
        lyrics: ImmersiveLyricsViewModel,
        navigateToArtist: @escaping (ArtistTapTarget) -> Void,
        navigateToAlbum: @escaping (AlbumTapTarget, String, URL?) -> Void
    ) {
        playbackViewModel = playback
        queueViewModel = queue
        lyricsModel = lyrics
        self.navigateToArtist = navigateToArtist
        self.navigateToAlbum = navigateToAlbum
    }

    func detach() {
        // Ahead of the closing, so the layer drops the lyrics' view when it hears of it.
        playbackViewModel = nil
        queueViewModel = nil
        lyricsModel = nil
        navigateToArtist = nil
        navigateToAlbum = nil
        stage?.setActive(false)
        stage?.giveKeyboardBack()
        stopWaitingForInput()
        stage = nil  // Nothing to fade: the lyrics' view goes.
        isPresented = false
    }

    /// Every page change closes the lyrics, mostly while they are closed already. Setting the
    /// same value again still re-rendered the window and rebuilt the menus, which made ⌘F to
    /// Search the slowest page change (#675), so only a real change is published.
    func dismiss() {
        if isPresented { isPresented = false }
    }

    /// Closes the lyrics because the page under them changed (⌘F, ⌘L, a sidebar row), or because it takes
    /// the keyboard (⌘F on the open Search page, #1384). The page is on from its next frame, not after
    /// the fade: Search puts the caret in its field, and a page that is off can't take it (#1363).
    func dismissForAnotherPage() {
        dismiss()
        if coverPresentation.isPresented { coverPresentation.isPresented = false }
    }

    /// Opens the lyrics only when there is a song to show them for: the one in the player bar,
    /// whichever service is on screen (#486).
    func setPresented(_ presented: Bool) {
        guard !presented || hasLyricsToShow, isPresented != presented else { return }
        isPresented = presented
    }

    /// What the bar's Lyrics button and View › Show Lyrics toggle.
    var presentedBinding: Binding<Bool> {
        Binding(
            get: { self.isPresented },
            set: { self.setPresented($0) }
        )
    }

    var hasLyricsToShow: Bool {
        guard let playbackViewModel else { return false }
        return playbackViewModel.audiblePlayer.currentLyricTrack != nil
    }
}

/// Renders ``ImmersiveLyricsView`` in the browser's main column, in place of the page that was
/// showing. The sidebar, the queue panel and the player bar stay where they are on every other
/// screen (#438); the backdrop runs up under the toolbar so the bar reads as part of the lyrics.
struct LyricsOverlayLayer: View {
    /// Whether the lyrics are open is not observed here (#1289): this body hands the hosting view a
    /// whole new root, and every environment value on it, which took about 9 ms for one flag. The
    /// lyrics follow the flag inside their own view, and the controller tells the container.
    let lyricsOverlay: LyricsOverlayController
    let keymapStore: CommandPaletteKeymapStore
    @EnvironmentObject private var settingsStore: SpotiglassSettingsStore
    @State private var keyboardFocus = LyricsKeyboardFocusProbe()
    /// Set a moment after the window shows (or when the lyrics first open, if sooner); from
    /// then on the lyrics stay built, so even the first ⌥⌘L only shows them (#674).
    @State private var isBuilt = false
    /// How much of the column's bottom the player bar covers. The lyrics run behind the bar
    /// (#474), and the column doesn't get the bar's safe area (the split view hosts it), so
    /// the browser measures the bar and hands its height in.
    let playerBarInset: CGFloat

    init(lyricsOverlay: LyricsOverlayController, keymapStore: CommandPaletteKeymapStore, playerBarInset: CGFloat = 0) {
        self.lyricsOverlay = lyricsOverlay
        self.keymapStore = keymapStore
        self.playerBarInset = playerBarInset
    }

    private static let buildDelay = Duration.seconds(1)

    /// The song and play-state changes the closed lyrics step out of the window for (#704): the
    /// on-screen player's, and the other service's, whose song they show while it is the one you
    /// hear (``LyricsOverlayPlayerResolver``). Position-only changes aren't in either.
    static func songChanges(of onScreenPlayer: PlaybackSessionViewModel) -> AnyPublisher<Void, Never> {
        let own = onScreenPlayer.connectionStatePublisher.dropFirst().map { _ in () }
        guard let other = onScreenPlayer.otherServicePlayer else { return own.eraseToAnyPublisher() }
        return own.merge(with: other.connectionStatePublisher.dropFirst().map { _ in () }).eraseToAnyPublisher()
    }

    var body: some View {
        #if DEBUG
            let _ = ViewBodyTally.record("LyricsOverlayLayer")
        #endif
        ZStack {
            // The container, its hosting view and the lyrics in it are built once, closed, and
            // stay: building them on ⌥⌘L held back the lyrics' first frame (#674). Closed, the
            // lyrics are paused and the container is hidden, so it takes no clicks, keys or
            // VoiceOver.
            if isBuilt || lyricsOverlay.isPresented,
                let playback = lyricsOverlay.playbackViewModel,
                let queue = lyricsOverlay.queueViewModel,
                let lyrics = lyricsOverlay.lyricsModel,
                let navigateArtist = lyricsOverlay.navigateToArtist,
                let navigateAlbum = lyricsOverlay.navigateToAlbum
            {
                LyricsOverlayFocusContainer(
                    content: LyricsOverlayContent(
                        presentation: lyricsOverlay.presentation,
                        onScreenPlayer: playback,
                        queueViewModel: queue,
                        lyricsModel: lyrics,
                        navigateToArtist: navigateArtist,
                        navigateToAlbum: navigateAlbum,
                        onDismiss: { lyricsOverlay.dismiss() }
                    )
                    .environmentObject(settingsStore)
                    .environment(\.locale, settingsStore.appLocale)
                    .environment(\.spotiglassLocale, settingsStore.appLocale)
                    .waxTypography(settingsStore)
                    // Its own hosting view: the look is handed down like the language, not left to
                    // SwiftUI carrying the window's environment across (#1205).
                    .modifier(WaxLookEnvironment(settingsStore: settingsStore))
                    .environment(\.lyricsKeyboardFocus, keyboardFocus)
                    .safeAreaPadding(.bottom, playerBarInset),
                    isActive: lyricsOverlay.isPresented,
                    keymapStore: keymapStore,
                    keyboardFocus: keyboardFocus,
                    songChanges: Self.songChanges(of: playback),
                    overlay: lyricsOverlay
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The lines scroll unclipped for the edge fade; without this they would draw past the
        // column's edges (#438). The column runs behind the player bar, so the backdrop reaches
        // the window's bottom edge and the lines fade out above the bar (#474).
        .clipped()
        .ignoresSafeArea(.container, edges: .top)
        .onReceive(lyricsOverlay.presentation.$isPresented) { presented in
            if presented {
                if !isBuilt { isBuilt = true }
            } else if isBuilt, lyricsOverlay.lyricsModel == nil {
                isBuilt = false  // Signed out or detached: the lyrics' view goes with its models.
            }
        }
        // Built a moment after the window shows rather than with it, so the window's own first
        // frame doesn't wait for lyrics nobody asked for yet.
        .task {
            guard lyricsOverlay.buildsLyricsAhead else { return }
            // try?: it only throws when cancelled, because the layer left the window.
            try? await Task.sleep(for: Self.buildDelay)
            if !Task.isCancelled, !isBuilt { isBuilt = true }
        }
    }
}

/// What the lyrics' hosting view shows. Once built, the lyrics stay built: closed, they are
/// invisible and paused (``EnvironmentValues/lyricsAreShowing``), and opening only shows them
/// again. Building them, every line, their text and the views inside, was most of the lyrics'
/// first frame, 50-70 ms where the budget is 50 (#674). Their fade is the container's
/// (``LyricsOverlayFocusContainerView``), not set here (#1289).
struct LyricsOverlayContent: View {
    @ObservedObject var presentation: LyricsPresentationState
    let onScreenPlayer: PlaybackSessionViewModel
    let queueViewModel: QueueViewModel
    let lyricsModel: ImmersiveLyricsViewModel
    let navigateToArtist: (ArtistTapTarget) -> Void
    let navigateToAlbum: (AlbumTapTarget, String, URL?) -> Void
    let onDismiss: () -> Void

    var body: some View {
        let isShowing = presentation.isPresented
        LyricsOverlayPlayerResolver(
            onScreenPlayer: onScreenPlayer,
            queueViewModel: queueViewModel,
            lyricsModel: lyricsModel,
            navigateToArtist: navigateToArtist,
            navigateToAlbum: navigateToAlbum,
            onDismiss: onDismiss
        )
        .modifier(LyricsFollowSongOnceShown(isShowing: isShowing, isShown: presentation.followsItsFrame))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Sets ``EnvironmentValues/lyricsAreShowing``, whether the built lyrics follow the song.
/// Closing stops them once they have faded out. Opening starts them right after the frame that
/// shows them: in ⌥⌘L's own frame, catching up with the song (the current line, every line's style around it,
/// the scroll to it) took 20-30 ms at the full window size and pushed that frame past 50 ms
/// (#870). The lyrics fade in from nothing, so the frame they spend on their last position
/// can't be seen.
struct LyricsFollowSongOnceShown: ViewModifier {
    let isShowing: Bool
    /// Whether the frame that shows them has been drawn already, so they can start at once.
    var isShown = false

    @State private var followsSong = false
    @State private var catchingUp = LyricsCatchingUp()
    /// Counts opens and closes, so a close before the frame after an open ends wins.
    @State private var change = 0

    func body(content: Content) -> some View {
        content
            .environment(\.lyricsAreShowing, followsSong)
            .environment(\.lyricsCatchingUp, catchingUp)
            .environment(\.lyricsTakeInput, isShowing)
            // Appearing open (built by ⌥⌘L, or put back in the window by it after a skip, #704)
            // is an open too: the lyrics follow the song from the frame after it.
            .onAppear { follow(isShowing) }
            .onChange(of: isShowing) { _, showing in follow(showing) }
    }

    private func follow(_ showing: Bool) {
        change += 1
        guard showing else {
            stopOnceFadedOut(change)
            return
        }
        // Opened again while they still faded out, they go on from where they were.
        let steps = [LyricsFollowHold.scrollAndLoading, .loading, .keyboard].filter {
            !followsSong || $0 < catchingUp.hold
        }
        // The keyboard moving into their list updates every view of the window, 12-16 ms (#1363).
        let open = change
        onceFaded {
            guard change == open else { return }
            // Ahead of the keyboard: a line that started during the fade shows now.
            catchingUp.holdsPosition = false
            if catchingUp.hold != .nothing { release(to: .nothing) }
        }
        guard isShown, let first = steps.first else { return catchUp(steps, for: change) }
        release(to: first)
        catchUp(Array(steps.dropFirst()), for: change)
    }

    /// Fading out, the lyrics only stay on their line (#1411). They stop after the fade: that took 12-17 ms in
    /// its second frame (#1289).
    private func stopOnceFadedOut(_ close: Int) {
        guard followsSong else { return }
        catchingUp.holdsPosition = true
        onceFaded {
            guard change == close else { return }
            followsSong = false
            catchingUp.hold = .scrollAndLoading
            catchingUp.holdsPosition = false
        }
    }

    private func onceFaded(_ work: @escaping @MainActor () -> Void) {
        let timer = Timer(timeInterval: LyricsOverlayController.fadeSeconds, repeats: false) { _ in
            MainActor.assumeIsolated { AfterThisFrame.run(work) }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    /// At once, not gliding: every line on its way from the song's last position to this one ran springs
    /// through the whole fade (#1289).
    private func release(to next: LyricsFollowHold) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            catchingUp.hold = next
            followsSong = true
        }
    }

    /// First of what waits, while the lyrics are still nearly clear: one hold less at a time.
    private func catchUp(_ holds: [LyricsFollowHold], for open: Int) {
        guard let next = holds.first else { return }
        AfterThisFrame.run(ahead: true) {
            guard change == open else { return }
            // Following since an earlier step, the lines are at the song's position by now, and stay there
            // until the fade has played. Before that they'd stay where they were as they last closed.
            if followsSong { catchingUp.holdsPosition = true }
            release(to: next)
            catchUp(Array(holds.dropFirst()), for: open)
        }
    }
}

/// Shows the lyrics of the song in the player bar (``PlaybackSessionViewModel/audiblePlayer``,
/// #486): the on-screen player, or the other service's while its music is the one you hear,
/// playing or paused. The bar, View › Show Lyrics and the pop-out window follow the same player.
struct LyricsOverlayPlayerResolver: View {
    @ObservedObject var onScreenPlayer: PlaybackSessionViewModel
    let queueViewModel: QueueViewModel
    let lyricsModel: ImmersiveLyricsViewModel
    let navigateToArtist: (ArtistTapTarget) -> Void
    let navigateToAlbum: (AlbumTapTarget, String, URL?) -> Void
    let onDismiss: () -> Void

    var body: some View {
        let player = onScreenPlayer.audiblePlayer
        ImmersiveLyricsView(
            playbackViewModel: player,
            queueViewModel: queueViewModel,
            lyricsModel: lyricsModel,
            navigateToArtist: navigateToArtist,
            navigateToAlbum: navigateToAlbum,
            onDismiss: onDismiss,
            followsOtherService: player !== onScreenPlayer
        )
        .id(ObjectIdentifier(player))
    }
}
