import AppKit
import SwiftUI
import XCTest

@testable import Spotiglass

/// The heart beside the playing song as it shows in a window (#982): what it says, what a click
/// does, and when it doesn't show at all.
@MainActor
final class NowPlayingLikeButtonTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() async throws {
        for window in windows { AppKitTestSupport.closeWindowSafely(window) }
        windows = []
        try await super.tearDown()
    }

    private func playing(_ uri: String) -> PlaybackNowPlaying {
        PlaybackNowPlaying(
            name: "Midnight City", artists: ["M83"], albumName: "Hurry Up, We're Dreaming", albumID: "a1",
            albumArtURL: nil, durationMilliseconds: 243_000, positionMilliseconds: 12_000, uri: uri)
    }

    /// The heart in a window of its own, as the player bar (or the pop-out) shows it.
    private func show(
        _ uri: String, service: MusicService = .spotify, hub: LikedSongsHub?,
        placement: NowPlayingLikeButton.Placement = .playerBar,
        announce: @escaping @MainActor (String) -> Void = { _ in }
    ) -> NSWindow {
        host(
            NowPlayingLikeButton(service: service, playing: playing(uri), placement: placement)
                .environment(\.likedSongsHub, hub)
                .environment(\.likedSongsAnnouncer, announce),
            size: CGSize(width: 120, height: 80))
    }

    private func host(_ view: some View, size: CGSize) -> NSWindow {
        AppKitTestSupport.activateAppIfNeeded()
        let window = KeyOffscreenTestWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderFrontRegardless()
        windows.append(window)
        return window
    }

    private func heart(in window: NSWindow) -> NSButton? {
        func buttons(in view: NSView) -> [NSButton] {
            ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap(buttons(in:))
        }
        let labels = [true, false].map { NowPlayingLikeButton.accessibilityLabel(isLiked: $0) }
        return window.contentView.flatMap { buttons(in: $0) }?.first {
            labels.contains($0.accessibilityLabel() ?? "")
        }
    }

    private func label(isLiked: Bool) -> String {
        NowPlayingLikeButton.accessibilityLabel(isLiked: isLiked)
    }

    /// A click on the empty heart likes the song: it says so at once and asks Spotify to save it,
    /// with the playing song handed over as the row to show.
    func testAClickLikesThePlayingSong() async throws {
        let api = MockBrowsingAPI(
            playlistResults: [], trackResults: [:], savedTrackStatusesHandler: { ids in ids.map { _ in false } })
        let hub = LikedSongsHub { $0 == .spotify ? api : nil }
        let window = show("spotify:track:t1", hub: hub)

        let ready = await AppKitTestSupport.settle(until: {
            self.heart(in: window)?.accessibilityLabel() == self.label(isLiked: false)
                && self.heart(in: window)?.isEnabled == true
        })
        XCTAssertTrue(ready, "the heart showed what the lookup said")
        XCTAssertEqual(heart(in: window)?.toolTip, label(isLiked: false), "hovering says what a click does")

        try XCTUnwrap(heart(in: window)).performClick(nil)
        let liked = await AppKitTestSupport.settle(until: {
            api.saveTracksCalls == [["t1"]] && self.heart(in: window)?.accessibilityLabel() == self.label(isLiked: true)
        })
        XCTAssertTrue(liked, "the heart filled and the save went out")
    }

    /// The heart as VoiceOver and the accessibility interface reach it (#1053): the elements in
    /// the window's published accessibility tree with the heart's label, read through the same
    /// API VoiceOver uses. `nil` where the test host has no accessibility API at all.
    private func accessibleHearts(in window: NSWindow) -> [AXUIElement]? {
        func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
        }
        let application = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        guard let windows = attribute(application, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        guard let root = windows.first(where: { attribute($0, kAXTitleAttribute) as? String == window.title })
        else { return [] }
        let labels = [true, false].map { NowPlayingLikeButton.accessibilityLabel(isLiked: $0) }
        var found: [AXUIElement] = []
        var queue = [root]
        while !queue.isEmpty {
            let element = queue.removeFirst()
            if let label = attribute(element, kAXDescriptionAttribute) as? String, labels.contains(label) {
                found.append(element)
            }
            queue += attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }
        return found
    }

    private func axLabel(_ element: AXUIElement?) -> String? {
        var value: CFTypeRef?
        guard let element,
            AXUIElementCopyAttributeValue(element, kAXDescriptionAttribute as CFString, &value) == .success
        else { return nil }
        return value as? String
    }

    /// VoiceOver reaches the heart as one button with a press action, and pressing it there likes
    /// and unlikes the song, in Spotify and in Apple Music (#1053: the element had the label and
    /// the button role but no action, so VoiceOver couldn't activate it).
    func testVoiceOverCanPressTheHeart() async throws {
        for service in [MusicService.spotify, .appleMusic] {
            let api = MockBrowsingAPI(
                playlistResults: [], trackResults: [:], savedTrackStatusesHandler: { ids in ids.map { _ in false } })
            let hub = LikedSongsHub { $0 == service ? api : nil }
            let uri = service == .spotify ? "spotify:track:t1" : "applemusic:song:t1"
            var said: [String] = []
            let window = show(uri, service: service, hub: hub, announce: { said.append($0) })
            window.title = "AXTestHeart-\(service)"
            await AppKitTestSupport.settle()
            guard accessibleHearts(in: window) != nil else {
                throw XCTSkip("The test host has no accessibility API in this environment.")
            }
            let ready = await AppKitTestSupport.settle(until: {
                self.heart(in: window)?.isEnabled == true
                    && self.accessibleHearts(in: window).map { $0.map(self.axLabel) } == [self.label(isLiked: false)]
            })
            XCTAssertTrue(
                ready, "\(service): VoiceOver finds one heart, ready to like; got \(accessibleHearts(in: window) ?? [])"
            )

            let heart = try XCTUnwrap(accessibleHearts(in: window)?.first)
            var role: CFTypeRef?
            AXUIElementCopyAttributeValue(heart, kAXRoleAttribute as CFString, &role)
            XCTAssertEqual(role as? String, kAXButtonRole, "\(service): it reads as a button")
            var actions: CFArray?
            AXUIElementCopyActionNames(heart, &actions)
            XCTAssertEqual(
                (actions as? [String])?.contains(kAXPressAction), true, "\(service): it offers the press action")

            XCTAssertEqual(AXUIElementPerformAction(heart, kAXPressAction as CFString), .success)
            let liked = await AppKitTestSupport.settle(until: {
                api.saveTracksCalls == [["t1"]]
                    && self.accessibleHearts(in: window).map { $0.map(self.axLabel) } == [self.label(isLiked: true)]
            })
            XCTAssertTrue(liked, "\(service): the press liked the song and the heart now says Remove")
            let heardAdded = await AppKitTestSupport.settle(until: {
                said == [SpotiglassL10n.string("nowPlaying.like.announce.added")]
            })
            XCTAssertTrue(heardAdded, "\(service): VoiceOver hears it was added; heard \(said)")

            let again = try XCTUnwrap(accessibleHearts(in: window)?.first)
            XCTAssertEqual(AXUIElementPerformAction(again, kAXPressAction as CFString), .success)
            let unliked = await AppKitTestSupport.settle(until: {
                api.removeSavedTracksCalls == [["t1"]]
                    && self.accessibleHearts(in: window).map { $0.map(self.axLabel) } == [self.label(isLiked: false)]
            })
            XCTAssertTrue(unliked, "\(service): a second press unliked it")
            let heardRemoved = await AppKitTestSupport.settle(until: {
                said.last == SpotiglassL10n.string("nowPlaying.like.announce.removed")
            })
            XCTAssertTrue(heardRemoved, "\(service): VoiceOver hears it was removed; heard \(said)")
        }
    }

    /// Apple Music asks before a removal: a press from VoiceOver opens the question, nothing is
    /// removed or said until Remove, and then VoiceOver hears it was removed (#1053).
    func testVoiceOverRemovesAnAppleMusicSongAfterTheQuestion() async throws {
        let api = MockBrowsingAPI(
            playlistResults: [], trackResults: [:], savedTrackStatusesHandler: { ids in ids.map { _ in true } },
            supportedLibraryEdits: [.confirmLibraryRemoval])
        let hub = LikedSongsHub { _ in api }
        var said: [String] = []
        let window = show("applemusic:song:1440", service: .appleMusic, hub: hub, announce: { said.append($0) })
        window.title = "AXTestHeart-confirm"
        await AppKitTestSupport.settle()
        guard accessibleHearts(in: window) != nil else {
            throw XCTSkip("The test host has no accessibility API in this environment.")
        }
        let ready = await AppKitTestSupport.settle(until: {
            self.accessibleHearts(in: window).map { $0.map(self.axLabel) } == [self.label(isLiked: true)]
        })
        XCTAssertTrue(ready, "VoiceOver finds the full heart")

        let heart = try XCTUnwrap(accessibleHearts(in: window)?.first)
        XCTAssertEqual(AXUIElementPerformAction(heart, kAXPressAction as CFString), .success)
        let asked = await AppKitTestSupport.settle(until: { window.attachedSheet != nil })
        XCTAssertTrue(asked, "the press asks first")
        XCTAssertEqual(api.removeSavedTracksCalls, [], "nothing removed before Remove")
        XCTAssertEqual(said, [], "nothing said before Remove")

        let sheet = try XCTUnwrap(window.attachedSheet)
        func buttons(in view: NSView) -> [NSButton] {
            ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap(buttons(in:))
        }
        let remove = try XCTUnwrap(
            sheet.contentView.flatMap { buttons(in: $0) }?.first {
                $0.title == SpotiglassL10n.string("libraryRemoval.confirm.remove")
            })
        remove.performClick(nil)
        let removed = await AppKitTestSupport.settle(until: {
            api.removeSavedTracksCalls == [["1440"]]
                && said == [SpotiglassL10n.string("nowPlaying.like.announce.removed")]
        })
        XCTAssertTrue(removed, "Remove removes it and VoiceOver hears so; heard \(said)")
    }

    /// After a click went through VoiceOver hears the new state; a click that changed nothing
    /// (it failed, or the state is unknown) says nothing here, its note at the heart does.
    func testTheHeartAnnouncesTheNewState() {
        XCTAssertEqual(
            NowPlayingLikeButton.announcement(wasLiked: false, isLiked: true),
            SpotiglassL10n.string("nowPlaying.like.announce.added"))
        XCTAssertEqual(
            NowPlayingLikeButton.announcement(wasLiked: true, isLiked: false),
            SpotiglassL10n.string("nowPlaying.like.announce.removed"))
        XCTAssertNil(NowPlayingLikeButton.announcement(wasLiked: false, isLiked: false))
        XCTAssertNil(NowPlayingLikeButton.announcement(wasLiked: nil, isLiked: true))
    }

    /// In the pop-out, on the dimmed artwork, the heart works the same.
    func testThePopOutsHeartUnlikes() async throws {
        let api = MockBrowsingAPI(
            playlistResults: [], trackResults: [:], savedTrackStatusesHandler: { ids in ids.map { _ in true } })
        let hub = LikedSongsHub { $0 == .spotify ? api : nil }
        let window = show("spotify:track:t1", hub: hub, placement: .artwork)
        let ready = await AppKitTestSupport.settle(until: {
            self.heart(in: window)?.accessibilityLabel() == self.label(isLiked: true)
        })
        XCTAssertTrue(ready)

        try XCTUnwrap(heart(in: window)).performClick(nil)
        let unliked = await AppKitTestSupport.settle(until: { api.removeSavedTracksCalls == [["t1"]] })
        XCTAssertTrue(unliked, "Spotify removes without asking")
    }

    /// An episode, a local file, or a window without the app's Liked Songs state: no heart in the
    /// pop-out. The player bar keeps a greyed heart that does nothing in its place (#976).
    func testNoHeartForWhatCantBeLiked() async {
        let api = MockBrowsingAPI(playlistResults: [], trackResults: [:])
        let hub = LikedSongsHub { $0 == .spotify ? api : nil }
        let episode = show("spotify:episode:e1", hub: hub, placement: .artwork)
        let noHub = show("spotify:track:t1", hub: nil)
        let unsupported = show("applemusic:song:1440", service: .appleMusic, hub: hub)
        let barEpisode = show("spotify:episode:e1", hub: hub)
        await AppKitTestSupport.settle()

        XCTAssertNil(heart(in: episode))
        XCTAssertNil(heart(in: noHub))
        XCTAssertNil(heart(in: unsupported))
        let off = heart(in: barEpisode)
        XCTAssertNotNil(off, "the bar's heart keeps its place")
        XCTAssertEqual(off?.isEnabled, false)
        XCTAssertEqual(api.savedTrackStatusesCalls, [], "nothing to ask about an episode")
    }

    /// Unliking an Apple Music song removes it from the library and every playlist: the heart
    /// asks first, as the song menu does, and removes it only after Remove.
    func testUnlikingAnAppleMusicSongAsksFirst() async throws {
        for placement in [NowPlayingLikeButton.Placement.playerBar, .artwork] {
            try await unlikeAsksFirst(placement)
        }
    }

    private func unlikeAsksFirst(_ placement: NowPlayingLikeButton.Placement) async throws {
        let api = MockBrowsingAPI(
            playlistResults: [], trackResults: [:], savedTrackStatusesHandler: { ids in ids.map { _ in true } },
            supportedLibraryEdits: [.confirmLibraryRemoval])
        let hub = LikedSongsHub { _ in api }
        let window = show("applemusic:song:1440", service: .appleMusic, hub: hub, placement: placement)
        let ready = await AppKitTestSupport.settle(until: {
            self.heart(in: window)?.accessibilityLabel() == self.label(isLiked: true)
        })
        XCTAssertTrue(ready)

        try XCTUnwrap(heart(in: window)).performClick(nil)
        let asked = await AppKitTestSupport.settle(until: { window.attachedSheet != nil })
        XCTAssertTrue(asked, "the removal asks first")
        XCTAssertEqual(api.removeSavedTracksCalls, [], "nothing removed before Remove")
        XCTAssertEqual(hub.isLiked(LikedSongsHub.Key(service: .appleMusic, id: "1440")), true)
        XCTAssertEqual(
            heart(in: window)?.accessibilityLabel(), label(isLiked: true), "the heart stays full while it asks")

        let sheet = try XCTUnwrap(window.attachedSheet)
        func buttons(in view: NSView) -> [NSButton] {
            ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap(buttons(in:))
        }
        let remove = try XCTUnwrap(
            sheet.contentView.flatMap { buttons(in: $0) }?.first {
                $0.title == SpotiglassL10n.string("libraryRemoval.confirm.remove")
            })
        remove.performClick(nil)
        let removed = await AppKitTestSupport.settle(until: { api.removeSavedTracksCalls == [["1440"]] })
        XCTAssertTrue(removed, "Remove removes it")
    }

    /// Remove asked in the bar and in the pop-out at once: the first Remove takes the song out,
    /// and the second, confirmed after that, leaves it out instead of liking it again (#1003).
    func testASecondConfirmedRemoveDoesntLikeTheSongAgain() async throws {
        let api = MockBrowsingAPI(
            playlistResults: [], trackResults: [:], savedTrackStatusesHandler: { ids in ids.map { _ in true } },
            supportedLibraryEdits: [.confirmLibraryRemoval])
        let hub = LikedSongsHub { _ in api }
        let bar = show("applemusic:song:1440", service: .appleMusic, hub: hub, placement: .playerBar)
        let popOut = show("applemusic:song:1440", service: .appleMusic, hub: hub, placement: .artwork)
        let ready = await AppKitTestSupport.settle(until: {
            [bar, popOut].allSatisfy { self.heart(in: $0)?.accessibilityLabel() == self.label(isLiked: true) }
        })
        XCTAssertTrue(ready)

        for window in [bar, popOut] { try XCTUnwrap(heart(in: window)).performClick(nil) }
        let asked = await AppKitTestSupport.settle(until: { bar.attachedSheet != nil && popOut.attachedSheet != nil })
        XCTAssertTrue(asked, "both hearts ask")

        func remove(in window: NSWindow) throws -> NSButton {
            func buttons(in view: NSView) -> [NSButton] {
                ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap(buttons(in:))
            }
            return try XCTUnwrap(
                window.attachedSheet?.contentView.flatMap { buttons(in: $0) }?.first {
                    $0.title == SpotiglassL10n.string("libraryRemoval.confirm.remove")
                })
        }
        try remove(in: popOut).performClick(nil)
        let removed = await AppKitTestSupport.settle(until: {
            api.removeSavedTracksCalls == [["1440"]]
                && self.heart(in: bar)?.accessibilityLabel() == self.label(isLiked: false)
        })
        XCTAssertTrue(removed, "the pop-out's Remove took it out, and the bar's heart emptied")

        try remove(in: bar).performClick(nil)
        await AppKitTestSupport.settle()
        XCTAssertEqual(api.saveTracksCalls, [], "the bar's Remove didn't like it again")
        XCTAssertEqual(api.removeSavedTracksCalls, [["1440"]], "nor removed it a second time")
        XCTAssertEqual(hub.isLiked(LikedSongsHub.Key(service: .appleMusic, id: "1440")), false)
    }

    /// A failed like: the heart goes back, and its note says why.
    func testAFailedLikeShowsWhyAtTheHeart() async throws {
        let api = MockBrowsingAPI(
            playlistResults: [], trackResults: [:],
            saveTracksHandler: { _ in throw URLError(.notConnectedToInternet) },
            savedTrackStatusesHandler: { ids in ids.map { _ in false } })
        let hub = LikedSongsHub { $0 == .spotify ? api : nil }
        let window = show("spotify:track:t1", hub: hub)
        let ready = await AppKitTestSupport.settle(until: { self.heart(in: window)?.isEnabled == true })
        XCTAssertTrue(ready)

        try XCTUnwrap(heart(in: window)).performClick(nil)
        let failed = await AppKitTestSupport.settle(until: { hub.failure != nil })
        XCTAssertTrue(failed)
        await AppKitTestSupport.settle()
        XCTAssertEqual(heart(in: window)?.accessibilityLabel(), label(isLiked: false), "the heart went back")

        let failure = try XCTUnwrap(hub.failure)
        let note = NSHostingView(rootView: NowPlayingLikeFailureNote(failure: failure))
        XCTAssertGreaterThan(note.fittingSize.height, 0, "the note has its title and reason")
        hub.dismissFailure()
        XCTAssertNil(hub.failure)
    }

    /// The player bar's heart and the pop-out's are one heart on one state (#1003): a click in the
    /// real player bar fills the pop-out's at once, a click in the pop-out empties the bar's, the
    /// song is looked up once for both, and each click goes out once.
    ///
    /// No step waits on the wall clock (#1042): the player's timers run on a clock only the test
    /// moves, each step waits for the signal the step before it gives (the lookup, the save held
    /// at the gate, the hub's edit), and a step whose signal never comes ends the test there,
    /// with the held save let go, instead of every later step waiting out its own time too.
    func testThePlayerBarAndThePopOutShowOneHeart() async throws {
        let (gate, open) = AsyncStream<Void>.makeStream()
        addTeardownBlock { open.finish() }
        let api = MockBrowsingAPI(
            playlistResults: [], trackResults: [:],
            saveTracksHandler: { _ in
                for await _ in gate { break }
            },
            savedTrackStatusesHandler: { ids in ids.map { _ in false } })
        let hub = LikedSongsHub { $0 == .spotify ? api : nil }
        let key = LikedSongsHub.Key(service: .spotify, id: "t1")
        let playback = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: MockPlaybackAPI(), webCommander: MockWebPlaybackCommander()),
            clock: ManualPlaybackClock())
        playback.handle(.ready(deviceID: "device-1"))
        playback.handle(.stateChanged(playing("spotify:track:t1"), isPaused: false, nextTracks: []))
        let bar = host(
            PlaybackControlsView(viewModel: playback, isLyricsPresented: .constant(false), openArtist: { _ in })
                .environment(\.likedSongsHub, hub),
            size: CGSize(width: 900, height: 160))
        let popOut = show("spotify:track:t1", hub: hub, placement: .artwork)

        try await step("both hearts show the lookup's answer") {
            [bar, popOut].allSatisfy {
                self.heart(in: $0)?.isEnabled == true
                    && self.heart(in: $0)?.accessibilityLabel() == self.label(isLiked: false)
            }
        }
        XCTAssertEqual(api.savedTrackStatusesCalls, [["t1"]], "one lookup answers both")

        try XCTUnwrap(heart(in: bar)).performClick(nil)
        try await step("the bar's click reached Spotify, which holds the save") {
            api.saveTracksCalls == [["t1"]] && hub.isEditing(key)
        }
        try await step("the bar's like filled the pop-out's heart before Spotify answered") {
            self.heart(in: popOut)?.accessibilityLabel() == self.label(isLiked: true)
        }
        open.yield()
        open.finish()
        try await step("the like went out") { !hub.isEditing(key) }

        try XCTUnwrap(heart(in: popOut)).performClick(nil)
        try await step("the pop-out's unlike emptied the bar's heart") {
            api.removeSavedTracksCalls == [["t1"]]
                && self.heart(in: bar)?.accessibilityLabel() == self.label(isLiked: false)
        }
        XCTAssertEqual(api.saveTracksCalls, [["t1"]], "each click went out once")
    }

    /// Waits for `signal`; when it doesn't come, the test fails here and stops (#1042).
    private func step(_ what: String, until signal: () -> Bool) async throws {
        guard await AppKitTestSupport.settle(until: signal) else { throw StepFailed(what: what) }
    }

    private struct StepFailed: Error, CustomStringConvertible {
        let what: String
        var description: String { "never happened: \(what)" }
    }
}
