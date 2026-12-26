import SwiftUI

// MARK: - Motion design constants

enum LyricsMotion {
    /// Long, organic spring that drives the scroll position. No overshoot, settles softly.
    static let centerSpring: Animation = .spring(response: 0.72, dampingFraction: 0.86)

    /// Fast, slightly bouncy spring for per-line styling transitions (font, opacity, scale).
    static let lineSpring: Animation = .spring(response: 0.42, dampingFraction: 0.78)

    /// Spring for the resume pill enter/exit.
    static let pillSpring: Animation = .spring(response: 0.46, dampingFraction: 0.82)

    /// Spring for lyrics-text-size changes — slightly longer to let typography settle.
    static let sizeSpring: Animation = .spring(response: 0.48, dampingFraction: 0.82)

    /// Quick spring for the lyrics following a timing hold's drag, line by line (#640).
    static let holdSpring: Animation = .spring(response: 0.22, dampingFraction: 0.9)

    /// Quick spring for a key that scrolls the lyrics (#1365).
    static let keyScrollSpring: Animation = .spring(response: 0.25, dampingFraction: 1)

    /// Engage/disengage state crossfade.
    static let engageSpring: Animation = .spring(response: 0.35, dampingFraction: 0.9)

    static func shouldAnimate(reduceMotion: Bool) -> Bool {
        !reduceMotion
    }

    static func animation(_ animation: Animation, reduceMotion: Bool) -> Animation? {
        shouldAnimate(reduceMotion: reduceMotion) ? animation : nil
    }
}

/// The semantic output of a lyrics scroll view, kept separate from SwiftUI's
/// realised container tree. Both scroll views render this model, so tests can
/// verify line order and emphasis without depending on OS-specific ViewInspector
/// traversal of `ScrollView`/`LazyVStack`.
struct LyricsScrollRenderModel: Equatable {
    struct Line: Equatable, Identifiable {
        let id: Int
        let text: String
        let distance: Int
        let seekPositionMs: Int?

        var isActive: Bool { distance == 0 }
    }

    let activeID: Int
    let lines: [Line]
    /// While the lyrics are held to fix their timing (#640): the shift letting go would save.
    /// The active line is then the held one, in the highlight.
    var holdShiftMs: Int?

    var isHolding: Bool { holdShiftMs != nil }

    /// The line held in the highlight and where the song is now, without any shift.
    struct Hold: Equatable {
        let lineID: Int
        let rawPositionMs: Int
    }

    static func timed(
        lines: [SyncedLyricLine],
        positionMs: Int,
        hold: Hold? = nil
    ) -> Self {
        let activeIndex = LrcLineParser.activeTimedLineIndex(positionMs: positionMs, lines: lines)
        let timedActiveID = lines.indices.contains(activeIndex) ? lines[activeIndex].id : (lines.first?.id ?? 0)
        let heldLine = hold.flatMap { hold in lines.first { $0.id == hold.lineID } }
        let activeID = heldLine?.id ?? timedActiveID
        let renderLines = lines.enumerated().map { _, line in
            Line(
                id: line.id,
                text: line.words,
                distance: line.id - activeID,
                seekPositionMs: line.startTimeMs
            )
        }
        // What letting go now would save: the held line starts at the song's position.
        let holdShiftMs = heldLine.flatMap { line in hold.map { line.startTimeMs - $0.rawPositionMs } }
        return Self(activeID: activeID, lines: renderLines, holdShiftMs: holdShiftMs)
    }

    static func plain(
        lines: [String],
        positionMs: Int,
        durationMs: Int?
    ) -> Self {
        let duration = max(durationMs ?? 1, 1)
        let activeIndex = LrcLineParser.activePlainLineIndex(
            positionMs: positionMs,
            durationMs: duration,
            lineCount: lines.count
        )
        let renderLines = lines.enumerated().map { index, text in
            Line(
                id: index,
                text: text,
                distance: index - activeIndex,
                seekPositionMs: nil
            )
        }
        return Self(activeID: activeIndex, lines: renderLines)
    }
}

enum ImmersiveLyricsReadyContentModel: Equatable {
    case instrumental
    case timed(LyricsScrollRenderModel)
    case plain(LyricsScrollRenderModel)

    static func renderModel(
        for lyrics: FetchedLyrics,
        positionMs: Int,
        trackDurationMs: Int?,
        hold: LyricsScrollRenderModel.Hold? = nil
    ) -> Self {
        switch lyrics {
        case .instrumental:
            .instrumental
        case .synced(let lines):
            .timed(.timed(lines: lines, positionMs: positionMs, hold: hold))
        case .unsyncedPlain(let lines):
            .plain(.plain(lines: lines, positionMs: positionMs, durationMs: trackDurationMs))
        }
    }
}

// MARK: - Keyboard focus

private struct LyricsListFocusKey: EnvironmentKey {
    static let defaultValue: FocusState<Bool>.Binding? = nil
}

extension EnvironmentValues {
    /// Where ``ImmersiveLyricsView`` puts keyboard focus when the lyrics open: the lyrics list
    /// itself, so VoiceOver starts at the lyrics (#438). The keys that scroll it come through
    /// ``LyricsKeyboardFocusProbe/scrollKeys`` (#1365).
    var lyricsListFocus: FocusState<Bool>.Binding? {
        get { self[LyricsListFocusKey.self] }
        set { self[LyricsListFocusKey.self] = newValue }
    }
}

