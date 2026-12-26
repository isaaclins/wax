import AppKit
import Combine
import SwiftUI
import XCTest

@testable import Spotiglass

@MainActor
final class LyricsOverlayControllerTests: XCTestCase {
    private func keyDown(
        keyCode: UInt16,
        characters: String = "",
        modifiers: NSEvent.ModifierFlags = [],
        windowNumber: Int
    ) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        )!
    }

    override func tearDown() {
        ImmersiveLyricsViewModel.resetSharedStateForTesting()
        super.tearDown()
    }

    func testAttachDetachAndDismiss() async {
        let controller = LyricsOverlayController()
        let api = MockPlaybackAPI()
        let playback = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: api, webCommander: MockWebPlaybackCommander()))
        let queue = QueueViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: api),
            playbackSession: playback,
            pollIntervalNanoseconds: 60_000_000_000
        )
        let lyrics = ImmersiveLyricsViewModel { _ in .instrumental }

        controller.attach(
            playback: playback,
            queue: queue,
            lyrics: lyrics,
            navigateToArtist: { _ in },
            navigateToAlbum: { _, _, _ in }
        )
        XCTAssertNotNil(controller.playbackViewModel)
        XCTAssertNotNil(controller.queueViewModel)
        XCTAssertNotNil(controller.lyricsModel)

        controller.isPresented = true
        controller.dismiss()
        XCTAssertFalse(controller.isPresented)
        XCTAssertNotNil(controller.playbackViewModel)

        controller.detach()
        XCTAssertNil(controller.playbackViewModel)
        XCTAssertNil(controller.queueViewModel)
        XCTAssertNil(controller.lyricsModel)
        XCTAssertFalse(controller.isPresented)
    }

    /// ⌥⌘L's first frame shows the lyrics and hides the page; the player bar's Lyrics buttons
    /// follow in the next one, so they don't hold it back (#674). A toggle
    /// back within the same frame leaves them as they were.
    func testTheFrameAroundTheLyricsFollowsOneFrameLater() {
        let controller = LyricsOverlayController()
        var chromeChanges = 0
        let watch = controller.chromePresentation.objectWillChange.sink { chromeChanges += 1 }
        defer { watch.cancel() }

        controller.isPresented = true
        XCTAssertTrue(controller.presentation.isPresented)
        XCTAssertFalse(
            controller.chromePresentation.isPresented, "the frame around the lyrics changed in their own frame")
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: { controller.chromePresentation.isPresented }),
            "the frame around the lyrics never followed")
        XCTAssertEqual(chromeChanges, 1)

        controller.isPresented = false
        controller.isPresented = true
        AppKitTestSupport.settle()
        XCTAssertTrue(controller.chromePresentation.isPresented)
        XCTAssertEqual(
            chromeChanges, 1, "closing and opening again within one frame swapped the frame around the lyrics twice")
    }

    /// #1289: with the lyrics built, ⌥⌘L's own frame only starts their fade. The page, the lyrics'
    /// views and the keyboard, which follow ``LyricsOverlayController/presentation``, hear of it
    /// right after that frame. Closed and opened again within one frame, they hear nothing.
    func testTheBuiltLyricsStartToFadeBeforeAnyViewHearsOfIt() {
        let controller = LyricsOverlayController()
        let view = LyricsOverlayFocusContainerView(content: Text("Lyrics"), isActive: false)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView?.addSubview(view)
        controller.stage = view
        var heard: [Bool] = []
        let watch = controller.presentation.$isPresented.dropFirst().sink { heard.append($0) }
        defer { watch.cancel() }
        XCTAssertTrue(view.isHidden)

        controller.isPresented = true
        XCTAssertTrue(controller.isPresented)
        XCTAssertFalse(view.isHidden)
        XCTAssertEqual(view.alphaValue, 1)
        XCTAssertNotNil(view.layer?.animation(forKey: "lyricsFade"), "the lyrics never started to fade in")
        XCTAssertEqual(heard, [], "the page and the lyrics' views were updated in ⌥⌘L's own frame")
        XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { heard == [true] }), "the views never followed")

        controller.isPresented = false
        XCTAssertEqual(view.alphaValue, 0)
        controller.isPresented = true
        XCTAssertEqual(view.alphaValue, 1)
        AppKitTestSupport.settle()
        XCTAssertEqual(heard, [true], "a close and an open within one frame reached the views")

        controller.isPresented = false
        XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { view.isHidden }), "the closed lyrics stayed in reach")
        XCTAssertEqual(heard, [true, false])
    }

    /// #1289: while the lyrics still fade out, the pointer, the keyboard and VoiceOver are the page's.
    /// VoiceOver reads the page again once the fade has played, and never both.
    func testClosingLyricsAreOutOfReachWhileTheyFade() {
        let controller = LyricsOverlayController()
        let view = LyricsOverlayFocusContainerView(content: Color.black, isActive: false)
        view.frame = NSRect(x: 0, y: 0, width: 200, height: 100)
        let window = NSWindow(
            contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView?.addSubview(view)
        controller.stage = view
        let middle = NSPoint(x: 100, y: 50)

        controller.isPresented = true
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: { controller.voiceOverPresentation.isPresented }),
            "VoiceOver never left the covered page")
        XCTAssertNotNil(view.hitTest(middle))
        XCTAssertFalse(view.isAccessibilityHidden())

        controller.isPresented = false
        XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { !controller.presentation.isPresented }))
        XCTAssertFalse(view.isHidden, "the fade was cut off")
        XCTAssertNil(view.hitTest(middle), "the fading lyrics took a click from the page")
        XCTAssertTrue(view.isAccessibilityHidden(), "VoiceOver could still read the closed lyrics")
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: { !controller.voiceOverPresentation.isPresented }),
            "VoiceOver never got the page back")
    }

    /// #1289: opened again while they still fade out, the lyrics put the keyboard back in their list:
    /// closing had given it to the page, and the container around the list only swallows the keys.
    func testLyricsOpenedAgainDuringTheirFadeTakeTheKeyboardAgain() {
        let showing = LyricsShowing()
        var changes: [Bool] = []
        func lyrics(open: Bool) -> some View {
            LyricsShowingObserver(taskID: "song", showing: showing, changed: { changes.append(showing.isOn) }, load: {})
                .modifier(LyricsFollowSongOnceShown(isShowing: open))
        }
        let host = NSHostingView(rootView: lyrics(open: false))
        host.frame = NSRect(x: 0, y: 0, width: 100, height: 100)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        host.rootView = lyrics(open: true)
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: {
                host.layoutSubtreeIfNeeded()
                return showing.isOn
            }), "the opened lyrics never took the keyboard")

        changes = []
        host.rootView = lyrics(open: false)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(changes, [false], "closing lyrics held on to the keyboard through their fade")
        host.rootView = lyrics(open: true)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(changes, [false, true], "opened again mid-fade, the lyrics never asked for the keyboard")
    }

    /// Work left for after a frame runs one piece per frame. Opening the lyrics leaves the frame
    /// around them, the keyboard and the lyrics following the song for after its first frame; run
    /// together right after it they made the next frame about 37 ms, two refreshes, so the lyrics'
    /// 0.22 s fade skipped steps (#752). Core Animation commits each frame in a run loop observer
    /// at order 2,000,000: one commits between every two pieces.
    func testWorkLeftForAfterAFrameRunsOnePiecePerFrame() {
        var commits = 0
        let commitPoint = CFRunLoopObserverCreateWithHandler(
            kCFAllocatorDefault, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue, true,
            2_000_000
        ) { _, _ in commits += 1 }
        CFRunLoopAddObserver(CFRunLoopGetMain(), commitPoint, .commonModes)
        defer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), commitPoint, .commonModes) }

        var ranAfterCommit: [Int] = []
        for _ in 0..<3 { AfterThisFrame.run { ranAfterCommit.append(commits) } }
        XCTAssertTrue(ranAfterCommit.isEmpty, "work ran before the frame it was left for")
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: { ranAfterCommit.count == 3 }), "the work left for later never ran")
        XCTAssertEqual(
            Set(ranAfterCommit).count, 3, "two pieces of work ran after the same frame: \(ranAfterCommit)")
        XCTAssertEqual(ranAfterCommit, ranAfterCommit.sorted(), "the work ran out of order")
    }

    /// #1289: two short frames in one display refresh are one long frame for the fade, so the pieces
    /// wait two refreshes for each other. Work that can't wait its turn goes ahead of the rest.
    func testWorkLeftForAfterAFrameIsDisplayRefreshesApart() {
        let refresh = 1 / Double(max(NSScreen.main?.maximumFramesPerSecond ?? 60, 1))
        var ran: [(name: String, at: Double)] = []
        for name in ["first", "second"] { AfterThisFrame.run { ran.append((name, CACurrentMediaTime())) } }
        AfterThisFrame.run(ahead: true) { ran.append(("ahead", CACurrentMediaTime())) }
        XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { ran.count == 3 }), "the work left for later never ran")
        XCTAssertEqual(ran.map(\.name), ["ahead", "first", "second"])
        for (earlier, later) in zip(ran, ran.dropFirst()) {
            XCTAssertGreaterThanOrEqual(later.at - earlier.at, 2 * refresh, "two pieces shared a display refresh")
        }
    }

    /// #953: a test that opened or closed the lyrics and ended before their follow-ups ran left
    /// them in the after-frame queue, and the next test's own work, the lyrics taking the
    /// keyboard, waited behind them, one piece per frame, while its checks ran. The test bundle
    /// drops what a finished test left before the next one starts, so new work runs after the
    /// first frame, and nothing a finished test left runs at all.
    func testWorkAnEarlierTestLeftForAFrameDoesNotHoldUpTheNextTest() {
        var leftoversRan = 0
        for _ in 0..<20 { AfterThisFrame.run { leftoversRan += 1 } }

        TestLeftoversObserver.shared.testCaseWillStart(self)
        var ran = false
        AfterThisFrame.run { ran = true }
        AppKitTestSupport.settle(passes: 1)

        XCTAssertTrue(ran, "new work waited behind work an earlier test left")
        AppKitTestSupport.settle()
        XCTAssertEqual(leftoversRan, 0, "work a finished test left still ran")
    }

    /// What changes while the lyrics fade is light: the bar's Lyrics buttons. The toolbar laying out
    /// its items again (about 20 ms; the window's name is in it, so it waits too, #933), switching the
    /// covered page off or on again (10-15 ms, #1363) and the menu bar rebuilding (two frames of 20-35 ms) wait
    /// until the fade has played, in frames of their own, so no frame of the fade takes longer
    /// than the display's refresh (#752).
    func testTheToolbarCoverAndMenusFollowOnceTheFadeHasPlayed() {
        let controller = LyricsOverlayController()
        var order: [String] = []
        var watches: [AnyCancellable] = []
        for (name, state) in [
            ("chrome", controller.chromePresentation), ("cover", controller.coverPresentation),
            ("toolbar", controller.toolbarPresentation), ("menus", controller.menuPresentation),
        ] {
            watches.append(state.objectWillChange.sink { order.append(name) })
        }
        defer { for watch in watches { watch.cancel() } }
        func settled(_ presented: Bool) -> Bool {
            [
                controller.chromePresentation, controller.coverPresentation, controller.toolbarPresentation,
                controller.menuPresentation,
            ].allSatisfy { $0.isPresented == presented }
        }

        let opened = Date()
        controller.isPresented = true
        XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { settled(true) }), "opening never settled")
        XCTAssertGreaterThanOrEqual(
            Date().timeIntervalSince(opened), LyricsOverlayController.fadeSeconds,
            "the toolbar, the cover or the menus changed while the lyrics faded in")
        XCTAssertEqual(order, ["chrome", "toolbar", "cover", "menus"])

        order = []
        let closed = Date()
        controller.isPresented = false
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: { !controller.coverPresentation.isPresented }),
            "the page never came back")
        XCTAssertGreaterThanOrEqual(
            Date().timeIntervalSince(closed), LyricsOverlayController.fadeSeconds,
            "the page, the toolbar or the menus changed while the lyrics faded out")
        XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { settled(false) }), "closing never settled")
        XCTAssertEqual(order, ["chrome", "cover", "toolbar", "menus"], "the page has to come back first")
    }

    /// #1363: closing, the keyboard going back updates every view of the window, 13-16 ms, and landed
    /// in the lyrics' fade. It goes back once the fade has played, to a page that is on again.
    func testClosingGivesTheKeyboardBackOnceTheFadeHasPlayed() {
        let page = CoveredPage(keymapURL: makeCommandPaletteTestsTempSettingsURL())
        defer { page.tearDown() }
        page.openLyrics()

        page.controller.isPresented = false
        page.waitUntilFading()
        AppKitTestSupport.settle()
        XCTAssertFalse(page.window.firstResponder === page.responder, "the keyboard moved while the lyrics faded out")
        XCTAssertTrue(page.controller.coverPresentation.isPresented, "the page came back in the fade")

        page.endFade()
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: { page.window.firstResponder === page.responder }),
            "the page never got the keyboard back")
        XCTAssertFalse(page.controller.coverPresentation.isPresented, "the keyboard went back to a page that was off")
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: { page.container.isHidden }), "the closed lyrics stayed in reach")
    }

    /// #1363: a key for the page pressed while the lyrics still fade out isn't lost: the page comes
    /// back at once, with the keyboard, and the key reaches it, once.
    func testAKeyForThePageDuringTheClosingFadeReachesIt() {
        let page = CoveredPage(keymapURL: makeCommandPaletteTestsTempSettingsURL())
        defer { page.tearDown() }
        page.openLyrics()
        let commandJ = keyDown(
            keyCode: 38, characters: "j", modifiers: [.command], windowNumber: page.window.windowNumber)
        page.send(commandJ)
        XCTAssertEqual(page.presses, 0, "a shortcut of the page worked under the open lyrics")

        page.controller.isPresented = false
        XCTAssertTrue(page.controller.coverPresentation.isPresented)
        XCTAssertFalse(page.window.firstResponder === page.responder)

        // ⌥⌘L, Space and the others that work anywhere leave the page for after the fade.
        page.send(
            keyDown(
                keyCode: 37, characters: "l", modifiers: [.option, .command], windowNumber: page.window.windowNumber))
        XCTAssertTrue(page.controller.coverPresentation.isPresented, "⌥⌘L brought the page back in the fade")

        page.send(commandJ)
        XCTAssertFalse(page.controller.coverPresentation.isPresented)
        XCTAssertTrue(page.window.firstResponder === page.responder, "the page came back without the keyboard")
        XCTAssertEqual(page.presses, 1, "the page's shortcut has to run once")
        page.waitUntilFading()
        page.endFade()
        AppKitTestSupport.settle()
        XCTAssertEqual(page.presses, 1)

        // The same once the views have heard of the closing.
        page.openLyrics()
        page.controller.isPresented = false
        page.waitUntilFading()
        XCTAssertTrue(page.controller.coverPresentation.isPresented)
        page.send(commandJ)
        XCTAssertEqual(page.presses, 2)
        XCTAssertTrue(page.window.firstResponder === page.responder)
    }

    /// #1363: ⌘F with the lyrics open closes them, and Search takes the caret as it appears. The page
    /// coming back only after the fade would still be off then.
    func testAnotherPageIsOnAsSoonAsItClosesTheLyrics() {
        let page = CoveredPage(keymapURL: makeCommandPaletteTestsTempSettingsURL())
        defer { page.tearDown() }
        page.openLyrics()
        page.controller.dismissForAnotherPage()
        XCTAssertFalse(page.controller.isPresented)
        XCTAssertFalse(page.controller.coverPresentation.isPresented, "the new page was off as it appeared")

        // What the new page gave the keyboard to keeps it after the fade.
        let field = LyricsTestFirstResponderView(frame: NSRect(x: 0, y: 40, width: 100, height: 32))
        page.window.contentView?.addSubview(field)
        XCTAssertTrue(page.window.makeFirstResponder(field))
        page.waitUntilFading()
        page.endFade()
        XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { !page.controller.menuPresentation.isPresented }))
        XCTAssertTrue(page.window.firstResponder === field, "the closed lyrics took the keyboard from the new page")

        // With the lyrics closed already, a page change publishes nothing (#675).
        var changes = 0
        let watch = page.controller.coverPresentation.objectWillChange.sink { changes += 1 }
        defer { watch.cancel() }
        page.controller.dismissForAnotherPage()
        XCTAssertEqual(changes, 0)
    }

    /// #1363: the keyboard moving into the opening lyrics is the same window-wide update, so it waits for
    /// their fade too. A key before that is the lyrics', not one for the page they cover.
    func testTheOpeningLyricsTakeTheKeyboardAfterTheirFadeOrWithTheFirstKey() {
        let page = CoveredPage(keymapURL: makeCommandPaletteTestsTempSettingsURL())
        defer { page.tearDown() }
        page.controller.isPresented = true
        page.waitUntilFading()
        AppKitTestSupport.settle()
        XCTAssertTrue(page.window.firstResponder === page.responder, "the keyboard moved while the lyrics faded in")
        page.endFade()
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: { page.container.hasKeyboardFocus }),
            "the lyrics never took the keyboard")
        XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { page.controller.menuPresentation.isPresented }))
        XCTAssertNil(page.controller.inputMonitor)
        page.controller.isPresented = false
        page.waitUntilFading()
        page.endFade()
        XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { page.window.firstResponder === page.responder }))
        XCTAssertNil(page.controller.inputMonitor)

        page.controller.isPresented = true
        XCTAssertTrue(page.window.firstResponder === page.responder)
        page.send(keyDown(keyCode: 125, windowNumber: page.window.windowNumber))
        XCTAssertTrue(page.container.hasKeyboardFocus, "the keyboard stayed on the covered page")
        XCTAssertEqual(page.responder.keys, 0, "↓ right after ⌥⌘L moved the page under the lyrics")
        page.waitUntilFading()
        page.endFade()
        XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { page.controller.menuPresentation.isPresented }))

        // Every wait for a key ends with its fade, also when nothing changed in the end.
        page.controller.isPresented = false
        page.controller.isPresented = true
        page.waitUntilFading()
        page.endFade()
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: { page.controller.inputMonitor == nil }),
            "closing and opening within one frame kept watching the keys")
    }

    /// The keyboard moved to the sidebar while the lyrics fade in stays there.
    func testAClickElsewhereWhileTheLyricsFadeInKeepsTheKeyboard() {
        let page = CoveredPage(keymapURL: makeCommandPaletteTestsTempSettingsURL())
        defer { page.tearDown() }
        let sidebar = LyricsTestFirstResponderView(frame: NSRect(x: 0, y: 40, width: 100, height: 32))
        page.window.contentView?.addSubview(sidebar)

        page.controller.isPresented = true
        page.waitUntilFading()
        XCTAssertTrue(page.window.makeFirstResponder(sidebar))
        page.endFade()
        XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { page.controller.menuPresentation.isPresented }))
        XCTAssertTrue(page.window.firstResponder === sidebar, "the lyrics took the keyboard from the sidebar")
    }

    /// #1393: closed by ⌘F and opened again before they had faded out, the lyrics left the keyboard in
    /// the Search field behind them. They take it from there, and give it back there, with the caret.
    func testLyricsOpenedAgainDuringTheirFadeTakeTheKeyboardFromWhereItWent() throws {
        // Before the views heard of the close, and after.
        for waitsForTheClose in [false, true] {
            let page = CoveredPage(keymapURL: makeCommandPaletteTestsTempSettingsURL())
            defer { page.tearDown() }
            let search = NSTextField(string: "daft punk")
            search.frame = NSRect(x: 0, y: 40, width: 100, height: 32)
            page.window.contentView?.addSubview(search)
            page.openLyrics()

            page.controller.dismissForAnotherPage()
            if waitsForTheClose { page.waitUntilFading() }
            XCTAssertTrue(page.window.makeFirstResponder(search))
            try XCTUnwrap(search.currentEditor()).selectedRange = NSRange(location: 4, length: 0)
            page.reopenLyrics()
            XCTAssertTrue(
                page.container.hasKeyboardFocus, "the keyboard stayed in Search (waited: \(waitsForTheClose))")
            XCTAssertTrue(page.controller.coverPresentation.isPresented, "Search stayed on under the lyrics")

            page.controller.isPresented = false
            page.waitUntilFading()
            page.endFade()
            XCTAssertTrue(
                AppKitTestSupport.pumpRunLoop(until: { search.currentEditor() != nil }),
                "Search never got the keyboard back (waited: \(waitsForTheClose))")
            XCTAssertEqual(search.currentEditor()?.selectedRange, NSRange(location: 4, length: 0))
        }
    }

    /// #1393: with ⌥⌘L right behind ⌘F, Search takes the caret only after the lyrics opened again, and
    /// loses it once they cover it. The keyboard was then nowhere, also after they closed.
    func testTheLyricsTakeTheKeyboardFromAPageThatTookItAsTheyOpenedAgain() throws {
        let page = CoveredPage(keymapURL: makeCommandPaletteTestsTempSettingsURL())
        defer { page.tearDown() }
        let search = NSTextField(string: "daft punk")
        search.frame = NSRect(x: 0, y: 40, width: 100, height: 32)
        page.window.contentView?.addSubview(search)
        page.openLyrics()

        page.controller.dismissForAnotherPage()
        // A field that goes off lets go of the keyboard, as Search does under the lyrics.
        let cover = page.controller.coverPresentation.$isPresented.sink { covered in
            if covered { page.window.makeFirstResponder(nil) }
        }
        defer { cover.cancel() }
        page.reopenLyrics {
            XCTAssertTrue(page.window.makeFirstResponder(search))
            search.currentEditor()?.selectedRange = NSRange(location: 4, length: 0)
        }
        XCTAssertTrue(page.container.hasKeyboardFocus, "the keyboard was nowhere under the open lyrics")

        page.controller.isPresented = false
        page.waitUntilFading()
        page.endFade()
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: { search.currentEditor() != nil }),
            "Search never got the keyboard back")
        XCTAssertEqual(search.currentEditor()?.selectedRange, NSRange(location: 4, length: 0))
    }

    /// #1393: a click elsewhere after they opened again is yours, also on what had the keyboard before
    /// they opened the first time.
    func testAClickElsewhereAfterTheLyricsOpenAgainKeepsTheKeyboard() {
        for movesBeforeReopening in [false, true] {
            let page = CoveredPage(keymapURL: makeCommandPaletteTestsTempSettingsURL())
            defer { page.tearDown() }
            let sidebar = LyricsTestFirstResponderView(frame: NSRect(x: 0, y: 40, width: 100, height: 32))
            page.window.contentView?.addSubview(sidebar)
            page.openLyrics()

            page.controller.isPresented = false
            page.waitUntilFading()
            if movesBeforeReopening { XCTAssertTrue(page.window.makeFirstResponder(sidebar)) }
            page.reopenLyrics {
                XCTAssertTrue(page.window.makeFirstResponder(page.responder))
            }
            XCTAssertTrue(
                page.window.firstResponder === page.responder,
                "the lyrics took the keyboard back (moved before: \(movesBeforeReopening))")
        }
    }

    /// #1363: what the opening lyrics hold back is let go step by step. Each step went through every
    /// line of the lyrics again, 6-7 ms, and the one that scrolls the list ran them all in the scroll's
    /// own frame. Now only what waits for the step runs.
    func testLettingGoOfAHoldRunsOnlyWhatWaitsForIt() {
        let seen = LyricsHoldSeen()
        let host = NSHostingView(rootView: LyricsHoldProbe(seen: seen))
        let window = OffscreenTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { AppKitTestSupport.closeWindowSafely(window) }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: {
                host.layoutSubtreeIfNeeded()
                return seen.holds.last == .nothing
            }), "the opened lyrics never let go of everything: \(seen.holds)")
        XCTAssertEqual(seen.holds, [.scrollAndLoading, .loading, .keyboard, .nothing])
        XCTAssertEqual(
            seen.lineRuns.filter { $0 > 1 }, [], "a step ran the lines again: \(seen.lineRuns)")
    }

    /// #1411: a line that started while the lyrics faded changed the look of every line and slid the
    /// list, 18 ms in one refresh. They stay at one position for the fade, in both directions, and
    /// follow the song again after it.
    func testThePositionStandsStillWhileTheLyricsFade() {
        checkThePositionStandsStill(isShown: true)
    }

    /// The same for lyrics that open without the container's fade.
    func testThePositionStandsStillWhenTheLyricsOpenInTheirOwnFrame() {
        checkThePositionStandsStill(isShown: false)
    }

    private func checkThePositionStandsStill(isShown: Bool) {
        let playback = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: MockPlaybackAPI(), webCommander: MockWebPlaybackCommander()))
        playback.handle(.ready(deviceID: "device-1"))
        playback.handle(
            .stateChanged(
                PlaybackNowPlaying(
                    name: "Song", artists: ["Artist"], albumName: "Album", albumID: nil, albumArtURL: nil,
                    durationMilliseconds: 600_000, positionMilliseconds: 12_000, uri: "spotify:track:fade"),
                isPaused: false, nextTracks: []))
        let seen = LyricsFadePositions()
        let host = NSHostingView(
            rootView: LyricsFadePositionProbe(isShowing: false, isShown: isShown, playback: playback, seen: seen))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        window.orderFrontRegardless()
        func pump(_ message: String, until done: () -> Bool) {
            XCTAssertTrue(
                AppKitTestSupport.pumpRunLoop(until: {
                    host.layoutSubtreeIfNeeded()
                    return done()
                }), "\(message): \(seen.stages)")
        }
        func toggle(_ isShowing: Bool) {
            host.rootView = LyricsFadePositionProbe(
                isShowing: isShowing, isShown: isShown, playback: playback, seen: seen)
            host.layoutSubtreeIfNeeded()
        }
        func followsTheSong() -> Bool { seen.positions(in: seen.stages.count - 1).count > 5 }

        toggle(true)
        pump("the opened lyrics never followed the song") { seen.stages.last?.fades == false && followsTheSong() }
        let opening = seen.stages.count - 2
        XCTAssertTrue(seen.stages[opening].fades, "the opening lyrics never stood still: \(seen.stages)")
        // One is where the song is as they stop.
        XCTAssertLessThanOrEqual(seen.positions(in: opening).count, 1, "they followed the song while they faded in")

        toggle(false)
        pump("the closing lyrics never stood still") { seen.stages.last?.fades == true }
        let closing = seen.stages.count - 1
        pump("the closed lyrics never stopped") { seen.stages.last?.fades == false }
        XCTAssertLessThanOrEqual(seen.positions(in: closing).count, 1, "they followed the song while they faded out")

        // Opened again, they stand where the song is now, not where it was as they closed.
        let reopenedAt = playback.progressAnchor?.interpolatedPositionMs(at: Date()) ?? .max
        toggle(true)
        pump("the lyrics opened again never stood still") { seen.stages.last?.fades == true }
        let reopening = seen.stages.count - 1
        pump("the lyrics opened again never followed the song") {
            seen.stages.last?.fades == false && followsTheSong()
        }
        XCTAssertEqual(
            seen.positions(in: reopening).filter { $0 < reopenedAt }, [], "they faded in on an old line")

        // Opened again before they have faded out, they follow it once that fade has played.
        toggle(false)
        pump("the closing lyrics never stood still") { seen.stages.last?.fades == true }
        toggle(true)
        pump("reopened mid-fade, the lyrics never followed the song") {
            seen.stages.last?.fades == false && followsTheSong()
        }
    }

    /// Closing and opening again before the fade has played starts the wait over: the toolbar and
    /// the menus follow the lyrics as they end up, once, and never mid-fade.
    func testAToggleDuringTheFadeWaitsForItsOwnFade() {
        let controller = LyricsOverlayController()
        var toolbarChanges = 0
        let watch = controller.toolbarPresentation.objectWillChange.sink { toolbarChanges += 1 }
        defer { watch.cancel() }

        controller.isPresented = true
        controller.isPresented = false
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: { controller.chromePresentation.isPresented == false })
        )
        let reopened = Date()
        controller.isPresented = true
        XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { controller.menuPresentation.isPresented }))
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(reopened), LyricsOverlayController.fadeSeconds)
        XCTAssertTrue(controller.toolbarPresentation.isPresented)
        XCTAssertEqual(toolbarChanges, 1, "the toolbar swapped for a state the lyrics had already left")
    }

    /// Opening again while a close's toolbar, cover and menus are still on their way, a frame each
    /// once its fade has played: what's left of them waits for the new fade instead of switching
    /// the page off for the keyboard and VoiceOver in the middle of it (about 15 ms).
    func testOpeningAgainWhileACloseCatchesUpLeavesTheRestToTheNewFade() throws {
        let controller = LyricsOverlayController()
        controller.isPresented = true
        XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { controller.menuPresentation.isPresented }))

        // Reopen right as the close's toolbar swaps, the first of the three.
        var reopened: Date?
        let reopen = controller.toolbarPresentation.$isPresented.dropFirst().sink { presented in
            guard !presented, reopened == nil else { return }
            reopened = Date()
            controller.isPresented = true
        }
        defer { reopen.cancel() }
        var coveredAt: Date?
        let cover = controller.coverPresentation.$isPresented.dropFirst().sink { covered in
            if covered, reopened != nil, coveredAt == nil { coveredAt = Date() }
        }
        defer { cover.cancel() }

        controller.isPresented = false
        XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { coveredAt != nil }), "the page never got covered again")
        let reopenedAt = try XCTUnwrap(reopened)
        XCTAssertGreaterThanOrEqual(
            try XCTUnwrap(coveredAt).timeIntervalSince(reopenedAt), LyricsOverlayController.fadeSeconds,
            "the close's cover switched the page off during the new fade")
    }

    /// ⌥⌘L's frame only shows the built lyrics. Catching up with the song (the current line, the
    /// style of every line around it, the scroll to it) starts in the frame after it: in the same
    /// frame it took 20-30 ms at the full window size and pushed ⌥⌘L to 50-58 ms (#870). Closing
    /// stops them once they have faded out, and a close before the next frame keeps them stopped.
    func testTheLyricsFollowTheSongFromTheFrameAfterTheyOpen() {
        let seen = LyricsFollowSongSeen()
        let host = NSHostingView(rootView: LyricsFollowSongProbe(isShowing: false, seen: seen))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        AppKitTestSupport.settle()
        XCTAssertEqual(seen.last, LyricsFollowSongSeen.State(isShowing: false, follows: false))

        // The frame that answers ⌥⌘L.
        host.rootView = LyricsFollowSongProbe(isShowing: true, seen: seen)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(
            seen.last, LyricsFollowSongSeen.State(isShowing: true, follows: false),
            "the lyrics caught up with the song in ⌥⌘L's own frame")
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: {
                host.layoutSubtreeIfNeeded()
                return seen.last?.follows == true
            }),
            "the open lyrics never followed the song")

        host.rootView = LyricsFollowSongProbe(isShowing: false, seen: seen)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(
            seen.last, LyricsFollowSongSeen.State(isShowing: false, follows: true),
            "stopping them landed in the closing lyrics' fade (#1289)")
        // Opened again before they have faded out, they never stopped.
        host.rootView = LyricsFollowSongProbe(isShowing: true, seen: seen)
        host.layoutSubtreeIfNeeded()
        AppKitTestSupport.settle()
        XCTAssertEqual(seen.last, LyricsFollowSongSeen.State(isShowing: true, follows: true))
        let closed = Date()
        host.rootView = LyricsFollowSongProbe(isShowing: false, seen: seen)
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: {
                host.layoutSubtreeIfNeeded()
                return seen.last == LyricsFollowSongSeen.State(isShowing: false, follows: false)
            }),
            "closed lyrics kept following the song")
        XCTAssertGreaterThanOrEqual(
            Date().timeIntervalSince(closed), LyricsOverlayController.fadeSeconds,
            "they stopped while they still showed")

        // Opened and closed again before the frame after the open ends.
        host.rootView = LyricsFollowSongProbe(isShowing: true, seen: seen)
        host.layoutSubtreeIfNeeded()
        host.rootView = LyricsFollowSongProbe(isShowing: false, seen: seen)
        host.layoutSubtreeIfNeeded()
        AppKitTestSupport.settle()
        XCTAssertEqual(
            seen.last, LyricsFollowSongSeen.State(isShowing: false, follows: false),
            "a close right after an open left the closed lyrics following the song")
    }

    func testLyricsFocusContainerRestoresTheResponderOnDismiss() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        let previousResponder = LyricsTestFirstResponderView(frame: NSRect(x: 0, y: 0, width: 100, height: 32))
        root.addSubview(previousResponder)

        let keymapStore = CommandPaletteKeymapStore(fileURL: makeCommandPaletteTestsTempSettingsURL())
        let focusContainer = LyricsOverlayFocusContainerView(
            content: Text("Lyrics"),
            isActive: false,
            keymapStore: keymapStore
        )
        focusContainer.frame = root.bounds
        focusContainer.autoresizingMask = [.width, .height]
        root.addSubview(focusContainer)

        let window = OffscreenTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = root
        defer {
            focusContainer.deactivate()
            AppKitTestSupport.closeWindowSafely(window)
        }

        XCTAssertTrue(AppKitTestSupport.makeFirstResponder(previousResponder, in: window))
        focusContainer.setActive(true)
        focusContainer.takeKeyboard()
        AppKitTestSupport.settle()
        XCTAssertTrue(
            window.firstResponder === focusContainer,
            "expected lyrics focus, got \(String(describing: window.firstResponder))"
        )

        let lyricsToggle = keyDown(
            keyCode: 37,
            characters: "l",
            modifiers: [.option, .command],
            windowNumber: window.windowNumber
        )
        let space = keyDown(
            keyCode: 49,
            characters: " ",
            windowNumber: window.windowNumber
        )
        let commandPalette = keyDown(
            keyCode: 40,
            characters: "k",
            modifiers: [.command],
            windowNumber: window.windowNumber
        )
        let escape = keyDown(
            keyCode: 53,
            windowNumber: window.windowNumber
        )
        let plainX = keyDown(
            keyCode: 7,
            characters: "x",
            windowNumber: window.windowNumber
        )

        XCTAssertFalse(focusContainer.ownsKeyEvent(lyricsToggle))
        XCTAssertFalse(focusContainer.ownsKeyEvent(space))
        XCTAssertFalse(focusContainer.ownsKeyEvent(commandPalette))
        XCTAssertFalse(focusContainer.ownsKeyEvent(escape))
        XCTAssertTrue(focusContainer.ownsKeyEvent(plainX))
        focusContainer.keyDown(with: plainX)
        XCTAssertFalse(focusContainer.performKeyEquivalent(with: lyricsToggle))
        XCTAssertFalse(focusContainer.performKeyEquivalent(with: space))
        XCTAssertFalse(focusContainer.performKeyEquivalent(with: commandPalette))
        XCTAssertFalse(focusContainer.performKeyEquivalent(with: escape))
        XCTAssertTrue(focusContainer.performKeyEquivalent(with: plainX))

        focusContainer.setActive(false)
        XCTAssertFalse(
            window.firstResponder === previousResponder, "the keyboard moved in the frame that closes the lyrics")
        focusContainer.giveKeyboardBack()
        XCTAssertTrue(
            window.firstResponder === previousResponder,
            "expected restored focus, got \(String(describing: window.firstResponder))"
        )
    }

    /// #438: the sidebar and the queue stay usable next to the lyrics. Clicking a sidebar row
    /// (which also closes the lyrics) or pressing Escape in the queue put the keyboard back on
    /// whatever had it before the lyrics opened, so the arrows stopped moving in the sidebar.
    /// With the keyboard moved out, the lyrics also stop claiming shortcuts, and they never
    /// claim ⌘ shortcuts, which belong to the menu bar (Repeat ⌥⌘R, seeking).
    func testKeyboardMovedOutOfTheLyricsStaysWhereTheUserPutIt() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        let previousResponder = LyricsTestFirstResponderView(frame: NSRect(x: 0, y: 0, width: 100, height: 32))
        let sidebar = LyricsTestFirstResponderView(frame: NSRect(x: 0, y: 40, width: 100, height: 32))
        root.addSubview(previousResponder)
        root.addSubview(sidebar)
        let keymapStore = CommandPaletteKeymapStore(fileURL: makeCommandPaletteTestsTempSettingsURL())
        let focusContainer = LyricsOverlayFocusContainerView(
            content: Text("Lyrics"),
            isActive: false,
            keymapStore: keymapStore
        )
        focusContainer.frame = NSRect(x: 120, y: 0, width: 200, height: 240)
        root.addSubview(focusContainer)
        let window = OffscreenTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = root
        defer {
            focusContainer.deactivate()
            AppKitTestSupport.closeWindowSafely(window)
        }

        XCTAssertTrue(AppKitTestSupport.makeFirstResponder(previousResponder, in: window))
        focusContainer.setActive(true)
        focusContainer.takeKeyboard()
        AppKitTestSupport.settle()
        XCTAssertTrue(focusContainer.hasKeyboardFocus)
        XCTAssertFalse(focusContainer.keyboardFocusMovedAway)

        let plainX = keyDown(keyCode: 7, characters: "x", windowNumber: window.windowNumber)
        let repeatShortcut = keyDown(
            keyCode: 15,
            characters: "r",
            modifiers: [.option, .command],
            windowNumber: window.windowNumber
        )
        XCTAssertTrue(focusContainer.performKeyEquivalent(with: plainX))
        XCTAssertFalse(
            focusContainer.performKeyEquivalent(with: repeatShortcut),
            "the lyrics swallowed ⌥⌘R before the menu bar saw it"
        )

        XCTAssertTrue(AppKitTestSupport.makeFirstResponder(sidebar, in: window))
        XCTAssertTrue(focusContainer.keyboardFocusMovedAway)
        XCTAssertFalse(
            focusContainer.performKeyEquivalent(with: plainX),
            "the lyrics claimed a key while the keyboard was in the sidebar"
        )

        focusContainer.setActive(false)
        focusContainer.giveKeyboardBack()
        AppKitTestSupport.settle()
        XCTAssertTrue(
            window.firstResponder === sidebar,
            "closing the lyrics moved the keyboard out of the sidebar to \(String(describing: window.firstResponder))"
        )
    }

    /// #438: opening the lyrics left the keyboard on the invisible container around them, so
    /// the arrow and page keys did nothing until Tab was pressed. The lyrics list now takes
    /// focus once it is laid out. Hosts the real list (`ImmersiveLyricsScrollCore`) with the
    /// same focus request `ImmersiveLyricsView` makes, in the real focus container.
    func testOpeningTheLyricsPutsFocusOnTheLyricsList() throws {
        let box = FocusProbeBox()
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        let previousResponder = LyricsTestFirstResponderView(frame: NSRect(x: 0, y: 0, width: 100, height: 32))
        root.addSubview(previousResponder)
        let focusContainer = LyricsOverlayFocusContainerView(
            content: FocusProbeLyrics(box: box),
            isActive: false,
            keymapStore: CommandPaletteKeymapStore(fileURL: makeCommandPaletteTestsTempSettingsURL())
        )
        focusContainer.frame = root.bounds
        root.addSubview(focusContainer)
        let window = OffscreenTestWindow(
            contentRect: root.bounds,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = root
        defer {
            focusContainer.deactivate()
            AppKitTestSupport.closeWindowSafely(window)
        }

        XCTAssertTrue(AppKitTestSupport.makeFirstResponder(previousResponder, in: window))
        focusContainer.setActive(true)
        focusContainer.takeKeyboard()
        // The focus request retries on its own timer (up to 1.35 s in): wait until it is done
        // and its last focus change has reached the view, however late a busy machine runs it,
        // not for a fixed time (#510). The request ends right after it sets focus, one SwiftUI
        // pass before `box.focused` follows, so waiting for the end alone is too early.
        _ = AppKitTestSupport.pumpRunLoop(until: { box.requestFinished && box.focused })
        XCTAssertTrue(box.requestFinished, "the focus request never finished")

        XCTAssertTrue(box.focused, "the lyrics list does not have the keyboard after opening")
        let responder = try XCTUnwrap(window.firstResponder as? NSView, "nothing has the keyboard")
        XCTAssertTrue(responder.isDescendant(of: focusContainer), "focus is outside the lyrics: \(responder)")

        focusContainer.setActive(false)
        focusContainer.giveKeyboardBack()
        AppKitTestSupport.settle()
        XCTAssertTrue(window.firstResponder === previousResponder, "closing the lyrics did not give focus back")
    }

    /// #438: lyrics that finish loading after the user clicked into the sidebar must not take
    /// the keyboard from there.
    func testListFocusIsNotTakenBackAfterTheUserMovedIt() async {
        var focusRequests = 0
        await ImmersiveLyricsView.requestListFocus(
            isFocused: { false },
            movedAway: { true },
            focus: { focusRequests += 1 }
        )
        XCTAssertEqual(focusRequests, 0, "the lyrics took the keyboard back from the sidebar")
    }

    /// #438: without a lyrics list (loading, instrumental, no lyrics) the container has the
    /// keyboard, and Tab must move on to the sidebar, the queue and the player bar next to it.
    func testTabLeavesTheLyricsContainer() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        let sidebar = LyricsTestFirstResponderView(frame: NSRect(x: 0, y: 0, width: 100, height: 32))
        root.addSubview(sidebar)
        let focusContainer = LyricsOverlayFocusContainerView(
            content: Text("Loading"),
            isActive: false,
            keymapStore: CommandPaletteKeymapStore(fileURL: makeCommandPaletteTestsTempSettingsURL())
        )
        focusContainer.frame = NSRect(x: 120, y: 0, width: 200, height: 240)
        root.addSubview(focusContainer)
        focusContainer.nextKeyView = sidebar
        sidebar.nextKeyView = focusContainer
        let window = OffscreenTestWindow(
            contentRect: root.bounds,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = root
        defer {
            focusContainer.deactivate()
            AppKitTestSupport.closeWindowSafely(window)
        }

        focusContainer.setActive(true)
        focusContainer.takeKeyboard()
        AppKitTestSupport.settle()
        XCTAssertTrue(window.firstResponder === focusContainer)
        focusContainer.keyDown(with: keyDown(keyCode: 48, characters: "\t", windowNumber: window.windowNumber))
        XCTAssertTrue(
            window.firstResponder === sidebar,
            "Tab stayed in the lyrics: \(String(describing: window.firstResponder))"
        )
    }

    /// #704: the closed lyrics are built in the window, hidden, and followed every skip: at the
    /// full window size their cover, the song's details and Next in Queue were laid out in the
    /// skip's own frame, which pushed Previous and Next a frame late. A song change while they are
    /// closed takes them out of the window before that frame, so it doesn't run them; they catch
    /// up once the songs settle, and opening sooner puts them back at once.
    func testASongChangeDoesNotRunTheClosedLyrics() {
        let song = ClosedLyricsSong()
        let changes = PassthroughSubject<Void, Never>()
        let focusContainer = LyricsOverlayFocusContainerView(
            content: ClosedLyricsProbe(song: song),
            isActive: false,
            keymapStore: CommandPaletteKeymapStore(fileURL: makeCommandPaletteTestsTempSettingsURL())
        )
        var settle: (@MainActor () -> Void)?
        focusContainer.scheduleSettle = { _, work in
            settle = work
            return nil
        }
        focusContainer.followSongChanges(changes.eraseToAnyPublisher())

        let window = OffscreenTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        focusContainer.frame = NSRect(x: 0, y: 0, width: 320, height: 240)
        focusContainer.autoresizingMask = [.width, .height]
        window.contentView = focusContainer
        defer {
            focusContainer.deactivate()
            AppKitTestSupport.closeWindowSafely(window)
        }
        // Built, closed and hidden, as the window holds them a second after it shows.
        focusContainer.isHidden = false
        AppKitTestSupport.settle()
        focusContainer.isHidden = true
        AppKitTestSupport.settle()
        XCTAssertEqual(song.shown, "Song 1")

        // Three skips in a row, each told before the player shows its song.
        for number in 2...4 {
            changes.send()
            song.title = "Song \(number)"
            AppKitTestSupport.settle()
        }
        XCTAssertFalse(focusContainer.lyricsAreInWindow)
        XCTAssertEqual(song.shown, "Song 1", "the skips ran the closed lyrics")

        // The songs settled: the lyrics come back and catch up, out of any skip's frame.
        settle?()
        AppKitTestSupport.settle()
        XCTAssertTrue(focusContainer.lyricsAreInWindow)
        XCTAssertEqual(song.shown, "Song 4")

        // ⌥⌘L before the songs settled puts them back in its own frame.
        changes.send()
        song.title = "Song 5"
        AppKitTestSupport.settle()
        XCTAssertFalse(focusContainer.lyricsAreInWindow)
        focusContainer.setActive(true)
        focusContainer.takeKeyboard()
        XCTAssertTrue(focusContainer.lyricsAreInWindow)
        AppKitTestSupport.settle()
        XCTAssertEqual(song.shown, "Song 5")

        // Open, they follow the song as before.
        changes.send()
        song.title = "Song 6"
        AppKitTestSupport.settle()
        XCTAssertTrue(focusContainer.lyricsAreInWindow)
        XCTAssertEqual(song.shown, "Song 6")
    }

    /// A ⌥⌘L right after a skip finds the closed lyrics out of the window and puts them back in
    /// its own frame. Coming back must not start them following the song in that frame: catching
    /// up there is the 20-30 ms that #870 moved to the frame after the open.
    func testOpeningRightAfterASkipStillFollowsTheSongFromTheNextFrame() {
        let seen = LyricsFollowSongSeen()
        let changes = PassthroughSubject<Void, Never>()
        let focusContainer = LyricsOverlayFocusContainerView(
            content: LyricsFollowSongProbe(isShowing: false, seen: seen),
            isActive: false,
            keymapStore: CommandPaletteKeymapStore(fileURL: makeCommandPaletteTestsTempSettingsURL())
        )
        focusContainer.scheduleSettle = { _, _ in nil }
        focusContainer.followSongChanges(changes.eraseToAnyPublisher())

        let window = OffscreenTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        focusContainer.frame = NSRect(x: 0, y: 0, width: 320, height: 240)
        focusContainer.autoresizingMask = [.width, .height]
        window.contentView = focusContainer
        defer {
            focusContainer.deactivate()
            AppKitTestSupport.closeWindowSafely(window)
        }
        focusContainer.isHidden = false
        AppKitTestSupport.settle()
        focusContainer.isHidden = true
        AppKitTestSupport.settle()

        // A skip takes the closed lyrics out of the window.
        changes.send()
        AppKitTestSupport.settle()
        XCTAssertFalse(focusContainer.lyricsAreInWindow)

        // ⌥⌘L before they came back, in the order the representable applies it.
        focusContainer.updateContent(LyricsFollowSongProbe(isShowing: true, seen: seen))
        focusContainer.setActive(true)
        focusContainer.takeKeyboard()
        focusContainer.layoutSubtreeIfNeeded()
        XCTAssertEqual(
            seen.last, LyricsFollowSongSeen.State(isShowing: true, follows: false),
            "the lyrics caught up with the song in ⌥⌘L's own frame")
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: {
                focusContainer.layoutSubtreeIfNeeded()
                return seen.last?.follows == true
            }),
            "the open lyrics never followed the song")
    }

    /// While the other service is the one you hear, the closed lyrics show its song, so its skips
    /// take them out of the window too, not only the on-screen player's. Moving the position does
    /// neither.
    func testTheClosedLyricsStepAsideForEitherServicesSongChanges() {
        let api = MockPlaybackAPI()
        let onScreen = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: api, webCommander: MockWebPlaybackCommander()))
        let other = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: api, webCommander: MockWebPlaybackCommander()))
        onScreen.otherServicePlayer = other
        func song(_ uri: String, at position: Int = 0) -> PlaybackConnectionState {
            .playing(
                PlaybackNowPlaying(
                    name: uri, artists: [], albumName: nil, albumID: nil, albumArtURL: nil,
                    durationMilliseconds: 200_000, positionMilliseconds: position, uri: uri))
        }
        var changes = 0
        let subscription = LyricsOverlayLayer.songChanges(of: onScreen).sink { changes += 1 }
        defer { subscription.cancel() }
        XCTAssertEqual(changes, 0, "the state it started with counted as a change")

        other.setConnectionState(song("other:1"))
        XCTAssertEqual(changes, 1, "a song change on the service you hear didn't reach the closed lyrics")
        onScreen.setConnectionState(song("own:1"))
        XCTAssertEqual(changes, 2)
        other.setConnectionState(song("other:1", at: 30_000))
        XCTAssertEqual(changes, 2, "moving the position took the closed lyrics out of the window")
    }

    func testLyricsFocusContainerRepresentableLifecycle() {
        let wrapper = LyricsOverlayFocusContainer(
            content: Text("Lyrics"),
            isActive: true,
            keymapStore: CommandPaletteKeymapStore(fileURL: makeCommandPaletteTestsTempSettingsURL())
        )
        let controller = ViewTestHost.host(wrapper, size: CGSize(width: 160, height: 80))
        XCTAssertTrue(controller.view.window?.firstResponder is LyricsOverlayFocusContainerView<Text>)
        ViewTestHost.tearDownAll()
    }

    func testLyricsFocusContainerDismantlesAnActiveView() {
        let keymapStore = CommandPaletteKeymapStore(fileURL: makeCommandPaletteTestsTempSettingsURL())
        let view = LyricsOverlayFocusContainerView(
            content: Text("Lyrics"),
            isActive: true,
            keymapStore: keymapStore
        )

        LyricsOverlayFocusContainer<Text>.dismantleNSView(view, coordinator: ())
    }

    func testDetachingOneSceneLeavesAnotherSceneOverlayAttached() {
        let first = LyricsOverlayController()
        let second = LyricsOverlayController()

        let firstAPI = MockPlaybackAPI()
        let firstPlayback = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: firstAPI, webCommander: MockWebPlaybackCommander()))
        let firstQueue = QueueViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: firstAPI),
            playbackSession: firstPlayback,
            pollIntervalNanoseconds: 60_000_000_000
        )
        first.attach(
            playback: firstPlayback,
            queue: firstQueue,
            lyrics: ImmersiveLyricsViewModel { _ in .instrumental },
            navigateToArtist: { _ in },
            navigateToAlbum: { _, _, _ in }
        )

        let secondAPI = MockPlaybackAPI()
        let secondPlayback = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: secondAPI, webCommander: MockWebPlaybackCommander()))
        let secondQueue = QueueViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: secondAPI),
            playbackSession: secondPlayback,
            pollIntervalNanoseconds: 60_000_000_000
        )
        second.attach(
            playback: secondPlayback,
            queue: secondQueue,
            lyrics: ImmersiveLyricsViewModel { _ in .instrumental },
            navigateToArtist: { _ in },
            navigateToAlbum: { _, _, _ in }
        )
        first.isPresented = true
        second.isPresented = true

        first.detach()

        XCTAssertFalse(first.isPresented)
        XCTAssertTrue(second.isPresented)
        XCTAssertTrue(second.playbackViewModel === secondPlayback)
        XCTAssertTrue(second.queueViewModel === secondQueue)
        XCTAssertNotNil(second.lyricsModel)
    }

    // MARK: - #644: the current line in the middle as soon as the lyrics open

    /// #644: opening the lyrics while a song played once left them scrolled to the top, the
    /// current line near the bottom, until the next line started. The first scroll ran before
    /// the list and the room above its first line had their real height: a window that opens
    /// small and then takes its size (as the pop-out does, restoring its last frame) shows it.
    /// Hosts the real list on line 30 of 60, opens it, then checks where line 30 sits.
    func testTheLyricsOpenWithTheCurrentLineInTheMiddle() throws {
        try assertOpensCentred(openingSize: CGSize(width: 360, height: 420), finalSize: nil)
    }

    func testTheLyricsOpenCentredWhenTheWindowTakesItsSizeAfterOpening() throws {
        try assertOpensCentred(
            openingSize: CGSize(width: 360, height: 60),
            finalSize: CGSize(width: 360, height: 520)
        )
    }

    func testTheLyricsOpenCentredWhenTheWindowStartsWithNoHeight() throws {
        try assertOpensCentred(
            openingSize: CGSize(width: 360, height: 0),
            finalSize: CGSize(width: 360, height: 420)
        )
    }

    /// #753: closed lyrics stay built (#674), so a list scrolled away from the current line before
    /// it closed would open there again. Opened again, it starts on the current line, as when each
    /// open built it anew.
    func testLyricsScrolledAwayBeforeClosingOpenAgainOnTheCurrentLine() throws {
        LyricsScrollTrace.events = []
        defer {
            LyricsScrollTrace.events = nil
            ViewTestHost.tearDownAll()
        }
        let showing = ReopenProbeShowing()
        let size = CGSize(width: 360, height: 420)
        let geometry = ReopenProbeGeometry()
        let controller = ViewTestHost.host(
            ReopenProbeLyrics(showing: showing, geometry: geometry), size: size, measuresLayout: true)
        let finalGeometry = ReopenProbeGeometry.Sizes(
            visible: size.height,
            content: size.height + CGFloat(ReopenProbeLyrics.lineCount) * ReopenProbeLyrics.lineHeight)
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: { geometry.last == finalGeometry }),
            "the lyrics never reported their real size: \(String(describing: geometry.last))")
        let scrollView = try XCTUnwrap(Self.firstScrollView(in: controller.view))
        // Where the list was after each step and what it did on the way, for a failure on CI to
        // show what happened.
        var steps: [String] = []
        func note(_ step: String) {
            let visible = scrollView.contentView.bounds
            let events = LyricsScrollTrace.events ?? []
            LyricsScrollTrace.events = []
            steps.append("\(step): top \(Int(visible.minY)) of \(Int(visible.height)) after \(events)")
        }
        func listDid(_ event: String) -> Bool { LyricsScrollTrace.events?.contains(event) == true }
        func isCentred() -> Bool {
            // In the list: half its visible height of room before the first line, then the lines.
            let visible = scrollView.contentView.bounds
            let lineMidY =
                visible.height / 2 + (CGFloat(ReopenProbeLyrics.activeLine) + 0.5) * ReopenProbeLyrics.lineHeight
            return abs(visible.midY - lineMidY) < ReopenProbeLyrics.lineHeight / 2
        }
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: isCentred),
            "the lyrics didn't open on the current line: \(scrollView.contentView.bounds)")
        note("opened")

        // Scrolled to the top, far from the current line, through a `ScrollViewReader` proxy. A
        // scroll of the AppKit view under the list, as before, let a later layout put the list
        // back on the current line on CI (#968); the proxy scroll doesn't. It doesn't update the
        // list's `ScrollPosition` either: that still holds the current line (#1160), which the
        // app now lets go of on close. (Starting the next line before it didn't help: in CI's
        // full run the first reopen after a line change stayed at the top.) The open's snaps
        // can't land later either: they only follow size reports, and the list reported its last
        // size above.
        let proxy = try XCTUnwrap(showing.scrollProxy)
        proxy.scrollTo(0, anchor: .top)
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: { scrollView.contentView.bounds.minY <= size.height }),
            "the lyrics didn't scroll to the top: \(steps)")
        // The list reports the new place itself once its own scrolling took it in.
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: {
                abs((geometry.offset ?? -1) - scrollView.contentView.bounds.minY) < 0.5
            }),
            "the lyrics didn't report their scroll to the top: \(String(describing: geometry.offset)) \(steps)")
        note("scrolled to the top")
        AppKitTestSupport.settle()
        note("settled")
        XCTAssertFalse(isCentred(), "scrolling to the top left the current line in the middle: \(steps)")
        let topBeforeClosing = scrollView.contentView.bounds.minY
        showing.isShowing = false
        // Opened again before the list took in the close, it never saw it close and rightly stays
        // where it was: a `settle()` here didn't always get the close to the list on CI (#1160).
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: { listDid("closed") }),
            "the list never took in the close: \(steps)")
        AppKitTestSupport.settle()
        note("closed")
        // Letting go of the position on close must not move the list: it can still be seen while
        // the lyrics fade out.
        XCTAssertEqual(
            scrollView.contentView.bounds.minY, topBeforeClosing, accuracy: 0.5,
            "closing alone scrolled the lyrics: \(steps)")

        showing.isShowing = true
        let reopened = AppKitTestSupport.pumpRunLoop(until: isCentred)
        let snappedAnew = listDid("snap to \(ReopenProbeLyrics.activeLine) from none")
        note("opened again")
        XCTAssertTrue(reopened, "opened again, the lyrics are where they were scrolled before closing: \(steps)")
        // Scrolled through the proxy, the list still held the current line as its position, so
        // the reopen's snap asked for the place it thought it was at (#1160). Closed, it lets go.
        XCTAssertTrue(snappedAnew, "opened again, the snap asked for the position the list already held: \(steps)")
    }

    private static func firstScrollView(in view: NSView) -> NSScrollView? {
        if let scrollView = view as? NSScrollView { return scrollView }
        for subview in view.subviews {
            if let found = firstScrollView(in: subview) { return found }
        }
        return nil
    }

    private func assertOpensCentred(
        openingSize: CGSize,
        finalSize: CGSize?,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        defer { ViewTestHost.tearDownAll() }
        let box = CentreProbeBox()
        let controller = ViewTestHost.host(CentreProbeLyrics(box: box), size: openingSize, measuresLayout: true)
        let window = try XCTUnwrap(controller.view.window, file: file, line: line)
        AppKitTestSupport.settle()
        if let finalSize {
            window.setContentSize(finalSize)
            AppKitTestSupport.settle()
        }
        let height = finalSize?.height ?? openingSize.height
        // No motion (reduce motion is on), so once the window has caught up the line is where it
        // stays until the next line starts.
        AppKitTestSupport.settle()
        let centred = box.activeLineMidY.map { abs($0 - box.viewMidY) < CentreProbeLyrics.lineHeight / 2 } ?? false
        XCTAssertEqual(
            box.viewHeight, height, accuracy: 1, "the list is not the window's height", file: file, line: line)
        XCTAssertTrue(
            centred,
            """
            the current line is not in the middle after opening: line at \(String(describing: box.activeLineMidY)), \
            middle at \(box.viewMidY)
            """,
            file: file,
            line: line
        )
    }

}

