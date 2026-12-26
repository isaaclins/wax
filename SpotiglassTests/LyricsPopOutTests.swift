import AppKit
import Combine
import SwiftUI
import XCTest

@testable import Spotiglass

/// The pop-out lyrics window (#439).
@MainActor
final class LyricsPopOutTests: XCTestCase {
    private func makeManager() -> (CommandPaletteManager, CommandPaletteKeymapStore) {
        let settings = SpotiglassSettingsStore(fileURL: makeCommandPaletteTestsTempSettingsURL())
        let keymap = CommandPaletteKeymapStore(settingsStore: settings)
        let manager = CommandPaletteManager(keymapStore: keymap)
        manager.isSignedIn = true
        return (manager, keymap)
    }

    private func makeWindow() -> OffscreenTestWindow {
        AppKitTestSupport.activateAppIfNeeded()
        let window = OffscreenTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        return window
    }

    private func keyDown(
        keyCode: UInt16,
        characters: String,
        modifiers: NSEvent.ModifierFlags = [],
        window: NSWindow
    ) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        )!
    }

    /// A Spotify player that is playing, as the app-wide host holds it.
    private func playingSpotify() -> (SpotiglassPlaybackHost, MockWebPlaybackCommander) {
        _ = NSApplication.shared
        let commander = MockWebPlaybackCommander()
        let host = SpotiglassPlaybackHost(
            provider: SpotifyPlaybackProvider(playbackAPI: MockPlaybackAPI(), webCommander: commander)
        )
        let playback = host.playbackViewModel
        playback.deviceID = "device-1"
        playback.hasTransferredPlaybackToCurrentDevice = true
        playback.setTransportStateKnown(true)
        playback.setConnectionState(
            .playing(
                PlaybackNowPlaying(
                    name: "Midnight City", artists: [], albumName: nil, albumID: nil, albumArtURL: nil,
                    durationMilliseconds: 240_000, positionMilliseconds: 1_000, uri: "spotify:track:1"
                )))
        return (host, commander)
    }

    /// Play / pause on a playing Spotify asks its in-app player to pause (#437), never toggles it.
    private func pauses(_ commander: MockWebPlaybackCommander) -> Int {
        XCTAssertFalse(commander.commands.contains { $0.command == .togglePlay }, "Spotify was toggled, not paused")
        return commander.commands.filter { $0.command == .pause }.count
    }

    // MARK: Opening it

    func testPopOutHasAPaletteRowAMenuChordAndARebindableDefault() throws {
        let spec = try XCTUnwrap(
            CommandPaletteCommandCatalog.editable.first { $0.commandID == CommandPaletteCommandID.popOutLyrics }
        )
        XCTAssertEqual(spec.defaultKeystroke, "shift-alt-cmd-l")
        XCTAssertTrue(CommandPaletteCommandCatalog.defaultKeymapJSON.contains(CommandPaletteCommandID.popOutLyrics))

        let (manager, keymap) = makeManager()
        let shortcut = try XCTUnwrap(keymap.menuShortcut(for: CommandPaletteCommandID.popOutLyrics))
        XCTAssertEqual(shortcut.key.character, "l")
        XCTAssertEqual(shortcut.modifiers, [.command, .option, .shift])

        // Listed only once something can open the window.
        XCTAssertFalse(
            manager.viewModel.staticItemsProvider().contains { $0.id == CommandPaletteCommandID.popOutLyrics })
        manager.popOutLyrics = {}
        XCTAssertTrue(
            manager.viewModel.staticItemsProvider().contains { $0.id == CommandPaletteCommandID.popOutLyrics })
    }

    func testThePopOutChordOpensTheWindow() {
        let (manager, _) = makeManager()
        var opened = 0
        manager.popOutLyrics = { opened += 1 }
        let window = makeWindow()
        defer { AppKitTestSupport.closeWindowSafely(window) }

        XCTAssertTrue(
            manager.handleKeyEvent(
                keyDown(keyCode: 37, characters: "l", modifiers: [.command, .option, .shift], window: window)
            )
        )
        XCTAssertEqual(opened, 1)
    }

    /// Choosing it in the palette closes the palette: the window it opens is where to look.
    func testChoosingItInThePaletteClosesThePalette() {
        let (manager, _) = makeManager()
        var opened = 0
        manager.popOutLyrics = { opened += 1 }
        manager.viewModel.show()
        manager.execute(commandID: CommandPaletteCommandID.popOutLyrics)
        XCTAssertEqual(opened, 1)
        XCTAssertFalse(manager.viewModel.isPresented)
    }

    /// Signing out or switching service detaches the browser's commands; the pop-out shows the
    /// app-wide player, so its command stays.
    func testDetachKeepsThePopOutCommand() {
        let (manager, _) = makeManager()
        var opened = 0
        manager.popOutLyrics = { opened += 1 }
        manager.detach()
        manager.execute(commandID: CommandPaletteCommandID.popOutLyrics)
        XCTAssertEqual(opened, 1)
    }

    // MARK: Keys pressed in the pop-out

    /// The key monitor is app-wide and runs the main window's commands. Escape in the pop-out
    /// used to reach the main window and close its lyrics view (and its palette).
    func testEscapeInThePopOutLeavesTheMainWindowAlone() {
        let (manager, _) = makeManager()
        var dismissedLyrics = false
        manager.dismissLyricsOverlayIfPresented = {
            dismissedLyrics = true
            return true
        }
        manager.viewModel.show()
        let popOut = makeWindow()
        LyricsPopOutWindow.adopt(popOut)
        defer { AppKitTestSupport.closeWindowSafely(popOut) }

        XCTAssertFalse(manager.handleKeyEvent(keyDown(keyCode: 53, characters: "\u{1b}", window: popOut)))
        XCTAssertFalse(dismissedLyrics)
        XCTAssertTrue(manager.viewModel.isPresented)

        // The same key in a main window still closes the palette.
        let main = makeWindow()
        defer { AppKitTestSupport.closeWindowSafely(main) }
        XCTAssertTrue(manager.handleKeyEvent(keyDown(keyCode: 53, characters: "\u{1b}", window: main)))
        XCTAssertFalse(manager.viewModel.isPresented)
    }

    /// The main windows' key handling leaves the pop-out alone entirely, Space included: the
    /// pop-out answers its own keys, so they work with no main window open.
    func testMainWindowKeyHandlingIgnoresEveryKeyInThePopOut() {
        let (manager, _) = makeManager()
        var toggled = 0
        manager.togglePlayback = { toggled += 1 }
        let popOut = makeWindow()
        LyricsPopOutWindow.adopt(popOut)
        defer { AppKitTestSupport.closeWindowSafely(popOut) }

        XCTAssertFalse(manager.handleKeyEvent(keyDown(keyCode: 49, characters: " ", window: popOut)))
        // ⌘K would open the palette in the main window, out of sight behind this one.
        XCTAssertFalse(
            manager.handleKeyEvent(keyDown(keyCode: 40, characters: "k", modifiers: [.command], window: popOut)))
        XCTAssertEqual(toggled, 0)
        XCTAssertFalse(manager.viewModel.isPresented)
    }

    /// Space in the pop-out plays or pauses the player it shows, through its own key monitor and
    /// with no main window or palette manager involved. Escape and ⌘K mean nothing there.
    func testThePopOutAnswersItsOwnTransportKeysWithoutAMainWindow() async throws {
        let (_, keymap) = makeManager()
        let (spotify, commander) = playingSpotify()
        let popOut = makeWindow()
        LyricsPopOutWindow.adopt(popOut)
        defer { AppKitTestSupport.closeWindowSafely(popOut) }
        let monitor = LyricsPopOutKeyMonitor.Coordinator(
            keymapStore: keymap, player: spotify.playbackViewModel, scrollKeys: PassthroughSubject())

        XCTAssertFalse(monitor.handle(keyDown(keyCode: 53, characters: "\u{1b}", window: popOut)))
        XCTAssertFalse(monitor.handle(keyDown(keyCode: 40, characters: "k", modifiers: [.command], window: popOut)))
        XCTAssertTrue(monitor.handle(keyDown(keyCode: 49, characters: " ", window: popOut)))
        await waitUntil("Spotify told to pause", changes: commander.changes) { pauses(commander) > 0 }
        XCTAssertEqual(pauses(commander), 1, "Space pauses what the pop-out shows")

        // The same key in another window is not the pop-out's to answer.
        let main = makeWindow()
        defer { AppKitTestSupport.closeWindowSafely(main) }
        XCTAssertFalse(monitor.handle(keyDown(keyCode: 49, characters: " ", window: main)))
    }

    /// A menu command chosen while the pop-out has focus: the music commands act in place, every
    /// other one brings the main window forward first instead of changing it out of sight.
    func testMenuCommandsFromThePopOutBringTheMainWindowForward() {
        let popOut = makeWindow()
        LyricsPopOutWindow.adopt(popOut)
        defer { AppKitTestSupport.closeWindowSafely(popOut) }
        let main = makeWindow()
        defer { AppKitTestSupport.closeWindowSafely(main) }

        for commandID in [
            CommandPaletteCommandID.openPalette,
            CommandPaletteCommandID.openSearch,
            CommandPaletteCommandID.toggleQueue,
            CommandPaletteCommandID.toggleLyrics,
            CommandPaletteCommandID.navigateBack,
        ] {
            XCTAssertTrue(LyricsPopOutWindow.bringsMainWindowForward(for: commandID, keyWindow: popOut), commandID)
            XCTAssertFalse(LyricsPopOutWindow.bringsMainWindowForward(for: commandID, keyWindow: main), commandID)
        }
        for commandID in [
            CommandPaletteCommandID.togglePlayback,
            CommandPaletteCommandID.nextTrack,
            CommandPaletteCommandID.previousTrack,
            CommandPaletteCommandID.popOutLyrics,
        ] {
            XCTAssertFalse(LyricsPopOutWindow.bringsMainWindowForward(for: commandID, keyWindow: popOut), commandID)
        }

        // The scene still runs the command.
        let (manager, _) = makeManager()
        let scene = SpotiglassSceneHost(commandPaletteManager: manager)
        scene.window = main
        var searched = 0
        manager.openSearch = { searched += 1 }
        scene.performMenuCommand(CommandPaletteCommandID.openSearch, keyWindow: popOut)
        XCTAssertEqual(searched, 1)
        XCTAssertTrue(main.isVisible)
    }

    /// With every main window closed (only the pop-out open), the menu has no window to act on:
    /// its items dim instead of doing nothing.
    func testMenuItemsDimWithNoMainWindow() {
        let (manager, keymap) = makeManager()
        manager.setPlaybackToggleAvailability(true)
        let registry = SpotiglassSceneRegistry()
        let commands = SpotiglassMenuCommands(
            sceneRegistry: registry,
            mainWindowFront: registry.mainWindowFront,
            keymapStore: keymap,
            settingsStore: SpotiglassSettingsStore(fileURL: makeCommandPaletteTestsTempSettingsURL()),
            serviceStore: MusicServiceStore(
                storage: InMemoryMusicServiceSelectionStorage(services: [.spotify], active: .spotify)
            ),
            isSignedIn: true
        )
        XCTAssertFalse(commands.isAvailable)
        XCTAssertFalse(commands.isRefreshEnabled)
        XCTAssertFalse(commands.isPlaybackToggleEnabled)

        let scene = SpotiglassSceneHost(commandPaletteManager: manager)
        registry.activate(scene)
        XCTAssertTrue(commands.isAvailable)
        XCTAssertTrue(commands.isRefreshEnabled)
        XCTAssertTrue(commands.isPlaybackToggleEnabled)

        registry.deactivate(scene)
        XCTAssertFalse(commands.isAvailable)
    }

    /// ⌘S in the pop-out: it has no sidebar, so the item works only through a main window, and
    /// dims when there is none.
    func testShowHideSidebarFromThePopOutNeedsAMainWindow() {
        let (manager, keymap) = makeManager()
        let popOut = makeWindow()
        LyricsPopOutWindow.adopt(popOut)
        defer { AppKitTestSupport.closeWindowSafely(popOut) }
        let registry = SpotiglassSceneRegistry()
        let commands = SpotiglassMenuCommands(
            sceneRegistry: registry,
            mainWindowFront: registry.mainWindowFront,
            keymapStore: keymap,
            settingsStore: SpotiglassSettingsStore(fileURL: makeCommandPaletteTestsTempSettingsURL()),
            serviceStore: MusicServiceStore(
                storage: InMemoryMusicServiceSelectionStorage(services: [.spotify], active: .spotify)
            ),
            isSignedIn: true
        )
        XCTAssertFalse(commands.isSidebarItemEnabled(keyWindow: popOut), "no main window to show a sidebar in")

        let main = makeWindow()
        defer { AppKitTestSupport.closeWindowSafely(main) }
        let scene = SpotiglassSceneHost(commandPaletteManager: manager)
        scene.window = main
        registry.activate(scene)
        registry.mainWindowResignedKey()
        XCTAssertTrue(commands.isSidebarItemEnabled(keyWindow: popOut))
        XCTAssertTrue(
            LyricsPopOutWindow.bringsMainWindowForward(for: CommandPaletteCommandID.toggleSidebar, keyWindow: popOut))
    }

    /// Popping out from the main window closes its lyrics view; asking again from the pop-out only
    /// brings the pop-out forward and leaves the lyrics view behind it alone.
    func testPoppingOutAgainFromThePopOutLeavesTheMainWindowsLyricsAlone() {
        let popOut = makeWindow()
        LyricsPopOutWindow.adopt(popOut)
        defer { AppKitTestSupport.closeWindowSafely(popOut) }
        let main = makeWindow()
        defer { AppKitTestSupport.closeWindowSafely(main) }
        XCTAssertTrue(LyricsPopOutWindow.popOutClosesLyricsView(keyWindow: main))
        XCTAssertFalse(LyricsPopOutWindow.popOutClosesLyricsView(keyWindow: popOut))
    }

    /// Clicking the Dock icon with only the pop-out open brings a main window back through File ›
    /// New Window; with a main window open the system handles it as before.
    func testReopeningTheAppWithOnlyThePopOutOpenOpensANewMainWindow() {
        let popOut = makeWindow()
        LyricsPopOutWindow.adopt(popOut)
        defer { AppKitTestSupport.closeWindowSafely(popOut) }
        popOut.setIsVisible(true)
        XCTAssertTrue(SpotiglassApplicationDelegate.onlyThePopOutIsOpen([popOut]))

        let main = makeWindow()
        defer { AppKitTestSupport.closeWindowSafely(main) }
        main.setIsVisible(true)
        XCTAssertFalse(SpotiglassApplicationDelegate.onlyThePopOutIsOpen([popOut, main]))
        XCTAssertFalse(SpotiglassApplicationDelegate.onlyThePopOutIsOpen([]))

        final class Target: NSObject {
            var opened = 0
            @objc func newWindow(_ sender: Any?) { opened += 1 }
        }
        let target = Target()
        let menu = NSMenu()
        let file = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
        file.submenu = NSMenu(title: "File")
        let newWindow = NSMenuItem(title: "New Window", action: #selector(Target.newWindow(_:)), keyEquivalent: "n")
        newWindow.keyEquivalentModifierMask = [.command]
        newWindow.target = target
        file.submenu?.addItem(newWindow)
        menu.addItem(file)

        XCTAssertTrue(SpotiglassApplicationDelegate.performNewWindow(in: menu))
        XCTAssertEqual(target.opened, 1)
        XCTAssertFalse(SpotiglassApplicationDelegate.performNewWindow(in: NSMenu()))
    }

    // MARK: Playback without a main window

    /// With every main window closed the pop-out keeps Spotify's page alive, so signing out of
    /// Spotify (from Settings) must stop its player without a main window to notice.
    func testSpotifySignOutStopsItsPlayerWithNoMainWindow() async throws {
        let (spotify, _) = playingSpotify()
        let hosts = SpotiglassPlaybackHosts(spotify: spotify) {
            SpotiglassPlaybackHost(provider: AppleMusicPlaybackProvider(player: ScriptedAppleMusicPlayer()))
        }
        let session = AuthenticatedSession(
            accessToken: "token",
            tokenType: "Bearer",
            scope: "streaming",
            expiresAt: Date(timeIntervalSinceNow: 3_600)
        )
        let states = CurrentValueSubject<AppConnectionState, Never>(.signedIn(session))
        hosts.followSpotifySession(states)

        // A token refresh keeps the session: the music plays on.
        states.send(.refreshing(session))
        states.send(.signedIn(session))
        XCTAssertNil(hosts.spotifyStop, "a token refresh started a stop of Spotify's player")
        XCTAssertTrue(spotify.playbackViewModel.connectionState.hasReadyDevice)

        states.send(.signedOut)
        let stop = try XCTUnwrap(hosts.spotifyStop, "signing out started no stop")
        await stop.value
        XCTAssertEqual(spotify.playbackViewModel.connectionState, .disconnected)
    }

    /// Signing out twice while the first stop is still telling the page to disconnect, then
    /// signing in again: the second stop must not wait behind the first and land on the new
    /// session once that one is ready.
    func testAStopHeldUpBySlowDisconnectDoesNotCutOffTheNextSession() async throws {
        let (spotify, commander) = playingSpotify()
        let hosts = SpotiglassPlaybackHosts(spotify: spotify) {
            SpotiglassPlaybackHost(provider: AppleMusicPlaybackProvider(player: ScriptedAppleMusicPlayer()))
        }
        let session = AuthenticatedSession(
            accessToken: "token",
            tokenType: "Bearer",
            scope: "streaming",
            expiresAt: Date(timeIntervalSinceNow: 3_600)
        )
        let states = CurrentValueSubject<AppConnectionState, Never>(.signedIn(session))
        hosts.followSpotifySession(states)
        let firstDisconnectSent = AsyncSignal()
        let releaseFirstDisconnect = AsyncSignal()
        let disconnects = LockedCounter()
        commander.onGenerationSend = { command, _ in
            guard command == .disconnect, disconnects.increment() == 1 else { return }
            firstDisconnectSent.signal()
            await releaseFirstDisconnect.wait()
        }

        states.send(.signedOut)
        let firstStop = try XCTUnwrap(hosts.spotifyStop)
        guard await firstDisconnectSent.wait(timeout: .seconds(mustHappenTimeout)) else {
            releaseFirstDisconnect.signal()
            return XCTFail("signing out never told the page to disconnect")
        }

        states.send(.signedIn(session))
        states.send(.signedOut)
        let secondStop = try XCTUnwrap(hosts.spotifyStop)
        let secondStopped = AsyncSignal()
        Task {
            await secondStop.value
            secondStopped.signal()
        }
        // The time limit only bounds how long a broken build takes to fail.
        guard await secondStopped.wait(timeout: .seconds(mustHappenTimeout)) else {
            releaseFirstDisconnect.signal()
            return XCTFail("the second stop waited for the first one's disconnect to finish")
        }

        states.send(.signedIn(session))
        let player = spotify.playbackViewModel
        player.setConnectionState(.ready(deviceID: "new-session"))

        releaseFirstDisconnect.signal()
        await firstStop.value
        XCTAssertEqual(
            player.connectionState, .ready(deviceID: "new-session"), "an old sign-out's stop cut off the new session")
    }

    // MARK: The window

    func testPinKeepsTheWindowAboveOtherAppsAndUnpinMakesItOrdinary() {
        let window = makeWindow()
        defer { AppKitTestSupport.closeWindowSafely(window) }

        LyricsPopOutWindow.apply(isPinned: true, to: window)
        XCTAssertEqual(window.level, .floating)
        XCTAssertTrue(window.collectionBehavior.contains(.fullScreenAuxiliary))

        LyricsPopOutWindow.apply(isPinned: false, to: window)
        XCTAssertEqual(window.level, .normal)
        XCTAssertFalse(window.collectionBehavior.contains(.fullScreenAuxiliary))
    }

    /// The subrole Accessibility gives another app for `window`, asked through the app's
    /// `AXUIElement` the way a window switcher (AltTab) asks. SwiftUI's own window answers this
    /// from its own record, not from `NSWindow.accessibilitySubrole()`, so only this path shows
    /// what the switcher sees.
    private func subroleAsOtherAppsSeeIt(_ window: NSWindow) throws -> String? {
        AppKitTestSupport.axAttribute(try AppKitTestSupport.hostedWindowElement(window), kAXSubroleAttribute) as? String
    }

    /// AltTab lists a window whose subrole is a standard window or a dialog. The pop-out, pinned at
    /// floating level, was listed all the same (#1201), so the level doesn't keep it out.
    private func windowSwitcherLists(subrole: String?) -> Bool {
        [kAXStandardWindowSubrole as String, kAXDialogSubrole as String].contains(subrole ?? "")
    }

    /// #1201: with the pop-out open, the window switcher showed it as a second Wax window called
    /// "Lyrics". Asked as the switcher asks, it is no window to switch to at any size, pinned or
    /// not, and stays out of the Window menu, while a main window is still listed.
    func testThePopOutStaysOutOfTheWindowSwitcherAtEverySizePinnedOrNot() throws {
        let (_, keymap) = makeManager()
        defer { ViewTestHost.tearDownAll() }
        let main = makeWindow()
        defer { AppKitTestSupport.closeWindowSafely(main) }

        for size in LyricsPopOutSize.allCases {
            let (playback, _, _, lyrics) = playingWithLyrics()
            let window = try hostPopOut(
                LyricsPopOutView(player: playback, keymapStore: keymap, makeLyricsModel: { lyrics }),
                size: size.glassSize
            )
            // Accessibility lists only windows that are on screen, as the real pop-out is.
            window.orderFront(nil)
            for isPinned in [true, false] {
                LyricsPopOutWindow.apply(isPinned: isPinned, to: window)
                let subrole = try subroleAsOtherAppsSeeIt(window)
                XCTAssertFalse(
                    windowSwitcherLists(subrole: subrole),
                    "listed at \(size), pinned: \(isPinned) as \(subrole ?? "no subrole")")
                XCTAssertTrue(
                    windowSwitcherLists(subrole: try subroleAsOtherAppsSeeIt(main)), "the main window must stay listed")
                XCTAssertTrue(window.isExcludedFromWindowsMenu, "\(size), pinned: \(isPinned)")
            }
            ViewTestHost.tearDownAll()
        }
    }

    /// The tests run inside the app, and AppKit saves window frames in the app's real preferences:
    /// a test window must never save one, or the real pop-out would open at a test window's frame.
    func testTestWindowsNeverSaveAFrame() {
        XCTAssertFalse(LyricsPopOutWindow.savesFrame)
        let window = makeWindow()
        defer { AppKitTestSupport.closeWindowSafely(window) }
        LyricsPopOutWindow.adopt(window)
        XCTAssertEqual(window.frameAutosaveName, "")
    }

    func testTheAdoptedWindowIsThePopOutAndPinnedByDefault() {
        let window = makeWindow()
        defer { AppKitTestSupport.closeWindowSafely(window) }
        LyricsPopOutWindow.adopt(window)
        XCTAssertTrue(LyricsPopOutWindow.isPopOut(window))
        XCTAssertTrue(window.isMovableByWindowBackground)
        XCTAssertTrue(LyricsPopOutWindow.isPinnedByDefault)
    }

    // MARK: Its three sizes (#977)

    func testItOpensWithTheLyricsAndStepsOneSizeAtATime() {
        XCTAssertEqual(LyricsPopOutWindow.defaultSize, LyricsPopOutWindow.roomSize)
        XCTAssertEqual(LyricsPopOutSizeStore(defaults: nil).size, .lyrics)
        XCTAssertEqual(LyricsPopOutSize.slim.stepped(grow: true), .medium)
        XCTAssertEqual(LyricsPopOutSize.medium.stepped(grow: true), .lyrics)
        XCTAssertEqual(LyricsPopOutSize.lyrics.stepped(grow: true), .lyrics, "the biggest stays")
        XCTAssertEqual(LyricsPopOutSize.lyrics.stepped(grow: false), .medium)
        XCTAssertEqual(LyricsPopOutSize.slim.stepped(grow: false), .slim, "the smallest stays")
        for size in LyricsPopOutSize.allCases {
            XCTAssertEqual(LyricsPopOutSize.fitting(height: size.glassSize.height), size)
            XCTAssertEqual(size.glassSize.width, LyricsPopOutSize.width, "one width for every size")
        }
        XCTAssertLessThan(LyricsPopOutSize.slim.glassSize.height, LyricsPopOutSize.medium.glassSize.height)
        XCTAssertLessThan(LyricsPopOutSize.medium.glassSize.height, LyricsPopOutSize.lyrics.glassSize.height)
    }

    func testThePickedSizeIsRememberedBetweenLaunches() {
        let defaults = makeEphemeralDefaults()
        LyricsPopOutSizeStore(defaults: defaults).size = .slim
        XCTAssertEqual(LyricsPopOutSizeStore(defaults: defaults).size, .slim)
        defaults.set("bogus", forKey: LyricsPopOutSize.storageKey)
        XCTAssertEqual(LyricsPopOutSizeStore(defaults: defaults).size, .lyrics)
    }

    /// The glass grows and shrinks downward from its top edge and never past the screen, and the
    /// window around it never changes size (#993): it only moves, when the glass would run off
    /// the screen.
    func testResizingKeepsTheTopEdgeAndStaysOnTheScreen() {
        let screen = NSRect(x: 0, y: 0, width: 1_440, height: 900)
        let room = LyricsPopOutWindow.roomSize
        let window = NSRect(origin: NSPoint(x: 100, y: 300), size: room)
        for size in LyricsPopOutSize.allCases {
            XCTAssertEqual(LyricsPopOutWindow.frame(for: size, from: window, within: screen), window, "\(size)")
            let glass = LyricsPopOutWindow.glassRect(for: size, in: window)
            XCTAssertEqual(glass.size, size.glassSize)
            XCTAssertEqual(glass.maxY, window.maxY - LyricsPopOutWindow.shadowRoom.top, "\(size): hangs from the top")
            XCTAssertEqual(glass.minX, window.minX + LyricsPopOutWindow.shadowRoom.left)
        }

        // Slim near the bottom of the screen, its clear room hanging below it: growing moves the
        // window up just enough to fit the glass, without changing its size.
        let low = NSRect(origin: NSPoint(x: 100, y: -300), size: room)
        XCTAssertEqual(LyricsPopOutWindow.frame(for: .slim, from: low, within: screen), low)
        let grown = LyricsPopOutWindow.frame(for: .lyrics, from: low, within: screen)
        XCTAssertEqual(grown.size, room)
        XCTAssertEqual(LyricsPopOutWindow.glassRect(for: .lyrics, in: grown).minY, screen.minY)
        XCTAssertEqual(grown.minX, low.minX)
    }

    /// A frame saved before the window had room around the glass was the glass itself: the glass
    /// opens where it was, in a window of the one size.
    func testAFrameSavedBeforeTheRoomKeepsTheGlassWhereItWas() {
        let screen = NSRect(x: 0, y: 0, width: 1_440, height: 900)
        let saved = NSRect(origin: NSPoint(x: 200, y: 400), size: LyricsPopOutSize.medium.glassSize)
        let frame = LyricsPopOutWindow.frame(for: .medium, from: saved, within: screen)
        XCTAssertEqual(frame.size, LyricsPopOutWindow.roomSize)
        XCTAssertEqual(LyricsPopOutWindow.glassRect(for: .medium, in: frame), saved)
    }

    // MARK: Dragging its edges (#1131)

    /// Each edge takes a drag along a band a little outside and inside it, and the corners take
    /// both of theirs. The middle of the glass and the clear room beyond the band take none.
    func testTheGlassEdgesAndCornersTakeADrag() {
        let glass = NSRect(x: 32, y: 48, width: 320, height: 432)
        let at = { (x: CGFloat, y: CGFloat) in LyricsPopOutResizeEdges.at(NSPoint(x: x, y: y), glass: glass) }
        XCTAssertEqual(at(glass.maxX + 3, glass.midY), .right)
        XCTAssertEqual(at(glass.maxX - 2, glass.midY), .right)
        XCTAssertEqual(at(glass.maxX - 7, glass.midY), .right, "well inside: the shadow beside it lets presses through")
        XCTAssertEqual(at(glass.maxX - 10, glass.midY), [])
        XCTAssertEqual(at(glass.minX - 3, glass.midY), .left)
        XCTAssertEqual(at(glass.midX, glass.maxY + 3), .top)
        XCTAssertEqual(at(glass.midX, glass.minY + 1), .bottom)
        XCTAssertEqual(at(glass.maxX, glass.minY), [.right, .bottom])
        XCTAssertEqual(at(glass.maxX - 10, glass.minY - 2), [.right, .bottom], "near the corner takes both")
        XCTAssertEqual(at(glass.minX + 2, glass.maxY - 10), [.left, .top])
        XCTAssertEqual(at(glass.midX, glass.midY), [], "the glass itself moves the window")
        XCTAssertEqual(at(glass.maxX + 20, glass.midY), [], "the clear room around it")
        XCTAssertEqual(at(glass.midX, glass.minY - 40), [])
    }

    /// A side follows the pointer between the smallest and the biggest width while the other side
    /// stays, the window keeping its size. The top or bottom edge steps through slim, medium and
    /// lyrics like the swipe, to the size closest to where the pointer took it, and the opposite
    /// edge stays.
    func testDraggingAnEdgeResizesTheGlassFromTheOtherSide() {
        let start = NSRect(origin: NSPoint(x: 100, y: 300), size: LyricsPopOutWindow.roomSize)
        let first = LyricsPopOutSize.width
        let resized = { (size: LyricsPopOutSize, edges: LyricsPopOutResizeEdges, drag: CGVector) in
            LyricsPopOutWindow.resized(start, showing: size, width: first, edges: edges, by: drag)
        }
        let glass = { (result: (frame: NSRect, size: LyricsPopOutSize, width: CGFloat)) in
            LyricsPopOutWindow.glassRect(for: result.size, width: result.width, in: result.frame)
        }
        let before = LyricsPopOutWindow.glassRect(for: .medium, width: first, in: start)

        let wider = resized(.medium, .right, CGVector(dx: 120, dy: -9))
        XCTAssertEqual(wider.size, .medium)
        XCTAssertEqual(wider.width, first + 120)
        XCTAssertEqual(glass(wider).minX, before.minX)
        XCTAssertEqual(glass(wider).maxY, before.maxY)
        XCTAssertEqual(wider.frame, start, "a new width never resizes or moves the window (#993)")

        let narrower = resized(.medium, .left, CGVector(dx: 500, dy: 0))
        XCTAssertEqual(narrower.width, LyricsPopOutSize.minWidth)
        XCTAssertEqual(glass(narrower).maxX, before.maxX, "the right side stays")
        XCTAssertEqual(narrower.frame.size, start.size, "the window moves, never resizes")
        let widest = resized(.medium, .left, CGVector(dx: -900, dy: 0))
        XCTAssertEqual(widest.width, LyricsPopOutSize.maxWidth)
        XCTAssertEqual(glass(widest).maxX, before.maxX)
        XCTAssertEqual(
            glass(widest).maxX + LyricsPopOutWindow.shadowRoom.right, widest.frame.maxX,
            "the widest glass fills the window")

        // Down from the bottom edge: a little stays, past halfway to the next size steps.
        XCTAssertEqual(resized(.medium, .bottom, CGVector(dx: 0, dy: -40)).size, .medium)
        let grown = resized(.medium, .bottom, CGVector(dx: 0, dy: -200))
        XCTAssertEqual(grown.size, .lyrics)
        XCTAssertEqual(grown.frame, start, "it grows downward from where its top is")
        XCTAssertEqual(resized(.medium, .bottom, CGVector(dx: 0, dy: 60)).size, .slim)

        // Up from the top edge: the bottom edge stays and the window moves up with the glass.
        let up = resized(.medium, .top, CGVector(dx: 0, dy: 200))
        XCTAssertEqual(up.size, .lyrics)
        XCTAssertEqual(glass(up).minY, before.minY)

        // A corner does both.
        let corner = resized(.slim, [.right, .bottom], CGVector(dx: 60, dy: -90))
        XCTAssertEqual(corner.size, .medium)
        XCTAssertEqual(corner.width, first + 60)
        XCTAssertEqual(glass(corner).maxY, LyricsPopOutWindow.glassRect(for: .slim, width: first, in: start).maxY)
    }

    /// The width you leave it at opens again, inside the range. A window saved before the glass
    /// could get wider gets the room for the widest glass, its glass staying where it was.
    func testASavedWidthOpensAgainInsideTheRange() {
        let defaults = makeEphemeralDefaults()
        XCTAssertEqual(LyricsPopOutSizeStore(defaults: defaults).width, LyricsPopOutSize.width, "the first width")
        LyricsPopOutSizeStore(defaults: defaults).width = 500
        XCTAssertEqual(LyricsPopOutSizeStore(defaults: defaults).width, 500)
        defaults.set(4_000.0, forKey: LyricsPopOutSize.widthStorageKey)
        XCTAssertEqual(LyricsPopOutSizeStore(defaults: defaults).width, LyricsPopOutSize.maxWidth)

        let older = NSRect(
            origin: NSPoint(x: 100, y: 300),
            size: CGSize(
                width: LyricsPopOutWindow.roomWidth(forGlassWidth: LyricsPopOutSize.width),
                height: LyricsPopOutWindow.roomSize.height))
        XCTAssertEqual(
            LyricsPopOutWindow.frame(for: .lyrics, from: older, within: nil),
            NSRect(origin: older.origin, size: LyricsPopOutWindow.roomSize))
    }

    /// The bug: dragging the pop-out's edge did nothing. Mouse events on the glass's right edge and
    /// on its bottom edge, sent through the window as AppKit sends a drag, make it wider and then
    /// a size smaller; the middle of the glass is left to the glass.
    func testDraggingTheGlassEdgesWithTheMouseResizesThePopOut() throws {
        let (_, keymap) = makeManager()
        defer {
            ViewTestHost.tearDownAll()
            LyricsPopOutSizeStore.shared.width = LyricsPopOutSize.width
        }
        let (playback, _, _, lyrics) = playingWithLyrics()
        let window = try hostPopOut(
            LyricsPopOutView(player: playback, keymapStore: keymap, makeLyricsModel: { lyrics }),
            size: LyricsPopOutSize.lyrics.glassSize,
            takesClicks: true
        )
        waitUntilReady(lyrics)
        let sizes = LyricsPopOutSizeStore.shared
        let content = try XCTUnwrap(window.contentView)
        // In the window, origin bottom left, where the glass hangs from the top of the content.
        func glassRect(_ size: LyricsPopOutSize) -> NSRect {
            LyricsPopOutWindow.glassRect(for: size, in: NSRect(origin: .zero, size: content.bounds.size))
        }
        func onScreen(_ point: NSPoint) -> NSPoint { window.convertPoint(toScreen: point) }
        func drag(from point: NSPoint, by delta: CGVector) {
            var at = point
            for (type, step) in [
                (NSEvent.EventType.leftMouseDown, CGVector.zero), (.leftMouseDragged, delta), (.leftMouseUp, .zero),
            ] {
                // Where the pointer is on the screen, in the window as it is now: the window may
                // have moved under it.
                let screen = NSPoint(x: at.x + step.dx, y: at.y + step.dy)
                guard
                    let event = NSEvent.mouseEvent(
                        with: type, location: window.convertPoint(fromScreen: screen), modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
                else { return XCTFail("no \(type) event") }
                // Handed to the app as its run loop hands a mouse event on: the app's event monitors,
                // the edges' among them, see it first, then the window finds the view under it. Not
                // posted to the app's queue: nothing in a test hands queued mouse events on but a
                // loop like the one this used to run, and on a busy machine an event could miss that
                // loop and sit there, the drag never reaching the edge (#1151). Straight in, it
                // doesn't matter which window is in front either: this one is never on screen.
                NSApp.sendEvent(event)
                at = screen
            }
            AppKitTestSupport.settle()
        }
        let glass = glassRect(.lyrics)
        let before = window.frame
        drag(
            from: onScreen(NSPoint(x: glass.maxX - 1, y: glass.midY)),
            by: CGVector(dx: 80, dy: 0))
        XCTAssertEqual(sizes.width, glass.width + 80, "the right edge follows the pointer")
        XCTAssertEqual(window.frame, before, "the window neither moves nor resizes")
        XCTAssertEqual(sizes.size, .lyrics)
        let wider = glassRect(.lyrics)
        XCTAssertEqual(wider.minX, glass.minX)

        drag(
            from: onScreen(NSPoint(x: wider.midX, y: wider.minY + 1)),
            by: CGVector(dx: 0, dy: 300))
        XCTAssertEqual(sizes.size, .medium, "up from the bottom edge: one size smaller")
        XCTAssertEqual(window.frame.maxY, before.maxY, "its top stays")

        // Down from the top edge: one size bigger, and the bottom edge stays where it was.
        let medium = glassRect(.medium)
        let bottom = onScreen(NSPoint(x: medium.midX, y: medium.minY)).y
        drag(from: onScreen(NSPoint(x: medium.midX, y: medium.maxY - 1)), by: CGVector(dx: 0, dy: 300))
        XCTAssertEqual(sizes.size, .lyrics, "up from the top edge: one size bigger")
        let pumped = AppKitTestSupport.pumpRunLoop(until: {
            onScreen(NSPoint(x: 0, y: glassRect(.lyrics).minY)).y == bottom
        })
        XCTAssertTrue(pumped, "the bottom edge moved: \(window.frame)")

        // The middle of the glass moves the window instead.
        let middle = glassRect(.lyrics)
        let width = window.frame.width
        let glassWidth = sizes.width
        drag(from: onScreen(NSPoint(x: middle.midX, y: middle.maxY - 30)), by: CGVector(dx: 40, dy: 0))
        XCTAssertEqual(window.frame.width, width)
        XCTAssertEqual(sizes.width, glassWidth, "a drag on the glass never resizes it")
    }

    /// A top corner dragged on sideways after the glass stepped to a bigger size, on a pop-out low
    /// on the screen. The window moves with the glass so the bottom edge stays: it doesn't jump at
    /// the step (a new size used to place it first, down from its top, and lift a glass low on the
    /// screen at once), the side's moves leave that move alone (they used to put the window at its
    /// end place at once, and then eased the side along), and it ends where the bottom edge and the
    /// other side stay. The events go straight to the edge handling, with no time passing between
    /// them, so the window's own move can't have run yet.
    func testATopCornerDraggedOnSidewaysKeepsTheBottomAndTheOtherSide() throws {
        try dragATopCornerOnSideways(reducingMotion: false)
    }

    /// With Reduce Motion the window goes to its new place at once, as the glass takes its new size
    /// at once: the bottom edge stays from the step on.
    func testATopCornerDraggedWithReduceMotionMovesTheWindowAtOnce() throws {
        try dragATopCornerOnSideways(reducingMotion: true)
    }

    private func dragATopCornerOnSideways(reducingMotion: Bool) throws {
        let (_, keymap) = makeManager()
        LyricsPopOutWindow.followsChosenSize = true
        LyricsPopOutResizeHandles.HandleView.reducesMotion = { reducingMotion }
        defer {
            LyricsPopOutResizeHandles.HandleView.reducesMotion = {
                NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            }
            LyricsPopOutWindow.followsChosenSize = false
            ViewTestHost.tearDownAll()
            LyricsPopOutSizeStore.shared.width = LyricsPopOutSize.width
        }
        let (playback, _, _, lyrics) = playingWithLyrics()
        let window = try hostPopOut(
            LyricsPopOutView(player: playback, keymapStore: keymap, makeLyricsModel: { lyrics }),
            size: LyricsPopOutSize.medium.glassSize
        )
        let visible = try XCTUnwrap(NSScreen.main?.visibleFrame)
        // The medium glass 10 pt above the bottom of the screen: the lyrics size, grown down from
        // its top, wouldn't fit.
        let room = LyricsPopOutWindow.roomSize
        window.setFrameOrigin(
            NSPoint(
                x: visible.minX + 200,
                y: visible.minY + 10 + LyricsPopOutSize.medium.glassSize.height + LyricsPopOutWindow.shadowRoom.top
                    - room.height))
        window.orderFrontRegardless()
        let sizes = LyricsPopOutSizeStore.shared
        let content = try XCTUnwrap(window.contentView)
        let handles = try XCTUnwrap(
            Self.subviews(of: content.superview ?? content).compactMap { $0 as? LyricsPopOutResizeHandles.HandleView }
                .first)
        func glass() -> NSRect {
            window.convertToScreen(LyricsPopOutWindow.glassRect(for: sizes.size, in: content.bounds))
        }
        let before = glass()
        let start = window.frame
        // Where the window ends: the bottom edge stays as the glass grows by the step.
        let end = start.minY + LyricsPopOutSize.lyrics.glassSize.height - LyricsPopOutSize.medium.glassSize.height
        var pointer = NSPoint(x: before.minX + 2, y: before.maxY - 2)
        func send(_ type: NSEvent.EventType) throws {
            let event = try XCTUnwrap(
                NSEvent.mouseEvent(
                    with: type, location: window.convertPoint(fromScreen: pointer), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
            XCTAssertTrue(handles.handle(event), "the edge handling didn't take the \(type)")
            // What SwiftUI does with a new size before the next frame, the window's placing included.
            content.layoutSubtreeIfNeeded()
        }
        try send(.leftMouseDown)
        pointer.y += 300
        try send(.leftMouseDragged)
        XCTAssertEqual(sizes.size, .lyrics, "up from the top edge: one size bigger")
        // Moving with the glass, it hasn't moved before a refresh; with Reduce Motion it is there.
        let atStep = reducingMotion ? end : start.minY
        XCTAssertEqual(window.frame.minY, atStep, "the window jumped at the step instead of moving with the glass")
        for _ in 0..<4 {
            pointer.x -= 10
            try send(.leftMouseDragged)
        }
        XCTAssertEqual(window.frame.minY, atStep, "the side's moves moved the window up or down")
        try send(.leftMouseUp)
        XCTAssertEqual(sizes.width, before.width + 40, "the left side followed the pointer")
        let settled = AppKitTestSupport.pumpRunLoop(until: {
            glass().minY == before.minY && glass().maxX == before.maxX
        })
        XCTAssertTrue(settled, "the bottom edge or the right side moved: \(glass()), was \(before)")
        XCTAssertEqual(glass().minX, before.minX - 40)
    }

    /// Size steps from the top edge add up, each on the glass's curve from when it was asked for,
    /// as SwiftUI adds up the glass's height animations: a step and straight back leaves the window
    /// where it was all along (an old move used to run on and lift the glass 284 pt), and a second
    /// step goes on top of the first rather than starting over from where the window is.
    func testTopEdgeStepsAddUpLikeTheGlasssAnimations() {
        let duration = LyricsPopOutSize.resizeDuration
        let progress = { (time: Double) in CGFloat(LyricsPopOutSize.resizeProgress(at: time / duration)) }

        var there = LyricsPopOutVerticalMove(from: 100)
        there.add(to: 384, at: 0)
        XCTAssertEqual(there.y(at: duration / 2), 100 + 284 * progress(duration / 2), accuracy: 0.001)
        XCTAssertFalse(there.hasEnded(at: duration / 2))
        XCTAssertEqual(there.y(at: duration), 384, accuracy: 0.001)
        XCTAssertTrue(there.hasEnded(at: duration))

        var andBack = LyricsPopOutVerticalMove(from: 100)
        andBack.add(to: 384, at: 0)
        andBack.add(to: 100, at: 0)
        for time in stride(from: 0, through: duration, by: duration / 8) {
            XCTAssertEqual(andBack.y(at: time), 100, accuracy: 0.001, "a step and straight back moves nothing")
        }

        // Slim to medium, and to lyrics a tenth of a second later.
        var twoSteps = LyricsPopOutVerticalMove(from: 0)
        twoSteps.add(to: 84, at: 0)
        twoSteps.add(to: 368, at: 0.1)
        XCTAssertEqual(twoSteps.end, 368)
        XCTAssertEqual(twoSteps.y(at: 0.2), 84 * progress(0.2) + 284 * progress(0.1), accuracy: 0.001)
        XCTAssertFalse(twoSteps.hasEnded(at: duration), "the second step is still on its way")
        XCTAssertEqual(twoSteps.y(at: duration + 0.1), 368, accuracy: 0.001)
    }

    /// The top edge dragged past the next size and straight back before the window could move: once
    /// it settles the glass is the size it was, where it was.
    func testATopEdgeDraggedToTheNextSizeAndBackLeavesTheGlassWhereItWas() throws {
        let (_, keymap) = makeManager()
        defer {
            ViewTestHost.tearDownAll()
            LyricsPopOutSizeStore.shared.width = LyricsPopOutSize.width
        }
        let (playback, _, _, lyrics) = playingWithLyrics()
        let window = try hostPopOut(
            LyricsPopOutView(player: playback, keymapStore: keymap, makeLyricsModel: { lyrics }),
            size: LyricsPopOutSize.medium.glassSize
        )
        // Left off screen: the edge handling gets the events straight, and nothing but the drag
        // has a reason to move a window no one can see (ordered on screen, it once ended up on a
        // display mid-test, #1151).
        let sizes = LyricsPopOutSizeStore.shared
        let content = try XCTUnwrap(window.contentView)
        let handles = try XCTUnwrap(
            Self.subviews(of: content.superview ?? content).compactMap { $0 as? LyricsPopOutResizeHandles.HandleView }
                .first)
        func glass() -> NSRect {
            window.convertToScreen(LyricsPopOutWindow.glassRect(for: sizes.size, in: content.bounds))
        }
        let before = glass()
        let start = before.maxY - 2
        func send(_ type: NSEvent.EventType, at y: CGFloat) throws {
            let event = try XCTUnwrap(
                NSEvent.mouseEvent(
                    with: type, location: window.convertPoint(fromScreen: NSPoint(x: before.midX, y: y)),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                    pressure: type == .leftMouseUp ? 0 : 1))
            XCTAssertTrue(handles.handle(event), "the edge handling didn't take the \(type)")
        }
        try send(.leftMouseDown, at: start)
        try send(.leftMouseDragged, at: start + 300)
        XCTAssertEqual(sizes.size, .lyrics)
        try send(.leftMouseDragged, at: start)
        XCTAssertEqual(sizes.size, .medium)
        try send(.leftMouseUp, at: start)
        // Longer than any move runs: the glass never leaves its place.
        // Within half a point: the parts of a step and back cancel to floating-point rounding.
        let moved = AppKitTestSupport.pumpRunLoop(
            until: { abs(glass().minY - before.minY) > 0.5 || glass().size != before.size }, timeout: 1)
        XCTAssertFalse(moved, "the glass moved: \(glass()), was \(before)")
    }

    /// A press on the glass's edge takes the drag even before SwiftUI has laid out the view that
    /// watches the edges: the edges are measured in the window's content, as the glass is laid
    /// out. Measured in that view, a first press could miss them and move the window instead
    /// (seen once on CI).
    func testAPressOnTheEdgeBeforeTheHandlesAreLaidOutStillResizes() throws {
        let (_, keymap) = makeManager()
        defer {
            ViewTestHost.tearDownAll()
            LyricsPopOutSizeStore.shared.width = LyricsPopOutSize.width
        }
        let (playback, _, _, lyrics) = playingWithLyrics()
        let window = try hostPopOut(
            LyricsPopOutView(player: playback, keymapStore: keymap, makeLyricsModel: { lyrics }),
            size: LyricsPopOutSize.lyrics.glassSize
        )
        let content = try XCTUnwrap(window.contentView)
        let handles = try XCTUnwrap(
            Self.subviews(of: content.superview ?? content).compactMap { $0 as? LyricsPopOutResizeHandles.HandleView }
                .first)
        // As before its first layout.
        handles.frame = .zero
        // In the window, origin bottom left, where the glass hangs from the top of the content.
        let glass = LyricsPopOutWindow.glassRect(for: .lyrics, in: NSRect(origin: .zero, size: content.bounds.size))
        let press = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: NSPoint(x: glass.maxX - 1, y: glass.midY),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        XCTAssertTrue(handles.handle(press), "the press on the right edge went to the glass")
        let release = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .leftMouseUp, location: press.locationInWindow, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 0))
        XCTAssertTrue(handles.handle(release))
    }

    /// The window's move with a new size from the top edge runs the glass's own curve: from 0 to 1,
    /// never back, fast at first.
    func testTheWindowsMoveFollowsTheGlasssCurve() {
        XCTAssertEqual(LyricsPopOutSize.resizeProgress(at: 0), 0, accuracy: 1e-9)
        XCTAssertEqual(LyricsPopOutSize.resizeProgress(at: 1), 1, accuracy: 1e-9)
        XCTAssertEqual(LyricsPopOutSize.resizeProgress(at: 2), 1, accuracy: 1e-9)
        let steps = (0...20).map { LyricsPopOutSize.resizeProgress(at: Double($0) / 20) }
        XCTAssertEqual(steps, steps.sorted())
        XCTAssertGreaterThan(LyricsPopOutSize.resizeProgress(at: 0.25), 0.5, "fast at first")
    }

    private static func subviews(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { subviews(of: $0) }
    }

    /// Dragged up, the glass parks flush under the menu bar, as when the window was the glass
    /// (#1045). AppKit keeps a titled window's top under the menu bar, also when the app moves it
    /// as the glass's drag does, which stopped the glass the clear room above it short. Other
    /// windows keep AppKit's rule. The test windows elsewhere skip that rule, so these are plain ones.
    func testDraggedUpTheGlassSitsFlushUnderTheMenuBar() throws {
        AppKitTestSupport.activateAppIfNeeded()
        func makeTitledWindow() -> NSWindow {
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: LyricsPopOutWindow.roomSize),
                styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.alphaValue = 0
            window.orderFront(nil)
            return window
        }
        let popOut = makeTitledWindow()
        let other = makeTitledWindow()
        defer {
            AppKitTestSupport.closeWindowSafely(popOut)
            AppKitTestSupport.closeWindowSafely(other)
        }
        LyricsPopOutWindow.adopt(popOut)
        let visible = try XCTUnwrap(popOut.screen?.visibleFrame)

        // Dragged well past the menu bar, the way the glass's drag moves the window.
        let past = NSPoint(x: visible.minX + 40, y: visible.maxY + 200 - LyricsPopOutWindow.roomSize.height)
        popOut.setFrameOrigin(past)
        other.setFrameOrigin(past)
        for size in LyricsPopOutSize.allCases {
            let glass = LyricsPopOutWindow.glassRect(for: size, in: popOut.frame)
            XCTAssertEqual(glass.maxY, visible.maxY, "\(size): the glass stops flush under the menu bar")
        }
        XCTAssertEqual(popOut.frame.size, LyricsPopOutWindow.roomSize, "only moved, never resized")
        XCTAssertEqual(other.frame.maxY, visible.maxY, "other windows still stop under the menu bar")

        // Below the menu bar nothing holds the window back.
        let lower = NSPoint(x: past.x, y: visible.maxY - 300 - LyricsPopOutWindow.roomSize.height)
        popOut.setFrameOrigin(lower)
        XCTAssertEqual(popOut.frame.origin, lower)

        // Placing a size from up there keeps the glass where it is.
        popOut.setFrameOrigin(past)
        for size in LyricsPopOutSize.allCases {
            LyricsPopOutWindow.place(popOut, for: size)
            XCTAssertEqual(LyricsPopOutWindow.glassRect(for: size, in: popOut.frame).maxY, visible.maxY, "\(size)")
        }
    }

    /// Every size change moves the real window at most, never resizes it: a resized window gets a
    /// new backing, and the frame that waited for it took 18-30 ms (#993).
    func testChangingTheSizeNeverResizesTheWindow() throws {
        let (_, keymap) = makeManager()
        defer { ViewTestHost.tearDownAll() }
        let (playback, _, _, lyrics) = playingWithLyrics()
        let window = try hostPopOut(
            LyricsPopOutView(player: playback, keymapStore: keymap, makeLyricsModel: { lyrics }),
            size: LyricsPopOutSize.lyrics.glassSize
        )
        waitUntilReady(lyrics)
        // The real pop-out, placed by its size (tests' windows otherwise keep their own).
        let sizes = LyricsPopOutSizeStore.shared
        let visible = window.screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1_024, height: 700)
        // The real window's frame is its content (its title bar is hidden over the content); the
        // test host's has a title bar of its own, so it gets the room's frame first.
        let room = LyricsPopOutWindow.roomSize
        window.setFrame(
            NSRect(x: visible.minX + 20, y: visible.maxY - 20 - room.height, width: room.width, height: room.height),
            display: false
        )
        var resizes = 0
        let observer = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification, object: window, queue: nil
        ) { _ in resizes += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }
        // Placed the way the real one is: the size store tells the window's configurator, which
        // places it before the view redraws at the new size.
        LyricsPopOutWindow.followsChosenSize = true
        defer { LyricsPopOutWindow.followsChosenSize = false }
        for next in [LyricsPopOutSize.medium, .slim, .medium, .lyrics, .slim, .lyrics] {
            sizes.size = next
            AppKitTestSupport.settle()
            XCTAssertEqual(window.frame.size, LyricsPopOutWindow.roomSize, "\(next)")
        }
        XCTAssertEqual(resizes, 0, "the window changed size")
    }

    /// Dragging the glass moves the window with the pointer, by exactly as far as the pointer went,
    /// counting the little way it moved before the drag was recognised (#993).
    func testDraggingTheGlassMovesTheWindowWithThePointer() {
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: 300, y: 300), size: LyricsPopOutWindow.roomSize),
            styleMask: .borderless, backing: .buffered, defer: true)
        defer { LyricsPopOutWindow.endDrag() }
        let grabbed = CGPoint(x: 100, y: 60)
        // Recognised after 4 pt right and 2 pt down (y-down), the pointer then at (504, 638).
        LyricsPopOutWindow.follow(
            window, pointer: NSPoint(x: 504, y: 638), translation: CGSize(width: 4, height: 2), from: grabbed)
        XCTAssertEqual(window.frame.origin, NSPoint(x: 304, y: 298))
        LyricsPopOutWindow.follow(window, pointer: NSPoint(x: 560, y: 700), translation: .zero, from: grabbed)
        XCTAssertEqual(window.frame.origin, NSPoint(x: 360, y: 360))
        // That drag cancelled without ending, a new one from the same point on the glass (the
        // pointer at (560, 700) again), recognised 40 pt right and 1 pt down: the pointer is as far
        // from the window's origin as before, so the window still follows it.
        LyricsPopOutWindow.follow(
            window, pointer: NSPoint(x: 600, y: 699), translation: CGSize(width: 40, height: 1), from: grabbed)
        XCTAssertEqual(window.frame.origin, NSPoint(x: 400, y: 359))
        // A new drag from elsewhere on the glass starts from where the window is.
        LyricsPopOutWindow.endDrag()
        LyricsPopOutWindow.follow(
            window, pointer: NSPoint(x: 700, y: 500), translation: CGSize(width: 2, height: 0),
            from: CGPoint(x: 10, y: 10))
        XCTAssertEqual(window.frame.origin, NSPoint(x: 402, y: 359))
    }

    /// Real trackpad phases: a swipe down grows once, however far it goes; up shrinks; a mostly
    /// sideways swipe and a nudge under the threshold do nothing.
    func testATwoFingerSwipeStepsTheSizeOncePerSwipe() {
        var swipe = LyricsPopOutSwipe()
        XCTAssertNil(swipe.handle(phase: .mayBegin, fingersDown: 0, sideways: 0))
        XCTAssertNil(swipe.handle(phase: .began, fingersDown: 4, sideways: 0))
        XCTAssertNil(swipe.handle(phase: .changed, fingersDown: 6, sideways: 1))
        XCTAssertEqual(swipe.handle(phase: .changed, fingersDown: 12, sideways: 0), true)
        XCTAssertNil(swipe.handle(phase: .changed, fingersDown: 40, sideways: 0), "one step per swipe")
        XCTAssertNil(swipe.handle(phase: .ended, fingersDown: 0, sideways: 0))
        XCTAssertFalse(swipe.isTracking)

        XCTAssertNil(swipe.handle(phase: .began, fingersDown: -10, sideways: 0))
        XCTAssertEqual(swipe.handle(phase: .changed, fingersDown: -10, sideways: 2), false)
        XCTAssertNil(swipe.handle(phase: .ended, fingersDown: 0, sideways: 0))

        XCTAssertNil(swipe.handle(phase: .began, fingersDown: 5, sideways: 30))
        XCTAssertNil(swipe.handle(phase: .changed, fingersDown: 10, sideways: 40), "sideways is not a size swipe")
        XCTAssertNil(swipe.handle(phase: .ended, fingersDown: 0, sideways: 0))

        XCTAssertNil(swipe.handle(phase: .began, fingersDown: 5, sideways: 0))
        XCTAssertNil(swipe.handle(phase: .changed, fingersDown: 5, sideways: 0))
        XCTAssertNil(swipe.handle(phase: .cancelled, fingersDown: 0, sideways: 0), "a nudge is not a swipe")

        // Nothing counts outside a swipe: a stray event after it ended.
        XCTAssertNil(swipe.handle(phase: .changed, fingersDown: 50, sideways: 0))
    }

    /// With the lyrics showing, a swipe on them scrolls them; on the header or the controls it
    /// resizes. The smaller sizes have nothing to scroll.
    func testASwipeOnTheLyricsScrollsThemInstead() {
        let bounds = NSRect(origin: .zero, size: LyricsPopOutWindow.roomSize)
        let glass = LyricsPopOutWindow.glassRect(for: .lyrics, in: bounds)
        let onHeader = NSPoint(x: glass.midX, y: glass.maxY - 20)
        let onLyrics = NSPoint(x: glass.midX, y: glass.midY)
        let onControls = NSPoint(x: glass.midX, y: glass.minY + 20)
        XCTAssertTrue(LyricsPopOutSwipeArea.resizes(size: .lyrics, at: onHeader, in: bounds))
        XCTAssertFalse(LyricsPopOutSwipeArea.resizes(size: .lyrics, at: onLyrics, in: bounds))
        XCTAssertTrue(LyricsPopOutSwipeArea.resizes(size: .lyrics, at: onControls, in: bounds))
        let medium = LyricsPopOutWindow.glassRect(for: .medium, in: bounds)
        XCTAssertTrue(
            LyricsPopOutSwipeArea.resizes(size: .medium, at: NSPoint(x: medium.midX, y: medium.midY), in: bounds))
        // The clear room below a smaller glass, and its shadow, belong to the window behind.
        XCTAssertFalse(
            LyricsPopOutSwipeArea.resizes(size: .medium, at: NSPoint(x: medium.midX, y: medium.minY - 30), in: bounds))
        XCTAssertFalse(LyricsPopOutSwipeArea.resizes(size: .slim, at: NSPoint(x: 4, y: bounds.maxY - 30), in: bounds))
    }

    /// The window makes room for a bigger glass before the views hear of the new size, and the
    /// layout it forces then must not leave them on the old size. Done in `@Published`'s own notice,
    /// before the value was stored, that layout drew the old size and the views never heard of the
    /// new one: With Lyrics picked from the menu through accessibility grew the window and left the
    /// glass small, with Medium still ticked.
    func testALayoutForcedWhileTheWindowMakesRoomStillShowsTheNewSize() throws {
        let (_, keymap) = makeManager()
        defer { ViewTestHost.tearDownAll() }
        let (playback, _, _, lyrics) = playingWithLyrics()
        let window = try hostPopOut(
            LyricsPopOutView(player: playback, keymapStore: keymap, makeLyricsModel: { lyrics }),
            size: LyricsPopOutSize.slim.glassSize
        )
        waitUntilReady(lyrics)
        // The slim size has its own Play/Pause next to the title; the bigger sizes only the one in
        // the row of controls (built at every size, only faded out in the slim one).
        let playPause: Set = [SpotiglassL10n.string("playback.pause"), SpotiglassL10n.string("playback.play")]
        // A button is met both as a view and as an accessibility child: counted once per place.
        func playPauseButtons() -> Int {
            Set(
                InteractionLatencyProbe.accessibilityFrames(under: window.contentView, labelledAnyOf: playPause)
                    .map(NSStringFromRect)
            ).count
        }
        XCTAssertEqual(playPauseButtons(), 2, "slim: its own and the faded row's")

        let sizes = LyricsPopOutSizeStore.shared
        var sizeWhileMakingRoom: LyricsPopOutSize?
        // What the window does for a bigger size: room first, laid out at once.
        let makingRoom = sizes.willChange.sink { next in
            sizeWhileMakingRoom = sizes.size
            window.setFrameOrigin(NSPoint(x: window.frame.minX, y: window.frame.minY + 10))
            window.contentView?.layoutSubtreeIfNeeded()
        }
        defer { makingRoom.cancel() }
        sizes.size = .medium

        XCTAssertEqual(sizeWhileMakingRoom, .slim, "the room is made before the size changes")
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: { playPauseButtons() == 1 }), "the views never showed the medium size")
    }

    /// SwiftUI can redraw right inside the store's change notice: a window just opened did, and the
    /// latency probe's slim pop-out then stayed at the size with lyrics for good, its views having
    /// drawn the old size and counted themselves up to date. The notice comes once the new size is
    /// stored, so a redraw there already draws it.
    func testARedrawInsideTheChangeNoticeDrawsTheNewSize() throws {
        let (_, keymap) = makeManager()
        defer { ViewTestHost.tearDownAll() }
        let (playback, _, _, lyrics) = playingWithLyrics()
        let window = try hostPopOut(
            LyricsPopOutView(player: playback, keymapStore: keymap, makeLyricsModel: { lyrics }),
            size: LyricsPopOutSize.lyrics.glassSize
        )
        waitUntilReady(lyrics)
        let playPause: Set = [SpotiglassL10n.string("playback.pause"), SpotiglassL10n.string("playback.play")]
        func playPauseButtons() -> Int {
            Set(
                InteractionLatencyProbe.accessibilityFrames(under: window.contentView, labelledAnyOf: playPause)
                    .map(NSStringFromRect)
            ).count
        }
        XCTAssertEqual(playPauseButtons(), 1, "with lyrics: only the row's")

        let sizes = LyricsPopOutSizeStore.shared
        var sizeInNotice: LyricsPopOutSize?
        let redrawing = sizes.objectWillChange.sink { _ in
            sizeInNotice = sizes.size
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
        defer { redrawing.cancel() }
        sizes.size = .slim

        XCTAssertEqual(sizeInNotice, .slim, "the notice comes once the new size is stored")
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: { playPauseButtons() == 2 }), "the views never showed the slim size")
    }

    /// #993: the waveform and the times beside the progress bar were drawn again on every frame of a
    /// resize. That used up SwiftUI's drawing buffers, and each frame then waited a whole refresh for one.
    /// Counts what SwiftUI's drawing layers draw during every step both ways: a few times for the new
    /// size is fine, once a frame is not.
    func testAResizeDrawsNothingAgainOnEveryFrame() throws {
        let (_, keymap) = makeManager()
        defer { ViewTestHost.tearDownAll() }
        let (playback, _, _, lyrics) = playingWithLyrics()
        let window = try hostPopOut(
            LyricsPopOutView(player: playback, keymapStore: keymap, makeLyricsModel: { lyrics })
                // With Reduce Motion, as on GitHub's Macs, the waveform never moves.
                .environment(\._accessibilityReduceMotion, false),
            size: LyricsPopOutSize.lyrics.glassSize
        )
        waitUntilReady(lyrics)
        try assertTheCounterSeesSomethingThatMoves()
        let drawing = try DrawingLayerCounter(window: window)
        defer { drawing.stop() }
        for size in [LyricsPopOutSize.medium, .slim, .medium, .lyrics] {
            // Only what is drawn during the animation counts, however late a busy Mac gets here.
            let end = CACurrentMediaTime() + LyricsPopOutSize.resizeDuration * 0.9
            drawing.start(until: end)
            LyricsPopOutSizeStore.shared.size = size
            XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { CACurrentMediaTime() > end }))
            XCTAssertLessThanOrEqual(
                drawing.most, 5, "to \(size): something was drawn again and again: \(drawing.counts)")
        }
    }

    /// #1415: the waveform was the symbol's own effect, which SwiftUI drew again on every refresh of the
    /// display for as long as music played. Now nothing in the pop-out is, and the waveform still moves.
    func testThePlayingWaveformMovesWithoutBeingDrawnAgain() throws {
        let (_, keymap) = makeManager()
        defer { ViewTestHost.tearDownAll() }
        let (playback, _, _, lyrics) = playingWithLyrics()
        let window = try hostPopOut(
            LyricsPopOutView(player: playback, keymapStore: keymap, makeLyricsModel: { lyrics })
                .environment(\._accessibilityReduceMotion, false),
            size: LyricsPopOutSize.medium.glassSize
        )
        waitUntilReady(lyrics)
        try assertTheCounterSeesSomethingThatMoves()

        let waveform = try XCTUnwrap(waveform(in: window.contentView))
        XCTAssertTrue(waveform.isMoving)
        let drawing = try DrawingLayerCounter(window: window)
        defer { drawing.stop() }
        drawing.start(until: .infinity)
        // As long as the bars take to light up one after the other, at least a second.
        var lit: Set<Int> = []
        let end = CACurrentMediaTime() + 1
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: {
                for (index, bar) in waveform.bars.enumerated() where waveform.bars.count == 6 {
                    let brightest = waveform.bars.max { opacity($0) < opacity($1) }
                    if brightest === bar, opacity(bar) > 0.8, waveform.bars.contains(where: { opacity($0) < 0.5 }) {
                        lit.insert(index)
                    }
                }
                return lit.count == 6 && CACurrentMediaTime() > end
            }), "only bars \(lit) lit up")
        XCTAssertLessThanOrEqual(drawing.most, 5, "something was drawn again and again: \(drawing.counts)")
    }

    func testTheWaveformHoldsStillWithReduceMotion() throws {
        let (_, keymap) = makeManager()
        defer { ViewTestHost.tearDownAll() }
        let (playback, _, _, lyrics) = playingWithLyrics()
        let window = try hostPopOut(
            LyricsPopOutView(player: playback, keymapStore: keymap, makeLyricsModel: { lyrics })
                .environment(\._accessibilityReduceMotion, true),
            size: LyricsPopOutSize.medium.glassSize
        )
        waitUntilReady(lyrics)
        let waveform = try XCTUnwrap(waveform(in: window.contentView))
        XCTAssertFalse(waveform.isMoving)
        XCTAssertEqual(waveform.bars.count, 6)
        for bar in waveform.bars {
            XCTAssertTrue((bar.animationKeys() ?? []).isEmpty)
            XCTAssertEqual(bar.opacity, 1)
        }
    }

    /// Paused, the round under way plays to its end and leaves every bar lit, as the symbol's effect did.
    func testPausingLetsTheWaveformFinishItsRound() throws {
        let window = OffscreenTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 40, height: 40), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.orderFrontRegardless()
        defer { AppKitTestSupport.closeWindowSafely(window) }
        let waveform = LyricsPopOutWaveformView()
        waveform.isMoving = true
        window.contentView?.addSubview(waveform)
        XCTAssertEqual(waveform.bars.count, 6)
        for bar in waveform.bars {
            XCTAssertEqual(rounds(of: bar)?.repeatCount, .infinity)
        }

        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: {
                opacity(waveform.bars[0]) > 0.9 && opacity(waveform.bars[5]) < 0.4
            }), "the first bar never lit up alone")

        waveform.isMoving = false
        for bar in waveform.bars {
            // How many rounds that makes depends on how late a busy Mac got here.
            let left = try XCTUnwrap(rounds(of: bar))
            XCTAssertGreaterThanOrEqual(left.repeatCount, 1)
            XCTAssertTrue(left.repeatCount.isFinite)
        }
        // Within a round the bars are never all lit at once.
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: { waveform.bars.allSatisfy { opacity($0) == 1 } }),
            "the bars never came to rest")
    }

    /// Paused before the first round, the bars light up again together instead of playing one.
    func testPausingAtOnceLightsTheWaveformAgain() throws {
        let waveform = LyricsPopOutWaveformView()
        let window = OffscreenTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 40, height: 40), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.orderFrontRegardless()
        defer { AppKitTestSupport.closeWindowSafely(window) }
        window.contentView?.addSubview(waveform)
        waveform.isMoving = true
        waveform.isMoving = false
        for bar in waveform.bars {
            let lighting = bar.animation(forKey: LyricsPopOutWaveformView.roundsKey) as? CABasicAnimation
            XCTAssertEqual(lighting?.toValue as? Double, 1)
            XCTAssertEqual(bar.opacity, 1)
        }
    }

    /// The pop-out keeps its views when it closes, and layers lose their animations with their window.
    func testTheWaveformMovesAgainWhenThePopOutOpensAgain() throws {
        let window = OffscreenTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 40, height: 40), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.orderFrontRegardless()
        defer { AppKitTestSupport.closeWindowSafely(window) }
        let waveform = LyricsPopOutWaveformView()
        window.contentView?.addSubview(waveform)
        waveform.isMoving = true
        waveform.removeFromSuperview()
        AppKitTestSupport.settle()
        for bar in waveform.bars { bar.removeAllAnimations() }
        window.contentView?.addSubview(waveform)
        for bar in waveform.bars {
            XCTAssertEqual(rounds(of: bar)?.repeatCount, .infinity)
        }
    }

    /// The bars together are the symbol, pixel for pixel, each in a picture of its own.
    func testTheWaveformsBarsAddUpToTheSymbol() throws {
        for scale in [1.0, 2.0, 3.0] {
            let renderer = ImageRenderer(content: LyricsPopOutWaveform.still)
            renderer.scale = scale
            let picture = try XCTUnwrap(renderer.cgImage)
            // Turned over, as a view shows it.
            let symbol = try stride(from: 0, to: picture.width * picture.height, by: picture.width).reversed()
                .flatMap { row in try alphas(of: picture)[row..<row + picture.width] }
            let bars = try LyricsPopOutWaveformView.barImages(scale: scale).map { try alphas(of: $0) }
            XCTAssertEqual(bars.count, 6)
            var sum = [Int](repeating: 0, count: symbol.count)
            for bar in bars {
                XCTAssertEqual(bar.count, symbol.count, "not the symbol's size at \(scale)x")
                for (index, alpha) in bar.enumerated() where index < sum.count {
                    if scale > 1, alpha > 0 { XCTAssertEqual(sum[index], 0, "two bars share a pixel at \(scale)x") }
                    sum[index] += alpha
                }
            }
            let worst = zip(sum, symbol).map { abs($0 - $1) }.max() ?? 0
            XCTAssertLessThanOrEqual(worst, 4, "at \(scale)x")
        }
    }

    private func alphas(of image: CGImage) throws -> [Int] {
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let count = image.width * image.height
        let pixels = try XCTUnwrap(context.data).bindMemory(to: UInt8.self, capacity: count * 4)
        return (0..<count).map { Int(pixels[$0 * 4 + 3]) }
    }

    private func opacity(_ bar: CALayer) -> Float { bar.presentation()?.opacity ?? bar.opacity }

    private func rounds(of bar: CALayer) -> CAKeyframeAnimation? {
        bar.animation(forKey: LyricsPopOutWaveformView.roundsKey) as? CAKeyframeAnimation
    }

    private func waveform(in view: NSView?) -> LyricsPopOutWaveformView? {
        guard let view else { return nil }
        return view as? LyricsPopOutWaveformView ?? view.subviews.lazy.compactMap { self.waveform(in: $0) }.first
    }

    /// The symbol's own effect, which is drawn on every refresh, shows that the counter counts.
    private func assertTheCounterSeesSomethingThatMoves() throws {
        let effect = Image(systemName: LyricsPopOutWaveform.symbol)
            .symbolEffect(.variableColor.iterative, isActive: true)
            .environment(\._accessibilityReduceMotion, false)
        let window = try XCTUnwrap(ViewTestHost.host(effect, size: CGSize(width: 40, height: 40)).view.window)
        let drawing = try DrawingLayerCounter(window: window)
        defer {
            drawing.stop()
            window.orderOut(nil)
        }
        XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { drawing.most > 5 }), "the counter saw nothing drawn")
    }

    /// While the glass grows or shrinks, the controls ride its bottom edge (#993). Taking the animation
    /// out of what is in them once made them jump to their new place in the first frame, on top of
    /// the lyrics.
    func testTheControlsRideTheGlassWhileItChangesSize() throws {
        let (_, keymap) = makeManager()
        defer { ViewTestHost.tearDownAll() }
        let (playback, _, _, lyrics) = playingWithLyrics()
        let window = try hostPopOut(
            LyricsPopOutView(player: playback, keymapStore: keymap, makeLyricsModel: { lyrics })
                .environment(\._accessibilityReduceMotion, false),
            size: LyricsPopOutSize.lyrics.glassSize
        )
        waitUntilReady(lyrics)
        let next = SpotiglassL10n.string("playback.controls.next")
        /// Where the Next button is now, not where it is going.
        func top() -> CGFloat? {
            func button(in view: NSView) -> NSView? {
                if view is NSButton, view.accessibilityLabel() == next { return view }
                return view.subviews.lazy.compactMap { button(in: $0) }.first
            }
            return window.contentView.flatMap { button(in: $0) }.map { $0.convert($0.bounds, to: nil).maxY }
        }
        let high = LyricsPopOutSize.lyrics.glassSize.height - LyricsPopOutSize.medium.glassSize.height
        let withLyrics = try XCTUnwrap(top())
        let sizes = LyricsPopOutSizeStore.shared
        for size in [LyricsPopOutSize.medium, .lyrics] {
            let end = size == .medium ? withLyrics + high : withLyrics
            let start = size == .medium ? withLyrics : withLyrics + high
            var between = false
            sizes.size = size
            let arrived = AppKitTestSupport.pumpRunLoop(until: {
                guard let now = top() else { return false }
                if abs(now - start) > 1, abs(now - end) > 1 { between = true }
                return abs(now - end) < 0.5
            })
            XCTAssertTrue(arrived, "to \(size): the controls never got to their place")
            XCTAssertTrue(between, "to \(size): the controls jumped to their new place")
        }
    }

    /// At the medium size the header, its spacing and the controls' room add up to more than the
    /// glass; the column once insisted on its height and pushed the row of controls 20 pt down,
    /// half under the glass's bottom edge. Every control sits inside the glass, with room below it.
    func testTheControlsSitInsideTheGlassAtTheBiggerSizes() throws {
        let (_, keymap) = makeManager()
        defer { ViewTestHost.tearDownAll() }
        let labels: Set = [
            SpotiglassL10n.string("playback.controls.previous"),
            SpotiglassL10n.string("playback.pause"),
            SpotiglassL10n.string("playback.play"),
            SpotiglassL10n.string("playback.controls.next"),
        ]
        for size in [LyricsPopOutSize.medium, .lyrics] {
            let (playback, _, _, lyrics) = playingWithLyrics()
            let window = try hostPopOut(
                LyricsPopOutView(player: playback, keymapStore: keymap, makeLyricsModel: { lyrics }),
                size: size.glassSize
            )
            waitUntilReady(lyrics)
            let glass = window.convertToScreen(
                LyricsPopOutWindow.glassRect(for: size, in: try XCTUnwrap(window.contentView).bounds))
            let controls = InteractionLatencyProbe.accessibilityFrames(under: window.contentView, labelledAnyOf: labels)
            XCTAssertFalse(controls.isEmpty, "\(size)")
            for frame in controls {
                XCTAssertGreaterThanOrEqual(
                    frame.minY - glass.minY,
                    SpotiglassDesign.spacingS,
                    "\(size): a control at \(frame) runs under the glass's bottom edge (\(glass.minY))"
                )
            }
            ViewTestHost.tearDownAll()
        }
    }

    /// The widget has no window buttons, no system background, no resize edges and no shadow of
    /// the window's own: around a smaller glass that outlined the whole window (#993).
    func testTheAdoptedWindowLooksLikeAPieceOfGlass() {
        let window = makeWindow()
        defer { AppKitTestSupport.closeWindowSafely(window) }
        LyricsPopOutWindow.adopt(window)
        XCTAssertFalse(window.isOpaque)
        XCTAssertEqual(window.backgroundColor, .clear)
        XCTAssertFalse(window.styleMask.contains(.resizable))
        XCTAssertFalse(window.hasShadow)
        XCTAssertEqual(window.standardWindowButton(.closeButton)?.isHidden ?? true, true)
        XCTAssertEqual(window.standardWindowButton(.zoomButton)?.isHidden ?? true, true)
    }

    // MARK: The strip's line

    /// Real LRC text through the parser: the title shows during the intro, then each line as it is
    /// sung. A blank timestamp line is dropped by the parser, so the line before it stays up, the
    /// same as in the lyrics view.
    func testStripShowsTheLineBeingSungAndTheTitleDuringTheIntro() {
        let lines = LrcLineParser.parseSyncedLines(
            """
            [00:20.00]First line
            [00:25.00]
            [00:30.00]Third line
            """)
        func text(_ phase: ImmersiveLyricsViewModel.Phase, at ms: Int) -> String {
            // The strip shows the title whenever there is no line to show.
            LyricsPopOutStripText.lyric(phase: phase, trackDurationMs: 60_000, positionMs: ms) ?? "Song"
        }
        XCTAssertEqual(text(.ready(.synced(lines)), at: 5_000), "Song")
        XCTAssertEqual(text(.ready(.synced(lines)), at: 20_000), "First line")
        XCTAssertEqual(text(.ready(.synced(lines)), at: 26_000), "First line")
        XCTAssertEqual(text(.ready(.synced(lines)), at: 31_000), "Third line")
        XCTAssertEqual(text(.ready(.unsyncedPlain(["One", "Two"])), at: 45_000), "Two")
        XCTAssertEqual(text(.ready(.synced([])), at: 0), "Song")
        XCTAssertEqual(text(.loading, at: 0), "Song")
        XCTAssertEqual(text(.failed(.reported(ErrorMessage(message: "No lyrics"))), at: 0), "Song")
        XCTAssertEqual(text(.ready(.instrumental), at: 0), SpotiglassL10n.string("lyrics.instrumental"))

    }

    // MARK: The window as it runs

    private let lyricsLRC = """
        [00:00.00]First line
        [00:30.00]Second line
        """

    /// A playing Spotify player with an artist, its mocks, and a lyrics model that answers from
    /// `lyricsLRC` instead of LRCLIB.
    private func playingWithLyrics() -> (
        PlaybackSessionViewModel, MockPlaybackAPI, MockWebPlaybackCommander, ImmersiveLyricsViewModel
    ) {
        _ = NSApplication.shared
        let api = MockPlaybackAPI()
        let commander = MockWebPlaybackCommander()
        let host = SpotiglassPlaybackHost(provider: SpotifyPlaybackProvider(playbackAPI: api, webCommander: commander))
        let playback = host.playbackViewModel
        playback.deviceID = "device-1"
        playback.hasTransferredPlaybackToCurrentDevice = true
        playback.setTransportStateKnown(true)
        playback.setConnectionState(
            .playing(
                PlaybackNowPlaying(
                    name: "Midnight City", artists: ["M83"], albumName: nil, albumID: nil, albumArtURL: nil,
                    durationMilliseconds: 240_000, positionMilliseconds: 5_000,
                    uri: "spotify:track:popout-\(UUID().uuidString)"
                )))
        let lines = LrcLineParser.parseSyncedLines(lyricsLRC)
        let lyrics = ImmersiveLyricsViewModel(fetchLyrics: { _ in .synced(lines) })
        return (playback, api, commander, lyrics)
    }

    /// Hosts the pop-out's content the way the app does and lets it settle. The content adopts
    /// its window as the pop-out (the configurator in its background).
    /// Hosts the pop-out showing the glass of `size` (its height picks the size), in a window of
    /// the real one's size.
    private func hostPopOut(_ view: some View, size: CGSize, takesClicks: Bool = false) throws -> NSWindow {
        LyricsPopOutSizeStore.shared.size = .fitting(height: size.height)
        LyricsPopOutSizeStore.shared.width = LyricsPopOutSize.width
        let room = LyricsPopOutWindow.roomSize
        let settings = try ViewTestHost.makeSettingsStore()
        let controller = ViewTestHost.host(view.environmentObject(settings), size: room, takesClicks: takesClicks)
        let window = try XCTUnwrap(controller.view.window)
        // The real window's size, not the content's smallest fitting size.
        controller.sizingOptions = []
        window.setContentSize(room)
        let adopted = AppKitTestSupport.pumpRunLoop(until: { LyricsPopOutWindow.isPopOut(window) })
        XCTAssertTrue(adopted, "the content never adopted its window")
        controller.view.layoutSubtreeIfNeeded()
        controller.view.displayIfNeeded()
        AppKitTestSupport.settle()
        XCTAssertEqual(controller.view.frame.size, room)
        return window
    }

    /// Runs the main run loop until the lyrics have loaded, however long a busy machine takes.
    private func waitUntilReady(_ lyrics: ImmersiveLyricsViewModel, file: StaticString = #filePath, line: UInt = #line)
    {
        let ready = AppKitTestSupport.pumpRunLoop(until: {
            if case .ready = lyrics.phase { return true }
            return false
        })
        XCTAssertTrue(ready, "the lyrics never loaded", file: file, line: line)
    }

    /// At every size the content loads the playing song's lyrics and makes its window the pinned
    /// pop-out, above other windows.
    func testAtEverySizeTheWindowLoadsTheSongsLyricsAndBecomesThePinnedPopOut() throws {
        let (_, keymap) = makeManager()
        defer { ViewTestHost.tearDownAll() }
        for size in LyricsPopOutSize.allCases.map(\.glassSize) {
            let (playback, _, _, lyrics) = playingWithLyrics()
            let window = try hostPopOut(
                LyricsPopOutView(player: playback, keymapStore: keymap, makeLyricsModel: { lyrics }),
                size: size
            )
            waitUntilReady(lyrics)
            guard case .ready(.synced(let lines)) = lyrics.phase else {
                return XCTFail("lyrics never loaded at \(size): \(lyrics.phase)")
            }
            XCTAssertEqual(lines.map(\.words), ["First line", "Second line"])
            XCTAssertTrue(LyricsPopOutWindow.isPopOut(window), "\(size)")
            XCTAssertEqual(window.level, .floating, "pinned by default at \(size)")
            // What the strip says at this moment of the song.
            XCTAssertEqual(
                LyricsPopOutStripText.lyric(phase: lyrics.phase, trackDurationMs: 240_000, positionMs: 5_000),
                "First line"
            )
            ViewTestHost.tearDownAll()
        }
    }

    /// #643: shrunk to the one-line strip, the pop-out took no right click at all, so a song's
    /// timing could only be fixed after making the window taller. The real strip, right-clicked,
    /// held and dragged up two lines, saves the shift; a short right-click then offers Reset timing.
    func testTheStripHoldsTheLyricsToFixTheirTimingAndOffersReset() throws {
        let (_, keymap) = makeManager()
        let (playback, _, _, lyrics) = playingWithLyrics()
        let songID = try XCTUnwrap(playback.connectionState.currentTrack?.uri)
        let store = LyricsTimingStore.shared
        defer {
            store.reset(for: songID)
            ViewTestHost.tearDownAll()
        }
        let window = try hostPopOut(
            LyricsPopOutView(player: playback, keymapStore: keymap, makeLyricsModel: { lyrics }),
            size: LyricsPopOutSize.slim.glassSize
        )
        waitUntilReady(lyrics)
        // Paused at 5 s, so the song stands still however long the machine takes.
        let track = try XCTUnwrap(playback.connectionState.currentTrack)
        playback.setConnectionState(.paused(track))
        AppKitTestSupport.settle()
        let surface = try XCTUnwrap(
            window.contentView?.firstDescendant(of: LyricsTimingHoldView.self),
            "the strip takes no timing hold"
        )
        let center = surface.convert(NSPoint(x: surface.bounds.midX, y: surface.bounds.midY), to: nil)
        func mouse(_ type: NSEvent.EventType, at point: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )!
        }

        // Up by two strip lines: the second line ("Second line", at 30 s) into the highlight.
        let up = NSPoint(x: center.x, y: center.y + 2 * LyricsPopOutStripLine.holdLinePitch + 1)
        XCTAssertNil(surface.route(mouse(.rightMouseDown, at: center)), "the strip's right click starts a hold")
        XCTAssertNil(surface.route(mouse(.rightMouseDragged, at: up)))
        XCTAssertNil(surface.route(mouse(.rightMouseUp, at: up)))
        // The song is at 5 s, so the second line (30 s) now starts 25 s sooner.
        XCTAssertEqual(store.offsetMs(for: songID), 25_000)

        XCTAssertNil(surface.route(mouse(.rightMouseDown, at: center)))
        XCTAssertNil(surface.route(mouse(.rightMouseUp, at: center)))
        let item = try XCTUnwrap(surface.resetMenu?.items.first, "no Reset timing in the strip")
        XCTAssertEqual(item.title, "Reset timing")
        try XCTUnwrap(item.target as? LyricsTimingResetTarget).reset()
        XCTAssertFalse(store.hasShift(for: songID))
    }

    /// #867: letting go of the strip's hold saved the song's timing in the shared store, and the
    /// whole pop-out followed that store: its header, controls and background were built again
    /// with the strip, which took the release over 50 ms. Only the lyrics follow the timing now.
    func testLettingGoOfTheStripsHoldBuildsOnlyTheLyricsAgain() throws {
        let (_, keymap) = makeManager()
        let (playback, _, _, lyrics) = playingWithLyrics()
        let songID = try XCTUnwrap(playback.connectionState.currentTrack?.uri)
        let store = LyricsTimingStore.shared
        defer {
            store.reset(for: songID)
            ViewBodyTally.counts = nil
            ViewTestHost.tearDownAll()
        }
        let window = try hostPopOut(
            LyricsPopOutView(player: playback, keymapStore: keymap, makeLyricsModel: { lyrics }),
            size: LyricsPopOutSize.slim.glassSize
        )
        waitUntilReady(lyrics)
        // Paused at 5 s, so nothing moves but the hold.
        let track = try XCTUnwrap(playback.connectionState.currentTrack)
        playback.setConnectionState(.paused(track))
        AppKitTestSupport.settle()
        let surface = try XCTUnwrap(window.contentView?.firstDescendant(of: LyricsTimingHoldView.self))
        let center = surface.convert(NSPoint(x: surface.bounds.midX, y: surface.bounds.midY), to: nil)
        func mouse(_ type: NSEvent.EventType, at point: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )!
        }
        let up = NSPoint(x: center.x, y: center.y + LyricsPopOutStripLine.holdLinePitch + 1)
        XCTAssertNil(surface.route(mouse(.rightMouseDown, at: center)))
        XCTAssertNil(surface.route(mouse(.rightMouseDragged, at: up)))
        AppKitTestSupport.settle()

        ViewBodyTally.counts = [:]
        XCTAssertNil(surface.route(mouse(.rightMouseUp, at: up)))
        AppKitTestSupport.settle()
        let counts = ViewBodyTally.counts ?? [:]

        // The second line (30 s) is now sung at 5 s.
        XCTAssertEqual(store.offsetMs(for: songID), 25_000)
        // Counted per song: windows earlier tests left open follow the same shared store.
        XCTAssertNotNil(counts["LyricsPositionReader:\(songID)"], "the strip didn't follow the saved timing")
        XCTAssertNil(
            counts["LyricsPopOutChrome:\(songID)"], "letting go built the window's header and controls again")
    }

    /// #1289: a click on the pop-out's Play/Pause ran the whole window again, its glass, header,
    /// lyrics and controls, though only the button's icon and the waveform change: 20-30 ms of work
    /// before the first frame on a busy Mac. Paused and played again, at every size, the window
    /// keeps its header and glass and only Play/Pause turns; a new song still names itself.
    func testPlayAndPauseLeaveThePopOutsGlassAndHeaderAlone() throws {
        let (_, keymap) = makeManager()
        defer {
            ViewBodyTally.counts = nil
            ViewTestHost.tearDownAll()
        }
        for size in LyricsPopOutSize.allCases {
            let (playback, _, _, lyrics) = playingWithLyrics()
            let track = try XCTUnwrap(playback.connectionState.currentTrack)
            let songID = try XCTUnwrap(track.uri)
            let window = try hostPopOut(
                LyricsPopOutView(player: playback, keymapStore: keymap, makeLyricsModel: { lyrics }),
                size: size.glassSize
            )
            waitUntilReady(lyrics)
            func shows(_ label: String) -> Bool {
                !InteractionLatencyProbe.accessibilityFrames(under: window.contentView, labelledAnyOf: [label]).isEmpty
            }
            XCTAssertTrue(shows(SpotiglassL10n.string("playback.pause")), "\(size): playing shows Pause")

            // As the player reports a pause: the song where it stopped, then playing on from there.
            ViewBodyTally.counts = [:]
            playback.setConnectionState(.paused(track.with(positionMilliseconds: 61_000)))
            XCTAssertTrue(
                AppKitTestSupport.pumpRunLoop(until: { shows(SpotiglassL10n.string("playback.play")) }),
                "\(size): Play/Pause never turned to Play")
            playback.setConnectionState(.playing(track.with(positionMilliseconds: 61_000)))
            XCTAssertTrue(
                AppKitTestSupport.pumpRunLoop(until: { shows(SpotiglassL10n.string("playback.pause")) }),
                "\(size): Play/Pause never turned back to Pause")
            AppKitTestSupport.settle()
            // Counted per song: windows earlier tests left open record into the same tally.
            XCTAssertNil(
                ViewBodyTally.counts?["LyricsPopOutChrome:\(songID)"],
                "\(size): play/pause built the glass and header again")

            let next = PlaybackNowPlaying(
                name: "Wait", artists: ["M83"], albumName: nil, albumID: nil, albumArtURL: nil,
                durationMilliseconds: 200_000, positionMilliseconds: 0, uri: "spotify:track:popout-\(UUID().uuidString)"
            )
            playback.setConnectionState(.playing(next))
            XCTAssertTrue(
                AppKitTestSupport.pumpRunLoop(until: {
                    ViewBodyTally.counts?["LyricsPopOutChrome:\(next.uri ?? "")"] != nil
                }),
                "\(size): the next song never reached the header")
            ViewTestHost.tearDownAll()
        }
    }

    /// #1289: a click on the pop-out's Play/Pause told the player first, so the frame that turned the
    /// button also drew the main window's player bar, rows and lyrics. The click's own frame now
    /// turns only the button, and the player hears of it right after that frame. Two clicks before
    /// the frame both reach the player, in their order.
    func testAClickTurnsPlayPauseBeforeThePlayerHearsOfIt() throws {
        let (_, keymap) = makeManager()
        defer { ViewTestHost.tearDownAll() }
        let (playback, _, _, lyrics) = playingWithLyrics()
        let window = try hostPopOut(
            LyricsPopOutView(player: playback, keymapStore: keymap, makeLyricsModel: { lyrics }),
            size: LyricsPopOutSize.medium.glassSize
        )
        waitUntilReady(lyrics)
        func button(_ label: String) -> NSButton? {
            var queue = [window.contentView].compactMap { $0 }
            while let view = queue.popLast() {
                if let button = view as? NSButton, button.accessibilityLabel() == label { return button }
                queue.append(contentsOf: view.subviews)
            }
            return nil
        }
        let play = SpotiglassL10n.string("playback.play")
        let pause = SpotiglassL10n.string("playback.pause")
        var labelsWhenThePlayerHeard: [String?] = []
        let toggle = try XCTUnwrap(button(pause), "playing shows Pause")
        let heard = playback.connectionStatePublisher.dropFirst().sink { _ in
            labelsWhenThePlayerHeard.append(toggle.accessibilityLabel())
        }
        defer { heard.cancel() }

        toggle.performClick(nil)
        XCTAssertEqual(labelsWhenThePlayerHeard.count, 0, "the player heard of the click inside its frame")
        XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { !labelsWhenThePlayerHeard.isEmpty }))
        XCTAssertEqual(labelsWhenThePlayerHeard.first, play, "the player changed before the button had turned")
        guard case .paused = playback.connectionState else { return XCTFail("the click never paused the player") }
        AppKitTestSupport.settle()
        XCTAssertNotNil(button(play), "the button turned back once the player had the click")

        labelsWhenThePlayerHeard = []
        toggle.performClick(nil)
        toggle.performClick(nil)
        XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { labelsWhenThePlayerHeard.count == 2 }))
        guard case .paused = playback.connectionState else { return XCTFail("play, then pause, left it playing") }
        AppKitTestSupport.settle()
        XCTAssertNotNil(button(play))
    }

    /// #1289: the window no longer follows the whole player but only what it shows of it. A pause
    /// or play of the same song leaves that alone; a refused play/pause, which replaces the
    /// header's artist line, comes through, and goes again when the refusal ends.
    func testThePopOutFollowsARefusedPlayPauseButNotAPause() throws {
        let (playback, _, _, _) = playingWithLyrics()
        let track = try XCTUnwrap(playback.connectionState.currentTrack)
        var shells: [LyricsPopOutShell] = []
        let subscription = LyricsPopOutShell.changes(of: playback).sink { shells.append($0) }
        defer { subscription.cancel() }
        let playing = LyricsPopOutShell(playback)
        XCTAssertEqual(shells.last, playing)

        playback.setConnectionState(.paused(track.with(positionMilliseconds: 61_000)))
        XCTAssertEqual(shells.last, playing, "a pause changed what the window shows")

        let refused = DisplayError.reported(
            ErrorMessage(title: "Couldn't play", message: "Spotify didn't answer.", action: nil))
        playback.refusedPlayPause = refused
        XCTAssertEqual(shells.last?.notice, refused, "the refusal never reached the window")
        XCTAssertEqual(LyricsPopOutShell(playback).notice, refused)
        playback.refusedPlayPause = nil
        XCTAssertNil(shells.last?.notice, "the refusal stayed in the window")
    }

    /// #879: holding the lyrics in the full pop-out, each line step moved the timing highlight from
    /// one line to the next, and the highlight wrapped the held line in an `if`. That made both
    /// lines new views on every step, built again with their button, hover region and text, which
    /// kept the step over 40 ms. They keep their views now and only gain or lose the box.
    func testALineStepInTheFullPopOutKeepsTheLinesTheHighlightMovesBetween() throws {
        let (_, keymap) = makeManager()
        let (playback, _, _, _) = playingWithLyrics()
        let lines = LrcLineParser.parseSyncedLines(
            """
            [00:00.00]First line
            [00:10.00]Second line
            [00:20.00]Third line
            [00:30.00]Fourth line
            [00:40.00]Fifth line
            [00:50.00]Sixth line
            """)
        let lyrics = ImmersiveLyricsViewModel(fetchLyrics: { _ in .synced(lines) })
        let songID = try XCTUnwrap(playback.connectionState.currentTrack?.uri)
        let store = LyricsTimingStore.shared
        defer {
            store.reset(for: songID)
            ViewBodyTally.counts = nil
            ViewTestHost.tearDownAll()
        }
        let window = try hostPopOut(
            LyricsPopOutView(player: playback, keymapStore: keymap, makeLyricsModel: { lyrics }),
            size: LyricsPopOutSize.lyrics.glassSize
        )
        waitUntilReady(lyrics)
        // Paused at 5 s, so nothing moves but the hold.
        let track = try XCTUnwrap(playback.connectionState.currentTrack)
        playback.setConnectionState(.paused(track))
        AppKitTestSupport.settle()
        let surface = try XCTUnwrap(
            window.contentView?.firstDescendant(of: LyricsTimingHoldView.self),
            "the full pop-out takes no timing hold"
        )
        let pitch = try XCTUnwrap(surface.input.context()?.linePitch)
        let center = surface.convert(NSPoint(x: surface.bounds.midX, y: surface.bounds.midY), to: nil)
        func mouse(_ type: NSEvent.EventType, at point: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )!
        }
        func heldLineID() -> Int? {
            surface.input.hold.session.map { $0.lines[$0.heldIndex].id }
        }

        // Held on the second line, then one line further, as a drag goes on.
        XCTAssertNil(surface.route(mouse(.rightMouseDown, at: center)))
        XCTAssertNil(surface.route(mouse(.rightMouseDragged, at: NSPoint(x: center.x, y: center.y + pitch + 1))))
        AppKitTestSupport.settle()
        let before = try XCTUnwrap(heldLineID(), "the drag didn't start a hold")
        ViewBodyTally.counts = [:]
        XCTAssertNil(surface.route(mouse(.rightMouseDragged, at: NSPoint(x: center.x, y: center.y + 2 * pitch + 1))))
        AppKitTestSupport.settle()
        let counts = ViewBodyTally.counts ?? [:]
        let after = try XCTUnwrap(heldLineID())
        XCTAssertEqual(after, before + 1, "the drag didn't move the hold one line")

        XCTAssertNil(counts["LyricsLine.appeared:\(before)"], "the line the highlight left was built again")
        XCTAssertNil(counts["LyricsLine.appeared:\(after)"], "the line the highlight reached was built again")
        XCTAssertNil(surface.route(mouse(.rightMouseUp, at: NSPoint(x: center.x, y: center.y + 2 * pitch + 1))))
    }

    /// While held, the strip shows the held line and what letting go would save, like the full
    /// window's highlight.
    func testTheHeldStripShowsTheHeldLineAndTheShift() {
        let lines = LrcLineParser.parseSyncedLines(lyricsLRC)
        let hold = LyricsTimingHold()
        hold.begin(songID: "song:a", lines: lines, savedOffsetMs: 0, rawPositionMs: { 5_000 })
        var held = LyricsPopOutStripText.held(session: hold.session!, rawPositionMs: 5_000)
        XCTAssertEqual(held.line, "First line")
        XCTAssertEqual(held.label, "Lyrics 5.0 s later")

        _ = hold.drag(contentUpBy: LyricsPopOutStripLine.holdLinePitch, linePitch: LyricsPopOutStripLine.holdLinePitch)
        held = LyricsPopOutStripText.held(session: hold.session!, rawPositionMs: 5_000)
        XCTAssertEqual(held.line, "Second line")
        XCTAssertEqual(held.label, "Lyrics 25.0 s sooner")

        // The strip itself shows the held line, not the one being sung, while the hold lasts.
        let track = PlaybackNowPlaying(
            name: "Midnight City", artists: ["M83"], albumName: nil, albumID: nil, albumArtURL: nil,
            durationMilliseconds: 240_000, positionMilliseconds: 5_000, uri: "song:a")
        let strip = LyricsPopOutStripLine(
            phase: .ready(.synced(lines)), track: track, notice: nil, positionMs: 5_000
        )
        let heldStrip = LyricsPopOutStripLine(
            phase: .ready(.synced(lines)), track: track, notice: nil, positionMs: 5_000, hold: hold
        )
        XCTAssertNoThrow(try heldStrip.inspect().find(text: "Lyrics 25.0 s sooner"))
        XCTAssertNoThrow(try heldStrip.inspect().find(text: "Second line"))
        XCTAssertNoThrow(try strip.inspect().find(text: "First line"), "without a hold it follows the song")
        XCTAssertThrowsError(try strip.inspect().find(text: "Lyrics 25.0 s sooner"))
    }

    /// A real Space key press in the hosted pop-out reaches its player through the window's own
    /// key monitor, with no main window or palette in the app.
    func testSpacePressedInTheHostedPopOutPausesItsPlayer() async throws {
        let (_, keymap) = makeManager()
        let (playback, _, commander, lyrics) = playingWithLyrics()
        defer { ViewTestHost.tearDownAll() }
        let window = try hostPopOut(
            LyricsPopOutView(player: playback, keymapStore: keymap, makeLyricsModel: { lyrics }),
            size: LyricsPopOutWindow.defaultSize
        )
        XCTAssertTrue(LyricsPopOutWindow.isPopOut(window))

        NSApp.postEvent(keyDown(keyCode: 49, characters: " ", window: window), atStart: false)
        let paused = await AppKitTestSupport.settle(until: { self.pauses(commander) > 0 })
        XCTAssertTrue(paused, "Space in the pop-out never reached its player")
        // Whatever else the press set off has run, so a second pause would be counted.
        await AppKitTestSupport.settle()
        XCTAssertEqual(pauses(commander), 1, "Space in the pop-out pauses what it shows")
    }

    /// With no service signed in the window has no player to follow and shows its empty state;
    /// signed in to Spotify it follows Spotify's app-wide player.
    func testTheWindowFollowsTheOnScreenServicesPlayerOrShowsNothingPlaying() throws {
        let (_, keymap) = makeManager()
        let (spotify, _) = playingSpotify()
        let hosts = SpotiglassPlaybackHosts(spotify: spotify) {
            SpotiglassPlaybackHost(provider: AppleMusicPlaybackProvider(player: ScriptedAppleMusicPlayer()))
        }
        defer { ViewTestHost.tearDownAll() }
        let lines = LrcLineParser.parseSyncedLines(lyricsLRC)
        var made: [ImmersiveLyricsViewModel] = []
        let makeLyrics: @MainActor () -> ImmersiveLyricsViewModel = {
            let model = ImmersiveLyricsViewModel(fetchLyrics: { _ in .synced(lines) })
            made.append(model)
            return model
        }

        let signedOut = MusicServiceStore(storage: InMemoryMusicServiceSelectionStorage(services: [], active: nil))
        let empty = try hostPopOut(
            LyricsPopOutRoot(
                playbackHosts: hosts, serviceStore: signedOut, keymapStore: keymap, makeLyricsModel: makeLyrics),
            size: LyricsPopOutWindow.defaultSize
        )
        XCTAssertTrue(LyricsPopOutWindow.isPopOut(empty))
        XCTAssertTrue(made.isEmpty, "no player, so no lyrics are loaded")

        let spotifyOnScreen = MusicServiceStore(
            storage: InMemoryMusicServiceSelectionStorage(services: [.spotify], active: .spotify)
        )
        _ = try hostPopOut(
            LyricsPopOutRoot(
                playbackHosts: hosts, serviceStore: spotifyOnScreen, keymapStore: keymap, makeLyricsModel: makeLyrics),
            size: LyricsPopOutWindow.defaultSize
        )
        let lyrics = try XCTUnwrap(made.first)
        waitUntilReady(lyrics)
        guard case .ready = lyrics.phase else { return XCTFail("\(lyrics.phase)") }
        XCTAssertEqual(spotify.playbackViewModel.currentLyricTrack?.name, "Midnight City")
    }

    /// Next and Previous from the pop-out reach the player, the same as the bar's buttons.
    func testNextAndPreviousFromThePopOutReachThePlayer() async throws {
        let (playback, api, _, _) = playingWithLyrics()
        XCTAssertTrue(LyricsPopOutTransport.canRun(CommandPaletteCommandID.nextTrack, on: playback))
        LyricsPopOutTransport.run(CommandPaletteCommandID.nextTrack, on: playback)
        await waitUntil("Next sent", changes: api.changes) { api.actions.contains { $0.hasPrefix("next") } }
        XCTAssertTrue(api.actions.contains { $0.hasPrefix("next") }, "\(api.actions)")

        // A fresh player: right after a skip the player holds further skips for a moment.
        let (fresh, freshAPI, _, _) = playingWithLyrics()
        XCTAssertTrue(LyricsPopOutTransport.canRun(CommandPaletteCommandID.previousTrack, on: fresh))
        LyricsPopOutTransport.run(CommandPaletteCommandID.previousTrack, on: fresh)
        await waitUntil("Previous sent", changes: freshAPI.changes) {
            freshAPI.actions.contains { $0.hasPrefix("previous") }
        }
        XCTAssertTrue(freshAPI.actions.contains { $0.hasPrefix("previous") }, "\(freshAPI.actions)")
        XCTAssertFalse(LyricsPopOutTransport.canRun(CommandPaletteCommandID.openSearch, on: playback))
    }

    /// With nothing loaded (the bar says "Ready to play") Next and Previous had nothing to skip
    /// from and did nothing (#500): the pop-out's buttons and keys, like the bar's, stay off until
    /// something is playing or paused. Play/Pause keeps following its own rule.
    func testNextAndPreviousStayOffWhileNothingIsLoaded() {
        let (playback, _, _, _) = playingWithLyrics()
        playback.setConnectionState(.ready(deviceID: "device-1"))
        XCTAssertFalse(playback.connectionState.hasTrackToSkipFrom)
        XCTAssertFalse(LyricsPopOutTransport.canRun(CommandPaletteCommandID.nextTrack, on: playback))
        XCTAssertFalse(LyricsPopOutTransport.canRun(CommandPaletteCommandID.previousTrack, on: playback))

        // Spotify reports a podcast or a local file paused on another device without an item,
        // and skipping works there.
        playback.setConnectionState(.paused(nil))
        XCTAssertTrue(LyricsPopOutTransport.canRun(CommandPaletteCommandID.nextTrack, on: playback))

        let song = PlaybackNowPlaying(
            name: "Midnight City", artists: ["M83"], albumName: nil, albumID: nil, albumArtURL: nil,
            durationMilliseconds: 240_000, positionMilliseconds: 0, uri: "spotify:track:1"
        )
        playback.setConnectionState(.paused(song))
        XCTAssertTrue(LyricsPopOutTransport.canRun(CommandPaletteCommandID.nextTrack, on: playback))
        XCTAssertTrue(LyricsPopOutTransport.canRun(CommandPaletteCommandID.previousTrack, on: playback))
    }

    // MARK: The Dock menu (#1057)

    /// Right-clicking Wax in the Dock showed only the window items: no song, no Play/Pause, Next
    /// or Previous. Now the song you hear and the three items lead the menu, and each does what
    /// the bar's button does.
    func testTheDockMenuShowsTheSongAndRunsTheBarsTransport() async throws {
        let (spotify, commander) = playingSpotify()
        let hosts = SpotiglassPlaybackHosts(spotify: spotify) {
            SpotiglassPlaybackHost(provider: AppleMusicPlaybackProvider(player: ScriptedAppleMusicPlayer()))
        }
        let player = try XCTUnwrap(DockPlaybackMenu.player(service: .spotify, hosts: hosts))
        XCTAssertTrue(player === spotify.playbackViewModel)

        SpotiglassApplicationDelegate.dockPlayer = { player }
        defer { SpotiglassApplicationDelegate.dockPlayer = { nil } }
        let menu = try XCTUnwrap(SpotiglassApplicationDelegate().applicationDockMenu(NSApplication.shared))
        let song = try XCTUnwrap(player.connectionState.currentTrack)
        XCTAssertEqual(
            menu.items.map { $0.isSeparatorItem ? "-" : $0.title },
            [song.name, song.artistText, "-", "Pause", "Next Track", "Previous Track"])
        XCTAssertFalse(menu.autoenablesItems, "AppKit would turn the song rows on")
        XCTAssertEqual(menu.items.map(\.isEnabled), [false, false, false, true, true, true])

        // Pause does what the bar's Pause does: it pauses Spotify, it doesn't toggle it.
        let pause = menu.items[3]
        NSApplication.shared.sendAction(try XCTUnwrap(pause.action), to: pause.target, from: pause)
        let paused = await AppKitTestSupport.settle(until: { self.pauses(commander) > 0 })
        XCTAssertTrue(paused, "Pause in the Dock menu never reached the player")
    }

    /// Next and Previous from the Dock reach the player, like the bar's buttons.
    func testTheDockMenusNextAndPreviousReachThePlayer() async throws {
        let (playback, api, _, _) = playingWithLyrics()
        let next = DockPlaybackMenu.make(player: playback).items[4]
        NSApplication.shared.sendAction(try XCTUnwrap(next.action), to: next.target, from: next)
        await waitUntil("Next sent", changes: api.changes) { api.actions.contains { $0.hasPrefix("next") } }
        XCTAssertTrue(api.actions.contains { $0.hasPrefix("next") }, "\(api.actions)")

        let (fresh, freshAPI, _, _) = playingWithLyrics()
        let previous = DockPlaybackMenu.make(player: fresh).items[5]
        NSApplication.shared.sendAction(try XCTUnwrap(previous.action), to: previous.target, from: previous)
        await waitUntil("Previous sent", changes: freshAPI.changes) {
            freshAPI.actions.contains { $0.hasPrefix("previous") }
        }
        XCTAssertTrue(freshAPI.actions.contains { $0.hasPrefix("previous") }, "\(freshAPI.actions)")
    }

    /// Paused, Play/Pause reads "Play". With nothing loaded there is no song and Next and Previous
    /// are off; with no player at all (no service, Apple Music's player not made yet) everything is.
    func testTheDockMenuSaysWhatPlayPauseWillDoAndTurnsOffWhatCantRun() throws {
        let (playback, _, _, _) = playingWithLyrics()
        let song = try XCTUnwrap(playback.connectionState.currentTrack)
        playback.setConnectionState(.paused(song))
        XCTAssertEqual(DockPlaybackMenu.make(player: playback).items[3].title, "Play")

        playback.setConnectionState(.ready(deviceID: "device-1"))
        let ready = DockPlaybackMenu.make(player: playback)
        XCTAssertEqual(ready.items.map(\.title), ["Play", "Next Track", "Previous Track"])
        XCTAssertEqual(
            ready.items.map(\.isEnabled), [playback.isPlaybackToggleReady, false, false])

        let (spotify, _) = playingSpotify()
        let hosts = SpotiglassPlaybackHosts(spotify: spotify) {
            SpotiglassPlaybackHost(provider: AppleMusicPlaybackProvider(player: ScriptedAppleMusicPlayer()))
        }
        XCTAssertNil(DockPlaybackMenu.player(service: nil, hosts: hosts))
        XCTAssertNil(DockPlaybackMenu.player(service: .appleMusic, hosts: hosts))
        XCTAssertNil(hosts.appleMusicIfCreated, "the Dock menu never makes Apple Music's player")
        let none = DockPlaybackMenu.make(player: nil)
        XCTAssertEqual(none.items.map(\.title), ["Play", "Next Track", "Previous Track"])
        XCTAssertEqual(none.items.map(\.isEnabled), [false, false, false])
    }

    /// The items follow the language set in Wax, not the Mac's.
    func testTheDockMenuFollowsWaxsLanguage() throws {
        let store = try ViewTestHost.makeSettingsStore()
        SpotiglassL10n.settingsStore = store
        defer { SpotiglassL10n.settingsStore = nil }
        let (playback, _, _, _) = playingWithLyrics()
        let expected: [AppLanguage: [String]] = [
            .english: ["Pause", "Next Track", "Previous Track"],
            .german: ["Pause", "Nächster Titel", "Vorheriger Titel"],
            .spanish: ["Pausa", "Canción siguiente", "Canción anterior"],
        ]
        for (language, titles) in expected {
            try store.mutate { $0.appearance.language = language }
            XCTAssertEqual(
                DockPlaybackMenu.make(player: playback).items.suffix(3).map(\.title), titles, "\(language)")
        }
    }

    /// Paused, or between progress anchors, the lyrics hold the player's last known position.
    func testTheLyricsPositionHoldsStillWhenThereIsNoProgressToFollow() {
        let song = PlaybackNowPlaying(
            name: "Midnight City", artists: ["M83"], albumName: nil, albumID: nil, albumArtURL: nil,
            durationMilliseconds: 240_000, positionMilliseconds: 42_000, uri: "spotify:track:1"
        )
        XCTAssertEqual(
            LyricsPositionReader<EmptyView>.staticPositionMs(anchor: nil, connectionState: .playing(song)), 42_000)
        XCTAssertEqual(
            LyricsPositionReader<EmptyView>.staticPositionMs(anchor: nil, connectionState: .paused(song)), 42_000)
        XCTAssertEqual(LyricsPositionReader<EmptyView>.staticPositionMs(anchor: nil, connectionState: .paused(nil)), 0)
        XCTAssertEqual(LyricsPositionReader<EmptyView>.staticPositionMs(anchor: nil, connectionState: .disconnected), 0)
    }

    // MARK: What it shows for what plays

    /// A podcast episode or a local file plays but has no lyrics: the window shows it (title,
    /// artwork, controls) and says there are no lyrics, never "Nothing playing".
    func testSomethingWithoutLyricsIsShownAsPlayingNotAsNothing() {
        func item(_ uri: String?) -> PlaybackNowPlaying {
            PlaybackNowPlaying(
                name: "The Daily", artists: ["NYT"], albumName: nil, albumID: nil, albumArtURL: nil,
                durationMilliseconds: 1_800_000, positionMilliseconds: 60_000, uri: uri
            )
        }
        let episode = item("spotify:episode:4rOoJ6Egrf8K2IrywzwOMk")
        XCTAssertEqual(LyricsPopOutContent.of(.playing(episode)), .noLyrics(episode))
        XCTAssertEqual(LyricsPopOutContent.of(.paused(item(nil))), .noLyrics(item(nil)))
        let song = item("spotify:track:1")
        XCTAssertEqual(LyricsPopOutContent.of(.playing(song)), .lyrics(song))
        XCTAssertEqual(LyricsPopOutContent.of(.playing(episode)).track, episode)
    }

    /// With no song to name, the window says what the player bar says, never "Nothing playing":
    /// a refused pause that ends in an error shows the error, and only an idle player gets the
    /// hint to play something.
    func testWithNoSongTheWindowSaysWhatThePlayerBarSays() {
        let expired = DisplayError.reported(
            ErrorMessage(title: "Spotify sign-in expired", message: "Sign in again to keep playing.", action: nil))
        XCTAssertEqual(
            LyricsPopOutContent.of(.error(expired)),
            .status(title: "Spotify sign-in expired", subtitle: "Sign in again to keep playing.", invitesPlay: false)
        )
        guard
            case .status(let title, let subtitle, let invitesPlay) = LyricsPopOutContent.of(
                .unavailable("Apple Music needs a subscription."), service: .appleMusic)
        else {
            return XCTFail("an unavailable player shows its reason")
        }
        XCTAssertEqual(subtitle, "Apple Music needs a subscription.")
        XCTAssertNotEqual(title, SpotiglassL10n.string("lyrics.popOut.nothingPlaying"))
        XCTAssertFalse(invitesPlay)

        for idle: PlaybackConnectionState in [.ready(deviceID: "device-1"), .paused(nil)] {
            guard case .status(_, _, let invitesPlay) = LyricsPopOutContent.of(idle) else { return XCTFail("\(idle)") }
            XCTAssertTrue(invitesPlay, "\(idle)")
        }
        guard case .status(_, _, let connectingInvites) = LyricsPopOutContent.of(.connecting) else { return XCTFail() }
        XCTAssertFalse(connectingInvites)
        XCTAssertNil(LyricsPopOutContent.of(.disconnected).track)
        // The bar's own lines come from the same place.
        XCTAssertEqual(
            PlaybackControlsView.statusLines(for: .error(expired), playerPushesState: true, service: .spotify)?
                .subtitle,
            "Sign in again to keep playing."
        )
        let song = PlaybackNowPlaying(
            name: "Midnight City", artists: ["M83"], albumName: nil, albumID: nil, albumArtURL: nil,
            durationMilliseconds: 240_000, positionMilliseconds: 1_000, uri: "spotify:track:1"
        )
        XCTAssertNil(PlaybackControlsView.statusLines(for: .paused(song), playerPushesState: true, service: .spotify))
    }

    /// A refused play / pause puts its title under the line for a moment, as on the player bar.
    func testARefusedPressShowsUnderTheStripLine() {
        let song = PlaybackNowPlaying(
            name: "Midnight City", artists: ["M83"], albumName: nil, albumID: nil, albumArtURL: nil,
            durationMilliseconds: 240_000, positionMilliseconds: 1_000, uri: "spotify:track:1"
        )
        let refused = DisplayError.reported(
            ErrorMessage(title: "Couldn't pause", message: "Spotify didn't answer.", action: nil))
        XCTAssertEqual(
            LyricsPopOutStripText.subtitle(track: song, lyric: "First line", notice: refused), "Couldn't pause")
        XCTAssertEqual(
            LyricsPopOutStripText.subtitle(track: song, lyric: "First line", notice: nil), "Midnight City · M83")
        XCTAssertEqual(LyricsPopOutStripText.subtitle(track: song, lyric: nil, notice: nil), "M83")
    }

    /// The window never creates Apple Music's player: with Apple Music on screen and its player
    /// not made yet, it has nothing to follow.
    func testTheWindowNeverCreatesTheAppleMusicPlayer() throws {
        let (_, keymap) = makeManager()
        let (spotify, _) = playingSpotify()
        var created = 0
        let hosts = SpotiglassPlaybackHosts(spotify: spotify) {
            created += 1
            return SpotiglassPlaybackHost(provider: AppleMusicPlaybackProvider(player: ScriptedAppleMusicPlayer()))
        }
        let services = MusicServiceStore(
            storage: InMemoryMusicServiceSelectionStorage(services: [.spotify, .appleMusic], active: .appleMusic)
        )
        defer { ViewTestHost.tearDownAll() }
        _ = try hostPopOut(
            LyricsPopOutRoot(playbackHosts: hosts, serviceStore: services, keymapStore: keymap),
            size: LyricsPopOutWindow.defaultSize
        )
        AppKitTestSupport.settle()
        XCTAssertEqual(created, 0)
        XCTAssertNil(hosts.appleMusicIfCreated)
    }

    /// Hosted with an episode playing, the window never looks lyrics up for it.
    func testTheWindowLooksUpNoLyricsForAnEpisode() throws {
        let (_, keymap) = makeManager()
        let (playback, _, _, _) = playingWithLyrics()
        playback.setConnectionState(
            .playing(
                PlaybackNowPlaying(
                    name: "The Daily", artists: ["NYT"], albumName: nil, albumID: nil, albumArtURL: nil,
                    durationMilliseconds: 1_800_000, positionMilliseconds: 60_000, uri: "spotify:episode:1"
                )))
        var lookups = 0
        let lyrics = ImmersiveLyricsViewModel(fetchLyrics: { _ in
            lookups += 1
            return .instrumental
        })
        defer { ViewTestHost.tearDownAll() }
        for size in [LyricsPopOutSize.lyrics.glassSize, LyricsPopOutSize.slim.glassSize] {
            _ = try hostPopOut(
                LyricsPopOutView(player: playback, keymapStore: keymap, makeLyricsModel: { lyrics }),
                size: size
            )
            AppKitTestSupport.settle()
        }
        XCTAssertEqual(lookups, 0)
        XCTAssertEqual(lyrics.phase, .idle)
    }

    /// #724: a song's lyrics failed offline and the window moved on to an episode. The song kept
    /// waiting for the connection, so its wait ending or the network coming back fetched it again
    /// in the background, for lyrics no longer on screen. Now it stops waiting with its song gone.
    func testASongThatFailedOfflineIsNotFetchedAgainOnceTheWindowShowsNoSong() throws {
        let offline = try failOfflineInPopOut()
        defer { ViewTestHost.tearDownAll() }

        // An episode plays: the window has no song to show lyrics for.
        offline.playback.setConnectionState(
            .playing(
                PlaybackNowPlaying(
                    name: "The Daily", artists: ["NYT"], albumName: nil, albumID: nil, albumArtURL: nil,
                    durationMilliseconds: 1_800_000, positionMilliseconds: 60_000, uri: "spotify:episode:1"
                )))
        AppKitTestSupport.settle()

        endWaitAndBringNetworkBack(offline)
        XCTAssertEqual(offline.fetches(), 1, "the song no longer on screen was fetched again")
    }

    /// #724: the same song still plays when the window closes. Nothing shows its lyrics any more,
    /// so neither its wait ending nor the network coming back fetches it again.
    func testASongThatFailedOfflineIsNotFetchedAgainOnceTheWindowCloses() throws {
        let offline = try failOfflineInPopOut()
        defer { ViewTestHost.tearDownAll() }

        // Closing the window takes its content down, as the app's window scene does.
        offline.window.contentViewController = nil
        AppKitTestSupport.closeWindowSafely(offline.window)
        AppKitTestSupport.settle()

        endWaitAndBringNetworkBack(offline)
        XCTAssertEqual(offline.fetches(), 1, "the song in a closed window was fetched again")
    }

    /// A pop-out showing a song whose lyrics failed for want of a connection, waiting for it.
    private func failOfflineInPopOut(file: StaticString = #filePath, line: UInt = #line) throws -> OfflineSong {
        let (_, keymap) = makeManager()
        let (playback, _, _, _) = playingWithLyrics()
        let waitGate = WaitGate()
        let counter = LockedCounter()
        let lyrics = ImmersiveLyricsViewModel(
            fetchLyrics: { _ in
                _ = counter.increment()
                throw URLError(.notConnectedToInternet)
            },
            // Ends only when the test opens the gate, whatever the window did meanwhile.
            connectionWait: { _ in await waitGate.wait() }
        )
        let window = try hostPopOut(
            LyricsPopOutView(player: playback, keymapStore: keymap, makeLyricsModel: { lyrics }),
            size: LyricsPopOutWindow.defaultSize
        )
        let waiting = AppKitTestSupport.pumpRunLoop(until: { waitGate.isWaiting })
        XCTAssertTrue(waiting, "the song never waited for the connection", file: file, line: line)
        XCTAssertEqual(counter.value, 1, file: file, line: line)
        return OfflineSong(
            playback: playback, lyrics: lyrics, waitGate: waitGate, window: window, fetches: { counter.value })
    }

    /// The song's wait ends, then the network comes back.
    private func endWaitAndBringNetworkBack(_ offline: OfflineSong) {
        offline.waitGate.open()
        AppKitTestSupport.settle()
        var networkBackHandled = false
        Task { @MainActor in
            await offline.lyrics.networkCameBack()
            networkBackHandled = true
        }
        XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { networkBackHandled }))
        AppKitTestSupport.settle()
    }

    /// With Apple Music on screen and Spotify's song the one you hear, the window follows Spotify's
    /// song: it looks up lyrics for what you hear, like the player bar's controls act on it.
    func testWithTheOtherServicePlayingTheWindowFollowsWhatYouHear() throws {
        let (_, keymap) = makeManager()
        let (spotify, _) = playingSpotify()
        // A song of its own: the lyrics cache is app-wide, and other tests already loaded track 1.
        spotify.playbackViewModel.setConnectionState(
            .playing(
                PlaybackNowPlaying(
                    name: "Midnight City", artists: ["M83"], albumName: nil, albumID: nil, albumArtURL: nil,
                    durationMilliseconds: 240_000, positionMilliseconds: 1_000,
                    uri: "spotify:track:follow-\(UUID().uuidString)"
                )))
        let hosts = SpotiglassPlaybackHosts(spotify: spotify) {
            SpotiglassPlaybackHost(provider: AppleMusicPlaybackProvider(player: ScriptedAppleMusicPlayer()))
        }
        hosts.gate(activeService: .appleMusic)
        let appleMusic = hosts.appleMusic.playbackViewModel
        appleMusic.handle(.ready(deviceID: AppleMusicPlaybackProvider.deviceID))
        let following = AppKitTestSupport.pumpRunLoop(until: { appleMusic.isOtherServiceHeard })
        XCTAssertTrue(following, "Apple Music's bar never followed Spotify")
        XCTAssertTrue(appleMusic.audiblePlayer === spotify.playbackViewModel)

        var looked: [String] = []
        let lines = LrcLineParser.parseSyncedLines(lyricsLRC)
        let services = MusicServiceStore(
            storage: InMemoryMusicServiceSelectionStorage(services: [.spotify, .appleMusic], active: .appleMusic)
        )
        defer { ViewTestHost.tearDownAll() }
        _ = try hostPopOut(
            LyricsPopOutRoot(
                playbackHosts: hosts,
                serviceStore: services,
                keymapStore: keymap,
                makeLyricsModel: {
                    ImmersiveLyricsViewModel(fetchLyrics: { track in
                        looked.append(track.name)
                        return .synced(lines)
                    })
                }
            ),
            size: LyricsPopOutWindow.defaultSize
        )
        let lookedUp = AppKitTestSupport.pumpRunLoop(until: { !looked.isEmpty })
        XCTAssertTrue(lookedUp, "the lyrics were never looked up")
        XCTAssertEqual(looked, ["Midnight City"])
    }

    /// A main window in the Dock comes back on a Dock click instead of a second one being made.
    func testADockClickBringsBackAMinimisedMainWindow() {
        final class MinimizedWindow: OffscreenTestWindow {
            override var isMiniaturized: Bool { true }
        }
        func minimizedWindow() -> MinimizedWindow {
            let window = MinimizedWindow(
                contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
                styleMask: [.titled, .closable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            return window
        }
        let popOut = makeWindow()
        LyricsPopOutWindow.adopt(popOut)
        popOut.setIsVisible(true)
        defer { AppKitTestSupport.closeWindowSafely(popOut) }
        // Settings, minimised: not a main window, so it never comes back in place of one.
        let settings = minimizedWindow()
        defer { AppKitTestSupport.closeWindowSafely(settings) }
        XCTAssertNil(SpotiglassApplicationDelegate.minimizedMainWindow([popOut, settings]))
        XCTAssertEqual(SpotiglassApplicationDelegate.reopenAction(for: [popOut, settings]), .newWindow)

        let main = minimizedWindow()
        SpotiglassMainWindows.add(main)
        defer { AppKitTestSupport.closeWindowSafely(main) }
        XCTAssertTrue(SpotiglassApplicationDelegate.minimizedMainWindow([popOut, settings, main]) === main)
        XCTAssertEqual(SpotiglassApplicationDelegate.reopenAction(for: [popOut, settings, main]), .restore(main))

        // A main window on screen: the system handles the click, as without the pop-out.
        let open = makeWindow()
        open.setIsVisible(true)
        defer { AppKitTestSupport.closeWindowSafely(open) }
        XCTAssertEqual(SpotiglassApplicationDelegate.reopenAction(for: [popOut, open]), .system)
    }

    /// A launch whose restore brings back no main window (windows saved before #1311, under a scene
    /// name that changed every launch) opens one, like File › New Window. A main window it did
    /// restore or open, shown or not yet laid out, means nothing more opens.
    func testALaunchThatRestoredNoMainWindowOpensOne() {
        final class Target: NSObject {
            var opened = 0
            @objc func newWindow(_ sender: Any?) { opened += 1 }
        }
        let target = Target()
        let menu = NSMenu()
        let file = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
        file.submenu = NSMenu(title: "File")
        let newWindow = NSMenuItem(title: "New Window", action: #selector(Target.newWindow(_:)), keyEquivalent: "n")
        newWindow.keyEquivalentModifierMask = [.command]
        newWindow.target = target
        file.submenu?.addItem(newWindow)
        menu.addItem(file)

        let popOut = makeWindow()
        LyricsPopOutWindow.adopt(popOut)
        defer { AppKitTestSupport.closeWindowSafely(popOut) }
        let settings = makeWindow()
        settings.identifier = SettingsWindowController.windowIdentifier
        defer { AppKitTestSupport.closeWindowSafely(settings) }

        XCTAssertTrue(
            SpotiglassApplicationDelegate.openMainWindowIfTheLaunchLeftNone(
                windows: [popOut, settings], mainMenu: menu))
        XCTAssertEqual(target.opened, 1, "nothing but the pop-out and Settings: a main window opens")

        // SwiftUI names a main window after the scene ("main-AppWindow-1") before its content is
        // laid out, so a restored window counts even while hidden.
        let restored = makeWindow()
        restored.identifier = NSUserInterfaceItemIdentifier(SpotiglassMainWindows.sceneID + "-AppWindow-1")
        defer { AppKitTestSupport.closeWindowSafely(restored) }
        XCTAssertFalse(
            SpotiglassApplicationDelegate.openMainWindowIfTheLaunchLeftNone(windows: [restored], mainMenu: menu))

        let shown = makeWindow()
        SpotiglassMainWindows.add(shown)
        defer { AppKitTestSupport.closeWindowSafely(shown) }
        XCTAssertFalse(
            SpotiglassApplicationDelegate.openMainWindowIfTheLaunchLeftNone(windows: [popOut, shown], mainMenu: menu))
        XCTAssertEqual(target.opened, 1, "a launch with a main window opens no second one")
    }

    /// Apple Music's player made by a main window after the pop-out opened: the window picks it up.
    func testTheWindowPicksUpAnAppleMusicPlayerMadeLater() throws {
        let (_, keymap) = makeManager()
        let (spotify, _) = playingSpotify()
        let hosts = SpotiglassPlaybackHosts(spotify: spotify) {
            SpotiglassPlaybackHost(provider: AppleMusicPlaybackProvider(player: ScriptedAppleMusicPlayer()))
        }
        let services = MusicServiceStore(
            storage: InMemoryMusicServiceSelectionStorage(services: [.spotify, .appleMusic], active: .appleMusic)
        )
        var made = 0
        defer { ViewTestHost.tearDownAll() }
        _ = try hostPopOut(
            LyricsPopOutRoot(
                playbackHosts: hosts,
                serviceStore: services,
                keymapStore: keymap,
                makeLyricsModel: {
                    made += 1
                    return ImmersiveLyricsViewModel(fetchLyrics: { _ in .instrumental })
                }
            ),
            size: LyricsPopOutWindow.defaultSize
        )
        XCTAssertEqual(made, 0, "no player yet, nothing to follow")

        _ = hosts.appleMusic
        let followed = AppKitTestSupport.pumpRunLoop(until: { made > 0 })
        XCTAssertTrue(followed, "the window never followed the new player")
        XCTAssertEqual(made, 1, "the window follows the player once it exists")
    }

    /// The player bar's lines for every state with no song to name, pinned: the bar and the pop-out
    /// share them, and an edit there must not change the bar unnoticed.
    func testThePlayerBarsStatusLinesForEveryState() {
        func lines(_ state: PlaybackConnectionState, pushes: Bool = true, _ service: MusicService = .spotify)
            -> [String]?
        {
            PlaybackControlsView.statusLines(for: state, playerPushesState: pushes, service: service).map {
                [$0.title, $0.subtitle]
            }
        }
        func l(_ key: String) -> String { SpotiglassL10n.string(key) }
        XCTAssertEqual(
            lines(.disconnected),
            [l("playback.controls.state.disconnected.title"), l("playback.controls.state.disconnected.subtitle")])
        XCTAssertEqual(
            lines(.disconnected, .appleMusic),
            [
                l("playback.controls.state.disconnected.title"),
                l("playback.controls.state.disconnected.subtitle.appleMusic"),
            ])
        XCTAssertEqual(
            lines(.connecting),
            [l("playback.controls.state.connecting.title"), l("playback.controls.state.connecting.subtitle")])
        XCTAssertEqual(
            lines(.connecting, .appleMusic),
            [
                l("playback.controls.state.connecting.title.appleMusic"),
                l("playback.controls.state.connecting.subtitle.appleMusic"),
            ])
        XCTAssertEqual(
            lines(.ready(deviceID: "d")),
            [l("playback.controls.state.ready.title"), l("playback.controls.state.ready.subtitle")])
        XCTAssertEqual(
            lines(.ready(deviceID: "d"), pushes: false),
            [l("playback.controls.state.ready.title"), l("playback.controls.state.ready.subtitle.appleMusic")])
        XCTAssertEqual(
            lines(.transferring(deviceID: "d")),
            [l("playback.controls.state.transferring.title"), l("playback.controls.state.transferring.subtitle")])
        XCTAssertEqual(
            lines(.paused(nil)),
            [l("playback.controls.state.paused.title"), l("playback.controls.state.paused.subtitle")])
        XCTAssertEqual(
            lines(.unavailable("No subscription.")),
            [l("playback.controls.state.unavailable.title"), "No subscription."])
        let error = DisplayError.reported(ErrorMessage(title: "Couldn't play", message: "Try again.", action: nil))
        XCTAssertEqual(lines(.error(error)), ["Couldn't play", "Try again."])
        let song = PlaybackNowPlaying(
            name: "Midnight City", artists: ["M83"], albumName: nil, albumID: nil, albumArtURL: nil,
            durationMilliseconds: 240_000, positionMilliseconds: 1_000, uri: "spotify:track:1"
        )
        XCTAssertNil(lines(.playing(song)))
        XCTAssertNil(lines(.paused(song)))
    }
}

/// Counts calls that may come from any thread.
private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }

    /// Adds one and returns the new count.
    func increment() -> Int {
        lock.withLock {
            count += 1
            return count
        }
    }
}