private struct LyricsAreShowingKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// `false` while the lyrics in the main window are closed. They stay built under the page
    /// so they open within 50 ms (#674), and meanwhile they follow no playback position, load no
    /// lyrics or queue, start no timing hold and take no keyboard focus. The backdrop still loads
    /// each song's artwork, so it is there when they open. It turns `true` in the frame after the
    /// one that opens them (``LyricsFollowSongOnceShown``, #870).
    var lyricsAreShowing: Bool {
        get { self[LyricsAreShowingKey.self] }
        set { self[LyricsAreShowingKey.self] = newValue }
    }
}

/// What opened lyrics still hold back (#1289). Catching up all at once, every line's look around the
/// current line, the scroll to it, the keyboard and the lyrics' loading, took three or more passes that
/// shared a display refresh, 17-20 ms, and the lyrics' fade skipped a step. So each starts a refresh
/// after the one before (``LyricsFollowSongOnceShown``), what shows first.
enum LyricsFollowHold: Int, Comparable {
    case nothing
    /// The keyboard isn't in the lyrics yet.
    case keyboard
    /// They haven't looked whether there is something to load yet either.
    case loading
    /// The lines follow the song's position, but the list doesn't scroll to it yet either.
    case scrollAndLoading

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// What the opened lyrics still hold back now. An object, so only the views that wait for something
/// follow it: as an environment value, each step went through every line of the lyrics again, 6-7 ms
/// for the ones that change nothing you see (#1363).
@MainActor
@Observable
final class LyricsCatchingUp {
    var hold = LyricsFollowHold.scrollAndLoading
    /// While the lyrics fade, they stay at the song's position from its start (opening, the one they
    /// caught up with). Following it ran them every refresh, and a line starting in those 0.22 s
    /// changed the look of every line and slid the list, 18 ms in one refresh (#1411).
    var holdsPosition = false
}

extension EnvironmentValues {
    /// `nil` where the lyrics are there from the start (the pop-out): they hold back nothing.
    @Entry var lyricsCatchingUp: LyricsCatchingUp?
    /// `false` from the moment the lyrics start to close. They stop following the song once they have faded
    /// out (``lyricsAreShowing``), but the pointer and the keyboard are the page's again at once (#1289).
    @Entry var lyricsTakeInput = true
}

private struct LyricsListFocusModifier: ViewModifier {
    let focus: FocusState<Bool>.Binding?

    func body(content: Content) -> some View {
        if let focus {
            content
                .focusable()
                .focused(focus)
                .focusEffectDisabled()
        } else {
            content
        }
    }
}

// MARK: - Auto-center controller

/// Drives teleprompter-style auto-centering for the immersive lyrics scroll view.
///
/// While `isAutoCentering` is `true`, the scroll view locks the active line to the
/// vertical center. The first real user scroll gesture flips it to `false`, freezing
/// the view under the user's control. After `ImmersiveLyricsLayout.autoCenterResumeDelay`
/// of no further scroll-phase activity, it re-engages.
@MainActor
@Observable
final class LyricsAutoCenterController {
    var isAutoCentering: Bool = true
    private var idleTask: Task<Void, Never>?
    /// The idle wait runs on this clock (a test steps it).
    @ObservationIgnored private let clock: any PlaybackClock

    init(clock: (any PlaybackClock)? = nil) {
        #if DEBUG
            self.clock = clock ?? LyricsScrollTrace.clock ?? ContinuousClock()
        #else
            self.clock = clock ?? ContinuousClock()
        #endif
    }

    /// Called from `.onScrollPhaseChange` when the user is actively scrolling
    /// (tracking / interacting / decelerating). Hover events don't reach here.
    func noteUserScrollActivity() {
        isAutoCentering = false
        idleTask?.cancel()
        let deadline = clock.now.advanced(by: ImmersiveLyricsLayout.autoCenterResumeDelay)
        idleTask = Task { [weak self, clock] in
            try? await clock.sleep(until: deadline, tolerance: nil)
            guard !Task.isCancelled else { return }
            self?.isAutoCentering = true
        }
    }

    /// Tapped via the "Return to current line" pill — re-engages immediately.
    func engageImmediately() {
        idleTask?.cancel()
        idleTask = nil
        isAutoCentering = true
    }

    /// Counts the taps that ask for the current line: a line tapped to seek, or the pill.
    private(set) var returnsToLine = 0

    /// Follows the song again and scrolls to its line, from inside the list.
    func returnToLine() {
        engageImmediately()
        returnsToLine += 1
    }
}

/// Where the lyrics list is, for the keys that scroll it (#1365). Not observed: it changes with
/// every step of a scroll, and nothing is drawn from it.
@MainActor
final class LyricsKeyScroll {
    struct Geometry: Equatable {
        var offset: CGFloat = 0
        var visibleHeight: CGFloat = 0
        var contentHeight: CGFloat = 0
    }

    /// Where the list last said it is. A slow Mac can be behind with that, so the end of a glide
    /// brings its own (``rest(at:)``).
    var geometry = Geometry()
    /// Where the last key takes the list, until it is there: a held key goes on from there, not
    /// from wherever the list has got to.
    private(set) var glideTarget: CGFloat?
    /// The last key, until its glide starts, right after the frame that took it.
    private(set) var waitingKey: LyricsScrollKey?
    /// The list is gliding, whoever started it: a key or the next line of the song.
    var isAnimating = false {
        didSet { if isAnimating { isStarting = false } }
    }
    /// A key's glide is asked for and the list hasn't started to move.
    private(set) var isStarting = false