@MainActor
private final class ClosedLyricsSong: ObservableObject {
    @Published var title = "Song 1"
    /// The title the lyrics' body last ran with.
    var shown: String?
}

/// Stands in for the lyrics: follows the player's song, and notes every time its body runs.
private struct ClosedLyricsProbe: View {
    @ObservedObject var song: ClosedLyricsSong

    var body: some View {
        song.shown = song.title
        return Text(song.title)
    }
}

@MainActor
private final class LyricsTestFirstResponderView: NSView {
    private(set) var keys = 0

    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) {
        keys += 1
        // On to the window, which offers a ⌘ key to the views as a shortcut.
        super.keyDown(with: event)
    }
}

final class FocusProbeBox {
    var focused = false
    /// The focus request stopped retrying.
    var requestFinished = false
}

/// The real lyrics list with the real focus request `ImmersiveLyricsView` makes on opening.
private struct FocusProbeLyrics: View {
    let box: FocusProbeBox
    @FocusState private var focused: Bool

    var body: some View {
        ImmersiveLyricsScrollCore(activeID: 0, reduceMotion: true, usesLyricsScrollEdgeFade: false, linePitch: 40) {
            _ in
            VStack { ForEach(0..<40) { Text("Line \($0)").id($0) } }
        }
        .environment(\.lyricsListFocus, $focused)
        .onChange(of: focused) { _, new in box.focused = new }
        .task {
            await ImmersiveLyricsView.requestListFocus(
                isFocused: { focused },
                movedAway: { false },
                focus: { focused = true }
            )
            box.requestFinished = true
        }
    }
}

