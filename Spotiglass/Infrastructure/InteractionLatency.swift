import AppKit

/// Every interaction in Wax shows its first visible result within 50 ms (#656). These types hold
/// what the latency probe measures and decide whether a run passes; the probe itself
/// (``InteractionLatencyProbe``) drives the real app.
enum InteractionLatency {
    /// The most any interaction may take, from the input to the first frame that shows it.
    static let budgetMilliseconds = 50.0

    /// Set by `scripts/latency-test.sh` to the file the report is written to. Only read in
    /// screenshot mode, so a normal launch never runs the probe.
    static let environmentKey = "WAX_LATENCY_PROBE"

    /// Where the probe writes its report, or `nil` when the probe isn't on. Screenshot mode must be
    /// on too: the probe presses keys and clicks in the window, which only the sample library may
    /// see.
    static func reportURL(in environment: [String: String], screenshotModeActive: Bool) -> URL? {
        guard screenshotModeActive,
            let path = environment[environmentKey],
            path.hasPrefix("/")
        else { return nil }
        return URL(fileURLWithPath: path)
    }

    /// What a run with `--only <ids>` (`WAX_LATENCY_ONLY`) does with a step. A step timed on one
    /// try only, for something that happens the first time after launch, still runs ahead of the
    /// rest, as in a full run, but stays out of the report unless asked for: left out, its
    /// first-time cost landed on the first try of whatever came first. The first menu shortcut
    /// after launch loads a framework for the menu bar's donations (12-20 ms), which made
    /// `--only menu.pinAfterClick`'s first try 54 ms (#1271).
    enum StepInRun: Equatable {
        case timed, warmUp, skipped
    }

    static func stepInRun(_ id: String, once: Bool, only: String?) -> StepInRun {
        let ids = Set((only ?? "").split(separator: ",").map(String.init))
        if ids.isEmpty || ids.contains(id) { return .timed }
        return once ? .warmUp : .skipped
    }

    /// What goes into the report from a step that ran: all of it when timed; from a warm-up only a
    /// measurement that didn't get through (no key window, or a try that never showed), since the
    /// tries after it then didn't start from where a full run would.
    static func reported(_ measured: [Measurement], _ inRun: StepInRun) -> [Measurement] {
        guard inRun == .warmUp else { return inRun == .timed ? measured : [] }
        return measured.filter { $0.setupProblem != nil || $0.timedOut > 0 }
    }

    /// What the probe writes to the progress file `scripts/latency-wait.sh` reads, once a step
    /// runs: the step on the first line, how many tries of the run got through (their result
    /// showed), and what last kept a try from getting through, on one line. The wait stops a run
    /// whose tries stop getting through, however many steps still start: steps of 8 tries that
    /// each fail just under the step limit ran on silently for half an hour (#1305).
    static func progressText(step: String, triesThrough: Int, lastProblem: String?) -> String {
        var lines = [step, "tries through: \(triesThrough)"]
        if let lastProblem {
            lines.append("last problem: " + lastProblem.split(whereSeparator: \.isNewline).joined(separator: " "))
        }
        return lines.joined(separator: "\n")
    }

    /// Whether one of the lyrics' `lines` starts in the `seconds` after `positionMs`: the list then
    /// glides to it, and a key pressed meanwhile times that glide too (#1409).
    static func lineStarts(within seconds: Double, of positionMs: Int, in lines: [SyncedLyricLine]) -> Bool {
        let end = positionMs + Int(seconds * 1000)
        return lines.contains { $0.startTimeMs > positionMs && $0.startTimeMs <= end }
    }

    /// The tries of one interaction that didn't get through. A try the app had no key window for
    /// proves nothing about the app: the input went to another app's window, so it is done again,
    /// up to as many times as there are tries (at least three) (#1195). That holds wherever the
    /// window went: before the try got ready, after the input, or in the pause between them,
    /// where `start` then finds nothing to press (#1309). The same goes for a try another app was in
    /// the way of (`inTheWay(windows:ownPID:menusCount:heldAt:)`), and for one whose window had
    /// become too small, where what it presses can be out of reach (#1450).
    struct MissedTries: Equatable {
        let wanted: Int
        private(set) var problems: [String] = []
        private(set) var redone = 0
        /// What took the tries that are done again, in the order they went, once each.
        private var lostTo: [String] = []
        /// Why no more tries are done, in the words of the report.
        var setupProblem: String {
            lostTo == [Self.keyboard]
                ? "the app had no key window in \(redone) tries: \(Self.keyboard)"
                : "\(redone) tries got lost: \(lostTo.joined(separator: ", "))"
        }
        private static let keyboard = "another app kept the keyboard"