    /// A glide is under way, or asked for and about to start.
    var isGliding: Bool { isAnimating || (glideTarget != nil && waitingKey == nil) }

    /// The list goes somewhere else: whatever the last key started is over.
    func stop() {
        glideTarget = nil
        waitingKey = nil
        isStarting = false
    }

    /// Where the last key's glide has to end, with the lines as tall as they are now.
    private var wantedOffset: CGFloat? {
        guard let target = glideTarget else { return nil }
        let end = max(0, geometry.contentHeight - geometry.visibleHeight)
        return goesToTheEnd ? end : min(target, end)
    }

    /// How often a glide that ended short may still be started again.
    private var restarts = 0
    private var goesToTheEnd = false

    /// The list came to rest at `geometry`. Before a glide has started, that is the end of the one before it.
    /// Returns where the list still has to go: SwiftUI drops a glide when lines it draws on the way
    /// turn out taller or lower than it guessed, which left Home and End short in the pop-out (#1370).
    func rest(at geometry: Geometry) -> CGFloat? {
        self.geometry = geometry
        guard waitingKey == nil, let wanted = wantedOffset else { return nil }
        guard abs(wanted - geometry.offset) > 1, restarts > 0 else {
            glideTarget = nil
            return nil
        }
        restarts -= 1
        glideTarget = wanted
        return wanted
    }

    /// `key` takes the list to `target`; `true` when its glide still has to be started.
    func aim(at target: CGFloat, with key: LyricsScrollKey) -> Bool {
        defer { waitingKey = key }
        glideTarget = target
        goesToTheEnd = key == .bottom
        restarts = 3
        return waitingKey == nil
    }

    /// The key whose glide starts now, if the list hasn't gone somewhere else meanwhile.
    func takeWaitingKey() -> LyricsScrollKey? {
        defer { waitingKey = nil }
        return waitingKey
    }

    /// The last key's glide is asked for now. One under way only turns: that starts nothing.
    func askForGlide() {
        isStarting = !isAnimating
    }

    /// SwiftUI is done with a glide it was asked for. Now and then it drops one before the list moves, and
    /// no scroll phase says so. Returns where the list still has to go then.
    func glideDone() -> CGFloat? {
        guard isStarting else { return nil }
        isStarting = false
        return rest(at: geometry)
    }

    /// How far down the list `key` scrolls it; ↑ and ↓ move it by one `line`.
    func offset(after key: LyricsScrollKey, line: CGFloat) -> CGFloat {
        let from = glideTarget ?? geometry.offset
        let page = geometry.visibleHeight * ImmersiveLyricsLayout.keyScrollPageShare
        let wanted =
            switch key {
            case .lineUp: from - line
            case .lineDown: from + line
            case .pageUp: from - page
            case .pageDown: from + page
            case .top: CGFloat.zero
            case .bottom: CGFloat.infinity
            }
        return max(0, min(wanted, geometry.contentHeight - geometry.visibleHeight))
    }
}

extension LyricsKeyScroll.Geometry {
    fileprivate init(_ geometry: ScrollGeometry) {
        self.init(
            offset: geometry.contentOffset.y, visibleHeight: geometry.containerSize.height,
            contentHeight: geometry.contentSize.height)
    }
}

#if DEBUG
    /// What the lyrics' scrolling did, step by step, while a test listens (#1160): so a test can
    /// wait for the list to have handled a change, and a failure on CI says what the list did.
    @MainActor
    enum LyricsScrollTrace {
        /// The steps so far, or `nil` while nobody listens (the app itself never does).
        static var events: [String]?
        /// The clock lyrics hosted from now on wait on before they follow the song again.
        static var clock: (any PlaybackClock)?

        static func record(_ event: String) {
            events?.append(event)
        }
    }
#endif

// MARK: - Generic teleprompter scroll core

/// Shared scroll container that locks `activeID` to the vertical center while
/// `controller.isAutoCentering` is `true`, freezes under the user when they scroll,
/// and re-engages after the idle timeout.
///
/// Note: hover/cursor movement does NOT trigger `ScrollPhase` transitions, so it
/// will not disengage auto-centering. Only real scroll/drag gestures do.
struct ImmersiveLyricsScrollCore<ID: Hashable, Content: View>: View {
    let activeID: ID
    let reduceMotion: Bool
    let usesLyricsScrollEdgeFade: Bool
    /// From one line to the next: how far ↑ and ↓ scroll (#1365).
    let linePitch: CGFloat
    /// While the lyrics are held to fix their timing, the active line stays centred whatever
    /// the user scrolled before, and follows the drag quickly.
    var isHolding = false
    /// Content closure receives an `engageAutoCenter` callback so tappable
    /// lines inside can re-engage the auto-center on tap (mirrors what the
    /// "Return to current line" pill does), letting the scroll position
    /// follow the seek.
    @ViewBuilder var content: (_ engageAutoCenter: @escaping () -> Void) -> Content

    @State private var controller = LyricsAutoCenterController()
    @Environment(\.lyricsListFocus) private var listFocus

    var body: some View {
        scrollView
            .modifier(LyricsListFocusModifier(focus: listFocus))
            .modifier(
                LyricsAutoScroll(
                    activeID: activeID, reduceMotion: reduceMotion, linePitch: linePitch, isHolding: isHolding,
                    controller: controller))
    }

