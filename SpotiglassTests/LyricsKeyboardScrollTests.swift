import AppKit
import Combine
import SwiftUI
import XCTest

@testable import Spotiglass

/// #1365: ↑, ↓, Page Up, Page Down, Home and End scroll the open lyrics. The keys are the
/// keyboard's own, sent to the window; the lyrics are the main window's, in their focus container.
@MainActor
final class LyricsKeyboardScrollTests: XCTestCase {
    override func tearDown() {
        LyricsScrollTrace.events = nil
        LyricsScrollTrace.clock = nil
        ImmersiveLyricsViewModel.resetSharedStateForTesting()
        super.tearDown()
    }

    func testTheKeysScrollTheOpenLyrics() async throws {
        let lyrics = try await openLyrics()
        defer { lyrics.close() }
        let listHasTheKeyboard = await AppKitTestSupport.settle(until: {
            lyrics.container.hasKeyboardFocus && lyrics.window.firstResponder !== lyrics.container
        })
        XCTAssertTrue(listHasTheKeyboard, "the lyrics list never got the keyboard")
        try await assertTheKeysScroll(lyrics)
    }

    /// Closed and opened again before a frame, the list never sees the close: the keyboard stays
    /// on the container around it.
    func testTheKeysScrollLyricsOpenedAgainAtOnce() async throws {
        let lyrics = try await openLyrics()
        defer { lyrics.close() }
        lyrics.show(false)
        lyrics.show(true)
        try await assertTheKeysScroll(lyrics)
    }

    /// Fading out, the lyrics have given the keyboard back and still follow the song (#1289).
    func testTheKeysScrollLyricsOpenedAgainWhileTheyFadeOut() async throws {
        let lyrics = try await openLyrics()
        defer { lyrics.close() }
        lyrics.show(false)
        let gaveBack = await AppKitTestSupport.settle(until: { !lyrics.container.hasKeyboardFocus })
        XCTAssertTrue(gaveBack, "the closing lyrics kept the keyboard")
        lyrics.show(true)
        try await assertTheKeysScroll(lyrics)
    }

    func testTheKeysScrollLyricsOpenedAgainOnceTheyFadedOut() async throws {
        let lyrics = try await openLyrics()
        defer { lyrics.close() }
        LyricsScrollTrace.events = []
        lyrics.show(false)
        let closed = await AppKitTestSupport.settle(until: { LyricsScrollTrace.events?.contains("closed") == true })
        XCTAssertTrue(closed, "the list never took in the close")
        lyrics.show(true)
        let opened = await AppKitTestSupport.settle(until: { LyricsScrollTrace.events?.contains("opened") == true })
        XCTAssertTrue(opened, "the list never took in the open")
        try await assertTheKeysScroll(lyrics)
    }

    /// A held key goes on from where the last press is heading, not from wherever the glide is.
    func testPressesDuringAGlideAddUp() async throws {
        let lyrics = try await openLyrics()
        defer { lyrics.close() }
        let start = lyrics.top
        for _ in 0..<4 { try lyrics.press(.up) }
        await assertScrolls(lyrics, "four presses of ↑") {
            abs($0 - (start - 4 * Self.line)) < 1
        }
    }

    /// The first bit of the way shows in the frame that takes the key, not a display refresh later
    /// as a glide does.
    func testAKeyMovesTheListInItsOwnFrame() async throws {
        let lyrics = try await openLyrics()
        defer { lyrics.close() }
        func oneFrame() { AppKitTestSupport.settle(passes: 1) }
        let start = lyrics.top
        try lyrics.press(.up)
        oneFrame()
        XCTAssertLessThan(lyrics.top, start)
        XCTAssertGreaterThan(lyrics.top, start - Self.line, "the rest of the way glides")
        await assertScrolls(lyrics, "↑") { abs($0 - (start - Self.line)) < 1 }
    }

