import AppKit
import SwiftUI
import XCTest

@testable import Spotiglass

/// Shared AppKit helpers for deterministic focus and layout in unit tests.
@MainActor
enum AppKitTestSupport {
    /// Makes sure `NSApp` exists. It deliberately never activates the app: the test host stays
    /// in the background so a test run never takes focus from whoever is using the Mac (#418).
    static func activateAppIfNeeded() {
        if NSApp == nil {
            _ = NSApplication.shared
        }
    }

    /// The native tables (`List` on macOS) inside `view`, outermost first.
    static func tables(in view: NSView?) -> [NSTableView] {
        guard let view else { return [] }
        return (view as? NSTableView).map { [$0] } ?? view.subviews.flatMap { tables(in: $0) }
    }

    /// Makes the lists created from now on show their scroll bars as on a Mac that always shows them
    /// (`.legacy`) or only while scrolling (`.overlay`), whatever this Mac has: that depends on its
    /// settings and on whether a mouse or a trackpad is connected. Returns what puts it back.
    static func preferScrollers(_ style: NSScroller.Style) throws -> () -> Void {
        let method = try XCTUnwrap(
            class_getClassMethod(NSScroller.self, #selector(getter: NSScroller.preferredScrollerStyle)))
        let preferred: @convention(block) (AnyObject) -> Int = { _ in style.rawValue }
        let replacement = imp_implementationWithBlock(preferred)
        let original = method_setImplementation(method, replacement)
        return {
            method_setImplementation(method, original)
            imp_removeBlock(replacement)
        }
    }

    /// Lets every window catch up with what the test just changed, without waiting for a fixed
    /// time (#567): lays out and draws each window (which runs the pending SwiftUI updates and
    /// starts the `.task`s they changed), then turns the main run loop until a turn finds nothing
    /// left to handle, main-queue work included. Each pass ends the moment its work is done,
    /// however busy the machine, so a check that something did NOT happen runs after the view had
    /// its chance. It doesn't wait for timers or animations: wait for those with
    /// ``pumpRunLoop(until:timeout:)`` and the condition the test needs.
    ///
    /// It asks the run loop whether it handled anything rather than queueing a marker on the main
    /// queue: an async test already runs inside a main-queue job, and the main queue doesn't drain
    /// nested inside one, so a marker would never run there.
    static func settle(passes: Int = 3) {
        settleRunLoop(passes: passes)
    }

    /// ``settle(passes:)`` for async tests. Their body runs inside a main-actor job, and the
    /// synchronous barrier never lets other main-actor work (or the main queue) run however long
    /// it turns: this one suspends after each pass so that work runs too, before a check that
    /// something did NOT happen. Swift picks it wherever the call can await: in an async test
    /// itself and in its async helpers. A synchronous helper called from an async test still gets
    /// the synchronous barrier, so a helper that settles before such a check must be async and
    /// await this one (#695).
    static func settle(passes: Int = 3) async {
        for _ in 0..<passes {
            settleRunLoop(passes: 1)
            await ViewTestHost.renderPendingUpdates(passes: 1)
        }
    }

    private static func settleRunLoop(passes: Int) {
        for _ in 0..<passes {
            for window in NSApp?.windows ?? [] {
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }
            // Bounded by turns, not time: a run loop that never goes idle stops here instead of
            // hanging the test.
            for _ in 0..<10_000 {
                guard CFRunLoopRunInMode(.defaultMode, 0, true) == .handledSource else { break }
            }
        }
    }

    /// Runs the main run loop until `condition` holds: for something an app timer does, so the
    /// test waits for it however late a busy machine fires it, instead of for a fixed time
    /// (#510). Returns whether it held before `timeout`.
    ///
    /// The default timeout is no time window: it only sits under the 120 s per-test limit, which
    /// can't stop a synchronous loop on the main thread, so a condition that never holds fails
    /// here instead of hanging the whole run (#535).
    static func pumpRunLoop(until condition: () -> Bool, timeout: TimeInterval = mustHappenTimeout) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return false }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        return true
    }