    @ViewBuilder
    private var scrollView: some View {
        let inner = ScrollView {
            // Half the view's height before the first line and after the last, so every line,
            // the first and last too, can sit in the middle where the current line is shown. A
            // timing hold's highlight stays there while the lyrics move under it (#640).
            VStack(spacing: 0) {
                Self.edgeRoom
                content { controller.returnToLine() }
                Self.edgeRoom
            }
        }
        if usesLyricsScrollEdgeFade {
            // Wider than the lyrics, so the timing highlight's box around a line isn't cut off.
            inner.mask {
                ImmersiveLyricsLayout.scrollEdgeFadeGradient
                    .padding(.horizontal, -SpotiglassDesign.spacingL)
            }
        } else {
            inner
        }
    }

    private static var edgeRoom: some View {
        Color.clear
            .containerRelativeFrame(.vertical) { length, _ in length / 2 }
            .accessibilityHidden(true)
    }
}

/// Keeps the current line of a lyrics list in the middle, and scrolls it with the keys (#1365). Apart from
/// the list, so scrolling doesn't run it again: a modifier's content stays as it is. In the list's own view,
/// the scroll to the current line as the lyrics open ran every line in its frame, 11-15 ms together (#1363),
/// and so did every key.
private struct LyricsAutoScroll<ID: Hashable>: ViewModifier {
    let activeID: ID
    let reduceMotion: Bool
    let linePitch: CGFloat
    let isHolding: Bool
    let controller: LyricsAutoCenterController

    @State private var position = ScrollPosition()
    /// From opening until the next line starts, a timing hold starts or the user scrolls (plain
    /// lyrics, whose line never changes, only the last two): the list and the room around its
    /// lines are still taking their real height, and each change moves the current line out of
    /// the middle again, so it is put back there at once (#644).
    @State private var isSettlingOpen = true
    @State private var keyScroll = LyricsKeyScroll()
    @Environment(\.lyricsKeyboardFocus) private var keyboardFocus
    @Environment(\.lyricsAreShowing) private var lyricsAreShowing
    @Environment(\.lyricsCatchingUp) private var catchingUp
    /// Whether the list scrolls with the song: open, and past the refreshes the lines catch up in.
    private var isShowing: Bool { lyricsAreShowing && (catchingUp?.hold ?? .nothing) <= .loading }

    func body(content: Content) -> some View {
        ZStack(alignment: .bottom) {
            content
                .scrollPosition($position, anchor: .center)
                // The sizes that move the lines under a fixed scroll position: the visible height,
                // and the height of the whole list, which changes as lines get their real size.
                .onScrollGeometryChange(for: CGFloat.self, of: \.containerSize.height) { _, _ in
                    resnapWhileOpening()
                }
                .onScrollGeometryChange(for: CGFloat.self, of: \.contentSize.height) { _, _ in
                    resnapWhileOpening()
                }
                .onScrollGeometryChange(for: LyricsKeyScroll.Geometry.self) {
                    .init($0)
                } action: { _, geometry in
                    keyScroll.geometry = geometry
                    // Without a glide the list is there at once, and no scroll phase says so.
                    if reduceMotion { keyScroll.stop() }
                }
                .onReceive(keyboardFocus?.scrollKeys ?? LyricsKeyboardFocusProbe.noScrollKeys) { scroll(by: $0) }
                .scrollClipDisabled()
                .onScrollPhaseChange { _, newPhase, context in
                    trace("scroll \(newPhase)")
                    keyScroll.isAnimating = newPhase == .animating
                    switch newPhase {
                    case .tracking, .interacting, .decelerating:
                        isSettlingOpen = false
                        keyScroll.stop()
                        controller.noteUserScrollActivity()
                    case .idle:
                        guard let target = keyScroll.rest(at: .init(context.geometry)) else {
                            trace("at rest")
                            break
                        }
                        trace("glides on to \(Int(target))")
                        glide { position.scrollTo(y: target) }
                    default:
                        break
                    }
                }
                .onAppear {
                    trace("appeared")
                    // First show: snap (no animation) so we don't see a long scroll-in.
                    isSettlingOpen = true
                    snapTo(activeID)
                }
                .onChange(of: activeID) { _, new in
                    trace("line \(new)")
                    // Not scrolling yet: the snap that starts it goes to the line of then.
                    guard isShowing else { return }
                    isSettlingOpen = false
                    guard controller.isAutoCentering || isHolding else { return }
                    centerOn(new, animated: !reduceMotion)
                }
                .onChange(of: isHolding) { _, _ in
                    // A hold moves the lines with its own quick glide; a snap would cut it.
                    isSettlingOpen = false
                    controller.engageImmediately()
                    centerOn(activeID, animated: !reduceMotion)
                }
                // The lyrics stay built while closed (#674); opened again, they start on the
                // current line, as they did when each open built them anew.
                .onChange(of: isShowing) { _, showing in
                    trace(showing ? "opened" : "closed")
                    guard showing else {
                        forgetPosition()
                        return
                    }
                    controller.engageImmediately()
                    isSettlingOpen = true
                    snapTo(activeID)
                }
                .onChange(of: controller.returnsToLine) {
                    centerOn(activeID, animated: !reduceMotion)
                }

            LyricsReturnToCurrentLine(controller: controller, reduceMotion: reduceMotion) { engaged in
                trace(engaged ? "follows the song" : "left where scrolled")
                guard engaged else { return }
                centerOn(activeID, animated: !reduceMotion)
            }
        }
    }

