import AppKit
import SwiftUI
import XCTest

@testable import Spotiglass

@MainActor
final class CommandPaletteEventMonitorTests: XCTestCase {
    override func tearDown() {
        ViewTestHost.tearDownAll()
        super.tearDown()
    }

    func testEventMonitorNSHostingLifecycle() {
        let manager = CommandPaletteManager()
        let host = ViewTestHost.host(
            CommandPaletteEventMonitor(manager: manager).frame(width: 1, height: 1),
            size: CGSize(width: 4, height: 4)
        )
        XCTAssertNotNil(host.view.window)
        XCTAssertTrue(manager.paletteWindow() === host.view.window, "the palette doesn't know its window")
    }

    /// Keys go to the manager the coordinator has now, and to none once the view is gone.
    func testCoordinatorUpdateAndDismantle() throws {
        let manager = CommandPaletteManager()
        let monitor = CommandPaletteEventMonitor(manager: manager)
        let coordinator = monitor.makeCoordinator()
        let nsView = NSView(frame: .zero)
        coordinator.start()
        let replacement = CommandPaletteManager()
        coordinator.manager = replacement
        manager.viewModel.show()
        replacement.viewModel.show()
        try sendEscape()
        XCTAssertFalse(replacement.viewModel.isPresented, "esc didn't reach the palette")
        XCTAssertTrue(manager.viewModel.isPresented, "esc went to the replaced palette")

        replacement.viewModel.show()
        CommandPaletteEventMonitor.dismantleNSView(nsView, coordinator: coordinator)
        try sendEscape()
        XCTAssertTrue(replacement.viewModel.isPresented, "the palette still gets keys after its view is gone")
    }

    func testCoordinatorIgnoresUnhandledEvents() {
        let manager = CommandPaletteManager()
        let coordinator = CommandPaletteEventMonitor.Coordinator(manager: manager)
        coordinator.start()
        let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "x",
            charactersIgnoringModifiers: "x",
            isARepeat: false,
            keyCode: 0
        )!
        let handled = MainActor.assumeIsolated {
            manager.handleKeyEvent(event)
        }
        XCTAssertFalse(handled)
        coordinator.stop()
    }

    /// A second start must not add a second monitor, which stop would leave running.
    func testMakeCoordinatorStartsOnlyOnce() throws {
        let manager = CommandPaletteManager()
        let monitor = CommandPaletteEventMonitor(manager: manager)
        let coordinator = monitor.makeCoordinator()
        coordinator.start()
        coordinator.start()
        coordinator.stop()
        manager.viewModel.show()
        try sendEscape()
        XCTAssertTrue(manager.viewModel.isPresented, "a monitor was left running after stop")
    }

    /// Sends esc through the app, where the palette's key monitor listens.
    private func sendEscape() throws {
        AppKitTestSupport.activateAppIfNeeded()
        NSApp.sendEvent(
            try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                    characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)))
    }

    func testFocusedRecorderReceivesSpaceBeforeGlobalShortcut() throws {
        let settings = SpotiglassSettingsStore(fileURL: makeCommandPaletteTestsTempSettingsURL())
        let keymap = CommandPaletteKeymapStore(settingsStore: settings)
        let manager = CommandPaletteManager(keymapStore: keymap)
        manager.isSignedIn = true

        var playbackToggles = 0
        manager.togglePlayback = { playbackToggles += 1 }

        let field = HotkeyRecorderField(
            commandID: CommandPaletteCommandID.openSettings,
            keymapStore: keymap,
            onRecordingChange: { manager.isRecordingHotkey = $0 },
            onCaptureConflict: { _, _ in },
            onApplied: {}
        )
        let recorderCoordinator = HotkeyRecorderField.Coordinator(field)
        let recorder = RecorderKeyContainerView(
            frame: NSRect(x: 0, y: 0, width: 220, height: 32)
        )
        recorder.coordinator = recorderCoordinator

        let window = OffscreenTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 40),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = recorder
        window.isReleasedWhenClosed = false

        let monitor = CommandPaletteEventMonitor.Coordinator(manager: manager)
        defer {
            monitor.stop()
            recorder.cancelRecording()
            AppKitTestSupport.closeWindowSafely(window)
        }

        AppKitTestSupport.activateAppIfNeeded()
        window.makeKeyAndOrderFront(nil)
        AppKitTestSupport.settle()
        XCTAssertTrue(window.makeFirstResponder(recorder))
        XCTAssertTrue(window.firstResponder === recorder)

        monitor.start()
        let space = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: " ",
                charactersIgnoringModifiers: " ",
                isARepeat: false,
                keyCode: 49
            )
        )
        NSApp.sendEvent(space)
        AppKitTestSupport.settle()

        XCTAssertTrue(recorder.isRecording)
        XCTAssertTrue(manager.isRecordingHotkey)
        XCTAssertEqual(playbackToggles, 0)
    }
}