final class CentreProbeBox {
    var activeLineMidY: CGFloat?
    var viewMidY: CGFloat = 0
    var viewHeight: CGFloat = 0
}

/// The real lyrics list, opened on line 30 of 60, reporting where that line and the list sit.
private struct CentreProbeLyrics: View {
    static let lineHeight: CGFloat = 32
    static let activeLine = 30
    let box: CentreProbeBox

    /// Lyrics lines differ in height (long lines wrap): the list only guesses the height of the
    /// lines it hasn't drawn yet. The first ones are short, the ones before the current line tall.
    static func height(of index: Int) -> CGFloat {
        index < 10 ? lineHeight : (index == activeLine ? lineHeight : lineHeight * 3)
    }

    var body: some View {
        ImmersiveLyricsScrollCore(
            activeID: Self.activeLine, reduceMotion: true, usesLyricsScrollEdgeFade: false, linePitch: 40
        ) { _ in
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(0..<60) { index in
                    Text("Line \(index)")
                        .frame(height: Self.height(of: index))
                        .onGeometryChange(for: CGFloat.self) {
                            $0.frame(in: .global).midY
                        } action: { midY in
                            if index == Self.activeLine { box.activeLineMidY = midY }
                        }
                        .id(index)
                }
            }
            .scrollTargetLayout()
        }
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .global)
        } action: { frame in
            box.viewMidY = frame.midY
            box.viewHeight = frame.height
        }
    }
}