    /// A key scrolls as the wheel does: the lyrics stop following the song, and "Return to
    /// current line" shows (#1365). A timing hold keeps its line in the middle.
    private func scroll(by key: LyricsScrollKey) {
        guard isShowing, !isHolding else { return }
        trace("key \(key)")
        isSettlingOpen = false
        controller.noteUserScrollActivity()
        let target = keyScroll.offset(after: key, line: linePitch)
        let shown = keyScroll.geometry.offset
        let isGliding = keyScroll.isGliding
        // At rest at the end the key asks for: no glide would come, or end.
        if !isGliding, keyScroll.waitingKey == nil, abs(target - shown) < 0.5 { return }
        let startsGlide = keyScroll.aim(at: target, with: key)
        guard !reduceMotion else {
            _ = keyScroll.takeWaitingKey()
            withTransaction(Self.withoutMotion) { go(to: key) }
            return
        }
        // A glide under way only turns to the new target. A scroll without motion in between made
        // SwiftUI play the next one on what was left of the old spring: the list jumped there, or,
        // when that spring ended just then, fell back to where it had been.
        if isGliding {
            _ = keyScroll.takeWaitingKey()
            glide { go(to: key) }
            return
        }
        // SwiftUI moves the list one display refresh after a glide is asked for, so from rest the
        // first bit goes without one, in the key's own frame: it shows within 50 ms (#656).
        withTransaction(Self.withoutMotion) {
            position.scrollTo(y: shown + (target - shown) * ImmersiveLyricsLayout.keyScrollFirstShare)
        }
        guard startsGlide else { return }
        MainRunLoop.afterThisFrame {
            guard let key = keyScroll.takeWaitingKey() else { return }
            glide { go(to: key) }
        }
    }

    private func go(to key: LyricsScrollKey) {
        guard let target = keyScroll.glideTarget else { return }
        // The ends by edge: the list only guesses the height of lines it hasn't drawn yet.
        switch key {
        case .top: position.scrollTo(edge: .top)
        case .bottom: position.scrollTo(edge: .bottom)
        default: position.scrollTo(y: target)
        }
    }

    /// Asks for a key's glide, and asks again when it never starts.
    private func glide(_ scroll: @escaping () -> Void) {
        keyScroll.askForGlide()
        withAnimation(LyricsMotion.keyScrollSpring, completionCriteria: .removed, scroll) {
            // On a slow Mac this can come before the scroll phase of a glide that does start. That mostly has
            // come after this frame, and asking for the same place once more changes nothing.
            MainRunLoop.afterThisFrame {
                guard let target = keyScroll.glideDone() else { return }
                trace("never started, asks for \(Int(target)) again")
                glide { position.scrollTo(y: target) }
            }
        }
    }

    private static var withoutMotion: Transaction {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        return transaction
    }

    private func centerOn(_ id: ID, animated: Bool) {
        keyScroll.stop()
        if animated {
            withAnimation(isHolding ? LyricsMotion.holdSpring : LyricsMotion.centerSpring) {
                position.scrollTo(id: id, anchor: .center)
            }
        } else {
            snapTo(id)
        }
    }

    /// Scrolls without motion. It asks even when the line is the one the list already holds as
    /// its position: after a layout change that line can be anywhere (#644). On CI a reopen's
    /// snap sometimes didn't move the list, most likely because SwiftUI skipped that unchanged
    /// request, so a close lets go of the position first (`forgetPosition()`, #1160).
    private func snapTo(_ id: ID) {
        keyScroll.stop()
        trace("snap to \(id) from \(position.viewID.map { "\($0)" } ?? "none")")
        withTransaction(Self.withoutMotion) {
            position.scrollTo(id: id, anchor: .center)
        }
    }

    /// Closed, the list lets go of the line it holds as its position, without moving. Opened
    /// again, the snap to the current line is then always a new position, as on the first open,
    /// even when the list was scrolled some way that didn't update the position (#1160).
    private func forgetPosition() {
        withTransaction(Self.withoutMotion) {
            position = ScrollPosition()
        }
    }

    private func trace(_ event: @autoclosure () -> String) {
        #if DEBUG
            // Only built while a test listens.
            if LyricsScrollTrace.events != nil { LyricsScrollTrace.record(event()) }
        #endif
    }

    private func resnapWhileOpening() {
        guard isShowing, isSettlingOpen, controller.isAutoCentering else { return }
        snapTo(activeID)
    }
}

/// "Return to current line", while the lyrics are left where they were scrolled.
private struct LyricsReturnToCurrentLine: View {
    let controller: LyricsAutoCenterController
    let reduceMotion: Bool
    /// Called when the lyrics start or stop following the song.
    let followsSong: (Bool) -> Void

    /// Shows a moment after the scroll that brings it up: building the button took part of the
    /// frame that shows a key's first bit of scrolling, which then missed the 50 ms (#1365).
    @State private var isOffered = false