    /// ``pumpRunLoop(until:timeout:)`` for async tests. Their body runs inside a main-actor job,
    /// so a synchronous loop never lets other main-actor work (or the main queue) run however long
    /// it spins: this one turns the run loop, then suspends so that work runs, until `condition`
    /// holds. Returns whether it held before `timeout`, which is no time window either.
    static func settle(until condition: () -> Bool, timeout: TimeInterval = mustHappenTimeout) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return false }
            await settle(passes: 1)
        }
        return true
    }

    @discardableResult
    static func makeFirstResponder(_ view: NSView, in window: NSWindow) -> Bool {
        activateAppIfNeeded()
        window.makeKeyAndOrderFront(nil)
        settle()
        return window.makeFirstResponder(view)
    }

    /// Closes a test window without releasing it out from under ARC or leaving
    /// an AppKit responder pointing into the view tree being torn down.
    static func closeWindowSafely(_ window: NSWindow) {
        window.isReleasedWhenClosed = false
        window.makeFirstResponder(nil)
        window.close()
    }
}

/// Where test windows live: far outside every display, so a window a test orders on screen is
/// never seen and never covers what someone is working on (#418).
private let offscreenTestWindowOrigin = NSPoint(x: -30_000, y: -30_000)

/// A window for tests that need one on screen. It behaves like `NSWindow` but is placed
/// outside every display, and AppKit is not allowed to pull it back onto one.
class OffscreenTestWindow: NSWindow {
    required override init(
        contentRect: NSRect,
        styleMask style: NSWindow.StyleMask,
        backing backingStoreType: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
        setFrameOrigin(offscreenTestWindowOrigin)
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// Reports itself key without taking focus from whatever is in front: SwiftUI hands mouse events
/// to gestures only in the key window, and a test run can't always make its process active.
final class KeyOffscreenTestWindow: OffscreenTestWindow {
    override var canBecomeKey: Bool { true }
    override var isKeyWindow: Bool { true }
}

/// Panel counterpart of ``OffscreenTestWindow``.
class OffscreenTestPanel: NSPanel {
    override init(
        contentRect: NSRect,
        styleMask style: NSWindow.StyleMask,
        backing backingStoreType: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
        setFrameOrigin(offscreenTestWindowOrigin)
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// Hosts SwiftUI views for ViewInspector tests on macOS.
@MainActor
enum ViewTestHost {
    private(set) static var windows: [NSWindow] = []
    private static let hostLock = NSLock()

    private static let appStorageSuite = EphemeralDefaultsSuite()

    /// Store that every hosted view's `@AppStorage` binds to.
    ///
    /// `@AppStorage` resolves against `UserDefaults.standard` unless the view
    /// tree supplies a store, and the test bundle shares the bundle identifier
    /// `com.isaaclins.spotiglass` with the shipping app. Without this, hosting a
    /// view that writes `queue.panel.visible` edits the real user's preferences.
    static var appStorageDefaults: UserDefaults { appStorageSuite.defaults }

    /// Hosts a view in a window that is deliberately never ordered on screen.
    ///
    /// An on-screen window makes macOS attach out-of-process view services to
    /// hosted controls (Safari's completion-list helper binds to text fields).
    /// When a later test tears its window down while such a service is still
    /// bound, the next `orderFront` raises an `NSRemoteView` assertion that
    /// kills the whole test process, so runs failed on whichever test happened
    /// to be next rather than on the code that changed (#364). Nothing here
    /// needs to be visible: layout, hit testing, ViewInspector and first
    /// responder all work in an off-screen window. Tests that genuinely need a
    /// key window ask for one through `AppKitTestSupport.makeFirstResponder`.
    ///
    /// `measuresLayout` is for tests that read view frames (#532). By default the hosting
    /// controller sizes the window to the content's ideal size, which for the browser is no width
    /// at all, and SwiftUI animates layout changes over wall-clock time. A test that then set the
    /// size it wanted in the same pass as an animated change (opening the lyrics) got the whole
    /// resize animated, and on a busy machine read a frame part-way through it. With it on, the
    /// window keeps `size` and nothing in the hosted tree animates, so every layout pass lands on
    /// the final frames, however late the run loop gets to it.
    ///
    /// - Parameter takesClicks: The window reports itself key, as `ClickableTestWindow` does, so
    ///   SwiftUI hands its clicks to gestures and selection (it does only in the key window).
    @discardableResult
    static func host<V: View>(
        _ view: V,
        size: CGSize = CGSize(width: 640, height: 480),
        measuresLayout: Bool = false,
        takesClicks: Bool = false
    ) -> NSHostingController<AnyView> {
        hostLock.lock()
        defer { hostLock.unlock() }

        AppKitTestSupport.activateAppIfNeeded()
        let rootView = AnyView(view.defaultAppStorage(appStorageDefaults))
        let controller = NSHostingController(
            rootView: measuresLayout ? AnyView(rootView.transaction(Self.withoutAnimation)) : rootView
        )
        if measuresLayout {
            controller.sizingOptions = []
        }
        let windowClass: OffscreenTestWindow.Type = takesClicks ? KeyOffscreenTestWindow.self : OffscreenTestWindow.self
        let window = windowClass.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = controller
        if measuresLayout {
            // Taking the controller sized the window to its view, which has no size yet.
            window.setContentSize(size)
        }
        window.isReleasedWhenClosed = false
        windows.append(window)
        controller.view.layoutSubtreeIfNeeded()
        AppKitTestSupport.settle()
        return controller
    }

    /// Every update in the tree, `withAnimation` and `.animation(_:value:)` ones included, lands
    /// at once: `disablesAnimations` keeps `.animation` modifiers below from adding theirs. For a
    /// hosted view that must keep the window's own sizing, apply it with `.transaction(_:)`.
    static func withoutAnimation(_ transaction: inout Transaction) {
        transaction.animation = nil
        transaction.disablesAnimations = true
    }

    /// Lets the hosted views catch up with what changed, without waiting for a fixed time: lays
    /// the windows out, which runs their pending SwiftUI updates (and starts the `.task`s an
    /// update changed), then lets the main actor run what those updates started. Each pass ends
    /// the moment its work is done, however busy the machine, so a check that something did NOT
    /// happen runs after the view had its chance to do it. For something that must happen, wait
    /// for it with ``AppKitTestSupport/settle(until:timeout:)``: SwiftUI can deliver it later than
    /// any number of passes (#1348).
    static func renderPendingUpdates(passes: Int = 3) async {
        for _ in 0..<passes {
            for window in windows {
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }
            await withCheckedContinuation { done in
                DispatchQueue.main.async { done.resume() }
            }
        }
    }

    static func tearDownAll() {
        for window in windows {
            AppKitTestSupport.closeWindowSafely(window)
        }
        windows.removeAll()
        appStorageSuite.removeAllValues()
        // The app's `StoredFlag`s stay in memory under the test host and are shared by every
        // hosted view, so put them back the way the next test expects, as wiping the store above
        // does for `@AppStorage` (#473).
        StoredFlag.queuePanelVisible.isOn = false
        StoredFlag.lyricsPopOutPinned.isOn = LyricsPopOutWindow.isPinnedByDefault
    }

    private static var spotiglassBundle: Bundle {
        if let bundle = Bundle.allBundles.first(where: { $0.bundleURL.pathExtension == "app" }) {
            return bundle
        }
        return Bundle(for: SpotiglassSettingsStore.self)
    }

    static func localizedString(_ key: String) -> String {
        String(localized: String.LocalizationValue(key), bundle: spotiglassBundle)
    }

    /// Finds copy from ``Localizable.xcstrings`` (unit tests host in the test bundle, not `.main`).
    /// Waits for it however long a busy machine takes to lay the view out; text that never shows
    /// runs into the per-test time limit.
    static func assertFindLocalizedText<V: View>(
        _ key: String,
        in view: V,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let candidates = [localizedString(key), key]
        let found = AppKitTestSupport.pumpRunLoop(until: {
            candidates.contains { (try? view.inspect().find(text: $0)) != nil }
        })
        XCTAssertTrue(found, "no text for \(key) (\(candidates))", file: file, line: line)
    }

    /// ViewInspector can miss text until SwiftUI finishes laying out the hosted window, so this
    /// waits for it however long a busy machine takes; text that never shows runs into the
    /// per-test time limit.
    static func assertFindText<V: View>(_ text: String, in view: V, file: StaticString = #filePath, line: UInt = #line)
    {
        let found = AppKitTestSupport.pumpRunLoop(until: { (try? view.inspect().find(text: text)) != nil })
        XCTAssertTrue(found, "no text \"\(text)\"", file: file, line: line)
    }

    static func makeSettingsStore() throws -> SpotiglassSettingsStore {
        let dir = spotiglassTestsTemporaryDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("settings.json")
        return SpotiglassSettingsStore(fileURL: url)
    }
}

// MARK: - Accessibility tree

extension AppKitTestSupport {
    /// Builds a view's or the menu bar's body once, as SwiftUI would, without naming its type: the
    /// Release test bundle (CI's latency job) can't link the type of a body that holds a `tag(_:)`.
    /// Kept generic in Release too, so that type is only reached at run time.
    @inline(never)
    @_semantics("optimize.sil.specialize.generic.never")
    static func buildBody<V: View>(of view: V) {
        _ = view.body
    }

    @inline(never)
    @_semantics("optimize.sil.specialize.generic.never")
    static func buildBody<C: Commands>(of commands: C) {
        _ = commands.body
    }
}

extension AppKitTestSupport {
    /// What VoiceOver can reach in `window`: every element under it as "role: text" lines, read
    /// through the same Accessibility API that VoiceOver uses, so SwiftUI builds the tree exactly
    /// as it does for an assistive app.
    private static func voiceOverReachableElements(in window: NSWindow) throws -> [String] {
        let target = try hostedWindowElement(window)

        var lines: [String] = []
        func walk(_ element: AXUIElement, depth: Int) {
            guard depth < 80 else { return }
            let role = axAttribute(element, kAXRoleAttribute) as? String ?? "?"
            let texts = [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute]
                .compactMap { axAttribute(element, $0) as? String }
                .filter { !$0.isEmpty }
            lines.append("\(role): \(texts.joined(separator: " | "))")
            for child in axAttribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                walk(child, depth: depth + 1)
            }
        }
        walk(target, depth: 0)
        return lines
    }

    /// Runs the VoiceOver action titled `title` on the first element in `window` that offers it,
    /// through the Accessibility API as VoiceOver does, once SwiftUI has published it. Returns
    /// whether one did. For views that read what they act on through the environment, which an
    /// offline inspection doesn't carry (#852).
    static func performAccessibilityAction(titled title: String, in window: NSWindow) throws -> Bool {
        func action(in element: AXUIElement, depth: Int) -> (AXUIElement, String)? {
            guard depth < 80 else { return nil }
            var names: CFArray?
            if AXUIElementCopyActionNames(element, &names) == .success,
                let match = (names as? [String])?.first(where: {
                    $0 == title || $0.split(separator: "\n").contains("Name:\(title)")
                })
            {
                return (element, match)
            }
            for child in axAttribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                if let found = action(in: child, depth: depth + 1) { return found }
            }
            return nil
        }
        let deadline = Date().addingTimeInterval(mustHappenTimeout)
        while true {
            if let (element, name) = action(in: try hostedWindowElement(window), depth: 0) {
                return AXUIElementPerformAction(element, name as CFString) == .success
            }
            guard Date() < deadline else { return false }
            settle(passes: 1)
        }
    }

    /// Presses the first button in `window` whose title or label is `title`, through the
    /// Accessibility API as VoiceOver does, once SwiftUI has published it. Returns whether one
    /// was pressed. For a view that reads what its button does through the environment, which
    /// an offline inspection can lose (#1286).
    static func pressAccessibilityButton(titled title: String, in window: NSWindow) throws -> Bool {
        func button(in element: AXUIElement, depth: Int) -> AXUIElement? {
            guard depth < 80 else { return nil }
            let names = [kAXTitleAttribute, kAXDescriptionAttribute].compactMap {
                axAttribute(element, $0) as? String
            }
            if axAttribute(element, kAXRoleAttribute) as? String == kAXButtonRole, names.contains(title) {
                return element
            }
            for child in axAttribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                if let found = button(in: child, depth: depth + 1) { return found }
            }
            return nil
        }
        let deadline = Date().addingTimeInterval(mustHappenTimeout)
        while true {
            if let element = button(in: try hostedWindowElement(window), depth: 0) {
                return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
            }
            guard Date() < deadline else { return false }
            settle(passes: 1)
        }
    }

    /// Every button in `window` with what VoiceOver reads for it (its title, else its
    /// description) and its tooltip, read through the Accessibility API once `done` holds. For a
    /// button whose words come from an environment value such as the app's language (#1286).
    static func settledAccessibilityButtons(
        in window: NSWindow, until done: ([(label: String, help: String?)]) -> Bool
    ) throws -> [(label: String, help: String?)] {
        func buttons(in element: AXUIElement, depth: Int) -> [(label: String, help: String?)] {
            guard depth < 80 else { return [] }
            var found: [(label: String, help: String?)] = []
            if axAttribute(element, kAXRoleAttribute) as? String == kAXButtonRole {
                let label = [kAXTitleAttribute, kAXDescriptionAttribute]
                    .compactMap { axAttribute(element, $0) as? String }
                    .first { !$0.isEmpty }
                found.append((label ?? "", axAttribute(element, kAXHelpAttribute) as? String))
            }
            for child in axAttribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                found += buttons(in: child, depth: depth + 1)
            }
            return found
        }
        let deadline = Date().addingTimeInterval(mustHappenTimeout)
        var found = buttons(in: try hostedWindowElement(window), depth: 0)
        while !done(found), Date() < deadline {
            settle(passes: 1)
            found = buttons(in: try hostedWindowElement(window), depth: 0)
        }
        return found
    }

    static func hostedWindowElement(_ window: NSWindow) throws -> AXUIElement {
        try XCTUnwrap(publishedWindowElement(window), "The hosted window is not in the app's accessibility tree")
    }

    /// The same, or `nil` while the window isn't in the tree yet: for a check that waits for it.
    private static func publishedWindowElement(_ window: NSWindow) -> AXUIElement? {
        let app = AXUIElementCreateApplication(getpid())
        let windows = axAttribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
        // Tests host windows of the same size, so the window is told apart by an identifier.
        let identifier = "test-window-\(ObjectIdentifier(window).hashValue)"
        window.setAccessibilityIdentifier(identifier)
        return windows.first { axAttribute($0, kAXIdentifierAttribute) as? String == identifier }
    }

    /// Where the element that reads `label` is on the screen now, from its top left corner as the
    /// Accessibility API counts, or `nil` while `window` has none.
    static func accessibilityFrame(of label: String, in window: NSWindow) -> CGRect? {
        func find(_ element: AXUIElement, depth: Int) -> AXUIElement? {
            guard depth < 80 else { return nil }
            let names = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute]
            if names.contains(where: { axAttribute(element, $0) as? String == label }) { return element }
            return (axAttribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [])
                .lazy.compactMap { find($0, depth: depth + 1) }.first
        }
        guard let root = publishedWindowElement(window), let element = find(root, depth: 0),
            let value = axAttribute(element, "AXFrame"), CFGetTypeID(value) == AXValueGetTypeID()
        else { return nil }
        var frame = CGRect.zero
        return AXValueGetValue(value as! AXValue, .cgRect, &frame) ? frame : nil
    }

    static func axAttribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    /// Reads the tree until `done` holds: SwiftUI publishes it on a later turn of the run loop,
    /// however late that is on a busy machine (#535). The deadline only stops a tree that never
    /// settles: the per-test limit can't stop a synchronous loop on the main thread.
    static func settledAccessibilityElements(in window: NSWindow, until done: ([String]) -> Bool) throws -> [String] {
        let deadline = Date().addingTimeInterval(mustHappenTimeout)
        var elements = try voiceOverReachableElements(in: window)
        while !done(elements), Date() < deadline {
            settle(passes: 1)
            elements = try voiceOverReachableElements(in: window)
        }
        return elements
    }
}
