import AppKit
import SwiftUI
import ViewInspector
import XCTest

@testable import Spotiglass

@MainActor
final class SettingsShellViewsTests: XCTestCase {
    override func tearDown() {
        ViewTestHost.tearDownAll()
        super.tearDown()
    }

    func testSpotiglassSettingsViewTabs() throws {
        let store = try ViewTestHost.makeSettingsStore()
        let manager = CommandPaletteManager()
        let auth = AuthViewModel(
            settings: SpotifyAuthSettings(defaults: makeEphemeralDefaults()),
            refreshTokenStore: MemoryOnlyRefreshTokenStore()
        )
        let view = SpotiglassSettingsView(
            keymapStore: manager.keymapStore,
            settingsStore: store,
            equalizerEngine: AudioEqualizerEngine()
        )
        .environmentObject(auth)
        ViewTestHost.host(view)
        for key in [
            "settings.section.equalizer",
            "settings.section.appearance",
            "settings.section.account",
            "settings.section.keyboard",
        ] {
            ViewTestHost.assertFindLocalizedText(key, in: view)
        }
    }

    /// The sidebar's search field follows the picked font in the real Settings view, and goes
    /// back to AppKit's font with System (#1206).
    func testSettingsSearchFieldFollowsThePickedFont() async throws {
        let store = try ViewTestHost.makeSettingsStore()
        let manager = CommandPaletteManager()
        let auth = AuthViewModel(
            settings: SpotifyAuthSettings(defaults: makeEphemeralDefaults()),
            refreshTokenStore: MemoryOnlyRefreshTokenStore()
        )
        let view = SpotiglassSettingsView(
            keymapStore: manager.keymapStore,
            settingsStore: store,
            equalizerEngine: AudioEqualizerEngine()
        )
        .environmentObject(auth)
        .waxTypography(store)
        let window = try XCTUnwrap(ViewTestHost.host(view).view.window)
        let searchField = { Self.searchFields(in: window.contentView?.superview).first }
        let shown = await AppKitTestSupport.settle(until: { searchField() != nil })
        XCTAssertTrue(shown, "Settings showed no search field")
        let original = try XCTUnwrap(searchField()?.font)

        store.update { $0.appearance.font = .mono }
        let followed = await AppKitTestSupport.settle(until: { searchField()?.font?.isFixedPitch == true })
        XCTAssertTrue(followed, "the search field kept the system font under Mono")

        store.update { $0.appearance.font = .system }
        let back = await AppKitTestSupport.settle(until: { searchField()?.font == original })
        XCTAssertTrue(back, "System didn't give the search field its own font back")
    }

    /// Settings opened with a font already picked shows its search field in that font.
    func testSettingsSearchFieldIsInThePickedFontWhenSettingsOpens() async throws {
        let store = try ViewTestHost.makeSettingsStore()
        store.update { $0.appearance.font = .mono }
        let manager = CommandPaletteManager()
        let auth = AuthViewModel(
            settings: SpotifyAuthSettings(defaults: makeEphemeralDefaults()),
            refreshTokenStore: MemoryOnlyRefreshTokenStore()
        )
        let view = SpotiglassSettingsView(
            keymapStore: manager.keymapStore,
            settingsStore: store,
            equalizerEngine: AudioEqualizerEngine()
        )
        .environmentObject(auth)
        .waxTypography(store)
        let window = try XCTUnwrap(ViewTestHost.host(view).view.window)
        let inMono = await AppKitTestSupport.settle(until: {
            Self.searchFields(in: window.contentView?.superview).first?.font?.isFixedPitch == true
        })
        XCTAssertTrue(inMono, "Settings opened under Mono showed its search field in the system font")
    }

    private static func searchFields(in view: NSView?) -> [NSSearchField] {
        guard let view else { return [] }
        if let field = view as? NSSearchField { return [field] }
        return view.subviews.flatMap { searchFields(in: $0) }
    }

