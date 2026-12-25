import AppKit
import Combine
import SwiftUI
import XCTest

@testable import Spotiglass

/// ⌘, took 100-130 ms because every open built the Settings window and all its views again
/// (#676). These replay an open, a close and a second open.
@MainActor
final class SettingsWindowControllerTests: XCTestCase {
    private var controllers: [SettingsWindowController] = []
    /// What the test's input source does when the run loop serves it (its perform can't capture).
    private static var onKeyPress: (() -> Void)?

    override func tearDown() {
        ViewTestHost.tearDownAll()
        for controller in controllers {
            controller.window.map(AppKitTestSupport.closeWindowSafely)
        }
        controllers = []
        super.tearDown()
    }

    /// Off screen and never key: the test host must not take focus from whoever uses the Mac (#418).
    private func makeController() -> SettingsWindowController {
        let controller = SettingsWindowController(
            frameAutosaveName: nil,
            present: { window in
                // Behind every other window and never key: it counts as shown, but takes
                // nothing from whoever uses the Mac.
                window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
                window.orderBack(nil)
            }
        )
        controllers.append(controller)
        return controller
    }

    func testOpeningAgainAfterACloseShowsTheWindowAlreadyBuilt() throws {
        let controller = makeController()
        var builds = 0
        let content = { () -> Text in
            builds += 1
            return Text(verbatim: "Settings")
        }

        controller.show { content() }
        let window = try XCTUnwrap(controller.window)
        let hosting = try XCTUnwrap(window.contentViewController)
        XCTAssertTrue(window.isVisible)

        window.performClose(nil)
        XCTAssertFalse(window.isVisible)

        controller.show { content() }

        XCTAssertTrue(controller.window === window, "a close must not throw the window away")
        XCTAssertTrue(window.contentViewController === hosting, "nor the views in it")
        XCTAssertEqual(builds, 1, "opening again must not build the content again")
        XCTAssertEqual(controller.contentBuildCount, 1)
        XCTAssertTrue(window.isVisible)
    }

    /// A fresh window opened on Equalizer with no search and no shortcut being recorded; the
    /// kept window has to start over the same way after each close.
    func testEachOpenAfterACloseStartsOver() async throws {
        let controller = makeController()
        let appearances = AppearanceLog()
        controller.show { StateProbe(log: appearances) }
        let appeared = await AppKitTestSupport.settle(until: { !appearances.tokens.isEmpty })
        XCTAssertTrue(appeared)
        let first = try XCTUnwrap(appearances.tokens.last)

        // Shown again without a close: the same state.
        controller.show { StateProbe(log: appearances) }
        await AppKitTestSupport.settle()
        XCTAssertEqual(appearances.tokens.last, first)

        try XCTUnwrap(controller.window).performClose(nil)
        // The content starts over after the close, while the window is off screen.
        let startedOver = await AppKitTestSupport.settle(until: { appearances.disappearances == 1 })
        XCTAssertTrue(startedOver)
        controller.show { StateProbe(log: appearances) }
        let reopened = await AppKitTestSupport.settle(until: { appearances.tokens.last != first })
        XCTAssertTrue(reopened)

        let afterClose = try XCTUnwrap(appearances.tokens.last)
        XCTAssertNotEqual(afterClose, first, "state from before the close must not survive it")
        XCTAssertEqual(appearances.disappearances, 1, "the old content disappears, so its panes clean up")
    }

    /// The window is built shortly after launch, so the first ⌘, doesn't build it either: it
    /// took about 250 ms where every later one took 40.
    func testTheFirstOpenShowsTheWindowBuiltAfterLaunch() throws {
        let controller = makeController()
        var builds = 0
        controller.prepare {
            builds += 1
            return Text(verbatim: "Settings")
        }
        let window = try XCTUnwrap(controller.window)
        XCTAssertFalse(window.isVisible, "built, not shown")

        controller.prepare { Text(verbatim: "again") }
        controller.show {
            builds += 1
            return Text(verbatim: "Settings")
        }

        XCTAssertEqual(builds, 1)
        XCTAssertTrue(controller.window === window)
        XCTAssertTrue(window.isVisible)
    }

    func testTheWindowKeepsTheSettingsSceneSizeAndCantBeResized() throws {
        let controller = makeController()
        controller.show { Text(verbatim: "Settings") }
        let window = try XCTUnwrap(controller.window)

        let size = window.contentRect(forFrameRect: window.frame).size
        XCTAssertEqual(size.width, SpotiglassDesign.settingsWindowWidth)
        XCTAssertEqual(size.height, SpotiglassDesign.settingsWindowHeight)
        XCTAssertFalse(window.styleMask.contains(.resizable))
    }

    /// Shown once on a desktop and closed, the kept window came back on that desktop: ⌘, over a
    /// main window in full screen switched away from it. The Settings scene's new window opened
    /// on the Space in use, so a closed window has to come back there too.
    func testAClosedWindowComesBackOnTheSpaceInUseAndAnOpenOneStaysPut() async throws {
        var shownWithMoveToActiveSpace: [Bool] = []
        let controller = SettingsWindowController(frameAutosaveName: nil) { window in
            shownWithMoveToActiveSpace.append(window.collectionBehavior.contains(.moveToActiveSpace))
            window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
            window.orderBack(nil)
        }
        controllers.append(controller)

        controller.show { Text(verbatim: "Settings") }
        let window = try XCTUnwrap(controller.window)
        await AppKitTestSupport.settle()
        XCTAssertFalse(
            window.collectionBehavior.contains(.moveToActiveSpace),
            "only for the show: an open window doesn't follow the user to other desktops"
        )

        controller.show { Text(verbatim: "Settings") }
        window.performClose(nil)
        controller.show { Text(verbatim: "Settings") }

        XCTAssertEqual(
            shownWithMoveToActiveSpace, [true, false, true], "closed: on the Space in use; open: stays where it is")
    }