/// Opens and closes ``ReopenProbeLyrics`` the way the main window does (#674).
@MainActor
private final class ReopenProbeShowing: ObservableObject {
    @Published var isShowing = true
    /// Scrolls the list the way SwiftUI does, so the list's own position follows.
    var scrollProxy: ScrollViewProxy?
}

/// The sizes the list in ``ReopenProbeLyrics`` last reported, the same reports that make the
/// lyrics snap to the current line while they open.
@MainActor
private final class ReopenProbeGeometry {
    struct Sizes: Equatable {
        let visible: CGFloat
        let content: CGFloat
    }

    private(set) var last: Sizes?
    func note(_ sizes: Sizes) { last = sizes }
    /// How far down the list last reported itself scrolled.
    private(set) var offset: CGFloat?
    func note(offset: CGFloat) { self.offset = offset }
}

/// The real lyrics list on line 30 of 60, kept built while it is closed.
private struct ReopenProbeLyrics: View {
    static let lineHeight: CGFloat = 32
    static let lineCount = 60
    static let activeLine = 30
    @ObservedObject var showing: ReopenProbeShowing
    let geometry: ReopenProbeGeometry

    var body: some View {
        ScrollViewReader { proxy in
            ImmersiveLyricsScrollCore(
                activeID: Self.activeLine, reduceMotion: true, usesLyricsScrollEdgeFade: false, linePitch: 40
            ) {
                _ in
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(0..<Self.lineCount, id: \.self) { index in
                        Text("Line \(index)").frame(height: Self.lineHeight).id(index)
                    }
                }
                .scrollTargetLayout()
            }
            .onAppear { showing.scrollProxy = proxy }
        }
        .onScrollGeometryChange(for: ReopenProbeGeometry.Sizes.self) {
            .init(visible: $0.containerSize.height, content: $0.contentSize.height)
        } action: { _, sizes in
            geometry.note(sizes)
        }
        .onScrollGeometryChange(for: CGFloat.self, of: \.contentOffset.y) { _, offset in
            geometry.note(offset: offset)
        }
        .environment(\.lyricsAreShowing, showing.isShowing)
    }
}

