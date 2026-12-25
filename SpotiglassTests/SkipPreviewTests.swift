import XCTest

@testable import Spotiglass

/// Next and previous name the new song at once, before Spotify answers (#687).
@MainActor
final class SkipPreviewTests: XCTestCase {
    private static func song(_ id: String, position: Int = 0) -> PlaybackNowPlaying {
        PlaybackNowPlaying(
            name: "Song \(id)",
            artists: ["Artist"],
            albumName: nil,
            albumID: nil,
            albumArtURL: nil,
            durationMilliseconds: 180_000,
            positionMilliseconds: position,
            uri: "spotify:track:\(id)"
        )
    }

    private struct Fixture {
        let session: PlaybackSessionViewModel
        let api: MockPlaybackAPI
        let clock: ManualPlaybackClock
    }

    /// A session playing song B with A before it and C, D after it, as Spotify's page reports.
    private func makeSession() -> Fixture {
        let api = MockPlaybackAPI()
        let clock = ManualPlaybackClock()
        let session = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: api, webCommander: MockWebPlaybackCommander()),
            clock: clock,
            skipCommandMinimumSpacing: .zero
        )
        session.handle(.ready(deviceID: "device-1"))
        session.handle(
            .stateChanged(
                Self.song("b", position: 40_000),
                isPaused: false,
                nextTracks: [Self.song("c"), Self.song("d")],
                previousTracks: [Self.song("a")]
            ))
        return Fixture(session: session, api: api, clock: clock)
    }

    private var shownURI: (PlaybackSessionViewModel) -> String? { { $0.currentNowPlaying?.uri } }

    /// Two seconds into B: a previous goes back a song instead of starting B again.
    private static func twoSecondsIn(_ session: PlaybackSessionViewModel) {
        session.handle(
            .stateChanged(
                song("b", position: 2_000),
                isPaused: false,
                nextTracks: [song("c"), song("d")],
                previousTracks: [song("a")]
            ))
    }

    // The real failure: the skip is on its way to Spotify (its request hasn't answered) and
    // Spotify's page still reports the old song. Before, the bar kept B the whole time.
    func testNextShowsTheNextSongBeforeSpotifyAnswersAndKeepsItThroughStaleReports() async {
        let fixture = makeSession()
        let started = AsyncSignal()
        let release = AsyncSignal()
        fixture.api.onNext = {
            started.signal()
            await release.wait()
        }

        let skip = Task { await fixture.session.next() }
        await started.wait()
        XCTAssertEqual(shownURI(fixture.session), "spotify:track:c")
        XCTAssertEqual(fixture.session.currentNowPlaying?.positionMilliseconds, 0)
        XCTAssertTrue(
            PlaylistBrowserPlaybackHelpers.isCurrentlyPlaying(connectionState: fixture.session.connectionState))

        // Spotify's page reports B again (its 4 s heartbeat, or a report sent before the skip).
        fixture.session.handle(
            .stateChanged(
                Self.song("b", position: 41_000),
                isPaused: false,
                nextTracks: [Self.song("c"), Self.song("d")],
                previousTracks: [Self.song("a")]
            ))
        XCTAssertEqual(
            shownURI(fixture.session), "spotify:track:c", "a report of the song the skip left must not put it back")

        release.signal()
        await skip.value
        // Spotify has it: its report settles the bar, position included.
        fixture.session.handle(
            .stateChanged(
                Self.song("c", position: 300),
                isPaused: false,
                nextTracks: [Self.song("d")],
                previousTracks: [Self.song("a"), Self.song("b")]
            ))
        XCTAssertEqual(shownURI(fixture.session), "spotify:track:c")
        XCTAssertEqual(fixture.session.currentNowPlaying?.positionMilliseconds, 300)
        XCTAssertNil(fixture.session.skipPreview)
        XCTAssertEqual(fixture.api.actions.filter { $0.hasPrefix("next:") }, ["next:device-1"])
    }

    func testPreviousShowsTheSongBeforeAtOnce() async {
        let fixture = makeSession()
        Self.twoSecondsIn(fixture.session)
        let started = AsyncSignal()
        let release = AsyncSignal()
        fixture.api.onPrevious = {
            started.signal()
            await release.wait()
        }

        let skip = Task { await fixture.session.previous() }
        await started.wait()
        XCTAssertEqual(shownURI(fixture.session), "spotify:track:a")
        release.signal()
        await skip.value
    }

    // The real failure (#707): on a busy machine more than a second of wall time passed between
    // the report 2 s in and the press, and previous started B again instead of going back to A.
    // Here the report's anchor is pushed 5 s into the past, as if the main thread had stalled
    // that long, while the session's clock hasn't moved: previous still goes back a song.
    func testPreviousGoesBackASongHoweverLateTheMainThreadGetsToIt() async throws {
        let fixture = makeSession()
        Self.twoSecondsIn(fixture.session)
        let anchor = try XCTUnwrap(fixture.session.progressAnchor)
        fixture.session.progressAnchor = PlaybackProgressAnchor(
            positionMilliseconds: anchor.positionMilliseconds,
            anchorDate: anchor.anchorDate.addingTimeInterval(-5),
            durationMilliseconds: anchor.durationMilliseconds,
            isAdvancing: anchor.isAdvancing
        )

        await fixture.session.previous()
        XCTAssertEqual(shownURI(fixture.session), "spotify:track:a")
        XCTAssertEqual(fixture.api.actions.filter { $0.hasPrefix("previous:") }, ["previous:device-1"])
    }

    // The time that counts is the session's clock: 2 s in plus 1.5 s on it is past the 3 s line,
    // so previous starts B again.
    func testPreviousStartsTheSongAgainOnceTheClockPassesTheLine() async {
        let fixture = makeSession()
        Self.twoSecondsIn(fixture.session)
        fixture.clock.advance(by: .milliseconds(1_500))

        await fixture.session.previous()
        XCTAssertEqual(shownURI(fixture.session), "spotify:track:b")
        XCTAssertEqual(fixture.session.currentNowPlaying?.positionMilliseconds, 0)
        XCTAssertEqual(fixture.session.skipPreview?.restartsSong, true)
    }

    // A previous 40 s into a song starts it again, as Spotify's own app does: the bar shows B
    // from its start at once. Before, it showed the song before until Spotify answered with B.
    func testAPreviousMidSongShowsTheSongFromItsStart() async {
        let fixture = makeSession()
        await fixture.session.previous()
        XCTAssertEqual(shownURI(fixture.session), "spotify:track:b")
        XCTAssertEqual(fixture.session.currentNowPlaying?.positionMilliseconds, 0)

        // A report sent before the press is still near 40 s: held back.
        fixture.session.handle(.stateChanged(Self.song("b", position: 41_000), isPaused: false, nextTracks: []))
        XCTAssertEqual(fixture.session.currentNowPlaying?.positionMilliseconds, 0)

        fixture.session.handle(.stateChanged(Self.song("b", position: 200), isPaused: false, nextTracks: []))
        XCTAssertEqual(shownURI(fixture.session), "spotify:track:b")
        XCTAssertEqual(fixture.session.currentNowPlaying?.positionMilliseconds, 200)
        XCTAssertNil(fixture.session.skipPreview)
        XCTAssertEqual(fixture.api.actions.filter { $0.hasPrefix("previous:") }, ["previous:device-1"])
    }

    // If Spotify goes back a song instead, its report of that song wins.
    func testAPreviousMidSongFollowsSpotifyGoingBackASong() async {
        let fixture = makeSession()
        await fixture.session.previous()

        fixture.session.handle(.stateChanged(Self.song("a", position: 100), isPaused: false, nextTracks: []))
        XCTAssertEqual(shownURI(fixture.session), "spotify:track:a")
        XCTAssertNil(fixture.session.skipPreview)
    }

    // A skip whose task is cancelled before its request goes out puts Spotify's song back.
    func testASkipThatNeverWentOutPutsTheSongBack() async {
        let fixture = makeSession()
        let skip = Task { await fixture.session.next() }
        skip.cancel()
        await skip.value

        XCTAssertEqual(shownURI(fixture.session), "spotify:track:b")
        XCTAssertNil(fixture.session.skipPreview)
        XCTAssertEqual(fixture.api.actions.filter { $0.hasPrefix("next:") }, [])
    }

    func testAPreviousAtTheStartOfASongStillHoldsItsOldReports() async {
        let fixture = makeSession()
        Self.twoSecondsIn(fixture.session)
        await fixture.session.previous()
        XCTAssertEqual(shownURI(fixture.session), "spotify:track:a")

        // Two seconds in, a previous goes back a song: B near the start is a report from before it.
        fixture.session.handle(.stateChanged(Self.song("b", position: 1_000), isPaused: false, nextTracks: []))
        XCTAssertEqual(shownURI(fixture.session), "spotify:track:a")
    }

    func testAPlayStartedMeanwhileEndsThePreview() async {
        let fixture = makeSession()
        await fixture.session.next()
        XCTAssertNotNil(fixture.session.skipPreview)

        await fixture.session.play(uri: "spotify:track:z")

        XCTAssertNil(fixture.session.skipPreview)
        XCTAssertNil(fixture.session.skipPreviewTimeoutTask)
    }

    func testANewSessionEndsThePreview() async {
        let fixture = makeSession()
        await fixture.session.next()
        XCTAssertNotNil(fixture.session.skipPreview)

        await fixture.session.disconnect()

        XCTAssertNil(fixture.session.skipPreview)
        XCTAssertNil(fixture.session.skipPreviewTimeoutTask)
        XCTAssertEqual(fixture.session.sdkPreviousTracks, [])
    }

    // The queue's Up next follows the bar: after a next it no longer starts with the song now
    // shown, and after a previous it starts with the song the previous left.
    func testUpNextFollowsTheSkipPreview() async {
        let fixture = makeSession()
        let spotifysList = ["c", "d", "e"].enumerated().map { index, id in
            QueueItem.from(playback: Self.song(id), id: "api:\(index)")
        }

        await fixture.session.next()
        XCTAssertEqual(
            QueueViewModel.upcoming(spotifysList, followingSkipPreview: fixture.session.skipPreview).map(\.uri),
            ["spotify:track:d", "spotify:track:e"]
        )

        let back = makeSession()
        Self.twoSecondsIn(back.session)
        await back.session.previous()
        XCTAssertEqual(
            QueueViewModel.upcoming(spotifysList, followingSkipPreview: back.session.skipPreview).map(\.uri),
            ["spotify:track:b", "spotify:track:c", "spotify:track:d", "spotify:track:e"]
        )

        // A song queued meanwhile leads Spotify's list: nothing is added in front of it twice.
        let queued = [QueueItem.from(playback: Self.song("q"), id: "api:q")] + spotifysList
        XCTAssertEqual(
            QueueViewModel.upcoming(queued, followingSkipPreview: back.session.skipPreview).map(\.uri),
            queued.map(\.uri)
        )
        XCTAssertEqual(QueueViewModel.upcoming(spotifysList, followingSkipPreview: nil), spotifysList)
    }

    // The real failure (#708): a playlist with A twice. After a previous the bar shows A, and
    // Spotify's list (still after B) has A's second copy further down. Before, Up next dropped
    // everything up to that copy and showed only F until Spotify reported the skip.
    func testUpNextKeepsItsSongsWhenThePlaylistHasTheShownSongTwice() async {
        let fixture = makeSession()
        let spotifysList = ["c", "d", "e", "a", "f"].enumerated().map { index, id in
            QueueItem.from(playback: Self.song(id), id: "api:\(index)")
        }

        Self.twoSecondsIn(fixture.session)
        await fixture.session.previous()
        XCTAssertEqual(shownURI(fixture.session), "spotify:track:a")
        XCTAssertEqual(
            QueueViewModel.upcoming(spotifysList, followingSkipPreview: fixture.session.skipPreview).map(\.uri),
            ["b", "c", "d", "e", "a", "f"].map { "spotify:track:\($0)" }
        )

        // Two nexts from B to D, with D twice in the list: only C and D, the songs the skips
        // moved past, leave its front.
        let ahead = makeSession()
        await ahead.session.next()
        ahead.session.clearPendingSkipCommand()
        await ahead.session.next()
        XCTAssertEqual(shownURI(ahead.session), "spotify:track:d")
        let withDTwice = ["c", "d", "e", "d", "f"].enumerated().map { index, id in
            QueueItem.from(playback: Self.song(id), id: "api:\(index)")
        }
        XCTAssertEqual(
            QueueViewModel.upcoming(withDTwice, followingSkipPreview: ahead.session.skipPreview).map(\.uri),
            ["e", "d", "f"].map { "spotify:track:\($0)" }
        )

        // Spotify has the first skip and its list starts after C: only D leaves the front.
        ahead.session.handle(.stateChanged(Self.song("c"), isPaused: false, nextTracks: [Self.song("d")]))
        XCTAssertEqual(shownURI(ahead.session), "spotify:track:d")
        XCTAssertEqual(
            QueueViewModel.upcoming(Array(withDTwice.dropFirst()), followingSkipPreview: ahead.session.skipPreview)
                .map(\.uri),
            ["e", "d", "f"].map { "spotify:track:\($0)" }
        )
    }

    func testSpotifyGoingToAnotherSongWinsOverTheGuess() async {
        let fixture = makeSession()
        await fixture.session.next()
        XCTAssertEqual(shownURI(fixture.session), "spotify:track:c")

        // The queue changed meanwhile (another device added a song): Spotify plays X.
        fixture.session.handle(.stateChanged(Self.song("x"), isPaused: false, nextTracks: []))
        XCTAssertEqual(shownURI(fixture.session), "spotify:track:x")
        XCTAssertNil(fixture.session.skipPreview)
    }

    func testTwoNextsBeforeSpotifyAnswersGoTwoSongsOn() async {
        let fixture = makeSession()
        await fixture.session.next()
        fixture.session.clearPendingSkipCommand()
        await fixture.session.next()
        XCTAssertEqual(shownURI(fixture.session), "spotify:track:d")

        // Spotify reports the first skip: C is one the skips moved past, so D stays.
        fixture.session.handle(.stateChanged(Self.song("c"), isPaused: false, nextTracks: [Self.song("d")]))
        XCTAssertEqual(shownURI(fixture.session), "spotify:track:d")
        fixture.session.handle(.stateChanged(Self.song("d"), isPaused: false, nextTracks: []))
        XCTAssertEqual(shownURI(fixture.session), "spotify:track:d")
        XCTAssertNil(fixture.session.skipPreview)
    }

    func testAFailedSkipGoesBackToTheSongSpotifyHas() async {
        let fixture = makeSession()
        fixture.api.nextError = MusicPlaybackError(service: .spotify, reason: .server, detail: "503")

        await fixture.session.next()

        XCTAssertNil(fixture.session.skipPreview)
        XCTAssertEqual(fixture.session.failedCommand?.restoreState?.nowPlayingURIForTests, "spotify:track:b")
    }

    func testWithoutAnAnswerTheBarShowsWhatSpotifyLastReported() async {
        let fixture = makeSession()
        await fixture.session.next()
        fixture.session.handle(.stateChanged(Self.song("b", position: 45_000), isPaused: false, nextTracks: []))
        XCTAssertEqual(shownURI(fixture.session), "spotify:track:c")

        let wait = fixture.session.skipPreviewTimeoutTask
        XCTAssertNotNil(wait)
        fixture.clock.advance(by: PlaybackSessionViewModel.skipPreviewTimeout)
        await wait?.value
        XCTAssertEqual(
            shownURI(fixture.session), "spotify:track:b", "after the wait the bar shows Spotify's own latest report")
        // The report waited the whole 5 s while the song played on (#709): before, the progress
        // bar jumped back to where the song was when Spotify sent it.
        XCTAssertEqual(fixture.session.currentNowPlaying?.positionMilliseconds, 50_000)
        XCTAssertTrue(
            PlaylistBrowserPlaybackHelpers.isCurrentlyPlaying(connectionState: fixture.session.connectionState))
    }

    /// Pauses from the bar while the preview shows, and lets Spotify's page answer the press
    /// without reporting its new state yet.
    private static func pauseWhileThePreviewShows(_ session: PlaybackSessionViewModel) async {
        await session.requestTogglePlayPause()?.value
        XCTAssertFalse(PlaylistBrowserPlaybackHelpers.isCurrentlyPlaying(connectionState: session.connectionState))
        XCTAssertEqual(session.currentNowPlaying?.uri, "spotify:track:c")
        session.handle(.playerCommandFinished(command: "pause", id: session.playPauseRequestSerial))
    }

    // The real failure (#709): I pause 2 s after pressing next, while the bar shows C, and
    // Spotify never reports the skip. Going back put B on the bar as playing, although I had
    // paused it, and where it was when I pressed next.
    func testWithoutAnAnswerGoingBackKeepsAPausePressedMeanwhile() async {
        let fixture = makeSession()
        await fixture.session.next()
        let wait = fixture.session.skipPreviewTimeoutTask
        fixture.clock.advance(by: .seconds(2))
        await Self.pauseWhileThePreviewShows(fixture.session)

        fixture.clock.advance(by: PlaybackSessionViewModel.skipPreviewTimeout - .seconds(2))
        await wait?.value
        XCTAssertEqual(shownURI(fixture.session), "spotify:track:b")
        XCTAssertFalse(
            PlaylistBrowserPlaybackHelpers.isCurrentlyPlaying(connectionState: fixture.session.connectionState),
            "the pause I pressed stays on the bar")
        XCTAssertEqual(
            fixture.session.currentNowPlaying?.positionMilliseconds, 42_000, "B played on until my pause, not after")

        // A resume Spotify refuses goes back to B paused, not to C, which Spotify never played.
        await fixture.session.requestTogglePlayPause()?.value
        fixture.session.handle(
            .playerCommandFailed(command: "resume", message: "failed", id: fixture.session.playPauseRequestSerial))
        XCTAssertEqual(shownURI(fixture.session), "spotify:track:b")
        XCTAssertEqual(fixture.session.currentNowPlaying?.positionMilliseconds, 42_000)
        XCTAssertFalse(
            PlaylistBrowserPlaybackHelpers.isCurrentlyPlaying(connectionState: fixture.session.connectionState))
    }

    // I pause 1 s into the preview and Spotify answers neither the pause nor the skip. At 4 s the
    // pause goes back to what Spotify last reported (B playing), while the preview still waits.
    // At 5 s B comes back moved on by the 2 s the bar showed playing, not by B's whole position.
    func testAnUnansweredPauseDuringThePreviewDoesNotMoveTheSongOnByItsPosition() async {
        let fixture = makeSession()
        await fixture.session.next()
        let wait = fixture.session.skipPreviewTimeoutTask
        fixture.clock.advance(by: .seconds(1))
        await fixture.session.requestTogglePlayPause()?.value
        XCTAssertFalse(
            PlaylistBrowserPlaybackHelpers.isCurrentlyPlaying(connectionState: fixture.session.connectionState))

        let rollback = fixture.session.pushedPlayStateExpectationTask
        XCTAssertNotNil(rollback)
        fixture.clock.advance(by: fixture.session.pushedPlayStateExpectationTimeout)
        await rollback?.value
        XCTAssertTrue(
            PlaylistBrowserPlaybackHelpers.isCurrentlyPlaying(connectionState: fixture.session.connectionState),
            "the unanswered pause went back")

        fixture.clock.advance(by: PlaybackSessionViewModel.skipPreviewTimeout - .seconds(4))
        await wait?.value
        XCTAssertNil(fixture.session.skipPreview)
        XCTAssertEqual(shownURI(fixture.session), "spotify:track:b")
        XCTAssertEqual(fixture.session.currentNowPlaying?.positionMilliseconds, 42_000)
        XCTAssertTrue(
            PlaylistBrowserPlaybackHelpers.isCurrentlyPlaying(connectionState: fixture.session.connectionState))
    }

    // The real failure (#709): Spotify never reports two nexts 2 s apart and nothing came in
    // meanwhile. B played on through both previews; the bar went back to where it was at the press.
    func testWithoutAnAnswerToTwoSkipsTheSongMovesOnByBothWaits() async {
        let fixture = makeSession()
        await fixture.session.next()
        fixture.clock.advance(by: .seconds(2))
        await fixture.session.next()
        XCTAssertEqual(shownURI(fixture.session), "spotify:track:d")

        let wait = fixture.session.skipPreviewTimeoutTask
        fixture.clock.advance(by: PlaybackSessionViewModel.skipPreviewTimeout)
        await wait?.value
        XCTAssertEqual(shownURI(fixture.session), "spotify:track:b")
        XCTAssertEqual(fixture.session.currentNowPlaying?.positionMilliseconds, 47_000)
        XCTAssertTrue(
            PlaylistBrowserPlaybackHelpers.isCurrentlyPlaying(connectionState: fixture.session.connectionState))
    }

    // The same with a report of B held back from before the pause: the bar shows B, paused.
    func testAHeldReportFromBeforeAPauseIsShownPaused() async {
        let fixture = makeSession()
        await fixture.session.next()
        fixture.session.handle(.stateChanged(Self.song("b", position: 45_000), isPaused: false, nextTracks: []))
        let wait = fixture.session.skipPreviewTimeoutTask
        fixture.clock.advance(by: .seconds(2))
        await Self.pauseWhileThePreviewShows(fixture.session)

        fixture.clock.advance(by: PlaybackSessionViewModel.skipPreviewTimeout - .seconds(2))
        await wait?.value
        XCTAssertEqual(shownURI(fixture.session), "spotify:track:b")
        XCTAssertFalse(
            PlaylistBrowserPlaybackHelpers.isCurrentlyPlaying(connectionState: fixture.session.connectionState))
        XCTAssertEqual(
            fixture.session.currentNowPlaying?.positionMilliseconds, 47_000,
            "the report moved on by the 2 s B played after it, up to my pause")

        // A resume Spotify refuses goes back to the pause it answered, not the older report.
        await fixture.session.requestTogglePlayPause()?.value
        XCTAssertTrue(
            PlaylistBrowserPlaybackHelpers.isCurrentlyPlaying(connectionState: fixture.session.connectionState))
        fixture.session.handle(
            .playerCommandFailed(command: "resume", message: "failed", id: fixture.session.playPauseRequestSerial))
        XCTAssertFalse(
            PlaylistBrowserPlaybackHelpers.isCurrentlyPlaying(connectionState: fixture.session.connectionState),
            "Spotify is still paused")
        XCTAssertEqual(fixture.session.currentNowPlaying?.uri, "spotify:track:b")
        XCTAssertEqual(fixture.session.currentNowPlaying?.positionMilliseconds, 47_000)

        // Spotify then reports the pause: it stays paused.
        fixture.session.handle(.stateChanged(Self.song("b", position: 46_000), isPaused: true, nextTracks: []))
        XCTAssertFalse(
            PlaylistBrowserPlaybackHelpers.isCurrentlyPlaying(connectionState: fixture.session.connectionState))
        XCTAssertEqual(fixture.session.currentNowPlaying?.positionMilliseconds, 46_000)
    }

    func testAnotherDeviceTakingOverEndsThePreview() async {
        let fixture = makeSession()
        await fixture.session.next()
        XCTAssertEqual(shownURI(fixture.session), "spotify:track:c")

        // I move playback to my phone before Spotify reported the skip: from now on the phone's
        // reads set the bar, and the preview's timeout mustn't put Wax's old song back over them.
        let wait = fixture.session.skipPreviewTimeoutTask
        fixture.session.setActivePlaybackDeviceID("phone")
        fixture.session.setConnectionState(.playing(Self.song("p", position: 9_000)))
        XCTAssertNil(fixture.session.skipPreview)

        fixture.clock.advance(by: PlaybackSessionViewModel.skipPreviewTimeout)
        await wait?.value
        XCTAssertEqual(shownURI(fixture.session), "spotify:track:p")
    }

    func testNothingChangesWhenTheNextSongIsntKnown() async {
        let fixture = makeSession()
        fixture.session.handle(.stateChanged(Self.song("b"), isPaused: false, nextTracks: [], previousTracks: []))

        await fixture.session.next()

        XCTAssertEqual(shownURI(fixture.session), "spotify:track:b")
        XCTAssertNil(fixture.session.skipPreview)
        XCTAssertEqual(fixture.api.actions.filter { $0.hasPrefix("next:") }, ["next:device-1"])
    }

    func testBridgeReadsThePreviousSongs() throws {
        let event = try SpotifyPlaybackBridgeParser.parse([
            "name": "state_changed",
            "payload": [
                "paused": false,
                "track": [
                    "name": "B", "artists": ["Artist"], "durationMilliseconds": 1000, "positionMilliseconds": 0,
                    "uri": "spotify:track:b",
                ],
                "nextTracks": [],
                "previousTracks": [
                    [
                        "name": "A", "artists": ["Artist"], "durationMilliseconds": 1000, "positionMilliseconds": 0,
                        "uri": "spotify:track:a",
                    ]
                ],
            ],
        ])
        guard case .stateChanged(_, _, _, let previousTracks) = event else {
            return XCTFail("expected state_changed")
        }
        XCTAssertEqual(previousTracks.map(\.uri), ["spotify:track:a"])
    }
}

extension PlaybackConnectionState {
    fileprivate var nowPlayingURIForTests: String? {
        switch self {
        case .playing(let song): song.uri
        case .paused(let song): song?.uri
        default: nil
        }
    }
}
