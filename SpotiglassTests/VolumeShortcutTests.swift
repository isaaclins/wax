import AppKit
import SwiftUI
import XCTest

@testable import Spotiglass

/// #1063: in Spotify mode the volume could only be changed with the slider. Playback › Volume Up
/// (⌘↑) and Volume Down (⌘↓) now move the same volume, in steps, and can be set like the other
/// shortcuts. Apple Music has no volume of its own, and text fields keep ⌘↑ and ⌘↓.
@MainActor
final class VolumeShortcutTests: XCTestCase {
    private static let deviceID = "wax-device"

    private func arrow(
        up: Bool, modifiers: NSEvent.ModifierFlags = [.command], isARepeat: Bool = false, window: NSWindow? = nil
    ) -> NSEvent {
        let character = String(Character(UnicodeScalar(up ? NSUpArrowFunctionKey : NSDownArrowFunctionKey)!))
        return NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: window?.windowNumber ?? 0, context: nil, characters: character,
            charactersIgnoringModifiers: character, isARepeat: isARepeat, keyCode: up ? 126 : 125
        )!
    }

    private func spotifySession(readyAt volume: Double) -> PlaybackSessionViewModel {
        let session = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: MockPlaybackAPI(), webCommander: MockWebPlaybackCommander()),
            defaults: makeEphemeralDefaults()
        )
        session.deviceID = Self.deviceID
        session.setActivePlaybackDeviceID(Self.deviceID)
        session.setConnectionState(.ready(deviceID: Self.deviceID))
        session.setPlaybackVolume(volume)
        return session
    }

    /// Wires a window's palette the way the browser does, with the menu bar that shows it.
    private func wire(
        _ playback: PlaybackSessionViewModel, service: MusicService
    ) -> (CommandPaletteManager, SpotiglassMenuCommands) {
        let keymap = CommandPaletteKeymapStore(
            settingsStore: SpotiglassSettingsStore(fileURL: makeCommandPaletteTestsTempSettingsURL()))
        let manager = CommandPaletteManager(keymapStore: keymap)
        PlaylistBrowserCommandPaletteConfiguration.apply(
            to: manager,
            dependencies: .init(
                viewModel: PlaylistBrowserViewModel(
                    api: MockBrowsingAPI(playlistResults: [], trackResults: [:]),
                    cache: MockBrowsingCache()
                ),
                playbackViewModel: playback,
                queueViewModel: QueueViewModel(provider: playback.provider, playbackSession: playback),
                commandPaletteManager: manager,
                pinnedStore: PinnedItemsStore(cache: InMemoryPinnedItemsCache()),
                catalogProvider: MockBrowsingAPI(playlistResults: [], trackResults: [:]),
                signOut: {},
                syncUnifiedRefreshRouting: {},
                canDisconnect: service == .spotify
            ),
            queueVisible: .constant(false),
            lyricsPresented: .constant(false)
        )
        let scene = SpotiglassSceneHost(commandPaletteManager: manager)
        let registry = SpotiglassSceneRegistry()
        registry.activate(scene)
        let menu = SpotiglassMenuCommands(
            sceneRegistry: registry,
            mainWindowFront: registry.mainWindowFront,
            keymapStore: keymap,
            settingsStore: SpotiglassSettingsStore(fileURL: makeCommandPaletteTestsTempSettingsURL()),
            serviceStore: MusicServiceStore(
                storage: InMemoryMusicServiceSelectionStorage(services: [.spotify, .appleMusic], active: service)
            ),
            isSignedIn: true
        )
        return (manager, menu)
    }

    private func paletteIDs(_ manager: CommandPaletteManager) -> Set<String> {
        Set(manager.viewModel.staticItemsProvider().map(\.id))
    }

    func testCommandArrowsMoveTheSlidersVolumeInSteps() {
        let spotify = spotifySession(readyAt: 0.5)
        let (manager, menu) = wire(spotify, service: .spotify)

        XCTAssertTrue(menu.isVolumeOffered, "Playback › Volume Up and Down are missing in Spotify mode")
        XCTAssertTrue(menu.isVolumeEnabled)
        XCTAssertTrue(
            paletteIDs(manager).isSuperset(of: [CommandPaletteCommandID.volumeUp, CommandPaletteCommandID.volumeDown]))
        // The menu shows the keymap's chords: ⌘↑ and ⌘↓.
        XCTAssertEqual(
            manager.keymapStore.menuShortcut(for: CommandPaletteCommandID.volumeUp),
            KeyboardShortcut(.upArrow, modifiers: .command))
        XCTAssertEqual(
            manager.keymapStore.menuShortcut(for: CommandPaletteCommandID.volumeDown),
            KeyboardShortcut(.downArrow, modifiers: .command))

        XCTAssertTrue(manager.handleKeyEvent(arrow(up: true)))
        XCTAssertEqual(spotify.volume.value, 0.55, accuracy: 0.000_001, "⌘↑ left the slider where it was")
        XCTAssertTrue(manager.handleKeyEvent(arrow(up: false)))
        // Held down, the key repeats like the Music app's, one step per repeat.
        XCTAssertTrue(manager.handleKeyEvent(arrow(up: false, isARepeat: true)))
        XCTAssertTrue(manager.handleKeyEvent(arrow(up: false, isARepeat: true)))
        XCTAssertEqual(spotify.volume.value, 0.4, accuracy: 0.000_001)

        // The menu item and the palette run the same step, and the volume stops at full.
        spotify.setPlaybackVolume(0.98)
        manager.execute(commandID: CommandPaletteCommandID.volumeUp)
        XCTAssertEqual(spotify.volume.value, 1, accuracy: 0.000_001)
        spotify.setPlaybackVolume(0.02)
        manager.execute(commandID: CommandPaletteCommandID.volumeDown)
        XCTAssertEqual(spotify.volume.value, 0, accuracy: 0.000_001)
    }

    /// "changeable like the other shortcuts": rebound in Settings › Keyboard, the new chord moves
    /// the volume and ⌘↑ is free again.
    func testVolumeShortcutsCanBeRebound() throws {
        let spotify = spotifySession(readyAt: 0.5)
        let (manager, _) = wire(spotify, service: .spotify)
        try manager.keymapStore.setBinding(
            commandID: CommandPaletteCommandID.volumeUp,
            shortcut: try CommandShortcut(keystroke: "alt-cmd-up"),
            replaceConflicting: false
        )
        XCTAssertFalse(manager.handleKeyEvent(arrow(up: true)))
        XCTAssertEqual(spotify.volume.value, 0.5, accuracy: 0.000_001)
        XCTAssertTrue(manager.handleKeyEvent(arrow(up: true, modifiers: [.option, .command])))
        XCTAssertEqual(spotify.volume.value, 0.55, accuracy: 0.000_001)
        XCTAssertEqual(
            manager.keymapStore.menuShortcut(for: CommandPaletteCommandID.volumeUp),
            KeyboardShortcut(.upArrow, modifiers: [.option, .command]))
    }

    /// With the music on another device the slider is off, and so are the keys and the items.
    func testVolumeFollowsTheSlidersReadiness() {
        let spotify = spotifySession(readyAt: 0.5)
        let (manager, menu) = wire(spotify, service: .spotify)
        spotify.setActivePlaybackDeviceID("phone")

        XCTAssertFalse(manager.canAdjustVolume)
        XCTAssertTrue(menu.isVolumeOffered)
        XCTAssertFalse(menu.isVolumeEnabled)
        XCTAssertFalse(manager.handleKeyEvent(arrow(up: true)))
        manager.execute(commandID: CommandPaletteCommandID.volumeUp)
        XCTAssertEqual(spotify.volume.value, 0.5, accuracy: 0.000_001)
        XCTAssertFalse(paletteIDs(manager).contains(CommandPaletteCommandID.volumeUp))

        spotify.setActivePlaybackDeviceID(Self.deviceID)
        XCTAssertTrue(manager.canAdjustVolume)
        XCTAssertTrue(manager.handleKeyEvent(arrow(up: true)))
        XCTAssertEqual(spotify.volume.value, 0.55, accuracy: 0.000_001)
    }

    /// Apple Music plays at the Mac's volume: no items, no palette rows, and ⌘↑ goes on untouched.
    func testAppleMusicHasNoVolumeItems() {
        let appleMusic = PlaybackSessionViewModel(
            provider: AppleMusicPlaybackProvider(player: ScriptedAppleMusicPlayer()),
            defaults: makeEphemeralDefaults()
        )
        appleMusic.deviceID = AppleMusicPlaybackProvider.deviceID
        appleMusic.setActivePlaybackDeviceID(AppleMusicPlaybackProvider.deviceID)
        appleMusic.setConnectionState(.ready(deviceID: AppleMusicPlaybackProvider.deviceID))
        let (manager, menu) = wire(appleMusic, service: .appleMusic)

        XCTAssertNil(manager.adjustVolume)
        XCTAssertFalse(manager.canAdjustVolume)
        XCTAssertFalse(menu.isVolumeOffered, "Playback › Volume Up shows for Apple Music")
        XCTAssertFalse(paletteIDs(manager).contains(CommandPaletteCommandID.volumeUp))
        XCTAssertFalse(paletteIDs(manager).contains(CommandPaletteCommandID.volumeDown))
        XCTAssertFalse(manager.handleKeyEvent(arrow(up: true)), "⌘↑ is swallowed in Apple Music mode")
        XCTAssertFalse(manager.handleKeyEvent(arrow(up: false)))
    }

    /// In a text field (search, a playlist name) ⌘↑ and ⌘↓ still move to its start and end and
    /// leave the volume alone, from the key monitor and from the Playback menu alike.
    func testTextFieldsKeepCommandArrows() throws {
        let spotify = spotifySession(readyAt: 0.5)
        let (manager, _) = wire(spotify, service: .spotify)

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 180, height: 22))
        field.stringValue = "first line"
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 60))
        container.addSubview(field)
        let window = OffscreenTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 60), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        addTeardownBlock { @MainActor in AppKitTestSupport.closeWindowSafely(window) }
        XCTAssertTrue(AppKitTestSupport.makeFirstResponder(field, in: window))
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView, "the field editor should hold focus")
        let length = (field.stringValue as NSString).length
        editor.setSelectedRange(NSRange(location: 5, length: 0))

        XCTAssertTrue(manager.handleKeyEvent(arrow(up: true, window: window)))
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 0), "⌘↑ didn't reach the field")
        XCTAssertTrue(manager.handleKeyEvent(arrow(up: false, window: window)))
        XCTAssertEqual(editor.selectedRange(), NSRange(location: length, length: 0), "⌘↓ didn't reach the field")
        // The menu bar matches ⌘↑ before the field sees it; its item hands the key back too.
        editor.setSelectedRange(NSRange(location: 5, length: 0))
        XCTAssertTrue(CommandPaletteManager.passVolumeKeyToTextField(arrow(up: true, window: window)))
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 0))
        XCTAssertEqual(spotify.volume.value, 0.5, accuracy: 0.000_001, "typing in a field changed the volume")

        // Outside a text field the same key moves the volume.
        XCTAssertTrue(window.makeFirstResponder(container))
        XCTAssertFalse(CommandPaletteManager.passVolumeKeyToTextField(arrow(up: true, window: window)))
        XCTAssertTrue(manager.handleKeyEvent(arrow(up: true, window: window)))
        XCTAssertEqual(spotify.volume.value, 0.55, accuracy: 0.000_001)
    }
}