/// A page with a shortcut of its own (⌘J) under the built lyrics, as in the main window.
@MainActor
private final class CoveredPage {
    let controller = LyricsOverlayController()
    let window: KeyOffscreenTestWindow
    /// What has the keyboard on the page.
    let responder = LyricsTestFirstResponderView(frame: NSRect(x: 0, y: 0, width: 100, height: 32))
    private(set) var presses = 0
    /// What waits for the fade to play. It never ends by itself here, so no test races it.
    private var afterFade: (() -> Void)?
    let container: LyricsOverlayFocusContainerView<Text>

    init(keymapURL: URL) {
        container = LyricsOverlayFocusContainerView(
            content: Text("Lyrics"), isActive: false,
            keymapStore: CommandPaletteKeymapStore(fileURL: keymapURL))
        window = KeyOffscreenTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let page = NSHostingView(
            rootView: Button("Play") { [weak self] in self?.presses += 1 }
                .keyboardShortcut("j", modifiers: .command)
                .modifier(
                    HiddenUnderLyrics(
                        coverPresentation: controller.coverPresentation,
                        voiceOverPresentation: controller.voiceOverPresentation)))
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        for view in [page, responder, container] as [NSView] { root.addSubview(view) }
        page.frame = root.bounds
        container.frame = root.bounds
        window.contentView = root
        // A window number, which the events are sent by.
        window.orderFrontRegardless()
        controller.stage = container
        controller.scheduleAfterFade = { [weak self] _, work in
            self?.afterFade = work
            return nil
        }
        XCTAssertTrue(AppKitTestSupport.makeFirstResponder(responder, in: window))
    }