    func testSettingsSidebarRowsFollowLanguageChange() throws {
        let store = try ViewTestHost.makeSettingsStore()
        try store.mutate { $0.appearance.language = .english }
        let view = SettingsSidebarRow(section: .appearance, settingsStore: store)
        let controller = ViewTestHost.host(view)

        ViewTestHost.assertFindText("Appearance", in: controller.rootView)
        try store.mutate { $0.appearance.language = .german }
        ViewTestHost.assertFindText("Darstellung", in: controller.rootView)
        XCTAssertThrowsError(try controller.rootView.inspect().find(text: "Appearance"))
    }

    /// The account row at the top of Settings showed one fixed name to everyone who used Wax
    /// (#1203). It now shows the name of the account that is signed in, and only "Account" when
    /// nobody is; it is a row of the sidebar list, so it gets that list's selection.
    func testAccountRowShowsTheSignedInAccountsNameAndNeverAFixedOne() async throws {
        let store = try ViewTestHost.makeSettingsStore()
        try store.mutate { $0.appearance.language = .english }
        let manager = CommandPaletteManager()
        let auth = AuthViewModel(
            settings: SpotifyAuthSettings(defaults: makeEphemeralDefaults()),
            refreshTokenStore: MemoryOnlyRefreshTokenStore(),
            initialState: .signedOut
        )
        let services = MusicServiceStore(
            storage: InMemoryMusicServiceSelectionStorage(services: [.spotify, .appleMusic], active: .appleMusic)
        )
        let appleMusic = AppleMusicSession(authorization: ScreenshotAppleMusicAuthorization())
        await appleMusic.refresh()
        XCTAssertEqual(appleMusic.state, .authorized)
        var asked: [MusicService] = []
        let model = SettingsAccountModel(auth: auth, services: services, appleMusic: appleMusic) { service in
            asked.append(service)
            return "Ana Example"
        }

        // In the sidebar it is a row of the list, so it gets the list's selection and arrow keys.
        let settings = SpotiglassSettingsView(
            keymapStore: manager.keymapStore,
            settingsStore: store,
            equalizerEngine: AudioEqualizerEngine(),
            serviceStore: services,
            appleMusicSession: appleMusic,
            accountModel: model
        )
        .environmentObject(auth)
        ViewTestHost.host(settings, size: CGSize(width: 760, height: 520))
        XCTAssertNoThrow(
            try settings.inspect().find(ViewType.List.self).find(SettingsAccountRow.self),
            "the account row is a row of the sidebar list")
        XCTAssertThrowsError(try settings.inspect().find(text: "Isaac Lins"), "no name written into the app")

        // Showing the row asks the signed-in service for the name.
        model.start()
        await waitUntil("the name loaded", changes: model.objectWillChange) { model.name == "Ana Example" }
        XCTAssertEqual(asked, [.appleMusic])
        let named = SettingsAccountRow(name: model.name).environment(\.spotiglassLocale, Locale(identifier: "en"))
        ViewTestHost.host(named)
        XCTAssertNoThrow(try named.inspect().find(text: "Ana Example"))
        XCTAssertNoThrow(try named.inspect().find(text: "Account"))

        // Spotify is not signed in: the row says "Account" and no one's name, and asks nobody.
        XCTAssertTrue(services.activate(.spotify))
        await waitUntil("the name went", changes: model.objectWillChange) { model.name == nil }
        XCTAssertEqual(model.account, SettingsAccount(service: .spotify, isSignedIn: false))
        XCTAssertEqual(asked, [.appleMusic], "no name is asked for while nobody is signed in")
        let unnamed = SettingsAccountRow(name: model.name).environment(\.spotiglassLocale, Locale(identifier: "en"))
        ViewTestHost.host(unnamed)
        XCTAssertNoThrow(try unnamed.inspect().find(text: "Account"))
        XCTAssertThrowsError(try unnamed.inspect().find(text: "Ana Example"))
        XCTAssertThrowsError(try unnamed.inspect().find(text: "Isaac Lins"))
    }

