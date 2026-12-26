import AppKit
import XCTest

@testable import Spotiglass

/// The verdicts `scripts/latency-test.sh` and CI rely on (#656).
final class InteractionLatencyTests: XCTestCase {
    private typealias Measurement = InteractionLatency.Measurement

    // MARK: - Fade frames per display refresh (#937)

    private static let refresh60 = 1.0 / 60

    /// Two short passes with no sleep between them that land in one refresh: the probe used to
    /// time them as two frames under budget, though together they miss the refresh.
    func testTwoPassesInOneRefreshAddUp() {
        var frames = InteractionLatency.RefreshFrames(deadline: 100.0, period: Self.refresh60)
        frames.add(passStartedAt: 100.001, seconds: 0.010)
        frames.add(passStartedAt: 100.011, seconds: 0.009)
        XCTAssertEqual(frames.all.count, 1)
        XCTAssertEqual(frames.all[0], 19, accuracy: 0.001)
        XCTAssertFalse(fadeFrames(frames.all).isWithinBudget)
    }

    /// A pass that overran the refresh it started in leaves the next one already due, so the main
    /// thread doesn't sleep before the next pass. Summing passes without a sleep between them made
    /// those two one 28 ms frame; they are two refreshes' work.
    func testAPassThatOverranIsNotAddedToTheNextRefresh() {
        var frames = InteractionLatency.RefreshFrames(deadline: 100.0, period: Self.refresh60)
        frames.add(passStartedAt: 100.002, seconds: 0.020)  // commits at 100.022, in the next refresh
        frames.add(passStartedAt: 100.022, seconds: 0.008)  // starts right after it, no sleep
        frames.add(passStartedAt: 100.034, seconds: 0.003)  // after a sleep, one refresh further on
        XCTAssertEqual(frames.all.count, 3)
        XCTAssertEqual(frames.all[0], 20, accuracy: 0.001)
        XCTAssertEqual(frames.all[1], 8, accuracy: 0.001)
        XCTAssertEqual(frames.all[2], 3, accuracy: 0.001)
    }

    /// Refreshes follow the display link's deadline, not round numbers: a pass right after a
    /// deadline starts the next refresh, one right before it still belongs to that one.
    func testRefreshesFollowTheDisplayLinksDeadline() {
        let deadline = 250.0042
        var frames = InteractionLatency.RefreshFrames(deadline: deadline, period: Self.refresh60)
        frames.add(passStartedAt: deadline - 0.004, seconds: 0.003)
        frames.add(passStartedAt: deadline - 0.0005, seconds: 0.0004)
        frames.add(passStartedAt: deadline + 0.0005, seconds: 0.006)
        frames.add(passStartedAt: deadline + 0.010, seconds: 0.005)
        XCTAssertEqual(frames.all.count, 2)
        XCTAssertEqual(frames.all[0], 3.4, accuracy: 0.001)
        XCTAssertEqual(frames.all[1], 11, accuracy: 0.001)
        XCTAssertTrue(fadeFrames(frames.all).isWithinBudget)
    }

    private func fadeFrames(_ slowest: [Double]) -> Measurement {
        Measurement(
            id: "lyrics.toggle.frames",
            title: "fade",
            milliseconds: Array(repeating: slowest.max() ?? 0, count: 8),
            timedOut: 0,
            problems: [],
            budgetMilliseconds: 1000 * Self.refresh60
        )
    }

    func testProbeIsOffInANormalLaunch() {
        XCTAssertNil(InteractionLatency.reportURL(in: [:], screenshotModeActive: false))
        // Asked for, but not in screenshot mode: it would press keys in someone's real library.
        XCTAssertNil(
            InteractionLatency.reportURL(in: ["WAX_LATENCY_PROBE": "/tmp/report.json"], screenshotModeActive: false)
        )
        XCTAssertNil(InteractionLatency.reportURL(in: [:], screenshotModeActive: true))
    }

    /// `--only menu.pinAfterClick` left out the first menu shortcut after launch, so that
    /// shortcut's one-time framework load landed on ⌥⌘P's first try: 54.5 ms, with 20 ms of it in
    /// the menu's first action (#1271). The first-time step runs first in every run, but is only
    /// reported when it was asked for.
    func testOnlyRunsTheFirstTimeStepsAheadWithoutReportingThem() {
        let only = "menu.pinAfterClick,popOut.toggle.click"
        XCTAssertEqual(InteractionLatency.stepInRun("menu.firstShortcut", once: true, only: only), .warmUp)
        XCTAssertEqual(InteractionLatency.stepInRun("menu.pinAfterClick", once: false, only: only), .timed)
        XCTAssertEqual(InteractionLatency.stepInRun("popOut.toggle.click", once: false, only: only), .timed)
        XCTAssertEqual(InteractionLatency.stepInRun("playback.toggle.key", once: false, only: only), .skipped)
        XCTAssertEqual(
            InteractionLatency.stepInRun("menu.firstShortcut", once: true, only: "menu.firstShortcut"), .timed)
        // A full run: everything is timed.
        XCTAssertEqual(InteractionLatency.stepInRun("menu.firstShortcut", once: true, only: nil), .timed)
        XCTAssertEqual(InteractionLatency.stepInRun("playback.toggle.key", once: false, only: ""), .timed)
    }

    /// A warm-up that worked stays out of the report; one that didn't get through is reported, so
    /// an `--only` run whose first shortcut never showed says so instead of timing from a state a
    /// full run never has.
    func testAWarmUpIsReportedOnlyWhenItDidNotGetThrough() {
        let worked = Measurement(id: "menu.firstShortcut", title: "⌘→", milliseconds: [31], timedOut: 0)
        var noWindow = worked
        noWindow.setupProblem = "the app had no key window"
        let neverShowed = Measurement(id: "menu.firstShortcut", title: "⌘→", milliseconds: [], timedOut: 1)
        XCTAssertEqual(InteractionLatency.reported([worked], .warmUp).map(\.id), [])
        XCTAssertEqual(InteractionLatency.reported([noWindow], .warmUp).map(\.setupProblem), [noWindow.setupProblem])
        XCTAssertEqual(InteractionLatency.reported([neverShowed], .warmUp).map(\.timedOut), [1])
        XCTAssertEqual(InteractionLatency.reported([worked], .timed).map(\.id), ["menu.firstShortcut"])
        XCTAssertEqual(InteractionLatency.reported([worked], .skipped).map(\.id), [])
    }