/// A pop-out whose song failed offline and waits for the connection (#724).
@MainActor
private struct OfflineSong {
    let playback: PlaybackSessionViewModel
    let lyrics: ImmersiveLyricsViewModel
    let waitGate: WaitGate
    let window: NSWindow
    let fetches: () -> Int
}

/// A connection wait that ends when the test says so, not after a time (#724).
@MainActor
private final class WaitGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var isOpen = false
    var isWaiting: Bool { continuation != nil }

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func open() {
        isOpen = true
        continuation?.resume()
        continuation = nil
    }
}

extension LyricsPopOutSize {
    /// The size whose height is closest to `height`: the size a test window of that height shows.
    static func fitting(height: CGFloat) -> LyricsPopOutSize {
        allCases.min { abs($0.glassSize.height - height) < abs($1.glassSize.height - height) } ?? .lyrics
    }
}

/// Counts how often each of SwiftUI's drawing layers in a window draws in quick succession (#993).
/// A layer that waited longer starts over: the times beside the progress bar, drawn once a second,
/// never add up to something that moves.
@MainActor
private final class DrawingLayerCounter {
    private typealias Display = @convention(c) (CALayer, Selector) -> Void

    private(set) var counts: [ObjectIdentifier: Int] = [:]
    var most: Int { counts.values.max() ?? 0 }

