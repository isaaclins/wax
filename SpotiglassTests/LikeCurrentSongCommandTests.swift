import AppKit
import Combine
import SwiftUI
import XCTest

@testable import Spotiglass

/// Playback › Add to / Remove from Liked Songs, ⌥⇧B and the palette's Like (#1064): the heart in
/// the player bar was the only way to like the playing song. Each of them clicks that heart, so
/// they do exactly what it does and it fills at once.
@MainActor
final class LikeCurrentSongCommandTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() async throws {
        for window in windows { AppKitTestSupport.closeWindowSafely(window) }
        windows = []
        try await super.tearDown()
    }

    private func song(_ uri: String) -> PlaybackNowPlaying {
        PlaybackNowPlaying(
            name: "Midnight City", artists: ["M83"], albumName: "Hurry Up, We're Dreaming", albumID: "a1",
            albumArtURL: nil, durationMilliseconds: 243_000, positionMilliseconds: 12_000, uri: uri)
    }

    /// A window's palette manager with the keymap a new install starts with.
    private func makeManager() -> CommandPaletteManager {
        let settings = SpotiglassSettingsStore(fileURL: makeCommandPaletteTestsTempSettingsURL())
        let manager = CommandPaletteManager(keymapStore: CommandPaletteKeymapStore(settingsStore: settings))
        manager.isSignedIn = true
        return manager
    }

    private func makePlayback() -> PlaybackSessionViewModel {
        PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: MockPlaybackAPI(), webCommander: MockWebPlaybackCommander()))
    }

    /// The player bar's heart, in a window of its own, taking the window's Like requests.
    private func showBarHeart(
        _ uri: String, service: MusicService = .spotify, hub: LikedSongsHub, requests: PassthroughSubject<Void, Never>
    ) -> NSWindow {
        AppKitTestSupport.activateAppIfNeeded()
        let window = KeyOffscreenTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 120, height: 80), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: NowPlayingLikeButton(service: service, playing: song(uri), placement: .playerBar)
                .environment(\.likedSongsHub, hub)
                .environment(\.nowPlayingLikeRequests, requests))
        window.orderFrontRegardless()
        windows.append(window)
        return window
    }

    /// ⌥⇧B as the keyboard sends it.
    private func optionShiftB() -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.option, .shift], timestamp: 0, windowNumber: 0,
            context: nil, characters: "ı", charactersIgnoringModifiers: "B", isARepeat: false, keyCode: 11)!
    }

    private func likeItem(_ manager: CommandPaletteManager) -> CommandPaletteItem? {
        manager.viewModel.staticItemsProvider().first { $0.id == CommandPaletteCommandID.toggleLikeCurrentSong }
    }

    /// ⌥⇧B likes the playing song out of the box, and the palette's item unlikes it again: each
    /// one does what a click on the heart does, and the heart and the item's title follow at once.
    func testOptionShiftBAndThePaletteLikeAndUnlikeThePlayingSong() async throws {
        let api = MockBrowsingAPI(
            playlistResults: [], trackResults: [:], savedTrackStatusesHandler: { ids in ids.map { _ in false } })
        let hub = LikedSongsHub { $0 == .spotify ? api : nil }
        let manager = makeManager()
        let playback = makePlayback()
        playback.setConnectionState(.playing(song("spotify:track:t1")))
        manager.bindCurrentSongLike(hub: hub, playback: playback)
        let window = showBarHeart("spotify:track:t1", hub: hub, requests: manager.likeRequests)
        let key = LikedSongsHub.Key(service: .spotify, id: "t1")

        let ready = await AppKitTestSupport.settle(until: { manager.currentSongLike == false })
        XCTAssertTrue(ready, "the item knows the song isn't liked yet once the heart does")
        XCTAssertEqual(likeItem(manager)?.title, SpotiglassL10n.string("nowPlaying.like"))
        XCTAssertEqual(likeItem(manager)?.iconSystemName, "heart")

        XCTAssertTrue(manager.handleKeyEvent(optionShiftB()), "⌥⇧B is Like out of the box")
        // As from a mouse click on the heart: it fills before the request goes out.
        let filled = await AppKitTestSupport.settle(until: { hub.isLiked(key) == true })
        XCTAssertTrue(filled, "the heart fills")
        let liked = await AppKitTestSupport.settle(until: { api.saveTracksCalls == [["t1"]] })
        XCTAssertTrue(liked, "the save went out, as from a click on the heart")
        XCTAssertEqual(manager.currentSongLike, true)
        XCTAssertEqual(
            likeItem(manager)?.title, SpotiglassL10n.string("nowPlaying.unlike"),
            "the item now reads Remove from Liked Songs")
        XCTAssertEqual(likeItem(manager)?.iconSystemName, "heart.fill", "its heart is filled, as the bar's is")

        try await XCTUnwrap(likeItem(manager)).action()
        let unliked = await AppKitTestSupport.settle(until: { api.removeSavedTracksCalls == [["t1"]] })
        XCTAssertTrue(unliked, "the palette's item removes it again")
        XCTAssertEqual(hub.isLiked(key), false)
        XCTAssertNotNil(window.contentView)
    }

    /// Removing an Apple Music song deletes it from the library and every playlist: from the menu
    /// or the key the heart asks first too, and removes nothing before Remove.
    func testRemovingAnAppleMusicSongFromTheMenuAsksFirst() async throws {
        let api = MockBrowsingAPI(
            playlistResults: [], trackResults: [:], savedTrackStatusesHandler: { ids in ids.map { _ in true } },
            supportedLibraryEdits: [.confirmLibraryRemoval])
        let hub = LikedSongsHub { _ in api }
        let requests = PassthroughSubject<Void, Never>()
        let window = showBarHeart("applemusic:song:1440", service: .appleMusic, hub: hub, requests: requests)
        let key = LikedSongsHub.Key(service: .appleMusic, id: "1440")
        let ready = await AppKitTestSupport.settle(until: { hub.isLiked(key) == true })
        XCTAssertTrue(ready)

        requests.send()
        let asked = await AppKitTestSupport.settle(until: { window.attachedSheet != nil })
        XCTAssertTrue(asked, "the removal asks first")
        XCTAssertEqual(api.removeSavedTracksCalls, [], "nothing removed before Remove")
        XCTAssertEqual(hub.isLiked(key), true)
    }

    /// Like is off, in the menu, the palette and on ⌥⇧B, while there is nothing the heart could
    /// do: nothing playing, an episode, the other service's song in the bar.
    func testLikeIsOffWhenThereIsNoSongToLike() async {
        let api = MockBrowsingAPI(
            playlistResults: [], trackResults: [:], savedTrackStatusesHandler: { ids in ids.map { _ in false } })
        let hub = LikedSongsHub { $0 == .spotify ? api : nil }
        let manager = makeManager()
        let playback = makePlayback()
        playback.setConnectionState(.ready(deviceID: "local-device"))
        manager.bindCurrentSongLike(hub: hub, playback: playback)
        var clicks = 0
        let listening = manager.likeRequests.sink { clicks += 1 }
        defer { listening.cancel() }

        func assertOff(_ why: String) async {
            await AppKitTestSupport.settle()
            XCTAssertNil(manager.currentSongLike, why)
            XCTAssertNil(likeItem(manager), "\(why): not in the palette")
            XCTAssertFalse(manager.handleKeyEvent(optionShiftB()), "\(why): ⌥⇧B goes on to the app")
            manager.execute(commandID: CommandPaletteCommandID.toggleLikeCurrentSong)
            XCTAssertEqual(clicks, 0, "\(why): nothing clicked")
        }

        await assertOff("nothing playing")

        playback.setConnectionState(.playing(song("spotify:episode:e1")))
        await AppKitTestSupport.settle()
        await assertOff("an episode can't be liked")

        // The song is known liked once someone asked: then the item is on.
        await hub.refresh(LikedSongsHub.Key(service: .spotify, id: "t1"))
        playback.setConnectionState(.playing(song("spotify:track:t1")))
        await AppKitTestSupport.settle()
        XCTAssertEqual(manager.currentSongLike, false)

        // The other service's music is what you hear and nothing plays here: the bar shows its
        // song without a heart.
        playback.setConnectionState(.paused(song("spotify:track:t1")))
        playback.isOtherServiceHeard = true
        await assertOff("the other service is heard")

        manager.bindCurrentSongLike(hub: nil, playback: playback)
        playback.isOtherServiceHeard = false
        await assertOff("no Liked Songs here")
    }

    /// ⌥⇧B types its character in search or a playlist name: the song isn't liked behind your back
    /// and the menu item, which AppKit would match before the field, never sees the key.
    func testOptionShiftBTypesInATextFieldInsteadOfLiking() async {
        let api = MockBrowsingAPI(
            playlistResults: [], trackResults: [:], savedTrackStatusesHandler: { ids in ids.map { _ in false } })
        let hub = LikedSongsHub { $0 == .spotify ? api : nil }
        let manager = makeManager()
        let playback = makePlayback()
        playback.setConnectionState(.playing(song("spotify:track:t1")))
        await hub.refresh(LikedSongsHub.Key(service: .spotify, id: "t1"))
        manager.bindCurrentSongLike(hub: hub, playback: playback)
        let ready = await AppKitTestSupport.settle(until: { manager.currentSongLike == false })
        XCTAssertTrue(ready, "Like is on")
        var clicks = 0
        let listening = manager.likeRequests.sink { clicks += 1 }
        defer { listening.cancel() }

        AppKitTestSupport.activateAppIfNeeded()
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 180, height: 22))
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 60))
        container.addSubview(field)
        let window = KeyOffscreenTestWindow(
            contentRect: container.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        window.orderFrontRegardless()
        windows.append(window)
        XCTAssertTrue(AppKitTestSupport.makeFirstResponder(field, in: window))

        let typed = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.option, .shift], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "ı", charactersIgnoringModifiers: "B",
            isARepeat: false, keyCode: 11)!
        XCTAssertTrue(manager.handleKeyEvent(typed), "the field takes the key, so the menu never sees it")
        XCTAssertEqual(field.stringValue, "ı", "the character is typed")
        XCTAssertEqual(clicks, 0, "the song isn't liked")

        // Outside a text field the same key likes the song.
        XCTAssertTrue(window.makeFirstResponder(container))
        XCTAssertTrue(manager.handleKeyEvent(typed))
        XCTAssertEqual(clicks, 1)
    }

    /// ⌥⇧B is Like's default, and it can be changed like every other shortcut.
    func testLikeIsAChangeableShortcut() throws {
        let spec = try XCTUnwrap(
            CommandPaletteCommandCatalog.bindable.first {
                $0.commandID == CommandPaletteCommandID.toggleLikeCurrentSong
            })
        XCTAssertEqual(spec.defaultKeystroke, "alt-shift-b")
        XCTAssertTrue(
            SpotiglassSettingsStore.defaultKeybinds().contains {
                $0.command == CommandPaletteCommandID.toggleLikeCurrentSong
            })
        XCTAssertNil(
            CommandPaletteReservedShortcuts.reservingMenuTitleKey(for: try CommandShortcut(keystroke: "alt-shift-b")),
            "no menu item owns the chord already")
    }
}