    func testProbeWritesWhereTheScriptAsks() {
        XCTAssertEqual(
            InteractionLatency.reportURL(in: ["WAX_LATENCY_PROBE": "/tmp/wax/report.json"], screenshotModeActive: true),
            URL(fileURLWithPath: "/tmp/wax/report.json")
        )
        // A relative path would land wherever the app happened to start.
        XCTAssertNil(InteractionLatency.reportURL(in: ["WAX_LATENCY_PROBE": "report.json"], screenshotModeActive: true))
    }

    /// The times my work Mac logged for play/pause before #645 was fixed: 50-610 ms per press.
    func testPlayPauseTimesFrom645FailTheBudget() {
        let before645 = Measurement(
            id: "playback.toggle.key", title: "Space", milliseconds: [52, 610, 140, 95, 71, 88, 230], timedOut: 0
        )
        XCTAssertFalse(before645.isWithinBudget)
        XCTAssertEqual(before645.median, 95)
        XCTAssertEqual(before645.gated, 230)
    }

    /// One stalled frame on a shared CI machine is dropped; a second slow try fails.
    func testOneSlowTryIsForgivenButNotTwo() {
        let oneStall = Measurement(id: "a", title: "a", milliseconds: [31, 33, 30, 97, 32, 34, 31], timedOut: 0)
        XCTAssertTrue(oneStall.isWithinBudget)
        XCTAssertEqual(oneStall.gated, 34)

        let twoStalls = Measurement(id: "a", title: "a", milliseconds: [31, 33, 61, 97, 32, 34, 31], timedOut: 0)
        XCTAssertFalse(twoStalls.isWithinBudget)
        XCTAssertEqual(twoStalls.gated, 61)
    }

    func testExactlyTheBudgetPasses() {
        XCTAssertTrue(Measurement(id: "a", title: "a", milliseconds: [50, 50, 50], timedOut: 0).isWithinBudget)
        XCTAssertFalse(Measurement(id: "a", title: "a", milliseconds: [50.1, 50.1, 50.1], timedOut: 0).isWithinBudget)
    }

    /// A press that never shows counts as the slowest try: one is forgiven like a stall, two fail.
    func testAnInteractionThatNeverShowedCountsAsTheSlowestTry() {
        let once = Measurement(id: "a", title: "a", milliseconds: [20, 21, 22, 20, 21, 20, 21], timedOut: 1)
        XCTAssertTrue(once.isWithinBudget)
        XCTAssertEqual(once.gated, 22)
        let twice = Measurement(id: "a", title: "a", milliseconds: [20, 21, 22, 20, 21, 20], timedOut: 2)
        XCTAssertFalse(twice.isWithinBudget)
        let never = Measurement(id: "a", title: "a", milliseconds: [], timedOut: 8)
        XCTAssertFalse(never.isWithinBudget)
        XCTAssertNil(never.median)
    }

    /// The long playlist right after it opened on my Mac: 60 rows of its 1000 songs, too few for
    /// the first long-list step to get ready (#864). The steps wait until all of them are there.
    func testTheLongPlaylistIsReadyOnlyOnceItsListHoldsEverySong() {
        XCTAssertFalse(InteractionLatencyProbe.listHoldsWholePlaylist(rows: 60, songs: 1000))
        XCTAssertFalse(InteractionLatencyProbe.listHoldsWholePlaylist(rows: nil, songs: 1000))
        XCTAssertTrue(InteractionLatencyProbe.listHoldsWholePlaylist(rows: 1000, songs: 1000))
        XCTAssertFalse(InteractionLatencyProbe.listHoldsWholePlaylist(rows: 400, songs: nil))
        XCTAssertTrue(InteractionLatencyProbe.listHoldsWholePlaylist(rows: 401, songs: nil))
    }

    /// #1230: a merge test ended in "never became ready (window: false, ...)" with the playlists
    /// loaded and a song playing. The window was on screen but had never become key, because the
    /// app launched behind another one. That launch is ready: the probe brings the app forward.
    func testALaunchBehindAnotherAppIsReadyOnceTheWindowIsShown() {
        let behindAnotherApp = InteractionLatency.LaunchState(
            windowShown: true, windowIsKey: false, appIsActive: false, appInFront: "Finder",
            library: nil, player: nil)
        XCTAssertTrue(behindAnotherApp.isReady)
        XCTAssertEqual(behindAnotherApp.progressLine, "the launch (ready)")
    }

    /// #1230: the scene learns its window only once it becomes key, and a launch behind another
    /// app never made it key, so the probe saw no window at all. A main window that isn't key
    /// counts; a window that isn't a main window (Settings, the pop-out) doesn't.
    @MainActor
    func testTheProbeFindsAMainWindowThatNeverBecameKey() {
        let settings = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        let main = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        settings.isReleasedWhenClosed = false
        main.isReleasedWhenClosed = false
        XCTAssertNil(InteractionLatencyProbe.probeWindow(scene: nil, windows: [settings, main]))
        SpotiglassMainWindows.add(main)
        XCTAssertFalse(main.isKeyWindow)
        XCTAssertTrue(InteractionLatencyProbe.probeWindow(scene: nil, windows: [settings, main]) === main)
        let sceneWindow = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        sceneWindow.isReleasedWhenClosed = false
        XCTAssertTrue(
            InteractionLatencyProbe.probeWindow(scene: sceneWindow, windows: [settings, main]) === sceneWindow)
        for window in [settings, main, sceneWindow] { AppKitTestSupport.closeWindowSafely(window) }
    }

    func testALaunchThatNeverGotReadyNamesWhatItWaitedFor() {
        let stuck = InteractionLatency.LaunchState(
            windowShown: false, windowIsKey: false, appIsActive: false, appInFront: "Xcode",
            library: "loading", player: nil)
        XCTAssertFalse(stuck.isReady)
        XCTAssertEqual(stuck.waitingFor, ["window", "library"])
        XCTAssertEqual(stuck.progressLine, "the launch (waiting for: window, library)")
        XCTAssertEqual(
            stuck.failure,
            "the launch never got ready, waiting for the window (none shown), the library (loading) "
                + "(window key: no, app active: no, in front: Xcode)")
        let noPlayer = InteractionLatency.LaunchState(
            windowShown: true, windowIsKey: true, appIsActive: true, appInFront: nil,
            library: nil, player: "connecting")
        XCTAssertEqual(
            noPlayer.failure,
            "the launch never got ready, waiting for the player (connecting) (window key: yes, app active: yes)")
    }