    private var lastDrawn: [ObjectIdentifier: Double] = [:]
    private weak var window: NSWindow?
    private var end = Double.infinity
    private let method: Method
    private let original: IMP

    init(window: NSWindow) throws {
        let display = #selector(CALayer.display)
        guard let layer = NSClassFromString("RBLayer"), let method = class_getInstanceMethod(layer, display) else {
            throw XCTSkip("this macOS draws SwiftUI some other way")
        }
        self.window = window
        self.method = method
        original = method_getImplementation(method)
        let draw = unsafeBitCast(original, to: Display.self)
        let counting: @convention(block) (CALayer) -> Void = { [weak self] layer in
            draw(layer, display)
            guard Thread.isMainThread else { return }
            MainActor.assumeIsolated { self?.count(layer) }
        }
        method_setImplementation(method, imp_implementationWithBlock(counting))
    }

    func stop() {
        method_setImplementation(method, original)
    }

    func start(until end: Double) {
        counts = [:]
        lastDrawn = [:]
        self.end = end
    }

    private func count(_ layer: CALayer) {
        let now = CACurrentMediaTime()
        guard now < end else { return }
        var above: CALayer? = layer
        while let current = above {
            if let view = current.delegate as? NSView {
                if view.window === window {
                    let id = ObjectIdentifier(layer)
                    counts[id] = now - lastDrawn[id, default: 0] < 0.5 ? counts[id, default: 0] + 1 : 1
                    lastDrawn[id] = now
                }
                return
            }
            above = current.superlayer
        }
    }
}
