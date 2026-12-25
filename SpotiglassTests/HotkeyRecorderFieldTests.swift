import AppKit
import Carbon
import SwiftUI
import XCTest

@testable import Spotiglass

/// US QWERTY virtual key codes so key events are layout-independent in tests.
private enum USKeyboard {
    static func virtualKey(for key: String) -> CGKeyCode? {
        guard key.count == 1, let scalar = key.unicodeScalars.first else { return nil }
        if scalar.value >= 97, scalar.value <= 122 {
            let codes: [CGKeyCode] = [
                0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6, 18, 19,
                20, 21, 23,
            ]
            return codes[Int(scalar.value - 97)]
        }
        if scalar.value >= 48, scalar.value <= 57 {
            return CGKeyCode(scalar.value - 48 + 29)
        }
        return nil
    }
}

@MainActor
/// `Z` prefix keeps this suite last; AppKit recording tests destabilize the next suite if they run immediately before it.
final class ZHotkeyRecorderFieldTests: XCTestCase {
    private static let suiteLock = NSLock()
    private var windows: [NSWindow] = []
    /// Keeps coordinators alive; `RecorderKeyContainerView` holds them only weakly.
    private var harnessRoots: [AnyObject] = []

    override func setUp() {
        Self.suiteLock.lock()
        super.setUp()
        AppKitTestSupport.activateAppIfNeeded()
        AppKitTestSupport.settle()
    }

    override func tearDown() {
        for view in harnessRoots.compactMap({ $0 as? RecorderKeyContainerView }) where view.isRecording {
            view.cancelRecording()
        }
        for coordinator in harnessRoots.compactMap({ $0 as? HotkeyRecorderField.Coordinator }) {
            coordinator.teardownMonitors()
        }
        for window in windows {
            AppKitTestSupport.closeWindowSafely(window)
        }
        windows.removeAll()
        harnessRoots.removeAll()
        ViewTestHost.tearDownAll()
        AppKitTestSupport.settle()
        super.tearDown()
        Self.suiteLock.unlock()
    }

    private func makeHarness(
        commandID: String = CommandPaletteCommandID.openSettings,
        onRecordingChange: @escaping (Bool) -> Void = { _ in },
        onCaptureConflict: @escaping (CommandShortcut, String) -> Void = { _, _ in },
        onCaptureFailure: @escaping (DisplayError) -> Void = { _ in },
        onApplied: @escaping () -> Void = {},
        attachWindow: Bool = false
    ) throws -> (
        HotkeyRecorderField,
        CommandPaletteKeymapStore,
        RecorderKeyContainerView,
        HotkeyRecorderField.Coordinator,
        NSWindow?
    ) {
        let url = makeCommandPaletteTestsTempSettingsURL()
        let settings = SpotiglassSettingsStore(fileURL: url)
        let keymap = CommandPaletteKeymapStore(settingsStore: settings)
        let field = HotkeyRecorderField(
            commandID: commandID,
            keymapStore: keymap,
            onRecordingChange: onRecordingChange,
            onCaptureConflict: onCaptureConflict,
            onCaptureFailure: onCaptureFailure,
            onApplied: onApplied
        )
        let coordinator = HotkeyRecorderField.Coordinator(field)
        let view = RecorderKeyContainerView(frame: NSRect(x: 0, y: 0, width: 220, height: 32))
        view.coordinator = coordinator
        var window: NSWindow?
        if attachWindow {
            let w = OffscreenTestWindow(
                contentRect: NSRect(x: 0, y: 0, width: 240, height: 40),
                styleMask: [.titled],
                backing: .buffered,
                defer: false
            )
            w.isReleasedWhenClosed = false
            w.contentView = view
            w.makeKeyAndOrderFront(nil)
            windows.append(w)
            window = w
        }
        harnessRoots.append(settings)
        harnessRoots.append(keymap)
        harnessRoots.append(coordinator)
        harnessRoots.append(view)
        return (field, keymap, view, coordinator, window)
    }

