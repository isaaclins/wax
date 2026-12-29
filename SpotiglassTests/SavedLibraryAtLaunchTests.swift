import AppKit
import MusicKit
import SwiftUI
import XCTest

@testable import Spotiglass

/// With Spotify, every launch showed a spinner until the saved sign-in had been renewed, though the
/// playlist list was on disk. Each test launches the main window with a saved sign-in, holds
/// Spotify's token answer back with a signal, and looks at what the window shows meanwhile and after.
/// Meanwhile it is a list to look at: no browser, player or menu command exists before the session.
@MainActor
final class SavedLibraryAtLaunchTests: XCTestCase {
    /// Spotify's token endpoint, answering only once told to; everything else fails.
    private final class HeldTokenHTTP: HTTPClient, @unchecked Sendable {
        let asked = AsyncSignal()
        let answer = AsyncSignal()
        private let result: Result<(body: String, status: Int), URLError>
        private let lock = NSLock()
        private var count = 0
        private var others = 0
        var tokenRequests: Int { lock.withLock { count } }
        var otherRequests: Int { lock.withLock { others } }

        init(_ result: Result<(body: String, status: Int), URLError>) {
            self.result = result
        }

        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            guard request.url?.path.hasSuffix("api/token") == true else {
                lock.withLock { others += 1 }
                throw URLError(.resourceUnavailable)
            }
            lock.withLock { count += 1 }
            asked.signal()
            await answer.wait()
            try Task.checkCancellation()
            let (body, status) = try result.get()
            return (
                Data(body.utf8),
                HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            )
        }
    }

    private static let scopes = SpotifyAuthConfiguration.requiredBrowsingScopes.joined(separator: " ")
    private static let grant =
        #"{"access_token":"new","token_type":"Bearer","expires_in":3600,"scope":"\#(scopes)"}"#

    private struct NoAppleMusicAccess: AppleMusicAuthorizing {
        func currentStatus() -> MusicAuthorization.Status { .denied }
        func requestAuthorization() async -> MusicAuthorization.Status { .denied }
        func canPlayCatalogContent() async -> Bool? { false }
    }

    /// One main window of the launch.
    @MainActor
    private struct Window {
        let scene: SpotiglassSceneHost
        let view: NSView

        var browser: PlaylistBrowserViewModel? { scene.existingBrowserViewModel(for: .spotify) }
        /// The sidebar's list, once it holds the saved playlists.
        var library: NSTableView? { AppKitTestSupport.tables(in: view).first { $0.numberOfRows >= 40 } }
        /// The saved playlists, to look at only.
        var showsSavedList: Bool { library != nil && browser == nil }
    }

    @MainActor
    private struct Launch {
        let auth: AuthViewModel
        let tokens: MemoryOnlyRefreshTokenStore
        let http: HeldTokenHTTP
        let cache: SpotifyLocalCache
        let services: MusicServiceStore
        let player: PlaybackSessionViewModel
        let windows: [Window]
        let restore: Task<Void, Never>

        var window: Window { windows[0] }
        var playerStarts: Int { player.diagnostics.playbackHostReloadAttemptCount }

        /// Lets Spotify answer. Each window's browser is the one RootView would make, on this
        /// test's cache and token instead of the app's.
        func answer() async {
            for window in windows {
                _ = window.scene.browserViewModel(for: .spotify) {
                    PlaylistBrowserViewModel(api: SpotifyAPIClient(tokenProvider: auth, httpClient: http), cache: cache)
                }
            }
            http.answer.signal()
            await restore.value
        }
    }

    override func setUp() {
        super.setUp()
        // The window asks for the account's profile once signed in; the guard stops it either way.
        SpotifyNetworkGuardObserver.shared.capturingReports { _ in }
    }

    override func tearDown() {
        ViewTestHost.tearDownAll()
        SpotifyNetworkGuardObserver.shared.capturingReports(nil)
        super.tearDown()
    }

    /// A launch up to Spotify being asked for the token.
    private func launch(
        _ result: Result<(body: String, status: Int), URLError>, savedLibrary: Bool = true,
        savedAgo: TimeInterval = 0,
        services: [MusicService] = [.spotify], windows windowCount: Int = 1,
        size: CGSize = CGSize(width: 1_100, height: 700)
    ) async throws -> Launch {
        let cache = try SpotifyLocalCache(rootDirectory: spotiglassTestsTemporaryDirectory())
        if savedLibrary {
            let lists = (0..<40).map { PlaylistBrowsingTestFixtures.playlist(id: "p\($0)", name: "Saved \($0)") }
            try cache.savePlaylists(lists, cachedAt: Date(timeIntervalSinceNow: -savedAgo))
        }
        var settings = SpotifyAuthSettings(defaults: makeEphemeralDefaults())
        settings.clientID = "client"
        settings.grantedScope = Self.scopes
        let tokens = MemoryOnlyRefreshTokenStore()
        let http = HeldTokenHTTP(result)
        let auth = AuthViewModel(
            settings: settings,
            tokenClient: SpotifyTokenClient(httpClient: http, random: { _ in 0 }, sleep: { _ in }),
            refreshTokenStore: tokens,
            signOutDataCleaner: { try? cache.clearPrivateAccountData() },
            artworkCacheClearer: {},
            sleep: { _ in try await Task.sleep(for: .seconds(3_600)) },
            refreshDeadlineSleep: { _ in try await Task.sleep(for: .seconds(3_600)) },
            recoverySignals: AsyncStream { _ in }
        )
        let host = SpotiglassPlaybackHost.standIn()
        let hosts = SpotiglassPlaybackHosts(spotify: host) { SpotiglassPlaybackHost.standIn() }
        hosts.followSpotifySession(auth.$state)
        let settingsStore = try ViewTestHost.makeSettingsStore()
        let registry = SpotiglassSceneRegistry()
        let serviceStore = MusicServiceStore(
            storage: InMemoryMusicServiceSelectionStorage(services: services, active: .spotify))
        let appleMusic = AppleMusicSession(authorization: NoAppleMusicAccess())
        var windows: [Window] = []
        for _ in 0..<windowCount {
            let root = RootView(
                keymapStore: CommandPaletteKeymapStore(settingsStore: settingsStore),
                sceneRegistry: registry,
                playbackHosts: hosts,
                serviceStore: serviceStore,
                appleMusicSession: appleMusic,
                appleMusicCatalog: { MockBrowsingAPI(playlistResults: [], trackResults: [:]) },
                savedPlaylists: { try? cache.loadPlaylistsBundle() }
            )
            .environmentObject(settingsStore)
            .environmentObject(auth)
            .pinnedItemsStore(PinnedItemsStore(cache: InMemoryPinnedItemsCache()))
            let view = ViewTestHost.host(root, size: size, takesClicks: true).view
            view.window?.setContentSize(size)
            let appeared = await AppKitTestSupport.settle(until: { registry.activeScene != nil })
            XCTAssertTrue(appeared, "the window never showed")
            // The window's own restore finds nothing yet; the one below is the launch's.
            await AppKitTestSupport.settle()
            let scene = try XCTUnwrap(registry.activeScene)
            windows.append(Window(scene: scene, view: view))
            // Off the registry for a moment, so the next window's scene is the one that comes up.
            if windowCount > 1 { registry.deactivate(scene) }
        }
        if windowCount > 1 {
            for window in windows { registry.activate(window.scene) }
        }
        try tokens.saveRefreshToken("saved")
        let restore = Task { await auth.restoreSessionIfAvailable() }
        await http.asked.wait()
        await AppKitTestSupport.settle()
        XCTAssertEqual(auth.state, .refreshing(nil))
        return Launch(
            auth: auth, tokens: tokens, http: http, cache: cache, services: serviceStore,
            player: host.playbackViewModel, windows: windows, restore: restore)
    }

    private func assertShowsSavedList(_ window: Window, line: UInt = #line) async {
        let shown = await AppKitTestSupport.settle(until: { window.showsSavedList })
        XCTAssertTrue(shown, "the saved playlists waited for Spotify", line: line)
    }

    private func assertNothingNeedsASession(_ launch: Launch, line: UInt = #line) {
        XCTAssertEqual(launch.http.tokenRequests, 1, "something asked for a token of its own", line: line)
        XCTAssertEqual(launch.http.otherRequests, 0, line: line)
        XCTAssertEqual(launch.playerStarts, 0, "the player started without a session", line: line)
        for window in launch.windows {
            XCTAssertNil(window.browser, "a browser that can edit is up", line: line)
            XCTAssertFalse(window.scene.commandPaletteManager.isSignedIn, "menu commands are on", line: line)
        }
    }

    private func assertPlayerStartsOnce(_ launch: Launch, line: UInt = #line) async {
        let started = await AppKitTestSupport.settle(until: { launch.playerStarts > 0 })
        XCTAssertTrue(started, "the player never started", line: line)
        await AppKitTestSupport.settle(passes: 6)
        XCTAssertEqual(launch.playerStarts, 1, "the player started twice", line: line)
        XCTAssertEqual(launch.http.tokenRequests, 1, line: line)
    }

    /// Closes the windows before the test's stand-ins go, so nothing they started outlives the test.
    private func end(_ launch: Launch) async {
        ViewTestHost.tearDownAll()
        launch.http.answer.signal()
        await launch.restore.value
        await launch.auth.signOut()
        await launch.player.disconnect()
    }

    func testTheSavedListShowsBeforeSpotifyAnswersAndTheBrowserTakesOver() async throws {
        let launch = try await launch(.success((Self.grant, 200)))
        await assertShowsSavedList(launch.window)
        assertNothingNeedsASession(launch)

        await launch.answer()
        await assertPlayerStartsOnce(launch)

        guard case .signedIn = launch.auth.state else { return XCTFail("got \(launch.auth.state)") }
        XCTAssertNotNil(launch.window.library)
        XCTAssertEqual(launch.window.browser?.playlistState.currentValue?.count, 40, "the browser isn't on screen")
        XCTAssertTrue(launch.window.scene.commandPaletteManager.isSignedIn)
        await end(launch)
    }

    func testClicksAndKeysOnTheSavedListDoNothing() async throws {
        let launch = try await launch(.success((Self.grant, 200)))
        await assertShowsSavedList(launch.window)
        let table = try XCTUnwrap(launch.window.library)
        let window = try XCTUnwrap(table.window)
        window.makeKeyAndOrderFront(nil)
        let row = table.rect(ofRow: 6)
        let point = table.convert(NSPoint(x: row.midX, y: row.midY), to: nil)
        for clicks in 1...2 {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks,
                    pressure: type == .leftMouseUp ? 0 : 1)
                NSApp.postEvent(try XCTUnwrap(event), atStart: false)
            }
        }
        while let next = NSApp.nextEvent(matching: .any, until: Date(), inMode: .default, dequeue: true) {
            NSApp.sendEvent(next)
        }
        window.makeFirstResponder(table)
        for (key, code) in [(String(UnicodeScalar(NSDownArrowFunctionKey)!), UInt16(125)), ("\r", 36), (" ", 49)] {
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
                isARepeat: false, keyCode: code)
            window.sendEvent(try XCTUnwrap(event))
        }
        await AppKitTestSupport.settle()

        XCTAssertEqual(table.selectedRow, -1, "a row was picked")
        XCTAssertTrue(launch.window.showsSavedList)
        assertNothingNeedsASession(launch)
        await end(launch)
    }

    /// Also for a list old enough to be read again, which the library shows under a "Refreshing" line.
    /// Also on a Mac that always shows scroll bars, where the library's bar takes room from its rows,
    /// but only when there is something to scroll.
    func testTheRowsStayInPlaceWhenTheLibraryTakesOver() async throws {
        for (savedAgo, bars, height) in [
            (0, .overlay, 700), (3_600, .overlay, 700), (0, .legacy, 700),
            // Only the header above the list makes this one scroll, then one where everything fits.
            (0, .legacy, 2_150), (0, .legacy, 2_600),
        ] as [(TimeInterval, NSScroller.Style, CGFloat)] {
            let restoreBars = try AppKitTestSupport.preferScrollers(bars)
            defer { restoreBars() }
            let name =
                "saved \(savedAgo) s ago, \(bars == .legacy ? "bars always shown" : "overlay bars"), \(height) high"
            let launch = try await launch(
                .success((Self.grant, 200)), savedAgo: savedAgo, size: CGSize(width: 1_100, height: height))
            await assertShowsSavedList(launch.window)
            let before = try rowPlace(in: launch)

            await launch.answer()
            await assertPlayerStartsOnce(launch)
            let opened = await AppKitTestSupport.settle(until: {
                launch.window.browser?.playlistState.currentValue?.count == 40 && launch.window.library != nil
            })
            XCTAssertTrue(opened, "the library didn't open")
            let after = try rowPlace(in: launch)
            XCTAssertEqual(after, before, "the rows moved, \(name)")
            let scrollView = try XCTUnwrap(launch.window.library?.enclosingScrollView)
            XCTAssertEqual(scrollView.scrollerStyle, bars, name)
            let room = scrollView.contentView.bounds.height - scrollView.contentInsets.top
            let scrolls = try XCTUnwrap(scrollView.documentView).frame.height > room
            XCTAssertEqual(scrolls, height < 2_600, name)
            await end(launch)
        }
    }

    /// Where a playlist's row is in the window.
    private func rowPlace(in launch: Launch) throws -> NSRect {
        let table = try XCTUnwrap(launch.window.library)
        table.layoutSubtreeIfNeeded()
        return table.convert(table.rect(ofRow: 8), to: nil)
    }

    /// The library that takes over is a list of its own and starts at the top: a list scrolled
    /// meanwhile would jump back under the pointer just as its rows can be clicked.
    func testTheWheelLeavesTheSavedListAtTheTop() async throws {
        let launch = try await launch(.success((Self.grant, 200)))
        await assertShowsSavedList(launch.window)
        let (table, clip, window) = try longList(in: launch)
        let top = clip.bounds.origin.y
        let row = try XCTUnwrap(table.rowView(atRow: 6, makeIfNecessary: false))
        XCTAssertTrue(row.window === window)

        // A mouse wheel's notch, then a trackpad's swipe (began, changed, ended). The swipe only on
        // a list the wheel left alone: one that scrolls asks for a display, which this window has none of.
        for phases in [[0], [1, 2, 4]] as [[Int64]] {
            for phase in phases {
                let scroll = try XCTUnwrap(
                    CGEvent(
                        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: phase == 4 ? 0 : -120,
                        wheel2: 0, wheel3: 0))
                scroll.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
                row.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: scroll)))
            }
            await AppKitTestSupport.settle(passes: 6)
            XCTAssertEqual(clip.bounds.origin.y, top, "phases \(phases) scrolled the list")
            guard clip.bounds.origin.y == top else { break }
        }
        await end(launch)
    }

    func testKeysLeaveTheSavedListAtTheTop() async throws {
        let launch = try await launch(.success((Self.grant, 200)))
        await assertShowsSavedList(launch.window)
        let (table, clip, window) = try longList(in: launch)
        let top = clip.bounds.origin.y
        window.makeFirstResponder(table)
        let keys = [
            ("Down", NSDownArrowFunctionKey, UInt16(125)), ("Page Down", NSPageDownFunctionKey, 121),
            ("End", NSEndFunctionKey, 119),
        ]
        for (name, character, code) in keys {
            let key = String(UnicodeScalar(character)!)
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .function,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)
            window.sendEvent(try XCTUnwrap(event))
            await AppKitTestSupport.settle(passes: 6)
            XCTAssertEqual(clip.bounds.origin.y, top, "\(name) scrolled the list")
        }
        await end(launch)
    }

    /// Dragging the scroll bar moves a list whose wheel is off, so there must be none, also for
    /// someone whose Mac always shows scroll bars.
    func testTheSavedListHasNoScrollBarToDrag() async throws {
        let restoreBars = try AppKitTestSupport.preferScrollers(.legacy)
        defer { restoreBars() }
        let launch = try await launch(.success((Self.grant, 200)))
        await assertShowsSavedList(launch.window)
        let (table, _, _) = try longList(in: launch)
        let scrollView = try XCTUnwrap(table.enclosingScrollView)
        XCTAssertFalse(scrollView.hasVerticalScroller && scrollView.verticalScroller?.isHidden != true)
        await end(launch)
    }

    private func longList(in launch: Launch) throws -> (NSTableView, NSClipView, NSWindow) {
        let table = try XCTUnwrap(launch.window.library)
        let clip = try XCTUnwrap(table.enclosingScrollView?.contentView)
        let window = try XCTUnwrap(table.window)
        window.makeKeyAndOrderFront(nil)
        XCTAssertGreaterThan(table.frame.height, clip.bounds.height + 200, "nothing to scroll to")
        return (table, clip, window)
    }

    func testARefusedSignInTakesTheListAway() async throws {
        let launch = try await launch(.success((#"{"error":"invalid_grant"}"#, 400)))
        await assertShowsSavedList(launch.window)

        launch.http.answer.signal()
        await launch.restore.value
        let gone = await AppKitTestSupport.settle(until: { launch.window.library == nil })
        XCTAssertTrue(gone, "the old account's playlists stayed on screen")
        guard case .failed = launch.auth.state else { return XCTFail("got \(launch.auth.state)") }
        XCTAssertNil(try launch.tokens.loadRefreshToken())
        XCTAssertNil(try launch.cache.loadPlaylistsBundle(), "the old account's list is still on disk")
        assertNothingNeedsASession(launch)
        await end(launch)
    }

    /// A refresh that fails for another reason, or grants too little to browse, keeps the saved
    /// sign-in and shows why, once.
    func testAnUnreadableAnswerOrMissingPermissionsShowTheErrorOnce() async throws {
        let fewerScopes = #"{"access_token":"new","token_type":"Bearer","expires_in":3600,"scope":"streaming"}"#
        for body in ["<html>", fewerScopes] {
            let launch = try await launch(.success((body, 200)))
            await assertShowsSavedList(launch.window)

            launch.http.answer.signal()
            await launch.restore.value
            let gone = await AppKitTestSupport.settle(until: { launch.window.library == nil })
            XCTAssertTrue(gone, "the list stayed next to the error")
            await AppKitTestSupport.settle(passes: 10)

            guard case .failed = launch.auth.state else { return XCTFail("got \(launch.auth.state)") }
            XCTAssertEqual(try launch.tokens.loadRefreshToken(), "saved")
            assertNothingNeedsASession(launch)
            await end(launch)
        }
    }

    func testOfflineTheBrowserTakesOverAndTheSignInPauses() async throws {
        let launch = try await launch(.failure(URLError(.notConnectedToInternet)))
        await assertShowsSavedList(launch.window)

        await launch.answer()
        let opened = await AppKitTestSupport.settle(until: {
            launch.window.browser?.playlistState.currentValue?.count == 40 && launch.window.library != nil
        })
        XCTAssertTrue(opened, "the library didn't open offline")
        guard case .paused(let pause) = launch.auth.state else { return XCTFail("got \(launch.auth.state)") }
        XCTAssertEqual(pause.reason, .offline)
        XCTAssertEqual(launch.http.tokenRequests, 3, "one refresh with its two retries, as before")
        await end(launch)
    }

    func testSigningOutWhileSpotifyIsSilentTakesTheListAway() async throws {
        let launch = try await launch(.success((Self.grant, 200)))
        await assertShowsSavedList(launch.window)

        await launch.auth.signOut()
        let gone = await AppKitTestSupport.settle(until: { launch.window.library == nil })
        XCTAssertTrue(gone)
        launch.http.answer.signal()
        await launch.restore.value
        await AppKitTestSupport.settle()

        XCTAssertEqual(launch.auth.state, .signedOut, "the answer that came late signed in again")
        XCTAssertNil(try launch.tokens.loadRefreshToken())
        XCTAssertNil(launch.window.library)
        assertNothingNeedsASession(launch)
        await end(launch)
    }

    func testWithoutASavedListOrRoomForItOnlyTheProgressShows() async throws {
        for (saved, width) in [(false, 1_100.0), (true, 600.0)] {
            let launch = try await launch(
                .success((Self.grant, 200)), savedLibrary: saved, size: CGSize(width: width, height: 500))
            XCTAssertTrue(AppKitTestSupport.tables(in: launch.window.view).isEmpty, "saved: \(saved)")
            assertNothingNeedsASession(launch)
            await end(launch)
        }
    }

    func testTwoWindowsAtLaunchShareOneRenewalAndOnePlayer() async throws {
        let launch = try await launch(.success((Self.grant, 200)), windows: 2)
        XCTAssertFalse(launch.windows[0].scene === launch.windows[1].scene)
        for window in launch.windows { await assertShowsSavedList(window) }
        assertNothingNeedsASession(launch)

        await launch.answer()
        await assertPlayerStartsOnce(launch)
        for window in launch.windows {
            XCTAssertNotNil(window.library)
            XCTAssertEqual(window.browser?.playlistState.currentValue?.count, 40)
        }
        await end(launch)
    }

    /// Spotify answers after the switch back, or while Apple Music is still on screen.
    func testSwitchingToAppleMusicAndBackDuringTheRenewal() async throws {
        for answersOnAppleMusic in [false, true] {
            let launch = try await launch(.success((Self.grant, 200)), services: [.spotify, .appleMusic])
            await assertShowsSavedList(launch.window)

            launch.services.activate(.appleMusic)
            let left = await AppKitTestSupport.settle(until: { launch.window.library == nil })
            XCTAssertTrue(left, "Spotify's playlists stayed under Apple Music")
            assertNothingNeedsASession(launch)

            if answersOnAppleMusic {
                await launch.answer()
                await AppKitTestSupport.settle()
                XCTAssertNil(launch.window.library, "Spotify took the window back")
                launch.services.activate(.spotify)
            } else {
                launch.services.activate(.spotify)
                await assertShowsSavedList(launch.window)
                assertNothingNeedsASession(launch)
                await launch.answer()
            }
            await assertPlayerStartsOnce(launch)
            XCTAssertNotNil(launch.window.library)
            XCTAssertTrue(launch.window.scene.commandPaletteManager.isSignedIn)
            await end(launch)
        }
    }
}
