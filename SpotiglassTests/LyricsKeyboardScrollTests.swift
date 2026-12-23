import AppKit
import Combine
import SwiftUI
import XCTest

@testable import Spotiglass

/// #1365: ↑, ↓, Page Up, Page Down, Home and End scroll the open lyrics. The keys are the
/// keyboard's own, sent to the window; the lyrics are the main window's, in their focus container.
@MainActor
final class LyricsKeyboardScrollTests: XCTestCase {
    override func tearDown() {
        LyricsScrollTrace.events = nil
        LyricsScrollTrace.clock = nil
        ImmersiveLyricsViewModel.resetSharedStateForTesting()
        super.tearDown()
    }

    func testTheKeysScrollTheOpenLyrics() async throws {
        let lyrics = try await openLyrics()
        defer { lyrics.close() }
        let listHasTheKeyboard = await AppKitTestSupport.settle(until: {
            lyrics.container.hasKeyboardFocus && lyrics.window.firstResponder !== lyrics.container
        })
        XCTAssertTrue(listHasTheKeyboard, "the lyrics list never got the keyboard")
        try await assertTheKeysScroll(lyrics)
    }

    /// Closed and opened again before a frame, the list never sees the close: the keyboard stays
    /// on the container around it.
    func testTheKeysScrollLyricsOpenedAgainAtOnce() async throws {
        let lyrics = try await openLyrics()
        defer { lyrics.close() }
        lyrics.show(false)
        lyrics.show(true)
        try await assertTheKeysScroll(lyrics)
    }

    func testTheKeysScrollLyricsOpenedAgainWhileTheyFadeOut() async throws {
        let lyrics = try await openLyrics()
        defer { lyrics.close() }
        LyricsScrollTrace.events = []
        lyrics.show(false)
        let closed = await AppKitTestSupport.settle(until: { LyricsScrollTrace.events?.contains("closed") == true })
        XCTAssertTrue(closed, "the list never took in the close")
        lyrics.show(true)
        let opened = await AppKitTestSupport.settle(until: { LyricsScrollTrace.events?.contains("opened") == true })
        XCTAssertTrue(opened, "the list never took in the open")
        try await assertTheKeysScroll(lyrics)
    }

    /// A held key goes on from where the last press is heading, not from wherever the glide is.
    func testPressesDuringAGlideAddUp() async throws {
        let lyrics = try await openLyrics()
        defer { lyrics.close() }
        let start = lyrics.top
        for _ in 0..<4 { try lyrics.press(.up) }
        await assertScrolls(lyrics, "four presses of ↑") {
            abs($0 - (start - 4 * ImmersiveLyricsLayout.keyScrollStep)) < 1
        }
    }

    /// AppKit can offer a key to the views as a key equivalent before it is a key press.
    func testAKeyOfferedAsAKeyEquivalentScrollsToo() async throws {
        let lyrics = try await openLyrics()
        defer { lyrics.close() }
        XCTAssertTrue(lyrics.window.performKeyEquivalent(with: try lyrics.event(.home, down: true)))
        await assertScrolls(lyrics, "Home") { abs($0) < 1 }
    }

    func testAKeyWithAModifierIsAShortcutNotAScroll() throws {
        for modifier: NSEvent.ModifierFlags in [.command, .option, .control, .shift] {
            let event = try XCTUnwrap(
                InteractionLatencyProbe.keyEvent(code: Key.up.rawValue, modifier, arrow: true, keyDown: true))
            XCTAssertNil(LyricsScrollKey(event))
        }
    }

    // MARK: - Helpers

    fileprivate enum Key: UInt16 {
        case up = 126
        case down = 125
        case pageUp = 116
        case pageDown = 121
        case home = 115
        case end = 119
    }

    private func openLyrics() async throws -> HostedLyrics {
        // A clock that stands still: the lyrics don't go back to the current line by themselves,
        // however slow the machine is between a key and its check.
        LyricsScrollTrace.clock = ManualPlaybackClock()
        let lyrics = try await HostedLyrics()
        lyrics.show(true)
        let ready = await AppKitTestSupport.settle(until: { lyrics.top > 0 && lyrics.container.hasKeyboardFocus })
        XCTAssertTrue(ready, "the lyrics never opened on the current line with the keyboard")
        await AppKitTestSupport.settle(passes: 5)
        return lyrics
    }

    private func assertTheKeysScroll(
        _ lyrics: HostedLyrics, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let ready = await AppKitTestSupport.settle(until: { lyrics.top > 0 && lyrics.container.hasKeyboardFocus })
        XCTAssertTrue(ready, "the keyboard isn't in the lyrics", file: file, line: line)
        await AppKitTestSupport.settle(passes: 5)
        LyricsScrollTrace.events = []
        let step = ImmersiveLyricsLayout.keyScrollStep

        var start = lyrics.top
        try lyrics.press(.up)
        await assertScrolls(lyrics, "↑", file: file, line: line) { abs($0 - (start - step)) < 1 }
        // What shows "Return to current line".
        XCTAssertEqual(
            LyricsScrollTrace.events?.contains("left where scrolled"), true,
            "the lyrics still follow the song after ↑", file: file, line: line)

        start = lyrics.top
        try lyrics.press(.down)
        await assertScrolls(lyrics, "↓", file: file, line: line) { abs($0 - (start + step)) < 1 }
        start = lyrics.top
        try lyrics.press(.pageUp)
        await assertScrolls(lyrics, "Page Up", file: file, line: line) { $0 < start - 3 * step }
        try lyrics.press(.home)
        await assertScrolls(lyrics, "Home", file: file, line: line) { abs($0) < 1 }
        try lyrics.press(.pageDown)
        await assertScrolls(lyrics, "Page Down", file: file, line: line) { $0 > 3 * step }
        try lyrics.press(.end)
        await assertScrolls(lyrics, "End", file: file, line: line) { abs($0 - lyrics.lastTop) < 1 }
        XCTAssertEqual(
            LyricsScrollTrace.events?.contains("follows the song"), false,
            "the lyrics went back to the current line", file: file, line: line)
    }

