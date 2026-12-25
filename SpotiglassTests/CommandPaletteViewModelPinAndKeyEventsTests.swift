import AppKit
import XCTest

@testable import Spotiglass

@MainActor
final class CommandPaletteViewModelPinAndKeyEventsTests: XCTestCase {
    func testCanPinSelectedItemFalseWhenNoPinAction() {
        let vm = CommandPaletteViewModel()
        let item = CommandPaletteItem(
            id: "cmd",
            title: "Cmd",
            subtitle: nil,
            iconSystemName: "gear",
            section: .commands,
            keywords: [],
            action: {}
        )
        vm.testingReplaceSections([(.commands, [item])])
        vm.selectedIndex = 0
        XCTAssertFalse(vm.canPinSelectedItem)
    }

    func testHandleKeyEventRunsDuplicateMatchedCommandOnlyOnce() {
        let url = makeCommandPaletteTestsTempSettingsURL()
        let settingsStore = SpotiglassSettingsStore(fileURL: url)
        let keymapStore = CommandPaletteKeymapStore(settingsStore: settingsStore)
        keymapStore.editorText = """
            {
              "bindings": [
                { "keystrokes": ["cmd-k"], "command": "\(CommandPaletteCommandID.toggleSidebar)", "when": "always" },
                { "keystrokes": ["cmd-k"], "command": "\(CommandPaletteCommandID.toggleSidebar)", "when": "always" }
              ]
            }
            """
        keymapStore.applyEditorText()

        let manager = CommandPaletteManager(keymapStore: keymapStore)
        var toggles = 0
        manager.toggleSidebar = { toggles += 1 }

        guard
            let event = NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.command],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "k",
                charactersIgnoringModifiers: "k",
                isARepeat: false,
                keyCode: 40
            )
        else {
            return XCTFail("Could not synthesize NSEvent for cmd-k.")
        }

        XCTAssertTrue(manager.handleKeyEvent(event))
        XCTAssertEqual(toggles, 1, "the second binding toggled the sidebar back")
    }
}