    /// A held key repeats while the list is gliding: each press turns it, and none of
    /// the way is lost.
    func testAHeldKeyAddsUpWhileTheListGlides() async throws {
        let lyrics = try await openLyrics()
        defer { lyrics.close() }
        for (key, direction) in [(Key.up, CGFloat(-1)), (.down, 1)] {
            LyricsScrollTrace.events = []
            let start = lyrics.top
            let presses = 8
            for press in 1...presses {
                let before = lyrics.top
                let way = abs(start + direction * CGFloat(press) * Self.line - before)
                try lyrics.press(key)
                guard press < presses else { break }
                // The next press comes once the glide has taken the list on from its first bit.
                let glides = await AppKitTestSupport.settle(until: {
                    abs(lyrics.top - before) > way * ImmersiveLyricsLayout.keyScrollFirstShare + 2
                })
                XCTAssertTrue(glides, "press \(press) started no glide: \(LyricsScrollTrace.events ?? [])")
            }
            await assertScrolls(lyrics, "\(presses) presses of \(key)") {
                abs($0 - (start + direction * CGFloat(presses) * Self.line)) < 1
            }
        }
    }

    /// A key pressed near the end of a glide turns that glide. A jump in between left the list
    /// where the jump had put it when the old glide ended just then.
    func testAKeyTurnsAGlideThatIsAboutToEnd() async throws {
        let lyrics = try await openLyrics()
        defer { lyrics.close() }
        let start = lyrics.top
        LyricsScrollTrace.events = []
        try lyrics.press(.pageUp)
        let nearlyThere = await AppKitTestSupport.settle(until: { lyrics.top < start - 0.7 * lyrics.pageStep })
        XCTAssertTrue(nearlyThere, "Page Up left the lyrics at \(lyrics.top)")
        try await assertHomeTurnsTheGlide(lyrics)
    }

    /// The same while the lyrics glide to the song's next line.
    func testAKeyTurnsTheGlideToTheNextLine() async throws {
        let lyrics = try await openLyrics()
        defer { lyrics.close() }
        let start = lyrics.top
        LyricsScrollTrace.events = []
        lyrics.play(line: 34)
        let glides = await AppKitTestSupport.settle(until: { lyrics.top > start + Self.line })
        XCTAssertTrue(glides, "the lyrics didn't follow the song: \(LyricsScrollTrace.events ?? [])")
        try await assertHomeTurnsTheGlide(lyrics)
    }

    /// Home at the very top starts nothing, so the next key still moves the list in its own frame.
    func testAKeyAfterOneThatHadNowhereToGoMovesInItsOwnFrame() async throws {
        let lyrics = try await openLyrics()
        defer { lyrics.close() }
        LyricsScrollTrace.events = []
        try lyrics.press(.home)
        await assertScrolls(lyrics, "Home") { abs($0) < 1 }
        let rests = await AppKitTestSupport.settle(until: { LyricsScrollTrace.events?.last == "scroll idle" })
        XCTAssertTrue(rests, "the glide to the top never ended: \(LyricsScrollTrace.events ?? [])")
        let top = lyrics.top
        try lyrics.press(.home)
        await AppKitTestSupport.settle(passes: 5)
        try lyrics.press(.down)
        func oneFrame() { AppKitTestSupport.settle(passes: 1) }
        oneFrame()
        XCTAssertGreaterThan(lyrics.top, top)
    }

    /// AppKit can offer a key to the views as a key equivalent before it is a key press.
    func testAKeyOfferedAsAKeyEquivalentScrollsToo() async throws {
        let lyrics = try await openLyrics()
        defer { lyrics.close() }
        XCTAssertTrue(lyrics.window.performKeyEquivalent(with: try lyrics.event(.home, down: true)))
        await assertScrolls(lyrics, "Home") { abs($0) < 1 }
    }

    func testAKeyWithAModifierIsAShortcutNotAScroll() throws {
        for modifier: NSEvent.ModifierFlags in [.command, .option, .control, .shift] {
            let event = try XCTUnwrap(
                InteractionLatencyProbe.keyEvent(code: Key.up.rawValue, modifier, arrow: true, keyDown: true))
            XCTAssertNil(LyricsScrollKey(event))
        }
    }