    func testAccountRowName() {
        XCTAssertEqual(SettingsAccount.shownName("  Ana  ", isSignedIn: true), "Ana")
        XCTAssertNil(SettingsAccount.shownName("Ana", isSignedIn: false))
        XCTAssertNil(SettingsAccount.shownName(" ", isSignedIn: true))
        XCTAssertNil(SettingsAccount.shownName(nil, isSignedIn: true))
    }

    /// Apple Music doesn't say whose Apple Account is signed in, and the Mac's login can be another
    /// person's, so its row never shows a name it can't vouch for: "Account" alone.
    func testAppleMusicAccountRowShowsNoNameItCantVouchFor() async {
        let auth = AuthViewModel(
            settings: SpotifyAuthSettings(defaults: makeEphemeralDefaults()),
            refreshTokenStore: MemoryOnlyRefreshTokenStore(),
            initialState: .signedOut
        )
        let name = await SpotiglassApp.accountName(for: .appleMusic, auth: auth)
        XCTAssertNil(name)
        XCTAssertNil(SettingsAccount.shownName(name, isSignedIn: true))
    }

    /// The Settings window must expose its native navigation shell (#23
    /// regression): AppKit autosaves the split view's collapsed flag, so the
    /// production shell binds column visibility explicitly instead of inheriting
    /// a remembered "Hide Sidebar" click. ViewInspector can verify the native
    /// sidebar/detail structure, but not SwiftUI's private binding storage.
    func testSettingsShellOpensWithTheSidebarVisible() throws {
        let store = try ViewTestHost.makeSettingsStore()
        let manager = CommandPaletteManager()
        let auth = AuthViewModel(
            settings: SpotifyAuthSettings(defaults: makeEphemeralDefaults()),
            refreshTokenStore: MemoryOnlyRefreshTokenStore()
        )
        let view = SpotiglassSettingsView(
            keymapStore: manager.keymapStore,
            settingsStore: store,
            equalizerEngine: AudioEqualizerEngine()
        )
        .environmentObject(auth)
        ViewTestHost.host(view)

        let splitView = try view.inspect().find(ViewType.NavigationSplitView.self)
        XCTAssertNoThrow(try splitView.sidebarView())
    }