    private func assertScrolls(
        _ lyrics: HostedLyrics, _ key: String, file: StaticString = #filePath, line: UInt = #line,
        to arrived: (CGFloat) -> Bool
    ) async {
        let scrolled = await AppKitTestSupport.settle(until: { arrived(lyrics.top) }, timeout: 10)
        XCTAssertTrue(
            scrolled, "\(key) left the lyrics at \(lyrics.top): \(LyricsScrollTrace.events ?? [])",
            file: file, line: line)
    }
}

/// The main window's lyrics on line 30 of 60 of a paused song, in their focus container.
@MainActor
private final class HostedLyrics {
    let window: NSWindow
    let container: LyricsOverlayFocusContainerView<AnyView>
    private let content: (Bool) -> AnyView

    init() async throws {
        let keymapURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyrics-keys-\(UUID().uuidString).json")
        let settings = try ViewTestHost.makeSettingsStore()
        let api = MockPlaybackAPI()
        let playback = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: api, webCommander: MockWebPlaybackCommander()))
        let queue = QueueViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: api),
            playbackSession: playback,
            pollIntervalNanoseconds: 60_000_000_000
        )
        let track = PlaybackNowPlaying(
            name: "Title", artists: ["Artist"], albumName: "Album", albumID: "album-1", albumArtURL: nil,
            durationMilliseconds: 180_000, positionMilliseconds: 90_500,
            uri: "spotify:track:keys-\(UUID().uuidString)")
        playback.handle(.ready(deviceID: "device-1"))
        playback.handle(.stateChanged(track, isPaused: true, nextTracks: []))
        let lines = (0..<60).map { SyncedLyricLine(id: $0, startTimeMs: $0 * 3_000, words: "Line \($0)") }
        let model = ImmersiveLyricsViewModel { _ in .synced(lines) }
        await model.load(track: track)
        let probe = LyricsKeyboardFocusProbe()
        content = { showing in
            AnyView(
                LyricsOverlayContent(
                    isShowing: showing,
                    onScreenPlayer: playback,
                    queueViewModel: queue,
                    lyricsModel: model,
                    navigateToArtist: { _ in },
                    navigateToAlbum: { _, _, _ in },
                    onDismiss: {}
                )
                .environmentObject(settings)
                .environment(\.lyricsKeyboardFocus, probe))
        }
        container = LyricsOverlayFocusContainerView(
            content: content(false), isActive: false,
            keymapStore: CommandPaletteKeymapStore(fileURL: keymapURL), keyboardFocus: probe)
        let size = NSRect(x: 0, y: 0, width: 960, height: 640)
        window = KeyOffscreenTestWindow(
            contentRect: size, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = NSView(frame: size)
        window.contentView = root
        container.frame = root.bounds
        root.addSubview(container)
        window.orderFront(nil)
        await AppKitTestSupport.settle()
    }

    func show(_ showing: Bool) {
        container.updateContent(content(showing))
        container.setActive(showing)
    }

    func close() {
        container.deactivate()
        AppKitTestSupport.closeWindowSafely(window)
    }

    /// The lyrics list: the tallest scroll view, next to the one of the song's details.
    private var list: NSScrollView? {
        func find(_ view: NSView) -> [NSScrollView] {
            ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(find)
        }
        return find(container).max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
    }

    var top: CGFloat { list?.contentView.bounds.minY ?? 0 }
    /// Where the list is at its end.
    var lastTop: CGFloat {
        guard let list, let lines = list.documentView else { return 0 }
        return lines.frame.height - list.contentView.bounds.height
    }

    func press(_ key: LyricsKeyboardScrollTests.Key) throws {
        window.sendEvent(try event(key, down: true))
        window.sendEvent(try event(key, down: false))
    }

    /// The keyboard's own key, addressed to this window.
    func event(_ key: LyricsKeyboardScrollTests.Key, down: Bool) throws -> NSEvent {
        let pressed = try XCTUnwrap(
            InteractionLatencyProbe.keyEvent(code: key.rawValue, [], arrow: true, keyDown: down))
        return try XCTUnwrap(
            NSEvent.keyEvent(
                with: pressed.type, location: .zero, modifierFlags: pressed.modifierFlags,
                timestamp: pressed.timestamp, windowNumber: window.windowNumber, context: nil,
                characters: pressed.characters ?? "",
                charactersIgnoringModifiers: pressed.charactersIgnoringModifiers ?? "",
                isARepeat: false, keyCode: key.rawValue))
    }
}