    /// ↑ and ↓ move by a line of the lyrics' text size.
    func testTheStepIsOneLineOfTheTextSize() {
        let scroll = LyricsKeyScroll()
        scroll.geometry = .init(offset: 1_000, visibleHeight: 500, contentHeight: 5_000)
        for size in [LyricsTextMetrics.small, .medium, .large, LyricsTextSize.large.metrics(scale: 3)] {
            XCTAssertEqual(scroll.offset(after: .lineUp, line: size.timedLinePitch), 1_000 - size.timedLinePitch)
            XCTAssertEqual(scroll.offset(after: .lineDown, line: size.plainLinePitch), 1_000 + size.plainLinePitch)
        }
    }

    /// With Reduce Motion the list jumps, and presses handled before it is laid out again add up.
    /// None of them builds the lines again: that made a key miss the 50 ms.
    func testPressesWithReduceMotionAddUp() async throws {
        LyricsScrollTrace.clock = ManualPlaybackClock()
        let probe = LyricsKeyboardFocusProbe()
        @MainActor final class Builds {
            var count = 0
            func add() { count += 1 }
        }
        let builds = Builds()
        let host = NSHostingView(
            rootView: ImmersiveLyricsScrollCore(
                activeID: 30, reduceMotion: true, usesLyricsScrollEdgeFade: false, linePitch: Self.line
            ) { _ in
                let _ = builds.add()
                VStack(spacing: 0) {
                    ForEach(0..<60, id: \.self) { Text("Line \($0)").frame(height: Self.line).id($0) }
                }
                .scrollTargetLayout()
            }
            .environment(\.lyricsKeyboardFocus, probe))
        let window = KeyOffscreenTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 500), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { AppKitTestSupport.closeWindowSafely(window) }
        func list(_ view: NSView) -> NSScrollView? {
            (view as? NSScrollView) ?? view.subviews.lazy.compactMap(list).first
        }
        var top: CGFloat { list(host)?.contentView.bounds.minY ?? 0 }
        let opened = await AppKitTestSupport.settle(until: { top > 0 })
        XCTAssertTrue(opened, "the list never went to its current line")
        await AppKitTestSupport.settle(passes: 5)