        init(wanted: Int) { self.wanted = wanted }

        /// Whether the app may do another try after one that got lost.
        var mayRedo: Bool { redone < max(wanted, 3) }

        /// Counts a try that didn't get through. Without a key window, or with something of another
        /// app `inTheWay`, or in a window too small (`windowProblem`), it is done again; else
        /// `problem` counts against the interaction. Returns what to note in the progress file.
        mutating func miss(
            _ problem: String, hadKeyWindow: Bool, inTheWay: String? = nil, windowProblem: String? = nil, state: String
        ) -> String {
            guard hadKeyWindow else {
                lose(to: Self.keyboard)
                return "no key window (\(state))"
            }
            if let inTheWay {
                lose(to: "\(inTheWay) was in the way")
                return "\(inTheWay) in the way (\(state))"
            }
            if let windowProblem {
                lose(to: windowProblem)
                return "\(windowProblem) (\(state))"
            }
            problems.append("\(problem) (\(state))")
            return problems[problems.count - 1]
        }

        private mutating func lose(to cause: String) {
            redone += 1
            if !lostTo.contains(cause) { lostTo.append(cause) }
        }
    }

    /// What of another app takes input away from this one right now, though this one is active and
    /// has its key window: the mouse button held for a drag, or, for the few interactions whose
    /// clicks they take (`menusCount`), an open menu or Spotlight.
    /// `windows` are the ones on screen, front to back, as `CGWindowListCopyWindowInfo` lists them;
    /// `heldAt` is where the pointer is while the real mouse button is down.
    static func inTheWay(
        windows: [[String: Any]], ownPID: Int, menusCount: Bool, heldAt pointer: CGPoint?
    ) -> String? {
        func name(_ window: [String: Any]) -> String {
            "\(window[kCGWindowOwnerName as String] as? String ?? "an app") (\(window[kCGWindowOwnerPID as String] as? Int ?? 0))"
        }
        for window in windows where menusCount && window[kCGWindowOwnerPID as String] as? Int != ownPID {
            switch window[kCGWindowLayer as String] as? Int {
            case 101: return "an open menu of \(name(window))"
            case 23: return "\(name(window)), over all windows,"  // Spotlight; its window is Siri's
            default: continue
            }
        }
        guard let pointer else { return nil }
        let under = windows.first {
            ($0[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }?
                .contains(pointer) == true
        }
        return "the mouse button held in \(under.map(name) ?? "the desktop")"
    }

    /// What the probe waits for before its first interaction: the main window, the sample library
    /// and the player (#1230). A launch that never got there said only "never became ready"; this
    /// names what was missing, in the progress file while it waits and in the report after.
    struct LaunchState: Equatable {
        /// A main window exists, key or not.
        let windowShown: Bool
        let windowIsKey: Bool
        let appIsActive: Bool
        /// The app in front, when it isn't this one.
        let appInFront: String?
        /// `nil` once the playlists are loaded, else the state they're in.
        let library: String?
        /// `nil` once a song plays, else the player's state.
        let player: String?

        var isReady: Bool { windowShown && library == nil && player == nil }

        /// What is still missing, in a word each.
        var waitingFor: [String] {
            (windowShown ? [] : ["window"]) + (library == nil ? [] : ["library"]) + (player == nil ? [] : ["player"])
        }

        /// The step `scripts/latency-wait.sh` names when the launch takes too long.
        var progressLine: String {
            "the launch (" + (isReady ? "ready" : "waiting for: \(waitingFor.joined(separator: ", "))") + ")"
        }

        /// The report's setup failure when the launch never got ready.
        var failure: String {
            var missing: [String] = []
            if !windowShown { missing.append("the window (none shown)") }
            if let library { missing.append("the library (\(library))") }
            if let player { missing.append("the player (\(player))") }
            let focus =
                "window key: \(windowIsKey ? "yes" : "no"), app active: \(appIsActive ? "yes" : "no")"
                + (appInFront.map { ", in front: \($0)" } ?? "")
            return "the launch never got ready, waiting for \(missing.joined(separator: ", ")) (\(focus))"
        }
    }

    /// The probe's limit for the launch (#1229). On a busy Mac the window, the library and the
    /// player can each take a while, and one limit for all three stopped launches that kept
    /// moving. Each time one of them is ready for the first time the limit starts over; a launch
    /// that sits on the same thing for `limit` seconds ends. Something that was ready and went
    /// again (the window closed) starts nothing over when it comes back, so a launch going back
    /// and forth still ends.
    struct LaunchClock {
        static let stages = ["window", "library", "player"]
        let limit: Double
        private(set) var deadline: Double
        private var everReady: Set<String>?

        init(limit: Double, now: Double) {
            self.limit = limit
            deadline = now + limit
        }

        /// True once the launch has gone `limit` seconds without a stage ready for the first time.
        mutating func ranOut(_ state: LaunchState, now: Double) -> Bool {
            let ready = Set(Self.stages).subtracting(state.waitingFor)
            if let everReady {
                if !ready.isSubset(of: everReady) { deadline = now + limit }
                self.everReady = everReady.union(ready)
            } else {
                everReady = ready
            }
            return now >= deadline
        }
    }

    /// The main thread's work during an animation, added up per display refresh (#937). Core
    /// Animation commits once per run loop pass, and a pass isn't a refresh: two short passes can
    /// share one refresh and together miss it. Each pass counts towards the refresh it started in,
    /// so those two add up, while a pass that overran into the next refresh stays its own frame
    /// and the pass that runs right after it, with no sleep between them, starts the next one.
    struct RefreshFrames {
        /// One refresh's deadline from the display link, and the time between refreshes. Fixed for
        /// the whole animation, so a refresh keeps its number from the first pass to the last.
        let deadline: Double
        let period: Double

        /// The work of each refresh that had any, in milliseconds, in order, but the last.
        private var finished: [Double] = []
        private var current: (refresh: Int, milliseconds: Double)?

        init(deadline: Double, period: Double) {
            self.deadline = deadline
            self.period = period
        }

        /// The refresh whose interval (the deadline before it, its own deadline] holds `time`.
        func refresh(at time: Double) -> Int {
            Int(((time - deadline) / period).rounded(.up))
        }

        /// A pass that started at `startedAt` (on waking, or right after the last commit when the
        /// main thread didn't sleep) and worked for `seconds` before its commit.
        mutating func add(passStartedAt startedAt: Double, seconds: Double) {
            let refresh = refresh(at: startedAt)
            if let current, current.refresh == refresh {
                self.current = (refresh, current.milliseconds + seconds * 1000)
            } else {
                if let current { finished.append(current.milliseconds) }
                current = (refresh, seconds * 1000)
            }
        }

        /// Every refresh's work, the one still open included.
        var all: [Double] { finished + (current.map { [$0.milliseconds] } ?? []) }
    }

    /// One interaction as the probe ran it: every try's time, or why it never showed.
    struct Measurement: Codable, Equatable {
        /// Stable id, e.g. `palette.open`; the docs table and CI output use it.
        let id: String
        /// What the user does, in plain words.
        let title: String
        /// Milliseconds from the input to the first frame that showed it, one per try. A try whose
        /// result never showed within the probe's timeout isn't in here: see ``timedOut``.
        let milliseconds: [Double]
        /// Tries whose result never showed.
        let timedOut: Int
        /// For each try that never showed, what went wrong and what the app showed then, so a
        /// failure can be told apart from a probe that lost its way.
        var problems: [String] = []
        /// What this one is held to, when not ``InteractionLatency/budgetMilliseconds``: the work
        /// of a follow-up frame gets one display refresh (#752).
        var budgetMilliseconds: Double?
        /// Set when the probe couldn't get its tries done because the app had no key window
        /// (another app on the same desktop took the keyboard and kept it) or its window stayed too
        /// small: a setup failure, not a slow interaction (#1195, #1450).
        var setupProblem: String?
        /// Tries done again because another app had the keyboard or the pointer, or the window was
        /// too small, for the report.
        var triesRedone = 0

        var median: Double? {
            let sorted = milliseconds.sorted()
            guard !sorted.isEmpty else { return nil }
            let middle = sorted.count / 2
            return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
        }

        /// The time the budget is checked against. Shared CI machines now and then stall a whole
        /// process for a frame or two, so the one worst try is dropped (a try that never showed
        /// counts as the worst); a second slow one fails the run. Every try still shows in the
        /// report.
        var gated: Double? {
            let tries = milliseconds.sorted() + Array(repeating: Double.infinity, count: timedOut)
            guard tries.count >= 3 else { return tries.last }
            return tries[tries.count - 2]
        }

        var isWithinBudget: Bool {
            guard setupProblem == nil, let gated else { return false }
            return gated <= budgetMilliseconds ?? InteractionLatency.budgetMilliseconds
        }
    }

    /// How long the launch took on a run (#1236): from the process starting to the first frame with
    /// the main window ordered in, and to the first frame with the library's playlists in it, one
    /// display refresh included as for every time. Reported, not held to a budget.
    struct Launch: Codable, Equatable {
        var firstWindowMilliseconds: Double?
        var libraryMilliseconds: Double?

        var isComplete: Bool { firstWindowMilliseconds != nil && libraryMilliseconds != nil }

        /// A frame was committed `milliseconds` after the process started. The library counts only
        /// in a frame that has the window too: a library loaded without a window isn't on screen.
        mutating func frameCommitted(afterMilliseconds milliseconds: Double, windowOrderedIn: Bool, libraryShown: Bool)
        {
            guard windowOrderedIn else { return }
            if firstWindowMilliseconds == nil { firstWindowMilliseconds = milliseconds }
            if libraryMilliseconds == nil, libraryShown { libraryMilliseconds = milliseconds }
        }

        /// When this process started, from the kernel: earlier than anything the app itself can see.
        static func processStartDate() -> Date? {
            var info = kinfo_proc()
            var size = MemoryLayout<kinfo_proc>.stride
            var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
            guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
            let started = info.kp_proc.p_un.__p_starttime
            return Date(timeIntervalSince1970: Double(started.tv_sec) + Double(started.tv_usec) / 1_000_000)
        }
    }

    /// Which frames count for ``Launch`` (#1236): every committed frame until both times are in, or
    /// until the probe starts pressing keys. The probe being ready doesn't end it: ready is the
    /// model's state (the library loaded), and the frame that first shows the library can still be
    /// to come.
    struct LaunchWatch {
        private(set) var launch = Launch()
        private(set) var isWatching = true

        mutating func frameCommitted(afterMilliseconds milliseconds: Double, windowOrderedIn: Bool, libraryShown: Bool)
        {
            guard isWatching else { return }
            launch.frameCommitted(
                afterMilliseconds: milliseconds, windowOrderedIn: windowOrderedIn, libraryShown: libraryShown)
            if launch.isComplete { isWatching = false }
        }

        /// Whether a frame has the main window, covered by another app or not. What macOS says about
        /// it being visible doesn't count: behind another app that comes only once the window is
        /// brought forward, so the launch's times said how long that took (#1276).
        @MainActor
        static func isOrderedIn(_ window: NSWindow?) -> Bool { window?.isVisible ?? false }

        /// The first key is about to go out: whatever is missing by now stays missing, so a launch
        /// without a window adds no work to the tries.
        mutating func probeStartsPressing() { isWatching = false }
    }

    /// Takes the launch's frames from the main run loop (#1236), right after Core Animation commits
    /// each one. It stops itself, and only when ``LaunchWatch`` says frames no longer count: both
    /// times are in, or the probe presses its first key. The probe being ready is not the end: the
    /// model can have the library a frame before the window shows it.
    @MainActor
    final class LaunchObserver {
        private(set) var watch = LaunchWatch()
        private var observer: CFRunLoopObserver?

        /// `elapsed` gives the milliseconds since the process started, one refresh included;
        /// `shown` what the frame just committed shows.
        init(elapsed: @escaping () -> Double, shown: @escaping () -> (windowOrderedIn: Bool, libraryShown: Bool)) {
            // Core Animation commits at order 2000000 before the run loop sleeps; this runs after it.
            let observer = CFRunLoopObserverCreateWithHandler(
                kCFAllocatorDefault,
                CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue,
                true,
                2_000_001
            ) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let frame = shown()
                    self.watch.frameCommitted(
                        afterMilliseconds: elapsed(), windowOrderedIn: frame.windowOrderedIn,
                        libraryShown: frame.libraryShown)
                    if !self.watch.isWatching { self.stop() }
                }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            self.observer = observer
        }

        /// The first key is about to go out: see ``LaunchWatch/probeStartsPressing()``.
        func probeStartsPressing() {
            watch.probeStartsPressing()
            stop()
        }

        private func stop() {
            guard let observer else { return }
            CFRunLoopObserverInvalidate(observer)
            self.observer = nil
        }
    }