    private func launch(window: Bool, library: String?, player: String?) -> InteractionLatency.LaunchState {
        InteractionLatency.LaunchState(
            windowShown: window, windowIsKey: window, appIsActive: window, appInFront: nil,
            library: library, player: player)
    }

    /// #1229: on a Mac with a load around 37 the launch hit its limit while it was still moving.
    /// Each stage that gets ready starts the limit over, so a launch that takes longer than the
    /// limit in all but never sits still gets through; it isn't one bigger limit.
    func testALaunchThatKeepsMovingGetsEachStageItsOwnLimit() {
        var clock = InteractionLatency.LaunchClock(limit: 90, now: 0)
        XCTAssertFalse(clock.ranOut(launch(window: false, library: "loading", player: "idle"), now: 0))
        XCTAssertFalse(clock.ranOut(launch(window: true, library: "loading", player: "idle"), now: 80))
        XCTAssertFalse(clock.ranOut(launch(window: true, library: nil, player: "idle"), now: 160))
        XCTAssertFalse(clock.ranOut(launch(window: true, library: nil, player: "idle"), now: 249))
        XCTAssertTrue(clock.ranOut(launch(window: true, library: nil, player: "idle"), now: 250))
    }

    /// The limit still ends a launch that sits on one stage, and a stage that was ready and went
    /// again (the window closed and came back) doesn't start it over.
    func testALaunchThatGoesBackAndForthStillRunsOut() {
        var clock = InteractionLatency.LaunchClock(limit: 90, now: 0)
        XCTAssertFalse(clock.ranOut(launch(window: true, library: nil, player: "idle"), now: 0))
        XCTAssertFalse(clock.ranOut(launch(window: false, library: nil, player: "idle"), now: 40))
        XCTAssertFalse(clock.ranOut(launch(window: true, library: nil, player: "idle"), now: 80))
        XCTAssertTrue(clock.ranOut(launch(window: true, library: nil, player: "idle"), now: 90))
    }

    /// A stage ready for the first time starts the limit over even while another one went again:
    /// the window shows at 80 s and closes at 100 s, the library loads at 160 s. Counting what is
    /// still missing saw two then as before and ended at 170 s.
    func testAStageReadyForTheFirstTimeCountsWhileAnotherWentAgain() {
        var clock = InteractionLatency.LaunchClock(limit: 90, now: 0)
        XCTAssertFalse(clock.ranOut(launch(window: false, library: "loading", player: "idle"), now: 0))
        XCTAssertFalse(clock.ranOut(launch(window: true, library: "loading", player: "idle"), now: 80))
        XCTAssertFalse(clock.ranOut(launch(window: false, library: "loading", player: "idle"), now: 100))
        XCTAssertFalse(clock.ranOut(launch(window: false, library: nil, player: "idle"), now: 160))
        XCTAssertFalse(clock.ranOut(launch(window: true, library: nil, player: "idle"), now: 200))
        XCTAssertFalse(clock.ranOut(launch(window: true, library: nil, player: "idle"), now: 249))
        XCTAssertTrue(clock.ranOut(launch(window: true, library: nil, player: "idle"), now: 250))
    }

    /// `scripts/latency-wait.sh` reads the step from the first line, the tries through from
    /// "tries through: ", and the last problem from one line (#1305).
    func testTheProgressFileGivesTheWaitTheStepTheTriesThroughAndTheLastProblemOnItsOwnLines() {
        XCTAssertEqual(
            InteractionLatency.progressText(step: "list.scroll", triesThrough: 0, lastProblem: nil),
            "list.scroll\ntries through: 0")
        let text = InteractionLatency.progressText(
            step: "list.scroll", triesThrough: 412,
            lastProblem: "list.scroll: couldn't get ready (page playlist(\"a\nb\"),\r\nplayer not playing)")
        XCTAssertEqual(
            text.components(separatedBy: "\n"),
            [
                "list.scroll", "tries through: 412",
                "last problem: list.scroll: couldn't get ready (page playlist(\"a b\"), player not playing)",
            ])
    }

    func testMedianOfAnEvenCount() {
        XCTAssertEqual(Measurement(id: "a", title: "a", milliseconds: [10, 40, 20, 30], timedOut: 0).median, 25)
    }

    func testAReportWithNothingMeasuredFails() {
        let empty = InteractionLatency.Report(
            appVersion: "1", configuration: "Release", frameMilliseconds: 16.7, measurements: [], setupFailure: nil
        )
        XCTAssertFalse(empty.passes)
        let brokenSetup = InteractionLatency.Report(
            appVersion: "1", configuration: "Release", frameMilliseconds: 16.7,
            measurements: [Measurement(id: "a", title: "a", milliseconds: [10, 10, 10], timedOut: 0)],
            setupFailure: "the library never loaded"
        )
        XCTAssertFalse(brokenSetup.passes)
        XCTAssertEqual(brokenSetup.summaryLines()[1], "setup failed: the library never loaded")
    }

    func testReportRoundTripsAndSaysWhatIsSlow() throws {
        let report = InteractionLatency.Report(
            appVersion: "0.8.62", configuration: "Release", frameMilliseconds: 16.7,
            measurements: [
                Measurement(
                    id: "playback.toggle.key", title: "Space pauses or resumes", milliseconds: [39, 40, 39], timedOut: 0
                ),
                Measurement(
                    id: "palette.open", title: "⌘K opens the command palette", milliseconds: [83, 87, 129], timedOut: 1,
                    problems: ["not shown after 3 s (palette closed)"]
                ),
            ],
            setupFailure: nil
        )
        XCTAssertFalse(report.passes)
        let decoded = try JSONDecoder().decode(InteractionLatency.Report.self, from: JSONEncoder().encode(report))
        XCTAssertEqual(decoded, report)
        let lines = report.summaryLines()
        XCTAssertEqual(lines[0], "Wax 0.8.62 (Release), one frame = 16.7 ms included: over budget")
        XCTAssertTrue(lines[1].hasPrefix("ok   playback.toggle.key"))
        XCTAssertTrue(lines[2].hasPrefix("SLOW palette.open"))
        XCTAssertTrue(lines[2].contains("1 never showed: not shown after 3 s (palette closed)"))
    }