    /// Waits until the views have heard of the toggle and the fade plays.
    func waitUntilFading() {
        XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { self.afterFade != nil }), "the fade never started")
    }

    func endFade() {
        let work = afterFade
        afterFade = nil
        work?()
    }

    /// Opens the lyrics and waits until the page under them is off and they have the keyboard.
    func openLyrics() {
        controller.isPresented = true
        waitUntilFading()
        endFade()
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: {
                self.controller.coverPresentation.isPresented && self.controller.menuPresentation.isPresented
                    && self.container.hasKeyboardFocus
            }), "the lyrics never opened")
        AppKitTestSupport.settle()
    }

    /// Opens the lyrics again while they still fade out; `click` comes right after the press.
    func reopenLyrics(then click: () -> Void = {}) {
        afterFade = nil
        controller.isPresented = true
        click()
        waitUntilFading()
        endFade()
        var done = false
        // Behind everything the end of the fade left for the frames after it.
        AfterThisFrame.run { done = true }
        XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { done }), "the lyrics never opened again")
        AppKitTestSupport.settle()
    }

    /// Sends `event` as the keyboard does, through the app's queue and its event monitors.
    func send(_ event: NSEvent) {
        NSApp.postEvent(event, atStart: false)
        while let next = NSApp.nextEvent(matching: .any, until: Date(), inMode: .default, dequeue: true) {
            NSApp.sendEvent(next)
        }
    }

    func tearDown() {
        controller.detach()
        AppKitTestSupport.closeWindowSafely(window)
    }
}