        LyricsScrollTrace.events = []
        builds.count = 0
        for presses in [3, 2] {
            let start = top
            for _ in 0..<presses { probe.scrollKeys.send(.lineUp) }
            let target = start - CGFloat(presses) * Self.line
            let arrived = await AppKitTestSupport.settle(until: { abs(top - target) < 1 }, timeout: 10)
            XCTAssertTrue(arrived, "\(presses) presses from \(start) left the list at \(top)")
        }
        XCTAssertEqual(LyricsScrollTrace.events?.contains("left where scrolled"), true)
        XCTAssertEqual(builds.count, 0, "the keys built the lines again")
    }

    // MARK: - Helpers

    /// A line at the default text size, which the hosted lyrics use.
    private static let line = LyricsTextMetrics.medium.timedLinePitch

    fileprivate enum Key: UInt16 {
        case up = 126
        case down = 125
        case pageUp = 116
        case pageDown = 121
        case home = 115
        case end = 119
    }

    private func openLyrics() async throws -> HostedLyrics {
        // A clock that stands still: the lyrics don't go back to the current line by themselves,
        // however slow the machine is between a key and its check.
        LyricsScrollTrace.clock = ManualPlaybackClock()
        let lyrics = try await HostedLyrics()
        lyrics.show(true)
        let ready = await AppKitTestSupport.settle(until: { lyrics.top > 0 && lyrics.container.hasKeyboardFocus })
        XCTAssertTrue(ready, "the lyrics never opened on the current line with the keyboard")
        await AppKitTestSupport.settle(passes: 5)
        return lyrics
    }

    private func assertTheKeysScroll(
        _ lyrics: HostedLyrics, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let ready = await AppKitTestSupport.settle(until: { lyrics.top > 0 && lyrics.container.hasKeyboardFocus })
        XCTAssertTrue(ready, "the keyboard isn't in the lyrics", file: file, line: line)
        await AppKitTestSupport.settle(passes: 5)
        LyricsScrollTrace.events = []
        let step = Self.line

        var start = lyrics.top
        try lyrics.press(.up)
        await assertScrolls(lyrics, "↑", file: file, line: line) { abs($0 - (start - step)) < 1 }
        XCTAssertEqual(
            LyricsScrollTrace.events?.contains("left where scrolled"), true,
            "the lyrics still follow the song after ↑", file: file, line: line)
        let offersReturn = await AppKitTestSupport.settle(until: {
            LyricsScrollTrace.events?.contains("offers the way back") == true
        })
        XCTAssertTrue(offersReturn, "\"Return to current line\" didn't show after ↑", file: file, line: line)

        start = lyrics.top
        try lyrics.press(.down)
        await assertScrolls(lyrics, "↓", file: file, line: line) { abs($0 - (start + step)) < 1 }
        start = lyrics.top
        try lyrics.press(.pageUp)
        await assertScrolls(lyrics, "Page Up", file: file, line: line) { $0 < start - 3 * step }
        try lyrics.press(.home)
        await assertScrolls(lyrics, "Home", file: file, line: line) { abs($0) < 1 }
        try lyrics.press(.pageDown)
        await assertScrolls(lyrics, "Page Down", file: file, line: line) { $0 > 3 * step }
        try lyrics.press(.end)
        await assertScrolls(lyrics, "End", file: file, line: line) { abs($0 - lyrics.lastTop) < 1 }
        XCTAssertEqual(
            LyricsScrollTrace.events?.contains("follows the song"), false,
            "the lyrics went back to the current line", file: file, line: line)
    }

    /// The list goes on to the top in one glide: it doesn't come to rest on the way.
    private func assertHomeTurnsTheGlide(
        _ lyrics: HostedLyrics, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        LyricsScrollTrace.events = []
        try lyrics.press(.home)
        await assertScrolls(lyrics, "Home", file: file, line: line) { abs($0) < 1 }
        let rests = await AppKitTestSupport.settle(until: { LyricsScrollTrace.events?.last == "scroll idle" })
        XCTAssertTrue(rests, "the glide never ended", file: file, line: line)
        let events = LyricsScrollTrace.events ?? []
        XCTAssertEqual(events.filter { $0 == "scroll idle" }.count, 1, "\(events)", file: file, line: line)
        XCTAssertLessThan(abs(lyrics.top), 1, "Home didn't stay at the top", file: file, line: line)
    }

    private func assertScrolls(
        _ lyrics: HostedLyrics, _ key: String, file: StaticString = #filePath, line: UInt = #line,
        to arrived: (CGFloat) -> Bool
    ) async {
        let scrolled = await AppKitTestSupport.settle(until: { arrived(lyrics.top) }, timeout: 10)
        XCTAssertTrue(
            scrolled, "\(key) left the lyrics at \(lyrics.top): \(LyricsScrollTrace.events ?? [])",
            file: file, line: line)
    }
}

/// The main window's lyrics on line 30 of 60 of a paused song, in their focus container. They glide
/// whatever the Mac's Reduce Motion setting says: GitHub's Macs have it on, and the lyrics jump there.
@MainActor
private final class HostedLyrics {
    let window: NSWindow
    let container: LyricsOverlayFocusContainerView<AnyView>
    private let controller = LyricsOverlayController()
    private let playback: PlaybackSessionViewModel
    private let trackURI = "spotify:track:keys-\(UUID().uuidString)"