    /// The launch is timed from the process starting (#1236): the first frame with the window
    /// ordered in, then the first that also has the library. Frames before that, or a library loaded
    /// while there is no window, don't count; later frames never move a time.
    func testLaunchTimesTakeTheFirstFrameThatShowsEach() throws {
        var launch = InteractionLatency.Launch()
        launch.frameCommitted(afterMilliseconds: 180, windowOrderedIn: false, libraryShown: true)
        XCTAssertNil(launch.firstWindowMilliseconds)
        XCTAssertNil(launch.libraryMilliseconds)
        launch.frameCommitted(afterMilliseconds: 420, windowOrderedIn: true, libraryShown: false)
        launch.frameCommitted(afterMilliseconds: 437, windowOrderedIn: true, libraryShown: false)
        XCTAssertEqual(launch.firstWindowMilliseconds, 420)
        XCTAssertFalse(launch.isComplete)
        launch.frameCommitted(afterMilliseconds: 960, windowOrderedIn: true, libraryShown: true)
        launch.frameCommitted(afterMilliseconds: 977, windowOrderedIn: true, libraryShown: true)
        XCTAssertEqual(launch.libraryMilliseconds, 960)
        XCTAssertEqual(launch.firstWindowMilliseconds, 420)
        XCTAssertTrue(launch.isComplete)

        // This test process started before the test ran, and not hours ago.
        let started = try XCTUnwrap(InteractionLatency.Launch.processStartDate())
        XCTAssertLessThan(started, Date())
        XCTAssertLessThan(Date().timeIntervalSince(started), 3600)

        let report = InteractionLatency.Report(
            appVersion: "0.8.268", configuration: "Release", frameMilliseconds: 16.7,
            measurements: [Measurement(id: "a", title: "a", milliseconds: [20, 21, 22], timedOut: 0)],
            setupFailure: nil, launch: launch
        )
        XCTAssertEqual(
            report.summaryLines()[1], "launch: first window 420.0 ms, library 960.0 ms after the process started")
        XCTAssertTrue(report.passes)
        XCTAssertEqual(
            try JSONDecoder().decode(InteractionLatency.Report.self, from: JSONEncoder().encode(report)), report)
        // A report written before the launch was timed still reads.
        let old = Data(
            #"{"appVersion":"0.8.260","configuration":"Release","frameMilliseconds":16.7,"measurements":[]}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(InteractionLatency.Report.self, from: old).launch)
    }

    /// The probe is ready once the model has the library, which can be before the frame that shows
    /// it (#1236). That frame still counts for the launch: frames count until the probe presses its
    /// first key, and after that nothing moves. Stopping at "ready" would leave the library's time
    /// out of the report.
    func testTheLibrarysFrameAfterTheProbeIsReadyStillCounts() {
        var watch = InteractionLatency.LaunchWatch()
        watch.frameCommitted(afterMilliseconds: 840, windowOrderedIn: true, libraryShown: false)
        // The model has the library now and the probe is ready; the frame showing it comes next.
        XCTAssertTrue(watch.isWatching)
        watch.frameCommitted(afterMilliseconds: 1_120, windowOrderedIn: true, libraryShown: true)
        XCTAssertEqual(watch.launch.firstWindowMilliseconds, 840)
        XCTAssertEqual(watch.launch.libraryMilliseconds, 1_120)
        XCTAssertFalse(watch.isWatching, "both times are in")

        // No window at launch: nothing counts once the probe starts pressing keys.
        var windowless = InteractionLatency.LaunchWatch()
        windowless.frameCommitted(afterMilliseconds: 900, windowOrderedIn: false, libraryShown: true)
        windowless.probeStartsPressing()
        windowless.frameCommitted(afterMilliseconds: 9_000, windowOrderedIn: true, libraryShown: true)
        XCTAssertFalse(windowless.isWatching)
        XCTAssertNil(windowless.launch.firstWindowMilliseconds)
        XCTAssertNil(windowless.launch.libraryMilliseconds)
    }

    /// Wax launched behind another app's window that covered it for 5 s (#1276): the window was
    /// ordered in at 354 ms and the library in it at 667 ms, as in a launch in front, while macOS
    /// called it visible only at 5398 ms. The launch keeps the times from when it was ordered in.
    @MainActor
    func testAWindowHiddenBehindAnotherAppKeepsItsRealLaunchTimes() {
        let window = LaunchedWindow()
        var watch = InteractionLatency.LaunchWatch()
        func frame(at milliseconds: Double, libraryShown: Bool) {
            watch.frameCommitted(
                afterMilliseconds: milliseconds,
                windowOrderedIn: InteractionLatency.LaunchWatch.isOrderedIn(window), libraryShown: libraryShown)
        }
        frame(at: 310, libraryShown: false)
        XCTAssertNil(watch.launch.firstWindowMilliseconds, "not ordered in yet")
        window.orderedIn = true
        frame(at: 354, libraryShown: false)
        frame(at: 667, libraryShown: true)
        window.covered = false
        frame(at: 5_398, libraryShown: true)
        XCTAssertEqual(watch.launch.firstWindowMilliseconds, 354)
        XCTAssertEqual(watch.launch.libraryMilliseconds, 667)
        XCTAssertFalse(InteractionLatency.LaunchWatch.isOrderedIn(nil))
    }

    /// A window at launch, as macOS describes it: ordered in or not, behind another app or not.
    private final class LaunchedWindow: NSWindow {
        var orderedIn = false
        var covered = true
        override var isVisible: Bool { orderedIn }
        override var occlusionState: NSWindow.OcclusionState { covered ? [] : .visible }
    }

    /// The same through the probe's observer on the main run loop (#1236): nothing about the probe
    /// being ready stops it, so the library's frame after "ready" counts; with both times in it
    /// looks at no frame again, and once the probe presses its first key nothing counts.
    @MainActor
    func testTheLaunchObserverCountsTheLibrarysFrameAfterReadyThenStopsLooking() {
        var now = 0.0
        var frame = (windowOrderedIn: true, libraryShown: false)
        var looks = 0
        let observer = InteractionLatency.LaunchObserver(
            elapsed: { now },
            shown: {
                looks += 1
                return frame
            })
        now = 840
        Self.runTheMainRunLoopOnce()
        XCTAssertEqual(observer.watch.launch.firstWindowMilliseconds, 840)
        XCTAssertNil(observer.watch.launch.libraryMilliseconds)
        XCTAssertTrue(observer.watch.isWatching)
        // The model has the library and the probe is ready; the frame showing it comes next.
        now = 1_120
        frame.libraryShown = true
        Self.runTheMainRunLoopOnce()
        XCTAssertEqual(observer.watch.launch.firstWindowMilliseconds, 840)
        XCTAssertEqual(observer.watch.launch.libraryMilliseconds, 1_120)
        let looksWithBothTimes = looks
        Self.runTheMainRunLoopOnce()
        XCTAssertEqual(looks, looksWithBothTimes, "both times are in: the observer is gone")

        // No window at launch: once the probe presses its first key, nothing counts.
        frame = (windowOrderedIn: false, libraryShown: true)
        let windowless = InteractionLatency.LaunchObserver(elapsed: { now }, shown: { frame })
        Self.runTheMainRunLoopOnce()
        windowless.probeStartsPressing()
        frame.windowOrderedIn = true
        now = 9_000
        Self.runTheMainRunLoopOnce()
        XCTAssertNil(windowless.watch.launch.firstWindowMilliseconds)
        XCTAssertNil(windowless.watch.launch.libraryMilliseconds)
        XCTAssertFalse(windowless.watch.isWatching)
    }

    /// Lets the main run loop go to sleep and wake once, which is where frames are committed.
    @MainActor
    private static func runTheMainRunLoopOnce() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }

    /// The scrubber on #1185's full run: 8 of 8 tries with "key window none", because a test
    /// run's window on the same Mac had the keyboard. Reported as a setup failure with its own
    /// words, never as a slow interaction (#1195).
    func testTriesWithoutAKeyWindowAreASetupFailureNotASlowInteraction() {
        let lost = "the app had no key window in 8 tries: another app kept the keyboard (key window none)"
        let scrub = Measurement(
            id: "player.scrub", title: "Click in the scrubber", milliseconds: [], timedOut: 0, setupProblem: lost
        )
        XCTAssertFalse(scrub.isWithinBudget)
        let report = InteractionLatency.Report(
            appVersion: "0.8.258", configuration: "Release", frameMilliseconds: 16.7, measurements: [scrub],
            setupFailure: nil
        )
        XCTAssertFalse(report.passes)
        XCTAssertTrue(report.summaryLines()[0].hasSuffix("a check couldn't run, see SETUP below"))
        let line = report.summaryLines()[1]
        XCTAssertTrue(line.hasPrefix("SETUP player.scrub"), line)
        XCTAssertTrue(line.contains("setup failed: \(lost)"), line)
        XCTAssertFalse(line.contains("never showed"), line)

        // Tries done again once the app had its window back count like any other.
        let redone = Measurement(id: "a", title: "a", milliseconds: [20, 21, 22], timedOut: 0, triesRedone: 2)
        XCTAssertTrue(redone.isWithinBudget)
    }

    /// `lyrics.holdRelease` on #1303's full run: in 2 of its tries the app lost its key window in
    /// the pause between getting ready and the input, so `start` found nothing to press, and the
    /// run failed it as an interaction that never showed. Those tries are done again (#1309).
    func testNothingToPressWithoutAKeyWindowIsRedoneNotAMiss() {
        let lost = "key window none, page playlist, app active false, focus none"
        var missed = InteractionLatency.MissedTries(wanted: 8)
        var times: [Double] = []
        // The run as it went: 2 tries lost the window after the input, 2 before `start`, the
        // rest showed in about 47 ms.
        var tries: [(shown: Bool, keyWindow: Bool, problem: String)] = [
            (true, true, ""), (false, false, "not shown after 3 s"), (true, true, ""),
            (false, false, "nothing to press"), (true, true, ""), (false, false, "not shown after 3 s"),
            (true, true, ""), (false, false, "nothing to press"),
        ]
        tries += Array(repeating: (true, true, ""), count: 8)
        var noted: [String] = []
        for attempt in tries where times.count + missed.problems.count < missed.wanted {
            XCTAssertTrue(missed.mayRedo)
            if attempt.shown {
                times.append(46.7)
            } else {
                noted.append(missed.miss(attempt.problem, hadKeyWindow: attempt.keyWindow, state: lost))
            }
        }
        XCTAssertEqual(missed.problems, [])
        XCTAssertEqual(missed.redone, 4)
        XCTAssertEqual(times.count, 8)
        XCTAssertEqual(noted, Array(repeating: "no key window (\(lost))", count: 4))

        let release = Measurement(
            id: "lyrics.holdRelease", title: "Let go of the held lyrics (lyrics view)", milliseconds: times,
            timedOut: missed.problems.count, problems: missed.problems, triesRedone: missed.redone
        )
        XCTAssertTrue(release.isWithinBudget)
        let report = InteractionLatency.Report(
            appVersion: "0.8.275", configuration: "Release", frameMilliseconds: 16.7, measurements: [release],
            setupFailure: nil
        )
        XCTAssertTrue(report.passes, report.summaryLines().joined(separator: "\n"))
        XCTAssertFalse(report.summaryLines().joined().contains("never showed"))
    }

    /// The scrubber on #1444's full run: 2 of 8 clicks never arrived, because a second Wax had a menu
    /// open, and the run called it slow. The windows are as macOS listed them then.
    func testATryTakenByAnotherAppsMenuIsRedoneAndNamesTheApp() {
        func window(_ owner: String, _ pid: Int, layer: Int, x: Int = 0) -> [String: Any] {
            [
                "kCGWindowOwnerName": owner, "kCGWindowOwnerPID": pid, "kCGWindowLayer": layer,
                "kCGWindowBounds": ["X": x, "Y": 0, "Width": 100, "Height": 100],
            ]
        }
        func found(_ windows: [[String: Any]], menusCount: Bool = true, heldAt: CGPoint? = nil) -> String? {
            InteractionLatency.inTheWay(windows: windows, ownPID: 1, menusCount: menusCount, heldAt: heldAt)
        }
        let usual = [
            window("Window Server", 9, layer: 24), window("UserNotificationCenter", 8, layer: 8),
            window("Wax", 1, layer: 0), window("Finder", 7, layer: 0, x: 200),
        ]
        XCTAssertNil(found(usual))
        XCTAssertNil(found([window("Wax", 1, layer: 101)] + usual), "the app's own menu")
        let menu = found([window("Wax", 2, layer: 101)] + usual)
        XCTAssertEqual(menu, "an open menu of Wax (2)")
        XCTAssertNil(found([window("Wax", 2, layer: 101)] + usual, menusCount: false), "keys aren't taken")
        XCTAssertEqual(found([window("Siri", 5, layer: 23)] + usual), "Siri (5), over all windows,")
        let held = found(usual, menusCount: false, heldAt: CGPoint(x: 250, y: 50))
        XCTAssertEqual(held, "the mouse button held in Finder (7)")
        XCTAssertEqual(found(usual, heldAt: CGPoint(x: 900, y: 50)), "the mouse button held in the desktop")

        var missed = InteractionLatency.MissedTries(wanted: 8)
        let noted = missed.miss("not shown after 3 s", hadKeyWindow: true, inTheWay: menu, state: "key window main")
        XCTAssertEqual(noted, "an open menu of Wax (2) in the way (key window main)")
        XCTAssertEqual(missed.problems, [])
        for _ in 0..<6 { _ = missed.miss("not shown after 3 s", hadKeyWindow: true, inTheWay: menu, state: "") }
        XCTAssertTrue(missed.mayRedo)
        _ = missed.miss("no key window", hadKeyWindow: false, inTheWay: menu, state: "")
        XCTAssertFalse(missed.mayRedo, "a menu that never closes ends the step")
        XCTAssertEqual(
            missed.setupProblem,
            "8 tries got lost: an open menu of Wax (2) was in the way, another app kept the keyboard")
    }