@MainActor
private final class LyricsHoldSeen {
    var holds: [LyricsFollowHold] = []
    /// For each run of the lines, how many holds had been seen by then.
    private(set) var lineRuns: [Int] = []

    func noteLines() { lineRuns.append(holds.count) }
}

/// Opened lyrics with the real list, and a view that follows the hold.
private struct LyricsHoldProbe: View {
    let seen: LyricsHoldSeen

    var body: some View {
        VStack {
            ImmersiveLyricsScrollCore(
                activeID: 0, reduceMotion: true, usesLyricsScrollEdgeFade: false, linePitch: 40
            ) { _ in
                let _ = seen.noteLines()
                Text(verbatim: "Line").id(0)
            }
            Waiting(seen: seen)
        }
        .modifier(LyricsFollowSongOnceShown(isShowing: true))
    }

    private struct Waiting: View {
        let seen: LyricsHoldSeen
        @Environment(\.lyricsCatchingUp) private var catchingUp

        var body: some View {
            if let hold = catchingUp?.hold, seen.holds.last != hold { seen.holds.append(hold) }
            return Color.clear
        }
    }
}

/// The song positions the lyrics were drawn at, for each stretch in or out of a fade.
@MainActor
private final class LyricsFadePositions {
    struct Stage {
        let fades: Bool
        var positions: Set<Int> = []
    }