    struct Report: Codable, Equatable {
        /// `CFBundleShortVersionString` of the build that was measured.
        let appVersion: String
        /// `Release` or `Debug`: only Release times count.
        let configuration: String
        /// One display refresh in milliseconds, already added to every time: the frame the probe
        /// sees committed reaches the screen at the next refresh.
        let frameMilliseconds: Double
        let measurements: [Measurement]
        /// Set when the probe couldn't start measuring at all (no window, the library never
        /// loaded), so a broken setup fails instead of passing with nothing measured.
        let setupFailure: String?
        /// How long the launch took (#1236); missing in reports from before it was measured.
        var launch: Launch?

        var passes: Bool {
            setupFailure == nil && !measurements.isEmpty && measurements.allSatisfy(\.isWithinBudget)
        }

        /// Nothing was slow: only checks whose tries got lost failed (#1195, #1450).
        private var onlySetupProblems: Bool {
            setupFailure == nil && measurements.contains { $0.setupProblem != nil }
                && measurements.allSatisfy { $0.setupProblem != nil || $0.isWithinBudget }
        }

        /// One line per interaction, for the CI log and `scripts/latency-test.sh`.
        func summaryLines() -> [String] {
            var lines = [
                "Wax \(appVersion) (\(configuration)), one frame = \(Self.format(frameMilliseconds)) ms included: "
                    + (passes
                        ? "every interaction within budget"
                        : onlySetupProblems ? "a check couldn't run, see SETUP below" : "over budget")
            ]
            if let setupFailure { lines.append("setup failed: \(setupFailure)") }
            if let launch {
                let shown = { (value: Double?) in value.map { "\(Self.format($0)) ms" } ?? "never" }
                lines.append(
                    "launch: first window \(shown(launch.firstWindowMilliseconds)), "
                        + "library \(shown(launch.libraryMilliseconds)) after the process started")
            }
            for m in measurements {
                let verdict = m.setupProblem != nil ? "SETUP" : m.isWithinBudget ? "ok  " : "SLOW"
                let tries = m.milliseconds.map { Self.format($0) }.joined(separator: " ")
                let timeouts =
                    m.timedOut > 0
                    ? "  (\(m.timedOut) never showed: \(Set(m.problems).sorted().joined(separator: "; ")))" : ""
                let setup = m.setupProblem.map { "  (setup failed: \($0))" } ?? ""
                let redone =
                    m.triesRedone > 0
                    ? "  (\(m.triesRedone) \(m.triesRedone == 1 ? "try" : "tries") redone: another app was in the way or the window too small)"
                    : ""
                lines.append(
                    "\(verdict) \(m.id.padding(toLength: 24, withPad: " ", startingAt: 0)) "
                        + "median \(m.median.map(Self.format) ?? "-") ms, checked \(m.gated.map { $0.isFinite ? Self.format($0) : "never" } ?? "-") ms"
                        + "  [\(tries)]\(timeouts)\(setup)\(redone)  \(m.title)"
                )
            }
            return lines
        }

        static func format(_ value: Double) -> String {
            String(format: "%.1f", value)
        }
    }
}