    /// With the key window still there, nothing to press is the app's own fault and counts.
    func testNothingToPressWithAKeyWindowCountsAgainstTheInteraction() {
        var missed = InteractionLatency.MissedTries(wanted: 8)
        let noted = missed.miss("nothing to press", hadKeyWindow: true, state: "key window main")
        XCTAssertEqual(noted, "nothing to press (key window main)")
        XCTAssertEqual(missed.problems, ["nothing to press (key window main)"])
        XCTAssertEqual(missed.redone, 0)
    }

    /// Redone tries stop at as many as there are tries, at least three, so a keyboard another
    /// app keeps ends as a setup failure instead of a run that never ends (#1195).
    func testRedoneTriesStopAtTheirLimit() {
        var eight = InteractionLatency.MissedTries(wanted: 8)
        for _ in 0..<8 {
            XCTAssertTrue(eight.mayRedo)
            _ = eight.miss("nothing to press", hadKeyWindow: false, state: "key window none")
        }
        XCTAssertFalse(eight.mayRedo)
        var once = InteractionLatency.MissedTries(wanted: 1)
        for _ in 0..<3 { _ = once.miss("couldn't get ready", hadKeyWindow: false, state: "key window none") }
        XCTAssertFalse(once.mayRedo)
        XCTAssertEqual(once.redone, 3)
    }

    // MARK: - The window's size (#1450)

