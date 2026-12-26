import AppKit
import Combine
import SwiftUI
import XCTest

@testable import Spotiglass

/// #1365: ↑, ↓, Page Up, Page Down, Home and End scroll the open lyrics. The keys are the
/// keyboard's own, sent to the window; the lyrics are the main window's, in their focus container,
/// or the pop-out's (#1370).
@MainActor
final class LyricsKeyboardScrollTests: XCTestCase {
    override func tearDown() {
        LyricsPopOutWindow.hidesWhenClosed = false
        LyricsScrollTrace.events = nil
        LyricsScrollTrace.clock = nil
        ViewTestHost.tearDownAll()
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
        let rests = await AppKitTestSupport.settle(until: { LyricsScrollTrace.events?.contains("at rest") == true })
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

    func testTheKeysScrollThePopOutsLyrics() async throws {
        let popOut = try await openPopOut()
        try await assertEachKeyScrolls(popOut)
    }

    /// The pop-out keeps its views when it closes. Closed while a key still glides, now and then the
    /// lyrics went on with that glide when it opened again: they were left where the key had put them,
    /// and the next key waited behind it instead of moving them in its own frame (#1409). SwiftUI only
    /// does it sometimes, so this also checks what rules it out: each opening has a new list.
    func testThePopOutOpensOnTheCurrentLineAfterClosingDuringAGlide() async throws {
        LyricsPopOutWindow.hidesWhenClosed = true
        let popOut = try await openPopOut()
        for round in 1...3 {
            LyricsScrollTrace.events = []
            try popOut.press(.up)
            let glides = await AppKitTestSupport.settle(
                until: {
                    LyricsScrollTrace.events?.contains("scroll animating") == true
                }, timeout: 3)
            XCTAssertTrue(glides, "round \(round) started no glide: \(LyricsScrollTrace.events ?? [])")
            let closed = try XCTUnwrap(popOut.list)
            await popOut.closeAndOpen()
            XCTAssertFalse(popOut.list === closed, "round \(round) shows the list that was gliding again")
            await assertLineThirty(popOut, isBelowTheMiddleBy: 0, "round \(round), opened")
            await AppKitTestSupport.settle(passes: 5)

            func oneFrame() { AppKitTestSupport.settle(passes: 1) }
            let before = popOut.top
            LyricsScrollTrace.events = []
            try popOut.press(.up)
            oneFrame()
            XCTAssertLessThan(
                popOut.top, before, "round \(round): ↑ waited for a glide: \(LyricsScrollTrace.events ?? [])")
            await assertScrolls(popOut, "↑") { abs($0 - (before - Self.line)) < 1 }
            await assertLineThirty(popOut, isBelowTheMiddleBy: Self.line, "round \(round), after ↑")
            let rests = await AppKitTestSupport.settle(until: {
                LyricsScrollTrace.events?.contains("at rest") == true
            })
            XCTAssertTrue(rests, "round \(round): the glide never ended")
        }
    }

    /// Opening the pop-out again built its lyrics list in the frames after the window showed, so the lyrics
    /// were first drawn at the top of the song and only then on the current line (#1418). The list is
    /// built when the window closes, and the opening's first frame has it on the line the song got to.
    func testThePopOutsLyricsAreOnTheCurrentLineInTheFirstFrameThatOpensIt() async throws {
        LyricsPopOutWindow.hidesWhenClosed = true
        let popOut = try await openPopOut()
        let content = popOut.window.contentView
        let lineThirty = popOut.top
        await popOut.close()
        XCTAssertFalse(popOut.window.isVisible)
        XCTAssertTrue(popOut.window.contentView === content, "closing took the views out of the window")
        let built = try XCTUnwrap(popOut.list, "no lyrics are ready for the next opening")

        // The song goes on while the window is closed; its lyrics don't follow.
        LyricsScrollTrace.events = []
        popOut.play(line: 32)
        await AppKitTestSupport.settle(passes: 5)
        XCTAssertEqual(LyricsScrollTrace.events?.filter { $0.contains("scroll animating") }, [])

        XCTAssertTrue(LyricsPopOutWindow.reopen())
        func oneFrame() { AppKitTestSupport.settle(passes: 1) }
        oneFrame()
        XCTAssertTrue(popOut.window.isVisible)
        XCTAssertTrue(popOut.list === built, "opening built the lyrics again")
        XCTAssertGreaterThan(
            popOut.top, lineThirty + Self.line, "opened on an old line: \(LyricsScrollTrace.events ?? [])")
        let first = popOut.top
        await AppKitTestSupport.settle(passes: 10)
        XCTAssertEqual(popOut.top, first, accuracy: 1, "the lyrics moved after the first frame")
        XCTAssertFalse(LyricsPopOutWindow.reopen(), "an open pop-out only comes forward")
    }

    /// The Window menu's own Lyrics item is SwiftUI's: it orders the closed window in by itself. The
    /// lyrics follow the song again then too (#1418).
    func testThePopOutRunsAgainWhenSomethingElseShowsItsWindow() async throws {
        LyricsPopOutWindow.hidesWhenClosed = true
        let popOut = try await openPopOut()
        let lineThirty = popOut.top
        await popOut.close()
        XCTAssertFalse(LyricsPopOutOpening.shared.isOpen)
        popOut.play(line: 32)
        await AppKitTestSupport.settle(passes: 5)
        popOut.window.orderFront(nil)
        XCTAssertTrue(LyricsPopOutOpening.shared.isOpen, "the window shows with its views still standing still")
        let onLine = await AppKitTestSupport.settle(until: { popOut.top > lineThirty + Self.line }, timeout: 3)
        XCTAssertTrue(onLine, "opened on an old line: \(LyricsScrollTrace.events ?? [])")
    }

    /// The strip and the medium size show no list: the keys leave the hidden one alone.
    func testTheKeysLeaveThePopOutsHiddenLyricsAlone() async throws {
        let popOut = try await openPopOut()
        LyricsScrollTrace.events = []
        for size in [LyricsPopOutSize.slim, .medium] {
            LyricsPopOutSizeStore.shared.size = size
            await AppKitTestSupport.settle(passes: 5)
            for key in Key.allCases { try popOut.press(key) }
            await AppKitTestSupport.settle(passes: 5)
        }
        // Back with the lyrics, the next key is the first one they take.
        LyricsPopOutSizeStore.shared.size = .lyrics
        let back = await AppKitTestSupport.settle(until: {
            LyricsScrollTrace.events?.last?.hasPrefix("snap to") == true && popOut.top > 0
        })
        XCTAssertTrue(back, "the lyrics never came back on the current line: \(LyricsScrollTrace.events ?? [])")
        await AppKitTestSupport.settle(passes: 5)
        try popOut.press(.home)
        await assertScrolls(popOut, "Home") { abs($0) < 1 }
        XCTAssertEqual(LyricsScrollTrace.events?.filter { $0.hasPrefix("key") }, ["key top"])
    }

    /// An arrow key you gave to a command of the pop-out stays that command, also while it is held.
    func testAnArrowKeyBoundToPlayPauseDoesNotScrollThePopOut() async throws {
        let keymap = CommandPaletteKeymapStore(settingsStore: try ViewTestHost.makeSettingsStore())
        let popOut = try await openPopOut(keymap: keymap)
        XCTAssertNil(LyricsPopOutTransport.commandID(for: try popOut.event(.down, down: true), keymapStore: keymap))
        try keymap.setBinding(
            commandID: CommandPaletteCommandID.togglePlayback, shortcut: try CommandShortcut(keystroke: "down"),
            replaceConflicting: true)
        LyricsScrollTrace.events = []
        try popOut.press(.down)
        NSApp.sendEvent(try popOut.event(.down, down: true, isARepeat: true))
        try popOut.press(.up)
        await AppKitTestSupport.settle(passes: 5)
        XCTAssertEqual(LyricsScrollTrace.events?.filter { $0.hasPrefix("key") }, ["key lineUp"])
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

    /// A glide that ends short goes on, to the end's new place too, but not forever (#1370).
    func testAGlideThatEndsShortGoesOnAtMostThreeTimes() {
        let scroll = LyricsKeyScroll()
        scroll.geometry = .init(offset: 1_000, visibleHeight: 500, contentHeight: 5_000)

        XCTAssertTrue(scroll.aim(at: 4_500, with: .bottom))
        XCTAssertNil(scroll.rest(at: scroll.geometry), "its glide hasn't started: this was the end of the one before")
        XCTAssertEqual(scroll.takeWaitingKey(), .bottom)
        let short = LyricsKeyScroll.Geometry(offset: 3_000, visibleHeight: 500, contentHeight: 5_200)
        for _ in 0..<3 { XCTAssertEqual(scroll.rest(at: short), 4_700, "End follows the lines' new height") }
        XCTAssertNil(scroll.rest(at: short), "it goes on at most three times")
        XCTAssertNil(scroll.glideTarget)

        _ = scroll.aim(at: 1_200, with: .lineDown)
        _ = scroll.takeWaitingKey()
        XCTAssertEqual(scroll.rest(at: short), 1_200, "the next key may go on again")
        let there = LyricsKeyScroll.Geometry(offset: 1_200, visibleHeight: 500, contentHeight: 5_200)
        XCTAssertNil(scroll.rest(at: there), "it is there")

        _ = scroll.aim(at: 1_400, with: .lineDown)
        _ = scroll.takeWaitingKey()
        scroll.stop()
        XCTAssertNil(scroll.rest(at: there), "the wheel took over")
    }

    /// The list can come to rest before it says where it moved to. What counts is where it stopped: sent on
    /// to where it already is, it would drop the glide of the next key.
    func testAGlideIsOverWhereTheListStopsNotWhereItLastSaidItWas() {
        let scroll = LyricsKeyScroll()
        scroll.geometry = .init(offset: 1_000, visibleHeight: 500, contentHeight: 5_000)
        _ = scroll.aim(at: 0, with: .top)
        _ = scroll.takeWaitingKey()
        XCTAssertTrue(scroll.isGliding)
        scroll.geometry.offset = 40
        XCTAssertNil(scroll.rest(at: .init(offset: 0, visibleHeight: 500, contentHeight: 5_000)))
        XCTAssertFalse(scroll.isGliding)
        XCTAssertEqual(scroll.geometry.offset, 0, "the next key goes from where the list is")
    }

    /// On a slow Mac, SwiftUI now and then drops a glide before the list moves. No scroll phase says so.
    func testAGlideThatNeverStartsIsAskedForAgain() {
        let scroll = LyricsKeyScroll()
        scroll.geometry = .init(offset: 46, visibleHeight: 500, contentHeight: 5_000)
        _ = scroll.aim(at: 457, with: .pageDown)
        _ = scroll.takeWaitingKey()
        scroll.askForGlide()
        XCTAssertEqual(scroll.glideDone(), 457)
        XCTAssertNil(scroll.glideDone(), "asked for once per glide")

        scroll.askForGlide()
        scroll.isAnimating = true
        XCTAssertNil(scroll.glideDone(), "it started: its scroll phase says how it ends")
        scroll.askForGlide()
        XCTAssertNil(scroll.glideDone(), "a key turned it")

        scroll.isAnimating = false
        scroll.askForGlide()
        scroll.stop()
        XCTAssertNil(scroll.glideDone(), "the wheel took over")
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

    fileprivate enum Key: UInt16, CaseIterable {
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

    private func openPopOut(keymap: CommandPaletteKeymapStore? = nil) async throws -> HostedPopOut {
        LyricsScrollTrace.clock = ManualPlaybackClock()
        let sizes = LyricsPopOutSizeStore.shared
        let size = sizes.size
        addTeardownBlock { @MainActor in sizes.size = size }
        let popOut = try HostedPopOut(keymap: keymap)
        let ready = await AppKitTestSupport.settle(until: {
            popOut.top > 0 && LyricsPopOutWindow.isPopOut(popOut.window)
        })
        XCTAssertTrue(ready, "the pop-out never opened on the current line")
        await AppKitTestSupport.settle(passes: 5)
        return popOut
    }

    private func assertTheKeysScroll(
        _ lyrics: HostedLyrics, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let ready = await AppKitTestSupport.settle(until: { lyrics.top > 0 && lyrics.container.hasKeyboardFocus })
        XCTAssertTrue(ready, "the keyboard isn't in the lyrics", file: file, line: line)
        await AppKitTestSupport.settle(passes: 5)
        try await assertEachKeyScrolls(lyrics, file: file, line: line)
    }

    private func assertEachKeyScrolls(
        _ lyrics: some KeyScrolledLyrics, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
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
        let rests = await AppKitTestSupport.settle(until: { LyricsScrollTrace.events?.contains("at rest") == true })
        XCTAssertTrue(rests, "the glide never ended", file: file, line: line)
        let events = LyricsScrollTrace.events ?? []
        XCTAssertEqual(events.filter { $0 == "scroll idle" }.count, 1, "\(events)", file: file, line: line)
        XCTAssertLessThan(abs(lyrics.top), 1, "Home didn't stay at the top", file: file, line: line)
    }

    /// Where the current line is in the list, not how far the list is scrolled: that also counts the
    /// lines above, whose height a lazy list only guesses until it has drawn them. With the line exactly
    /// in the middle, two openings of the same window were 18 pt apart.
    private func assertLineThirty(
        _ lyrics: some KeyScrolledLyrics, isBelowTheMiddleBy distance: CGFloat, _ when: String,
        file: StaticString = #filePath, line: UInt = #line
    ) async {
        var measured: CGFloat?
        let isThere = await AppKitTestSupport.settle(
            until: {
                measured = lyrics.distanceBelowTheMiddle(of: "Line 30")
                return measured.map { abs($0 - distance) < 1 } ?? false
            }, timeout: 3)
        XCTAssertTrue(
            isThere,
            "\(when): line 30 is \(measured.map { "\($0)" } ?? "not") below the middle, not \(distance): "
                + "\(LyricsScrollTrace.events ?? [])", file: file, line: line)
    }

    private func assertScrolls(
        _ lyrics: some KeyScrolledLyrics, _ key: String, file: StaticString = #filePath, line: UInt = #line,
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
private final class HostedLyrics: KeyScrolledLyrics {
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
        let track = Self.pause(playback, uri: trackURI)
        let model = Self.lyrics()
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

    var root: NSView? { container }

    func press(_ key: LyricsKeyboardScrollTests.Key) throws {
        window.sendEvent(try event(key, down: true))
        window.sendEvent(try event(key, down: false))
    }
}

/// The pop-out with the same lyrics, in its real size. They glide whatever Reduce Motion says, too.
@MainActor
private final class HostedPopOut: KeyScrolledLyrics {
    let window: NSWindow
    private let playback: PlaybackSessionViewModel
    private let trackURI = "spotify:track:keys-\(UUID().uuidString)"

    init(keymap: CommandPaletteKeymapStore?) throws {
        let playback = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: MockPlaybackAPI(), webCommander: MockWebPlaybackCommander()))
        self.playback = playback
        Self.pause(playback, uri: trackURI)
        let model = Self.lyrics()
        LyricsPopOutSizeStore.shared.size = .lyrics
        let settings = try ViewTestHost.makeSettingsStore()
        let room = LyricsPopOutWindow.roomSize
        let controller = ViewTestHost.host(
            LyricsPopOutView(
                player: playback,
                keymapStore: keymap ?? CommandPaletteKeymapStore(settingsStore: settings),
                makeLyricsModel: { model }
            )
            .environmentObject(settings)
            .environment(\._accessibilityReduceMotion, false),
            size: room, takesClicks: true)
        window = try XCTUnwrap(controller.view.window)
        controller.sizingOptions = []
        window.setContentSize(room)
    }

    var root: NSView? { window.contentView }

    /// As ⌘W or its menu closes it: the window hides and keeps its views (#1418).
    func close() async {
        window.close()
        await AppKitTestSupport.settle(passes: 5)
    }

    func closeAndOpen() async {
        await close()
        XCTAssertTrue(LyricsPopOutWindow.reopen(), "there was no closed pop-out to open")
        await AppKitTestSupport.settle(passes: 5)
    }

    /// The song goes to `line`.
    func play(line: Int) {
        playback.handle(.stateChanged(Self.track(uri: trackURI, onLine: line), isPaused: true, nextTracks: []))
    }

    /// Through the app, where the pop-out's key monitor listens.
    func press(_ key: LyricsKeyboardScrollTests.Key) throws {
        NSApp.sendEvent(try event(key, down: true))
        NSApp.sendEvent(try event(key, down: false))
    }
}

@MainActor
private protocol KeyScrolledLyrics: AnyObject {
    var window: NSWindow { get }
    /// What the lyrics list is somewhere in.
    var root: NSView? { get }
    func press(_ key: LyricsKeyboardScrollTests.Key) throws
}

extension KeyScrolledLyrics {
    fileprivate static func track(uri: String, onLine line: Int) -> PlaybackNowPlaying {
        PlaybackNowPlaying(
            name: "Title", artists: ["Artist"], albumName: "Album", albumID: "album-1", albumArtURL: nil,
            durationMilliseconds: 180_000, positionMilliseconds: line * 3_000 + 500, uri: uri)
    }

    /// Line 30 of 60 of a paused song.
    @discardableResult
    fileprivate static func pause(
        _ playback: PlaybackSessionViewModel, uri: String = "spotify:track:keys-\(UUID().uuidString)"
    ) -> PlaybackNowPlaying {
        let track = track(uri: uri, onLine: 30)
        playback.handle(.ready(deviceID: "device-1"))
        playback.handle(.stateChanged(track, isPaused: true, nextTracks: []))
        return track
    }

    fileprivate static func lyrics() -> ImmersiveLyricsViewModel {
        let lines = (0..<60).map { SyncedLyricLine(id: $0, startTimeMs: $0 * 3_000, words: "Line \($0)") }
        return ImmersiveLyricsViewModel { _ in .synced(lines) }
    }

    /// The lyrics list: the tallest scroll view, next to the one of the song's details.
    fileprivate var list: NSScrollView? {
        func find(_ view: NSView) -> [NSScrollView] {
            ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(find)
        }
        return root.map(find)?.max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
    }

    fileprivate var top: CGFloat { list?.contentView.bounds.minY ?? 0 }
    /// How far below the middle of the list the middle of `text` shows, or `nil` while it isn't drawn.
    fileprivate func distanceBelowTheMiddle(of text: String) -> CGFloat? {
        guard let list, let primary = NSScreen.screens.first,
            let frame = AppKitTestSupport.accessibilityFrame(of: text, in: window)
        else { return nil }
        // AppKit counts from the bottom of the first screen, accessibility from its top.
        return frame.midY - (primary.frame.maxY - window.convertToScreen(list.convert(list.bounds, to: nil)).midY)
    }
    /// How far Page Up and Page Down go.
    fileprivate var pageStep: CGFloat {
        (list?.contentView.bounds.height ?? 0) * ImmersiveLyricsLayout.keyScrollPageShare
    }
    /// Where the list is at its end.
    fileprivate var lastTop: CGFloat {
        guard let list, let lines = list.documentView else { return 0 }
        return lines.frame.height - list.contentView.bounds.height
    }

    /// The keyboard's own key, addressed to this window.
    fileprivate func event(
        _ key: LyricsKeyboardScrollTests.Key, down: Bool, isARepeat: Bool = false
    ) throws -> NSEvent {
        let pressed = try XCTUnwrap(
            InteractionLatencyProbe.keyEvent(code: key.rawValue, [], arrow: true, keyDown: down))
        return try XCTUnwrap(
            NSEvent.keyEvent(
                with: pressed.type, location: .zero, modifierFlags: pressed.modifierFlags,
                timestamp: pressed.timestamp, windowNumber: window.windowNumber, context: nil,
                characters: pressed.characters ?? "",
                charactersIgnoringModifiers: pressed.charactersIgnoringModifiers ?? "",
                isARepeat: isARepeat, keyCode: key.rawValue))
    }
}