    /// The player bar's Reconnect and the palette's Open Settings reach Settings through the
    /// environment: the app's own window, not SwiftUI's `openSettings`, which only opens a
    /// `Settings` scene the app no longer has.
    func testAViewsSettingsActionShowsTheAppsWindow() async throws {
        let controller = makeController()
        ViewTestHost.host(
            OpensSettingsOnAppear()
                .environment(
                    \.openWaxSettings,
                    OpenWaxSettingsAction {
                        controller.show { Text(verbatim: "Settings") }
                    })
        )

        let shown = await AppKitTestSupport.settle(until: { controller.window?.isVisible == true })
        XCTAssertTrue(shown, "the view's Settings action never showed the window")
    }

    /// Taking key costs a key change and a redraw of the main window as inactive. Handed to the main
    /// queue it ran before the frame that shows Settings was committed, and held that frame back by
    /// about 25 ms: the run loop drains the main queue first.
    func testSettingsTakesKeyOnlyOnceTheFrameThatShowsItIsCommitted() {
        let log = EventLog()
        // At Core Animation's own place in the run loop's pass (`beforeWaiting`, order 2,000,000).
        let commits = CFRunLoopObserverCreateWithHandler(
            kCFAllocatorDefault,
            CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue,
            true,
            2_000_000
        ) { _, _ in log.events.append("commit") }
        CFRunLoopAddObserver(CFRunLoopGetMain(), commits, .commonModes)
        defer { CFRunLoopObserverInvalidate(commits) }
        let window = OrderLoggingWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        window.log = log

        // From an input source, like the one that delivers ⌘,: only there does the run loop drain
        // the main queue between the event and the commit.
        Self.onKeyPress = {
            log.events.append("press")
            SettingsWindowController.orderFrontThenMakeKey(window) { log.events.append("activate") }
        }
        defer { Self.onKeyPress = nil }
        var context = CFRunLoopSourceContext()
        context.perform = { _ in MainActor.assumeIsolated { SettingsWindowControllerTests.onKeyPress?() } }
        let press = CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &context)
        CFRunLoopAddSource(CFRunLoopGetMain(), press, .commonModes)
        defer { CFRunLoopSourceInvalidate(press) }

        CFRunLoopSourceSignal(press)
        // Ends as soon as the window takes key; the time only bounds a run where it never does.
        let ended = CFRunLoopRunInMode(.defaultMode, 60, false)

        XCTAssertEqual(ended, .stopped, "Settings never took key")
        XCTAssertEqual(
            Array(log.events.drop { $0 != "press" }.prefix(5)), ["press", "front", "commit", "activate", "key"],
            "on screen first, key only after that frame"
        )
    }

    func testOnlyItsOwnWindowCountsAsSettings() throws {
        let controller = makeController()
        controller.show { Text(verbatim: "Settings") }

        XCTAssertTrue(SettingsWindowController.isSettingsWindow(controller.window))
        let other = OffscreenTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
        other.isReleasedWhenClosed = false
        XCTAssertFalse(SettingsWindowController.isSettingsWindow(other))
        XCTAssertFalse(SettingsWindowController.isSettingsWindow(nil))
    }

    /// The main window going behind Settings only changes a View menu title. Published by the
    /// scene registry, it re-ran the app's whole scene and menu tree on every ⌘, (about 20 ms).
    func testTheMainWindowGoingBehindSettingsLeavesTheRegistryAlone() {
        let registry = SpotiglassSceneRegistry()
        var registryChanges = 0
        var frontChanges = 0
        let registryWatch = registry.objectWillChange.sink { registryChanges += 1 }
        let frontWatch = registry.mainWindowFront.objectWillChange.sink { frontChanges += 1 }
        defer {
            registryWatch.cancel()
            frontWatch.cancel()
        }

        registry.mainWindowResignedKey()

        XCTAssertFalse(registry.mainWindowFront.isInFront)
        XCTAssertEqual(frontChanges, 1, "the View menu still hears it")
        XCTAssertEqual(registryChanges, 0, "nothing else that watches the registry does")
    }
}

@MainActor
private final class EventLog {
    var events: [String] = []
}

/// Logs being ordered in and made key without doing either: the test host takes no focus (#418).
private final class OrderLoggingWindow: OffscreenTestWindow {
    var log: EventLog?

    override func orderFront(_ sender: Any?) { log?.events.append("front") }
    override func makeKey() {
        log?.events.append("key")
        CFRunLoopStop(CFRunLoopGetMain())
    }
}

@MainActor
private final class AppearanceLog {
    var tokens: [UUID] = []
    var disappearances = 0
}

/// Holds one piece of view state and reports it, like a pane's selection or search text.
///
/// A state object, made once for each identity of the view. A `@State` initial value is part of
/// the view value the window keeps, and built with CI's Xcode 26 a rebuilt identity started from
/// that same `UUID()`, so the test couldn't tell the new state from the old.
private struct StateProbe: View {
    let log: AppearanceLog
    @StateObject private var state = ProbeState()

    var body: some View {
        Text(verbatim: state.token.uuidString)
            .onAppear { log.tokens.append(state.token) }
            .onDisappear { log.disappearances += 1 }
    }
}

/// A view that opens Settings the way the player bar's Reconnect does.
private struct OpensSettingsOnAppear: View {
    @Environment(\.openWaxSettings) private var openSettings

    var body: some View {
        Color.clear.onAppear { openSettings() }
    }
}

@MainActor
private final class ProbeState: ObservableObject {
    let token = UUID()
}