    init() async throws {
        let keymapURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyrics-keys-\(UUID().uuidString).json")
        let settings = try ViewTestHost.makeSettingsStore()
        let api = MockPlaybackAPI()
        playback = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: api, webCommander: MockWebPlaybackCommander()))
        let queue = QueueViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: api),
            playbackSession: playback,
            pollIntervalNanoseconds: 60_000_000_000
        )
        let track = Self.track(uri: trackURI, onLine: 30)
        playback.handle(.ready(deviceID: "device-1"))
        playback.handle(.stateChanged(track, isPaused: true, nextTracks: []))
        let lines = (0..<60).map { SyncedLyricLine(id: $0, startTimeMs: $0 * 3_000, words: "Line \($0)") }
        let model = ImmersiveLyricsViewModel { _ in .synced(lines) }
        await model.load(track: track)
        let probe = LyricsKeyboardFocusProbe()
        container = LyricsOverlayFocusContainerView(
            content: AnyView(
                LyricsOverlayContent(
                    presentation: controller.presentation,
                    onScreenPlayer: playback,
                    queueViewModel: queue,
                    lyricsModel: model,
                    navigateToArtist: { _ in },
                    navigateToAlbum: { _, _, _ in },
                    onDismiss: {}
                )
                .environmentObject(settings)
                .environment(\.lyricsKeyboardFocus, probe)
                .environment(\._accessibilityReduceMotion, false)),
            isActive: false,
            keymapStore: CommandPaletteKeymapStore(fileURL: keymapURL), keyboardFocus: probe)
        controller.stage = container
        let size = NSRect(x: 0, y: 0, width: 960, height: 640)
        window = KeyOffscreenTestWindow(
            contentRect: size, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = NSView(frame: size)
        window.contentView = root
        container.frame = root.bounds
        root.addSubview(container)
        window.orderFront(nil)
        await AppKitTestSupport.settle()
    }

    private static func track(uri: String, onLine line: Int) -> PlaybackNowPlaying {
        PlaybackNowPlaying(
            name: "Title", artists: ["Artist"], albumName: "Album", albumID: "album-1", albumArtURL: nil,
            durationMilliseconds: 180_000, positionMilliseconds: line * 3_000 + 500, uri: uri)
    }

    /// The song goes to `line`.
    func play(line: Int) {
        playback.handle(.stateChanged(Self.track(uri: trackURI, onLine: line), isPaused: true, nextTracks: []))
    }

    /// Opens or closes them as ⌥⌘L does.
    func show(_ showing: Bool) { controller.isPresented = showing }

    func close() {
        container.deactivate()
        AppKitTestSupport.closeWindowSafely(window)
    }

    /// The lyrics list: the tallest scroll view, next to the one of the song's details.
    private var list: NSScrollView? {
        func find(_ view: NSView) -> [NSScrollView] {
            ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(find)
        }
        return find(container).max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
    }

    var top: CGFloat { list?.contentView.bounds.minY ?? 0 }
    /// How far Page Up and Page Down go.
    var pageStep: CGFloat {
        (list?.contentView.bounds.height ?? 0) * ImmersiveLyricsLayout.keyScrollPageShare
    }
    /// Where the list is at its end.
    var lastTop: CGFloat {
        guard let list, let lines = list.documentView else { return 0 }
        return lines.frame.height - list.contentView.bounds.height
    }

    func press(_ key: LyricsKeyboardScrollTests.Key) throws {
        window.sendEvent(try event(key, down: true))
        window.sendEvent(try event(key, down: false))
    }

    /// The keyboard's own key, addressed to this window.
    func event(_ key: LyricsKeyboardScrollTests.Key, down: Bool) throws -> NSEvent {
        let pressed = try XCTUnwrap(
            InteractionLatencyProbe.keyEvent(code: key.rawValue, [], arrow: true, keyDown: down))
        return try XCTUnwrap(
            NSEvent.keyEvent(
                with: pressed.type, location: .zero, modifierFlags: pressed.modifierFlags,
                timestamp: pressed.timestamp, windowNumber: window.windowNumber, context: nil,
                characters: pressed.characters ?? "",
                charactersIgnoringModifiers: pressed.charactersIgnoringModifiers ?? "",
                isARepeat: false, keyCode: key.rawValue))
    }
}