    /// A recorded chord is saved right after the frame that shows it (#815). Turns the run loop
    /// until that save ran.
    private func waitForTheSave(
        of view: RecorderKeyContainerView,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let deadline = Date().addingTimeInterval(2)
        while view.savingShortcut != nil, Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        XCTAssertNil(view.savingShortcut, "the chord is saved after the frame", file: file, line: line)
    }

    private func keyEvent(
        virtualKey: CGKeyCode,
        modifierFlags: NSEvent.ModifierFlags = []
    ) -> NSEvent {
        let source = CGEventSource(stateID: .combinedSessionState)
        let cgEvent = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: true)!
        var flags = CGEventFlags()
        if modifierFlags.contains(.command) { flags.insert(.maskCommand) }
        if modifierFlags.contains(.shift) { flags.insert(.maskShift) }
        if modifierFlags.contains(.control) { flags.insert(.maskControl) }
        if modifierFlags.contains(.option) { flags.insert(.maskAlternate) }
        cgEvent.flags = flags
        return NSEvent(cgEvent: cgEvent)!
    }

    private func keyEvent(for shortcut: CommandShortcut) throws -> NSEvent {
        guard let virtualKey = USKeyboard.virtualKey(for: shortcut.key) else {
            throw XCTSkip("No US virtual key mapping for \(shortcut.key)")
        }
        return keyEvent(virtualKey: virtualKey, modifierFlags: shortcut.modifiers)
    }

    func testCaptureConflictShortcutEndsRecording() throws {
        var conflict: (CommandShortcut, String)?
        let stolen = try CommandShortcut(keystroke: "ctrl-j")
        let (field, keymap, view, _, _) = try makeHarness(
            onCaptureConflict: { shortcut, otherID in conflict = (shortcut, otherID) }
        )
        try keymap.setBinding(
            commandID: CommandPaletteCommandID.openPalette,
            shortcut: stolen,
            replaceConflicting: true
        )

        view.testing_beginKeyCapture()
        view.updateLiveModifierChips([.command, .shift])
        view.keyDown(with: try keyEvent(for: stolen))

        XCTAssertEqual(conflict?.0, stolen)
        XCTAssertEqual(conflict?.1, CommandPaletteCommandID.openPalette)
        XCTAssertFalse(view.isRecording)
        _ = field
    }

    func testApplyShortcutUpdatesKeymap() throws {
        var applied = 0
        let (_, keymap, view, _, _) = try makeHarness(onApplied: { applied += 1 })

        view.testing_beginKeyCapture()
        view.keyDown(with: keyEvent(virtualKey: 25, modifierFlags: [.control]))
        waitForTheSave(of: view)

        XCTAssertEqual(applied, 1)
        XCTAssertNotNil(keymap.primaryShortcut(for: CommandPaletteCommandID.openSettings))
        XCTAssertFalse(view.isRecording)
    }

    /// Pressing a new chord showed it about 95 ms later (#815): saving it rewrote the settings file
    /// and refreshed the Keyboard page and the menu bar inside the frame that was to show it. The
    /// field now shows the chord in that frame, before anything is saved or published, and the
    /// save follows right after.
    func testANewChordShowsBeforeItIsSavedAndIsSavedRightAfter() throws {
        var applied = 0
        var recording: [Bool] = []
        let (_, keymap, view, _, _) = try makeHarness(
            onRecordingChange: { recording.append($0) },
            onApplied: { applied += 1 }
        )
        let commandID = CommandPaletteCommandID.openSettings
        let before = keymap.primaryShortcut(for: commandID)
        let fileBefore = try? Data(contentsOf: keymap.fileURL)
        var published = 0
        let keymapChanges = keymap.objectWillChange.sink { published += 1 }
        let settingsChanges = keymap.settingsStore.objectWillChange.sink { published += 1 }
        defer {
            keymapChanges.cancel()
            settingsChanges.cancel()
        }
        let new = try CommandShortcut(keystroke: "ctrl-alt-shift-j")

        view.testing_beginKeyCapture()
        view.keyDown(with: keyEvent(virtualKey: 38, modifierFlags: [.control, .option, .shift]))

        XCTAssertFalse(view.isRecording)
        XCTAssertEqual(view.content, .keys(new.displayChips), "the field shows the new keys in this frame")
        XCTAssertTrue(view.showsClearControl)
        XCTAssertEqual(published, 0, "nothing the Keyboard page or the menu bar follow changes in this frame")
        XCTAssertEqual(keymap.primaryShortcut(for: commandID), before, "not saved yet")
        XCTAssertEqual(try? Data(contentsOf: keymap.fileURL), fileBefore, "the file isn't written in this frame")
        XCTAssertEqual(applied, 0)
        XCTAssertEqual(recording, [true], "the page hears that recording ended after the frame")

        waitForTheSave(of: view)

        XCTAssertEqual(recording, [true, false])
        XCTAssertEqual(keymap.primaryShortcut(for: commandID), new)
        XCTAssertGreaterThan(published, 0)
        XCTAssertNotEqual(try? Data(contentsOf: keymap.fileURL), fileBefore, "saved to the settings file")
        XCTAssertEqual(applied, 1)
        XCTAssertEqual(view.content, .keys(new.displayChips))
        XCTAssertNil(keymap.lastError)
    }

    /// Keys queued right behind a new chord are handled before the run loop turns, so before the
    /// chord's deferred save. Space would arm the field again and Delete would clear it, and the
    /// late save then put the chord back over them. They now find the chord saved and the field
    /// done, as when the save ran in the key press: the field gave up focus, so they aren't its.
    func testKeysRightBehindAChordFindItSavedAndTheFieldDone() throws {
        var recording: [Bool] = []
        var applied = 0
        let (_, keymap, view, _, attached) = try makeHarness(
            onRecordingChange: { recording.append($0) },
            onApplied: { applied += 1 },
            attachWindow: true
        )
        let window = try XCTUnwrap(attached)
        XCTAssertTrue(window.makeFirstResponder(view))
        let commandID = CommandPaletteCommandID.openSettings
        let new = try CommandShortcut(keystroke: "ctrl-alt-shift-j")

        view.testing_beginKeyCapture()
        view.keyDown(with: keyEvent(virtualKey: 38, modifierFlags: [.control, .option, .shift]))
        view.keyDown(with: keyEvent(virtualKey: 49))
        view.keyDown(with: keyEvent(virtualKey: 51))

        XCTAssertEqual(keymap.primaryShortcut(for: commandID), new, "saved, and Delete didn't clear it")
        XCTAssertEqual(applied, 1)
        XCTAssertFalse(view.isRecording, "Space didn't arm the field again")
        XCTAssertFalse(window.firstResponder === view)
        XCTAssertEqual(recording, [true, false])

        waitForTheSave(of: view)

        XCTAssertEqual(keymap.primaryShortcut(for: commandID), new, "the late frame changes nothing")
        XCTAssertEqual(applied, 1)
        XCTAssertEqual(recording, [true, false])
    }

    /// Another shortcut field armed before the first one's chord was saved: the first one finishes
    /// first, and its end doesn't end the new recording.
    func testArmingAnotherFieldRightBehindAChordKeepsTheNewRecording() throws {
        var firstRecording: [Bool] = []
        var secondRecording: [Bool] = []
        let (_, firstKeymap, first, _, _) = try makeHarness(
            onRecordingChange: { firstRecording.append($0) }
        )
        let (_, _, second, _, _) = try makeHarness(
            commandID: CommandPaletteCommandID.openPalette,
            onRecordingChange: { secondRecording.append($0) }
        )
        let new = try CommandShortcut(keystroke: "ctrl-alt-shift-j")

        first.testing_beginKeyCapture()
        first.keyDown(with: keyEvent(virtualKey: 38, modifierFlags: [.control, .option, .shift]))
        second.testing_beginKeyCapture()

        XCTAssertEqual(firstKeymap.primaryShortcut(for: CommandPaletteCommandID.openSettings), new)
        XCTAssertEqual(firstRecording, [true, false])
        XCTAssertNil(first.savingShortcut)

        let deadline = Date().addingTimeInterval(0.2)
        while Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }

        XCTAssertTrue(second.isRecording)
        XCTAssertEqual(secondRecording, [true], "the second field is still recording")
        XCTAssertEqual(firstRecording, [true, false])
    }

    /// A chord the field showed but that couldn't be saved (here the settings folder became a
    /// file) goes back to the saved shortcut, with the reason on its row.
    func testAChordThatCannotBeSavedGoesBackAndSaysWhy() throws {
        var failure: DisplayError?
        var applied = 0
        let (_, keymap, view, _, _) = try makeHarness(
            onCaptureFailure: { failure = $0 },
            onApplied: { applied += 1 }
        )
        let commandID = CommandPaletteCommandID.openSettings
        let before = keymap.primaryShortcut(for: commandID)
        let folder = keymap.fileURL.deletingLastPathComponent()

        view.testing_beginKeyCapture()
        view.keyDown(with: keyEvent(virtualKey: 38, modifierFlags: [.control, .option, .shift]))
        XCTAssertEqual(view.content, .keys(try CommandShortcut(keystroke: "ctrl-alt-shift-j").displayChips))
        // Before the save runs, the folder it writes to stops being one.
        try? FileManager.default.removeItem(at: folder)
        try Data("not a folder".utf8).write(to: folder)
        defer { try? FileManager.default.removeItem(at: folder) }

        waitForTheSave(of: view)

        XCTAssertNotNil(failure, "the reason shows on the row")
        XCTAssertNotNil(keymap.lastError)
        XCTAssertEqual(applied, 0)
        XCTAssertEqual(keymap.primaryShortcut(for: commandID), before)
        XCTAssertEqual(
            view.content,
            before.map { .keys($0.displayChips) }
                ?? .prompt(SpotiglassL10n.string("palette.hotkeyRecorder.clickToRecord")),
            "the field goes back to the shortcut that is saved")
    }

    /// The reason under the row, and the pane's message, follow a language switch made while
    /// they are showing (#571): they were looked up once and stayed in the old language.
    func testAnUnusableKeysReasonFollowsALanguageSwitch() throws {
        let languageStore = try ViewTestHost.makeSettingsStore()
        SpotiglassL10n.settingsStore = languageStore
        defer { SpotiglassL10n.settingsStore = nil }
        try languageStore.mutate { $0.appearance.language = .english }
        var failure: DisplayError?
        let (_, keymap, view, _, _) = try makeHarness(onCaptureFailure: { failure = $0 })

        view.testing_beginKeyCapture()
        view.keyDown(with: keyEvent(virtualKey: 55, modifierFlags: [.command]))
        XCTAssertEqual(failure?.message, SpotiglassL10n.string("palette.settings.recordingUnsupported"))

        try languageStore.mutate { $0.appearance.language = .german }
        let german = SpotiglassL10n.string("palette.settings.recordingUnsupported", locale: Locale(identifier: "de"))
        XCTAssertEqual(failure?.message, german, "The row's reason stayed in the old language")
        XCTAssertEqual(keymap.lastError?.message, german, "The pane's message stayed in the old language")
    }

    /// A key that can't be used says why and keeps recording, so the next
    /// press is the next try, and a valid chord after it saves at once (#541).
    func testUnsupportedRecordedEventShowsReasonAndKeepsRecording() throws {
        var failure: String?
        var applied = 0
        let (_, keymap, view, _, _) = try makeHarness(
            onCaptureFailure: { failure = $0.message },
            onApplied: { applied += 1 }
        )

        view.testing_beginKeyCapture()
        // A modifier-only key-down cannot become a CommandShortcut.
        view.keyDown(with: keyEvent(virtualKey: 55, modifierFlags: [.command]))

        XCTAssertTrue(view.isRecording)
        XCTAssertEqual(failure, SpotiglassL10n.string("palette.settings.recordingUnsupported"))
        XCTAssertEqual(keymap.lastError?.message, failure)

        // A key that becomes a shortcut but can't be stored (⌃F1) is no different.
        failure = nil
        let f1 = String(Character(UnicodeScalar(NSF1FunctionKey)!))
        view.keyDown(
            with: try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [.control, .function], timestamp: 0,
                    windowNumber: 0,
                    context: nil, characters: f1, charactersIgnoringModifiers: f1, isARepeat: false, keyCode: 122
                )))
        XCTAssertTrue(view.isRecording, "⌃F1 keeps recording")
        XCTAssertEqual(failure, SpotiglassL10n.string("palette.settings.recordingUnsupported"))
        XCTAssertEqual(applied, 0)

        view.keyDown(with: keyEvent(virtualKey: 38, modifierFlags: [.control, .option]))
        XCTAssertFalse(view.isRecording)
        waitForTheSave(of: view)
        XCTAssertEqual(applied, 1)
        XCTAssertEqual(
            keymap.primaryShortcut(for: CommandPaletteCommandID.openSettings),
            try CommandShortcut(keystroke: "ctrl-alt-j"))
    }

    func testMenuOwnedShortcutShowsReasonAndKeepsRecording() throws {
        var failure: String?
        let (_, _, view, _, _) = try makeHarness(
            onCaptureFailure: { failure = $0.message }
        )
        view.testing_beginKeyCapture()
        view.keyDown(with: keyEvent(virtualKey: 124, modifierFlags: [.command]))

        XCTAssertTrue(view.isRecording)
        XCTAssertEqual(
            failure,
            SpotiglassL10n.format(
                "keymap.conflict.menuItem",
                SpotiglassL10n.string("menu.playback.seekForward")
            )
        )
    }

    /// The field used to be a grey button reading "Click to record" under an
    /// instruction line. It now says what to do itself, shows the keys being
    /// held as key caps while recording, and the saved chord after (#541).
    func testFieldShowsWhatToDoAndTheKeysHeldWhileRecording() throws {
        let (field, keymap, view, _, _) = try makeHarness()
        try keymap.clearBinding(commandID: field.commandID)
        view.syncFromStore()
        XCTAssertEqual(view.content, .prompt(SpotiglassL10n.string("palette.hotkeyRecorder.clickToRecord")))
        XCTAssertEqual(
            SpotiglassL10n.string("palette.hotkeyRecorder.clickToRecord", locale: Locale(identifier: "en")),
            "Record Shortcut")
        XCTAssertFalse(view.showsClearControl, "nothing to clear")

        view.testing_beginKeyCapture()
        view.updateLiveModifierChips([])
        XCTAssertEqual(view.content, .prompt(SpotiglassL10n.string("palette.hotkeyRecorder.recording")))
        view.updateLiveModifierChips([.command])
        XCTAssertEqual(view.content, .keys(["⌘"]))
        view.updateLiveModifierChips([.command, .shift, .function])
        XCTAssertEqual(view.content, .keys(["⇧", "⌘"]), "live, in Mac order, only the four modifiers")

        view.keyDown(with: keyEvent(virtualKey: 40, modifierFlags: [.control, .option]))
        XCTAssertFalse(view.isRecording, "a valid chord saves at once")
        XCTAssertEqual(view.content, .keys(["⌃", "⌥", "K"]))
        XCTAssertTrue(view.showsClearControl)
        XCTAssertEqual(view.accessibilityRole(), .button)
        XCTAssertEqual(view.accessibilityLabel(), "⌃ ⌥ K")
        XCTAssertEqual(view.accessibilityHelp(), SpotiglassL10n.string("palette.hotkeyRecorder.hint"))
    }

    /// Clearing used to be a separate button beside the field. It is now a
    /// small control on the field itself, also reachable by VoiceOver.
    func testClearControlOnTheFieldClearsTheShortcut() throws {
        var applied = 0
        let (field, keymap, view, _, _) = try makeHarness(onApplied: { applied += 1 })
        try keymap.setBinding(
            commandID: field.commandID, shortcut: try CommandShortcut(keystroke: "ctrl-k"), replaceConflicting: true)
        view.syncFromStore()

        let clear = try XCTUnwrap(view.subviews.compactMap { $0 as? NSButton }.first)
        XCTAssertFalse(clear.isHidden)
        XCTAssertEqual(clear.accessibilityLabel(), SpotiglassL10n.string("a11y.palette.clearShortcut"))
        // VoiceOver gets the button itself, named, not a nameless group around it.
        let children = view.accessibilityChildren() ?? []
        XCTAssertEqual(children.count, 1)
        let element = try XCTUnwrap(children.first as? NSAccessibilityProtocol)
        XCTAssertEqual(element.accessibilityRole(), .button)
        XCTAssertEqual(element.accessibilityLabel(), SpotiglassL10n.string("a11y.palette.clearShortcut"))
        clear.performClick(nil)

        XCTAssertNil(keymap.primaryShortcut(for: field.commandID))
        XCTAssertEqual(applied, 1)
        XCTAssertTrue(clear.isHidden, "nothing left to clear")
        XCTAssertEqual(view.accessibilityChildren()?.count, 0)
        XCTAssertEqual(view.content, .prompt(SpotiglassL10n.string("palette.hotkeyRecorder.clickToRecord")))
    }

    /// SwiftUI updates every field on each change in the pane, a search
    /// keystroke included. VoiceOver hears about a field only when what it
    /// reads out changes, not once per row per keystroke.
    func testFieldTellsVoiceOverOnlyWhenWhatItReadsChanges() throws {
        let (field, keymap, view, _, _) = try makeHarness()
        view.syncFromStore()
        let settled = view.accessibilityChangeCount
        for _ in 0..<5 {
            view.syncFromStore()
        }
        XCTAssertEqual(view.accessibilityChangeCount, settled, "unchanged field, no notice")

        try keymap.setBinding(
            commandID: field.commandID, shortcut: try CommandShortcut(keystroke: "ctrl-k"), replaceConflicting: true)
        view.syncFromStore()
        view.syncFromStore()
        XCTAssertEqual(view.accessibilityChangeCount, settled + 1, "one notice for the new shortcut")
    }

    /// A taken chord shows on the field that was recording, in its problem
    /// state, and the row names the command that has it.
    func testConflictShowsTheTakenChordOnTheField() throws {
        let stolen = try CommandShortcut(keystroke: "ctrl-j")
        var conflict: (CommandShortcut, String)?
        let (_, keymap, view, _, _) = try makeHarness(onCaptureConflict: { conflict = ($0, $1) })
        try keymap.setBinding(
            commandID: CommandPaletteCommandID.openPalette, shortcut: stolen, replaceConflicting: true)

        view.testing_beginKeyCapture()
        view.keyDown(with: try keyEvent(for: stolen))
        XCTAssertEqual(conflict?.1, CommandPaletteCommandID.openPalette)
        // What the Settings row hands back to its field while the conflict stands.
        view.conflictingShortcut = conflict?.0
        view.showsProblem = true
        XCTAssertEqual(view.content, .keys(["⌃", "J"]))
        XCTAssertFalse(view.showsClearControl, "Replace on the row is the way out, not clear")
        let otherTitle = CommandPaletteCommandCatalog.editable.first {
            $0.commandID == CommandPaletteCommandID.openPalette
        }!.title
        XCTAssertTrue(SpotiglassL10n.format("palette.settings.conflict", otherTitle).contains(otherTitle))
    }

    func testRecordingKeyEquivalentRoutesToRecorder() throws {
        var applied = 0
        let (_, keymap, view, _, _) = try makeHarness(onApplied: { applied += 1 })
        let event = keyEvent(virtualKey: 9, modifierFlags: [.control])

        view.testing_beginKeyCapture()
        XCTAssertTrue(view.performKeyEquivalent(with: event))
        waitForTheSave(of: view)

        XCTAssertEqual(applied, 1)
        let recorded = keymap.primaryShortcut(for: CommandPaletteCommandID.openSettings)
        XCTAssertEqual(recorded, try CommandShortcut(keystroke: "ctrl-v"))
        XCTAssertFalse(view.isRecording)
    }

    func testRecordingNumericShortcutsOneThroughFivePersistsBindings() throws {
        let numericKeys: [(digit: String, virtualKey: CGKeyCode)] = [
            ("1", 18),
            ("2", 19),
            ("3", 20),
            ("4", 21),
            ("5", 23),
        ]
        let (_, keymap, view, _, _) = try makeHarness()

        for (digit, virtualKey) in numericKeys {
            view.testing_beginKeyCapture()
            view.keyDown(with: keyEvent(virtualKey: virtualKey, modifierFlags: [.command, .shift]))
            waitForTheSave(of: view)

            XCTAssertEqual(
                keymap.primaryShortcut(for: CommandPaletteCommandID.openSettings),
                try CommandShortcut(keystroke: "shift-cmd-\(digit)"),
                "recording \(digit) should persist the physical numeric key with modifiers"
            )
            XCTAssertFalse(view.isRecording, "recording \(digit) should finish normally")
        }
    }

    func testDeleteClearsBinding() throws {
        var applied = 0
        let (field, keymap, view, _, _) = try makeHarness(onApplied: { applied += 1 })
        let bound = try CommandShortcut(keystroke: "ctrl-k")
        try keymap.setBinding(commandID: field.commandID, shortcut: bound, replaceConflicting: true)

        view.testing_beginKeyCapture()
        view.keyDown(with: keyEvent(virtualKey: 51))

        XCTAssertEqual(applied, 1)
        XCTAssertNil(keymap.primaryShortcut(for: field.commandID))
        XCTAssertFalse(view.isRecording)
    }

    func testEscapeCancelsRecording() throws {
        var recording = false
        let (_, _, view, _, _) = try makeHarness(onRecordingChange: { recording = $0 })

        view.testing_beginKeyCapture()
        XCTAssertTrue(recording)
        view.keyDown(with: keyEvent(virtualKey: 53))

        XCTAssertFalse(view.isRecording)
        XCTAssertFalse(recording)
    }

    /// Focus alone used to start capture, so Tab into the field then Tab again
    /// bound Tab to the command instead of moving on (#128).
    func testFocusDoesNotRecordAndTabLeavesTheField() throws {
        var recording = false
        var applied = 0
        // No real key window here: this suite drives the field through its test
        // seam because first-responder churn destabilizes the XCTest host.
        let (_, keymap, view, _, _) = try makeHarness(
            onRecordingChange: { recording = $0 },
            onApplied: { applied += 1 }
        )

        let original = keymap.primaryShortcut(for: CommandPaletteCommandID.openSettings)
        _ = view.becomeFirstResponder()
        XCTAssertFalse(view.isRecording, "focus alone must not arm the recorder")
        XCTAssertFalse(recording)

        // Tab while focused but not recording is left to AppKit.
        view.keyDown(with: keyEvent(virtualKey: 48))
        XCTAssertFalse(view.isRecording)
        XCTAssertEqual(
            keymap.primaryShortcut(for: CommandPaletteCommandID.openSettings),
            original,
            "tabbing through must not change the binding"
        )
        XCTAssertEqual(applied, 0, "tabbing through must not write a binding")

        // Space arms it, the way Space activates a focused button.
        view.keyDown(with: keyEvent(virtualKey: 49))
        XCTAssertTrue(view.isRecording, "Space must arm the recorder")
        XCTAssertTrue(recording)

        // Tab while recording leaves rather than binding Tab.
        view.keyDown(with: keyEvent(virtualKey: 48))
        XCTAssertFalse(view.isRecording)
        XCTAssertEqual(keymap.primaryShortcut(for: CommandPaletteCommandID.openSettings), original)
        XCTAssertEqual(applied, 0)
    }
}