    var body: some View {
        ZStack {
            if isOffered {
                LyricsReturnToCurrentLinePill { controller.returnToLine() }
                    .padding(.bottom, ImmersiveLyricsLayout.resumePillBottomInset)
                    .transition(transition)
            }
        }
        .onChange(of: controller.isAutoCentering) { _, engaged in
            followsSong(engaged)
            if engaged {
                isOffered = false
            } else {
                AfterThisFrame.run { isOffered = !controller.isAutoCentering }
            }
        }
        #if DEBUG
            .onChange(of: isOffered) { _, offered in
                LyricsScrollTrace.record(offered ? "offers the way back" : "no way back needed")
            }
        #endif
        .animation(
            LyricsMotion.animation(LyricsMotion.engageSpring, reduceMotion: reduceMotion),
            value: isOffered
        )
    }

    private var transition: AnyTransition {
        guard LyricsMotion.shouldAnimate(reduceMotion: reduceMotion) else { return .identity }
        return .asymmetric(
            insertion: .scale(scale: 0.85, anchor: .bottom)
                .combined(with: .opacity)
                .combined(with: .offset(y: SpotiglassDesign.spacingS)),
            removal: .scale(scale: 0.9, anchor: .bottom)
                .combined(with: .opacity)
                .combined(with: .offset(y: SpotiglassDesign.spacingXS))
        )
    }
}

// MARK: - Timed lyrics

/// Compared by what it shows (#1289): a new position comes 60 times a second and changes the lines only
/// when the next one starts, or the hold's label. Every line ran again for each, about 6 ms a refresh.
struct ImmersiveLyricsTimedLyricsScrollView: View, Equatable {
    let renderModel: LyricsScrollRenderModel
    let maxHeight: CGFloat
    let reduceMotion: Bool
    let usesLyricsScrollEdgeFade: Bool
    let lyricsTextSize: LyricsTextMetrics
    /// The song `onSeek` seeks in: another one with the same lines has its own timing.
    let songID: String?
    /// Called with `startTimeMs` of the tapped line. When non-nil, lines
    /// become tappable buttons that seek playback there.
    var onSeek: ((Int) -> Void)? = nil

    /// The hold label's width, kept for the whole list: each line step moves the label to the
    /// next line with the same text, which then needs no measuring and laying out again (#879).
    @State private var holdLabelWidth: CGFloat = 0

    init(
        renderModel: LyricsScrollRenderModel,
        maxHeight: CGFloat,
        reduceMotion: Bool,
        usesLyricsScrollEdgeFade: Bool,
        lyricsTextSize: LyricsTextMetrics,
        songID: String? = nil,
        onSeek: ((Int) -> Void)? = nil
    ) {
        self.renderModel = renderModel
        self.maxHeight = maxHeight
        self.reduceMotion = reduceMotion
        self.usesLyricsScrollEdgeFade = usesLyricsScrollEdgeFade
        self.lyricsTextSize = lyricsTextSize
        self.songID = songID
        self.onSeek = onSeek
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.renderModel == rhs.renderModel && lhs.maxHeight == rhs.maxHeight && lhs.reduceMotion == rhs.reduceMotion
            && lhs.usesLyricsScrollEdgeFade == rhs.usesLyricsScrollEdgeFade
            && lhs.lyricsTextSize == rhs.lyricsTextSize && lhs.songID == rhs.songID
            && (lhs.onSeek == nil) == (rhs.onSeek == nil)
    }

    var body: some View {
        #if DEBUG
            let _ = ViewBodyTally.record("ImmersiveLyricsTimedLyricsScrollView:\(songID ?? "-")")
        #endif
        ImmersiveLyricsScrollCore(
            activeID: renderModel.activeID,
            reduceMotion: reduceMotion,
            usesLyricsScrollEdgeFade: usesLyricsScrollEdgeFade,
            linePitch: lyricsTextSize.timedLinePitch,
            isHolding: renderModel.isHolding
        ) { engageAutoCenter in
            LazyVStack(alignment: .leading, spacing: lyricsTextSize.timedLineSpacing) {
                ForEach(renderModel.lines) { line in
                    lyricLine(line, engageAutoCenter: engageAutoCenter)
                        #if DEBUG
                            // A line built anew, as opposed to restyled (#879).
                            .onAppear { ViewBodyTally.record("LyricsLine.appeared:\(line.id)") }
                        #endif
                        .modifier(
                            LyricsTimingHighlight(
                                shiftMs: line.isActive ? renderModel.holdShiftMs : nil,
                                labelWidth: holdLabelWidth,
                                measuredLabelWidth: { holdLabelWidth = $0 }
                            )
                        )
                        .id(line.id)
                }
            }
            .scrollTargetLayout()
            .animation(reduceMotion ? nil : LyricsMotion.lineSpring, value: renderModel.activeID)
            .animation(reduceMotion ? nil : LyricsMotion.sizeSpring, value: lyricsTextSize)
        }
        .frame(maxWidth: .infinity, maxHeight: maxHeight, alignment: .leading)
    }

    private func lyricLine(
        _ line: LyricsScrollRenderModel.Line,
        engageAutoCenter: @escaping () -> Void
    ) -> some View {
        TappableLyricLine(
            isActive: line.isActive,
            reduceMotion: reduceMotion,
            onTap: onSeek.flatMap { seek in
                line.seekPositionMs.map { seekPositionMs in
                    {
                        seek(seekPositionMs)
                        engageAutoCenter()
                    }
                }
            }
        ) {
            ImmersiveLyricsLineText(
                line.text,
                distance: line.distance,
                size: lyricsTextSize,
                reduceMotion: reduceMotion
            )
        }
    }
}

/// The fixed highlight around the held line during a timing hold, with how far the timing
/// has moved (#640).
struct LyricsTimingHighlight: ViewModifier {
    /// Set on the held line only.
    let shiftMs: Int?
    /// The label's width, kept clear at the end of the line so a long line wraps before it.
    let labelWidth: CGFloat
    /// Called with the label's width when it is measured anew.
    let measuredLabelWidth: (CGFloat) -> Void