    /// The settings-file lines sit above every pane (#597): the copy kept of a file that
    /// couldn't be read in full, a hand edit that can't be read right now, and a save that
    /// failed. Dismiss takes the copy's line away.
    func testSettingsFileNoticesShowAboveThePaneAndTheCopyCanBeDismissed() throws {
        let dir = spotiglassTestsTemporaryDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("settings.json")
        try Data(#"{"version":1,"keybinds":["#.utf8).write(to: url)
        let store = SpotiglassSettingsStore(fileURL: url)
        let copyLine = try XCTUnwrap(store.backupNotice?.message)

        try Data(#"{"version":2,"appearance":{"#.utf8).write(to: url)
        store.reloadFromDisk()
        XCTAssertNotNil(store.lastError)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }
        store.update { $0.appearance.colorScheme = .dark }
        let saveLine = try XCTUnwrap(store.saveFailure?.message)

        let manager = CommandPaletteManager()
        let auth = AuthViewModel(
            settings: SpotifyAuthSettings(defaults: makeEphemeralDefaults()),
            refreshTokenStore: MemoryOnlyRefreshTokenStore()
        )
        let view = SpotiglassSettingsView(
            keymapStore: manager.keymapStore,
            settingsStore: store,
            equalizerEngine: AudioEqualizerEngine()
        )
        .environmentObject(auth)
        ViewTestHost.host(view)

        ViewTestHost.assertFindText(copyLine, in: view)
        ViewTestHost.assertFindText(saveLine, in: view)
        ViewTestHost.assertFindLocalizedText("settings.file.reloadFailed", in: view)
        ViewTestHost.assertFindLocalizedText("settings.file.reveal", in: view)

        try view.inspect().find(button: SpotiglassL10n.string("settings.file.dismiss")).tap()
        XCTAssertNil(store.backupNotice)
    }

    func testInformationalPlaybackPaneIsNotAdvertised() {
        XCTAssertEqual(
            SpotiglassSettingsSection.allCases,
            [.equalizer, .appearance, .account, .keyboard]
        )
    }

    /// Settings panes must never contain a bare `ScrollView`.
    ///
    /// Originally this held because the shell owned the only scroll container.
    /// The shell no longer scrolls: each pane is a grouped `Form`, which supplies
    /// its own scrolling and group insets, matching System Settings. The
    /// invariant that matters is unchanged and is what #21 and #22 actually
    /// regressed on: exactly one scrollable container per pane, never a
    /// hand-rolled `ScrollView` nested inside another one.
    ///
    /// The standalone Keyboard window is the deliberate exception. It is not
    /// hosted in the settings shell and is not a Form, so it brings its own.
    func testSettingsPanesLeaveScrollingToTheirFormContainer() throws {
        let store = try ViewTestHost.makeSettingsStore()
        let manager = CommandPaletteManager()

        let appearance = AppearanceSettingsView(settingsStore: store)
        ViewTestHost.host(appearance)
        XCTAssertThrowsError(try appearance.inspect().find(ViewType.ScrollView.self))
        XCTAssertNoThrow(try appearance.inspect().find(ViewType.Form.self))

        let keyboard = CommandPaletteSettingsView(
            keymapStore: manager.keymapStore,
            presentation: .settingsTabs
        )
        ViewTestHost.host(keyboard)
        XCTAssertThrowsError(try keyboard.inspect().find(ViewType.ScrollView.self))

        let standaloneKeyboard = CommandPaletteSettingsView(
            keymapStore: manager.keymapStore,
            presentation: .standalone
        )
        ViewTestHost.host(standaloneKeyboard)
        XCTAssertNoThrow(try standaloneKeyboard.inspect().find(ViewType.ScrollView.self))
    }

    /// A Form's trailing spacer is part of its scroll document, so it must be
    /// large enough to let a last-row control clear the window edge at maximum
    /// scroll. Keep this assertion on the SwiftUI layout model rather than on
    /// AppKit's realised view hierarchy: macOS 26's headless runner does not
    /// expose the private focus-ring views that macOS 27 creates (#331).
    func testEqualizerScrollContentProvidesTrailingClearance() throws {
        let store = try ViewTestHost.makeSettingsStore()
        let view = EqualizerSettingsView(
            settingsStore: store,
            engine: AudioEqualizerEngine()
        )
        let form = try view.inspect().find(ViewType.Form.self)
        // The last section's footer, under "Remove Equalizer Driver…", carries the trailing inset.
        let trailingSection = try form.section(5)
        let trailingSpacer = try trailingSection.footer().find(ViewType.Color.self)
        let trailingInset = try trailingSpacer.fixedHeight()

        // Model the worst case: the last row ends exactly at the pane's
        // 641-point viewport edge before the trailing inset is added. The Form
        // document must then grow by the inset, making that row clearable at its
        // maximum scroll position.
        let layout = SettingsPaneScrollLayout(
            viewportHeight: 748 - 52 - 55,
            lastControlBottom: 748 - 52 - 55,
            trailingInset: trailingInset
        )

        XCTAssertGreaterThanOrEqual(trailingInset, SpotiglassDesign.spacingL)
        XCTAssertGreaterThan(layout.documentHeight, layout.viewportHeight)
        XCTAssertGreaterThan(layout.bottomClearanceAtMaximumScroll, 0)
        XCTAssertGreaterThanOrEqual(
            layout.bottomClearanceAtMaximumScroll,
            SpotiglassDesign.spacingL
        )
    }

    private struct SettingsPaneScrollLayout {
        let viewportHeight: CGFloat
        let lastControlBottom: CGFloat
        let trailingInset: CGFloat

        var documentHeight: CGFloat {
            lastControlBottom + trailingInset
        }

        var maximumScrollOffset: CGFloat {
            max(0, documentHeight - viewportHeight)
        }

        var bottomClearanceAtMaximumScroll: CGFloat {
            maximumScrollOffset + viewportHeight - lastControlBottom
        }
    }
}