    /// The window as a checkout's first launch opens it, 900 by 450.
    @MainActor
    private func smallWindow(_ type: NSWindow.Type = NSWindow.self) -> NSWindow {
        let window = type.init(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 450), styleMask: [.borderless, .resizable],
            backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    /// The part of the screen windows can use, on a Mac and on GitHub's runner with its low screen.
    private static let macScreen = NSRect(x: 0, y: 0, width: 1920, height: 1050)
    private static let lowScreen = NSRect(x: 0, y: 63, width: 1024, height: 674)

    /// A window that keeps its size whatever it is asked.
    private final class StubbornWindow: NSWindow {
        override func setFrame(_ frameRect: NSRect, display flag: Bool) {}
    }

    /// The run on #1438: sized once after the launch, 900 by 450 again when the steps ran.
    @MainActor
    func testAWindowThatIsTooSmallAgainAfterTheFirstSizingIsMadeBigEnough() async {
        let window = smallWindow()
        defer { AppKitTestSupport.closeWindowSafely(window) }
        var waits = 0
        let sizing = InteractionLatencyProbe.WindowSizing(
            window: { window },
            visibleFrame: { _ in Self.macScreen },
            wait: { _ in
                waits += 1
                // Put back while it lays itself out after the first sizing.
                if waits == 1 { window.setFrame(NSRect(x: 0, y: 0, width: 900, height: 450), display: false) }
            })
        XCTAssertEqual(sizing.problem, "the window was 900×450 instead of 1320×860")
        let first = await sizing.run()
        XCTAssertNil(first)
        XCTAssertEqual(window.frame.size, NSSize(width: 1320, height: 860))
        XCTAssertEqual(waits, 2)

        // Small again between two steps: the look before the next try finds it.
        window.setFrame(NSRect(x: 0, y: 0, width: 900, height: 450), display: false)
        let later = await sizing.run()
        XCTAssertNil(later)
        XCTAssertEqual(window.frame.size, NSSize(width: 1320, height: 860))

        // Big enough: left alone, without waiting.
        window.setFrame(NSRect(x: 7, y: 9, width: 1400, height: 900), display: false)
        waits = 0
        let bigger = await sizing.run()
        XCTAssertNil(bigger)
        XCTAssertEqual(waits, 0)
        XCTAssertEqual(window.frame, NSRect(x: 7, y: 9, width: 1400, height: 900))
    }

    @MainActor
    func testAWindowThatAppearsLateIsSized() async {
        let window = smallWindow()
        defer { AppKitTestSupport.closeWindowSafely(window) }
        var shown: NSWindow?
        let sizing = InteractionLatencyProbe.WindowSizing(
            window: { shown }, visibleFrame: { _ in Self.macScreen }, wait: { _ in shown = window })
        let problem = await sizing.run()
        XCTAssertNil(problem)
        XCTAssertEqual(window.frame.size, NSSize(width: 1320, height: 860))
    }

    @MainActor
    func testAWindowThatStaysTooSmallIsASetupProblem() async {
        let window = smallWindow(StubbornWindow.self)
        defer { AppKitTestSupport.closeWindowSafely(window) }
        func problem(_ window: NSWindow?) async -> String? {
            await InteractionLatencyProbe.WindowSizing(
                window: { window }, visibleFrame: { _ in Self.macScreen }, wait: { _ in }
            ).run()
        }
        let stubborn = await problem(window)
        XCTAssertEqual(stubborn, "the window was 900×450 instead of 1320×860")
        let none = await problem(nil)
        XCTAssertEqual(none, "the app had no main window")
    }

    /// A screen lower than 860 points can't hold the full height, so the window gets all of the
    /// screen's and stays on it; its width isn't limited. The numbers are the runner's.
    @MainActor
    func testOnALowScreenTheWindowIsAsTallAsTheScreen() async {
        let window = smallWindow()
        defer { AppKitTestSupport.closeWindowSafely(window) }
        let sizing = InteractionLatencyProbe.WindowSizing(
            window: { window }, visibleFrame: { _ in Self.lowScreen }, wait: { _ in })
        XCTAssertEqual(sizing.problem, "the window was 900×450 instead of 1320×674")
        let problem = await sizing.run()
        XCTAssertNil(problem)
        XCTAssertEqual(window.frame, NSRect(x: 120, y: 63, width: 1320, height: 674))
    }

    /// `list.down` in that run: "not shown", with the window at 900 by 450. Done again, and never
    /// counted as an interaction that didn't show.
    func testATryInAWindowTooSmallIsRedoneNotAMiss() {
        let small = "the window was 900×450 instead of 1320×860"
        var missed = InteractionLatency.MissedTries(wanted: 8)
        let noted = missed.miss(
            "not shown after 3 s", hadKeyWindow: true, windowProblem: small, state: "key window main")
        XCTAssertEqual(noted, "\(small) (key window main)")
        XCTAssertEqual(missed.problems, [])
        for _ in 0..<7 {
            XCTAssertTrue(missed.mayRedo)
            _ = missed.miss("nothing to press", hadKeyWindow: true, windowProblem: small, state: "")
        }
        XCTAssertFalse(missed.mayRedo, "a window that never stays big enough ends the step")
        XCTAssertEqual(missed.setupProblem, "8 tries got lost: \(small)")
    }

    // MARK: - Getting the keyboard back (#1240)

    /// The desktop as macOS 26 treats activation, as tried on a Mac: in front of an ordinary app,
    /// `activate(ignoringOtherApps:)`, `activate(from:)` and LaunchServices all bring the app back;
    /// in front of a system alert (UserNotificationCenter) only LaunchServices does.
    @MainActor
    private final class Desktop {
        static let alert = "UserNotificationCenter"
        var front = "Wax"
        var askedLaunchServices = 0

        /// `oldProbe`: what the probe did before #1240, `activate(ignoringOtherApps:)` alone.
        func reclaim(oldProbe: Bool = false) -> InteractionLatencyProbe.KeyboardReclaim {
            InteractionLatencyProbe.KeyboardReclaim(
                isActive: { self.front == "Wax" },
                // The old probe's activate(ignoringOtherApps:) and the new activate(from:) alike.
                activateFromFront: { if self.front != Self.alert { self.front = "Wax" } },
                activateThroughLaunchServices: {
                    guard !oldProbe else { return }
                    self.askedLaunchServices += 1
                    self.front = "Wax"
                },
                wait: { _, condition in condition() }
            )
        }
    }

    /// Runs 45 checks; before the 9th `thief` comes to the front and stays there, as in the run on
    /// #1217 where every try after it said "app active false". Returns how many checks measured
    /// and how many couldn't start.
    @MainActor
    private func runChecks(on desktop: Desktop, thief: String, oldProbe: Bool = false) async -> (
        measured: Int, setup: Int
    ) {
        var measured = 0
        var setup = 0
        for check in 0..<45 {
            if check == 8 { desktop.front = thief }
            await desktop.reclaim(oldProbe: oldProbe).run()
            if desktop.front == "Wax" { measured += 1 } else { setup += 1 }
        }
        return (measured, setup)
    }

    @MainActor
    func testChecksAfterASystemAlertTookTheKeyboardStillMeasure() async {
        // What #1240's run did: the old probe never got the keyboard back from the alert, and
        // the 37 checks after it failed as setup failures.
        let before = await runChecks(on: Desktop(), thief: Desktop.alert, oldProbe: true)
        XCTAssertEqual(before.setup, 37)

        let desktop = Desktop()
        let after = await runChecks(on: desktop, thief: Desktop.alert)
        XCTAssertEqual(after.measured, 45)
        XCTAssertEqual(after.setup, 0)
        XCTAssertEqual(desktop.askedLaunchServices, 1, "only once, when the alert took the keyboard")
    }

    @MainActor
    func testAnOrdinaryAppPassesTheKeyboardBackWithoutLaunchServices() async {
        let desktop = Desktop()
        let after = await runChecks(on: desktop, thief: "Xcode test host")
        XCTAssertEqual(after.measured, 45)
        XCTAssertEqual(desktop.askedLaunchServices, 0, "activate(from:) is enough, no reopen event")
    }

    /// ⌥⌘S, ⌥⌘R, ⌘→ and ⌘[ live only in the menu bar, and SwiftUI's menu bar items ignore a key
    /// made with `NSEvent.keyEvent`: in screenshot mode none of them ever did anything (#677). The
    /// probe's keys are made as the keyboard's are, from a Core Graphics event, on the key that
    /// types each character on this Mac's layout. `scripts/latency-test.sh` checks that the menu
    /// bar answers them.
    @MainActor
    func testProbeKeysAreTheKeyboardsKeys() {
        let keys: [InteractionLatencyProbe.Key] = [.s, .r, .k, .m, .q, .l, .f, .comma]
        for key in keys {
            let code = InteractionLatencyProbe.keyCode(for: key)
            guard
                let down = InteractionLatencyProbe.keyEvent(
                    code: code, [.command, .option], arrow: false, keyDown: true),
                let up = InteractionLatencyProbe.keyEvent(
                    code: code, [.command, .option], arrow: false, keyDown: false)
            else { return XCTFail("no key event for \(key)") }
            XCTAssertNotNil(down.cgEvent)
            XCTAssertEqual(down.type, .keyDown)
            XCTAssertEqual(up.type, .keyUp)
            XCTAssertEqual(down.charactersIgnoringModifiers, key.characters, "\(key) is on another key on this layout")
            XCTAssertEqual(
                down.modifierFlags.intersection([.command, .option, .shift, .control]), [.command, .option])
        }

        let right = InteractionLatencyProbe.keyEvent(
            code: InteractionLatencyProbe.keyCode(for: .rightArrow), [.command], arrow: true, keyDown: true
        )
        XCTAssertEqual(right?.charactersIgnoringModifiers, InteractionLatencyProbe.Key.rightArrow.characters)
        XCTAssertEqual(right?.modifierFlags.intersection([.command, .option, .shift, .control]), [.command])
    }

    /// The menu bar moves a shortcut whose character the layout can't type (Back's ⌘[ is ⌘ö on a
    /// Swiss German keyboard), so the probe looks up the key for the character the item shows.
    @MainActor
    func testProbeFindsTheKeyThatTypesACharacter() {
        for character in ["s", "r", "k", ","] {
            guard let code = InteractionLatencyProbe.keyCode(typing: character) else {
                return XCTFail("no key types \(character)")
            }
            XCTAssertEqual(
                InteractionLatencyProbe.keyEvent(code: code, [], arrow: false, keyDown: true)?
                    .charactersIgnoringModifiers,
                character
            )
        }
        XCTAssertNil(InteractionLatencyProbe.keyCode(typing: "\u{2603}"), "no key types a snowman")
    }

    /// The probe clicks Play or Pause in the player bar only (#680). A Home card or a song row
    /// with a Play button found first in the window would otherwise take the click, and
    /// `playback.toggle.click` would time out instead of timing play/pause.
    @MainActor
    func testPlayPauseIsLookedUpInThePlayerBarOnly() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        window.contentView = content
        // A Home card first in the window, with the same label.
        let page = NSView(frame: NSRect(x: 0, y: 120, width: 800, height: 480))
        let cardPlay = NSButton(frame: NSRect(x: 40, y: 300, width: 44, height: 44))
        cardPlay.setAccessibilityLabel("Play")
        page.addSubview(cardPlay)
        content.addSubview(page)
        // The bar along the bottom, its button inside a group as in the app.
        let bar = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 114))
        let controls = NSView(frame: bar.bounds)
        let barPlay = NSButton(frame: NSRect(x: 380, y: 60, width: 28, height: 28))
        barPlay.setAccessibilityLabel("Play")
        controls.addSubview(barPlay)
        controls.addSubview(ScrubberTrackCanvasView(frame: NSRect(x: 200, y: 20, width: 400, height: 18)))
        bar.addSubview(controls)
        content.addSubview(bar)

        // Where the probe clicks: the middle of the frame it found.
        func clicks(_ frame: NSRect?, _ button: NSButton) -> Bool {
            guard let frame else { return false }
            return window.convertToScreen(button.convert(button.bounds, to: nil)).contains(
                NSPoint(x: frame.midX, y: frame.midY))
        }
        XCTAssertTrue(InteractionLatencyProbe.playerBar(in: content) === bar)
        let frame = try XCTUnwrap(InteractionLatencyProbe.playerBarFrame(in: window, labelledAnyOf: ["Pause", "Play"]))
        XCTAssertTrue(clicks(frame, barPlay))
        // Searched in the whole window, the card comes first.
        XCTAssertTrue(
            clicks(InteractionLatencyProbe.accessibilityFrames(under: content, labelledAnyOf: ["Play"]).first, cardPlay)
        )
    }

    /// `settings.shortcut` (#800) presses ⌃⌥⇧J in the Keyboard page's field for Refresh, the
    /// way the probe makes a key, and waits for the field to show it as key caps. Each try then
    /// puts ⌘R back, or 7 of the 8 tries would find ⌃⌥⇧J already there. The chord must be free:
    /// on a taken one the field asks to replace instead of saving, and the try never shows.
    @MainActor
    func testShortcutStepRecordsItsChordAndPutsTheOldOneBack() throws {
        let store = CommandPaletteKeymapStore(
            settingsStore: SpotiglassSettingsStore(fileURL: makeCommandPaletteTestsTempSettingsURL()))
        let commandID = InteractionLatencyProbe.shortcutStepCommandID
        let before = try XCTUnwrap(store.primaryShortcut(for: commandID), "Refresh has ⌘R by default")
        var conflicts: [String] = []
        let field = HotkeyRecorderField(
            commandID: commandID,
            keymapStore: store,
            onRecordingChange: { _ in },
            onCaptureConflict: { _, other in conflicts.append(other) },
            onApplied: {}
        )
        let coordinator = HotkeyRecorderField.Coordinator(field)
        let view = RecorderKeyContainerView(frame: NSRect(x: 0, y: 0, width: 220, height: 32))
        view.coordinator = coordinator
        let new = try XCTUnwrap(InteractionLatencyProbe.shortcutStepShortcut)
        let chord = InteractionLatencyProbe.shortcutStepChord

        for _ in 0..<2 {
            view.testing_beginKeyCapture()
            XCTAssertTrue(view.isRecording)
            let press = try XCTUnwrap(
                InteractionLatencyProbe.keyEvent(code: chord.code, chord.modifiers, arrow: false, keyDown: true))
            coordinator.handleKeyDown(press, in: view)
            // The field saves it right after the frame that shows it (#815).
            let deadline = Date().addingTimeInterval(2)
            while view.savingShortcut != nil, Date() < deadline {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
            }

            XCTAssertEqual(conflicts, [], "⌃⌥⇧J is taken")
            XCTAssertNil(store.lastError)
            XCTAssertFalse(view.isRecording)
            XCTAssertEqual(view.content, .keys(new.displayChips))
            XCTAssertEqual(store.primaryShortcut(for: commandID), new)

            try InteractionLatencyProbe.restoreShortcut(before, of: commandID, in: store)
            XCTAssertEqual(store.primaryShortcut(for: commandID), before)
            XCTAssertEqual(view.content, .keys(before.displayChips))
        }

        // A command with no shortcut goes back to none.
        try store.clearBinding(commandID: commandID)
        try store.setBinding(commandID: commandID, shortcut: new, replaceConflicting: false)
        try InteractionLatencyProbe.restoreShortcut(nil, of: commandID, in: store)
        XCTAssertNil(store.primaryShortcut(for: commandID))
    }

    /// The probe opens a Settings page by its row in Settings' sidebar, so the row order it counts
    /// must be the list's own. A wrong count put Keyboard one row too far down, past the last row,
    /// so `settings.shortcut` never found its page (#800). Account heads the list (#1203).
    func testSettingsPagesAreClickedByTheirSidebarRow() {
        XCTAssertEqual(SpotiglassSettingsView.sidebarRows, [.account, .equalizer, .appearance, .keyboard])
    }

    /// ↑ in the lyrics is timed only when the song starts no new line around the press (#1409).
    func testAKeyInTheLyricsWaitsForTheNextLineToPass() {
        let lines = [1000, 3000].enumerated().map { SyncedLyricLine(id: $0, startTimeMs: $1, words: "la") }
        func starts(at positionMs: Int) -> Bool {
            InteractionLatency.lineStarts(within: 0.6, of: positionMs, in: lines)
        }
        XCTAssertFalse(starts(at: 2399), "the next line is far enough off")
        XCTAssertTrue(starts(at: 2400))
        XCTAssertTrue(starts(at: 2999))
        XCTAssertFalse(starts(at: 3000), "the line has started; the list's own glide is waited for")
        XCTAssertFalse(starts(at: 9000), "no line comes after the last")
    }
}