    /// How far the box reaches past the line on each side. The lyrics leave at least this much
    /// room beside them, in the main window and the pop-out.
    static let boxOverhang = SpotiglassDesign.spacingS

    /// The box around the held line, here and in the pop-out's strip (#643).
    static var box: some View {
        RoundedRectangle(cornerRadius: SpotiglassDesign.spacingS, style: .continuous)
            .fill(.white.opacity(0.14))
            .overlay {
                RoundedRectangle(cornerRadius: SpotiglassDesign.spacingS, style: .continuous)
                    .strokeBorder(.white.opacity(0.22), lineWidth: 1)
            }
    }

    /// One shape for held and other lines alike: a line the highlight reaches or leaves keeps its
    /// views (its button, hover region and text) and only gains or loses the box and label. An
    /// `if` around `content` would make each of the two lines a new view on every line step of a
    /// hold, built again from scratch (#879).
    func body(content: Content) -> some View {
        let label = shiftMs.map(LyricsTimingHold.label(forShiftMs:))
        // The box is drawn around the line without changing its height.
        content
            .padding(.trailing, label == nil ? 0 : labelWidth + SpotiglassDesign.spacingS)
            .overlay(alignment: .trailing) {
                if let label {
                    Text(label)
                        .waxFont(.callout.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, SpotiglassDesign.spacingS)
                        .padding(.vertical, SpotiglassDesign.spacingXS)
                        .background(.black.opacity(0.55), in: Capsule())
                        .fixedSize()
                        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width in
                            if labelWidth != width { measuredLabelWidth(width) }
                        }
                }
            }
            .background {
                if label != nil {
                    Self.box
                        .padding(.vertical, -SpotiglassDesign.spacingS)
                        .padding(.horizontal, -Self.boxOverhang)
                }
            }
            .accessibilityValue(label.map { Text($0) } ?? Text(verbatim: ""))
    }
}

// MARK: - Plain (unsynced) lyrics

/// Compared by what it shows, like the timed lyrics (#1289).
struct ImmersiveLyricsPlainLyricsScrollView: View, Equatable {
    let renderModel: LyricsScrollRenderModel
    let maxHeight: CGFloat
    let reduceMotion: Bool
    let usesLyricsScrollEdgeFade: Bool
    let lyricsTextSize: LyricsTextMetrics

    init(
        renderModel: LyricsScrollRenderModel,
        maxHeight: CGFloat,
        reduceMotion: Bool,
        usesLyricsScrollEdgeFade: Bool,
        lyricsTextSize: LyricsTextMetrics
    ) {
        self.renderModel = renderModel
        self.maxHeight = maxHeight
        self.reduceMotion = reduceMotion
        self.usesLyricsScrollEdgeFade = usesLyricsScrollEdgeFade
        self.lyricsTextSize = lyricsTextSize
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.renderModel == rhs.renderModel && lhs.maxHeight == rhs.maxHeight && lhs.reduceMotion == rhs.reduceMotion
            && lhs.usesLyricsScrollEdgeFade == rhs.usesLyricsScrollEdgeFade
            && lhs.lyricsTextSize == rhs.lyricsTextSize
    }

    var body: some View {
        ImmersiveLyricsScrollCore(
            activeID: renderModel.activeID,
            reduceMotion: reduceMotion,
            usesLyricsScrollEdgeFade: usesLyricsScrollEdgeFade,
            linePitch: lyricsTextSize.plainLinePitch
        ) { _ in
            // Plain unsynced lyrics have no per-line timestamp to seek to, so
            // they're not tappable and don't need the engageAutoCenter hook.
            LazyVStack(alignment: .leading, spacing: lyricsTextSize.plainLineSpacing) {
                ForEach(renderModel.lines) { line in
                    ImmersiveLyricsLineText(
                        line.text,
                        distance: line.distance,
                        size: lyricsTextSize,
                        reduceMotion: reduceMotion
                    )
                    .id(line.id)
                }
            }
            .scrollTargetLayout()
            .animation(reduceMotion ? nil : LyricsMotion.lineSpring, value: renderModel.activeID)
            .animation(reduceMotion ? nil : LyricsMotion.sizeSpring, value: lyricsTextSize)
        }
        .frame(maxWidth: .infinity, maxHeight: maxHeight, alignment: .leading)
    }
}

// MARK: - Line text

/// A lyric line styled by its `distance` (in lines) from the currently active line.
///
/// `distance == 0` is the active line: full white, bold, slight glow, scale 1.0.
/// As `|distance|` grows, the line fades, blurs, and shrinks subtly — Apple-Music-style.
struct ImmersiveLyricsLineText: View {
    let text: String
    let distance: Int
    let size: LyricsTextMetrics
    let reduceMotion: Bool

    init(_ text: String, distance: Int, size: LyricsTextMetrics, reduceMotion: Bool = false) {
        self.text = text
        self.distance = distance
        self.size = size
        self.reduceMotion = reduceMotion
    }