    private(set) var stages = [Stage(fades: false)]

    func note(fades: Bool) {
        if stages.last?.fades != fades { stages.append(Stage(fades: fades)) }
    }

    func note(position: Int) { stages[stages.count - 1].positions.insert(position) }
    func positions(in stage: Int) -> Set<Int> { stages[stage].positions }
}

private struct LyricsFadePositionProbe: View {
    let isShowing: Bool
    let isShown: Bool
    let playback: PlaybackSessionViewModel
    let seen: LyricsFadePositions

    var body: some View {
        Reader(playback: playback, seen: seen)
            .modifier(LyricsFollowSongOnceShown(isShowing: isShowing, isShown: isShown))
    }

    private struct Reader: View {
        let playback: PlaybackSessionViewModel
        let seen: LyricsFadePositions
        @Environment(\.lyricsCatchingUp) private var catchingUp

        var body: some View {
            let _ = seen.note(fades: catchingUp?.holdsPosition == true)
            LyricsPositionReader(
                playbackViewModel: playback, songID: "spotify:track:fade",
                changesMs: Array(stride(from: 0, to: 600_000, by: 10))
            ) { positionMs in
                let _ = seen.note(position: positionMs)
                Color.clear
            }
        }
    }
}

/// What ``LyricsFollowSongOnceShown`` handed the lyrics each time they were drawn.
@MainActor
private final class LyricsFollowSongSeen {
    struct State: Equatable {
        let isShowing: Bool
        let follows: Bool
    }

    private(set) var last: State?
    func note(_ state: State) { last = state }
}

private struct LyricsFollowSongProbe: View {
    let isShowing: Bool
    let seen: LyricsFollowSongSeen

    var body: some View {
        LyricsFollowSongReader(isShowing: isShowing, seen: seen)
            .modifier(LyricsFollowSongOnceShown(isShowing: isShowing))
    }
}

private struct LyricsFollowSongReader: View {
    let isShowing: Bool
    let seen: LyricsFollowSongSeen
    @Environment(\.lyricsAreShowing) private var follows

    var body: some View {
        seen.note(.init(isShowing: isShowing, follows: follows))
        return Color.clear
    }
}