    private var isActive: Bool { distance == 0 }

    /// Continuous distance, capped so very-far lines don't visually disappear entirely.
    private var clampedDistance: CGFloat {
        min(CGFloat(abs(distance)), 6)
    }

    private var opacity: Double {
        // 0 -> 1.0, 1 -> 0.62, 2 -> 0.45, 3 -> 0.34, 4 -> 0.28, 5 -> 0.24, 6 -> 0.22
        let d = clampedDistance
        if d == 0 { return 1.0 }
        return max(0.22, 0.78 * pow(0.72, Double(d - 1)) + 0.22)
    }

    private var scale: CGFloat {
        // 0 -> 1.0, 1 -> 0.985, 2 -> 0.97, 3 -> 0.955, capped at ~0.93
        max(0.93, 1.0 - clampedDistance * 0.015)
    }

    private var blurRadius: CGFloat {
        // Active is crisp; lines fall off softly.
        min(clampedDistance * 0.45, 2.0)
    }

    private var fontSize: CGFloat {
        isActive ? size.activeFontSize : size.inactiveFontSize
    }

    private var font: WaxFontSpec {
        .system(size: fontSize, weight: isActive ? .semibold : .regular)
    }

    var body: some View {
        Text(text)
            .waxFont(font)
            // The fade by distance is the line's opacity rather than its text colour: a new colour
            // is new text content, which `.interpolate` below redraws glyph by glyph on every line
            // a step moves. Only the two lines whose font changes need that (#879). For white
            // text the two look the same.
            .foregroundStyle(.white)
            .blur(radius: blurRadius)
            .opacity(opacity)
            .scaleEffect(scale, anchor: .leading)
            // Soft white halo around the active line — disappears smoothly for non-active lines.
            .shadow(
                color: .white.opacity(isActive ? 0.18 : 0),
                radius: isActive ? size.activeGlowRadius : 0,
                x: 0,
                y: 0
            )
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentTransition(reduceMotion ? .identity : .interpolate)
            .animation(
                LyricsMotion.animation(LyricsMotion.lineSpring, reduceMotion: reduceMotion),
                value: distance
            )
            .animation(
                LyricsMotion.animation(LyricsMotion.lineSpring, reduceMotion: reduceMotion),
                value: isActive
            )
            .animation(
                LyricsMotion.animation(LyricsMotion.sizeSpring, reduceMotion: reduceMotion),
                value: size
            )
    }
}

// MARK: - Tappable line wrapper for click-to-seek

/// Wraps a lyric line in an interactive button when an `onTap` action is
/// provided. Press = scale only (no glow), release springs back with a
/// subtle overshoot, hover lifts brightness on non-active lines and shows
/// the link cursor.
///
/// When `onTap` is nil (e.g., unsynced plain lyrics with no per-line
/// timestamp), the content is rendered without any button wrapper so
/// there's zero interaction overhead.
struct TappableLyricLine<Content: View>: View {
    let isActive: Bool
    let reduceMotion: Bool
    let onTap: (() -> Void)?
    @ViewBuilder var content: () -> Content

    @State private var isHovered = false

    var body: some View {
        if let onTap = onTap {
            Button(action: onTap) {
                content()
                    // Subtle brightness lift on hover so the line feels
                    // reachable. Active line is already at peak luminance so
                    // no extra lift — just the cursor cue.
                    .brightness(isHovered && !isActive ? 0.08 : 0)
                    .animation(
                        reduceMotion ? nil : .easeOut(duration: 0.12),
                        value: isHovered
                    )
            }
            .buttonStyle(TappableLyricButtonStyle(reduceMotion: reduceMotion))
            .pointerStyle(.link)
            .onHover { isHovered = $0 }
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(Text(SpotiglassL10n.string("lyrics.jumpToLineHint")))
        } else {
            content()
        }
    }
}

/// Press-driven animation for tappable lyric lines. The spring's low damping
/// fraction (0.62) is what produces the ~1.02 release overshoot the design
/// calls for, without needing an explicit two-stage withAnimation chain.
private struct TappableLyricButtonStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0, anchor: .leading)
            .animation(
                reduceMotion
                    ? nil
                    : .spring(response: 0.32, dampingFraction: 0.62),
                value: configuration.isPressed
            )
    }
}

// MARK: - "Return to current line" pill

struct LyricsReturnToCurrentLinePill: View {
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var iconPulse = false

    var body: some View {
        Button(action: action) {
            if LyricsMotion.shouldAnimate(reduceMotion: reduceMotion) {
                Label(SpotiglassL10n.string("lyrics.returnToLine"), systemImage: "scope")
                    .labelStyle(.titleAndIcon)
                    .symbolEffect(.pulse, options: .repeating, value: iconPulse)
                    .foregroundStyle(.white)
            } else {
                Label(SpotiglassL10n.string("lyrics.returnToLine"), systemImage: "scope")
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(.white)
            }
        }
        .buttonStyle(.spotiglassGlass)
        // Dark glass under the white title: the lyrics sit on darkened artwork in either appearance (#1202).
        .environment(\.colorScheme, .dark)
        .onAppear {
            if LyricsMotion.shouldAnimate(reduceMotion: reduceMotion) {
                iconPulse.toggle()
            }
        }
        .accessibilityLabel(SpotiglassL10n.string("lyrics.returnToLine"))
    }
}
