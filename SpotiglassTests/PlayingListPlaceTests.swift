import Combine
import XCTest

@testable import Spotiglass

/// A list with the same song twice: only the copy that plays is marked, and a click on the other
/// one starts there instead of pausing (#1441).
@MainActor
final class PlayingListPlaceTests: XCTestCase {
    private static let inOrder = PlayingListPlace.Order(followsList: true, wraps: false)
    private static let shuffled = PlayingListPlace.Order(followsList: false, wraps: false)

    /// A place in `songs`, whose rows are called by their position.
    private func place(_ songs: String, at index: Int) throws -> PlayingListPlace {
        let uris = songs.map(String.init)
        return try XCTUnwrap(
            PlayingListPlace(rowIDs: uris.indices.map(String.init), uris: uris, startIndex: index))
    }

    func testAListWithoutRepeatsIsNotFollowed() {
        XCTAssertNil(PlayingListPlace(rowIDs: ["0", "1"], uris: ["a", "b"], startIndex: 0))
    }

    func testTheCopyIsFollowedThroughTheListInBothDirections() throws {
        var place = try place("xabxc", at: 0)
        XCTAssertEqual(place.copy, PlayingCopy(rowID: "0", uri: "x", copyIDs: ["0", "3"]))
        for song in ["a", "b"] {
            place.move(to: song, step: nil, order: Self.inOrder)
            XCTAssertNil(place.copy)
        }
        place.move(to: "x", step: nil, order: Self.inOrder)
        XCTAssertEqual(place.copy?.rowID, "3")
        place.move(to: "b", step: .previous, order: Self.inOrder)
        place.move(to: "a", step: .previous, order: Self.inOrder)
        place.move(to: "x", step: .previous, order: Self.inOrder)
        XCTAssertEqual(place.copy?.rowID, "0")
    }

    func testBetweenTwoCopiesTheDirectionDecides() throws {
        for (step, row) in [(PlayingListPlace.Step.next, "2"), (.previous, "0"), (nil, nil)] {
            var place = try place("xax", at: 1)
            place.move(to: "x", step: step, order: Self.inOrder)
            XCTAssertEqual(place.copy?.rowID, row)
        }
    }

    func testAMoveThatIsNotInTheListsOrderLeavesTheCopyOpen() throws {
        var shuffledPlace = try place("axbxc", at: 0)
        shuffledPlace.move(to: "x", step: .next, order: Self.shuffled)
        XCTAssertNil(shuffledPlace.copy, "shuffle can go to either copy")

        var jumped = try place("axbcxd", at: 0)
        jumped.move(to: "d", step: nil, order: Self.inOrder)
        jumped.move(to: "x", step: nil, order: Self.inOrder)
        XCTAssertNil(jumped.copy, "d may have been a queued song, then the list goes on at row 1")

        // Two songs in the list's order again: the place is certain from there.
        jumped.move(to: "b", step: nil, order: Self.inOrder)
        jumped.move(to: "c", step: nil, order: Self.inOrder)
        jumped.move(to: "x", step: nil, order: Self.inOrder)
        XCTAssertEqual(jumped.copy?.rowID, "4")
    }

    func testAQueuedSongDoesNotLoseThePlace() throws {
        var place = try place("axbx", at: 0)
        place.move(to: "queued", step: nil, order: Self.inOrder)
        place.move(to: "another", step: nil, order: Self.inOrder)
        place.move(to: "x", step: nil, order: Self.inOrder)
        XCTAssertEqual(place.copy?.rowID, "1")
        place.move(to: "queued", step: nil, order: Self.inOrder)
        place.move(to: "x", step: .previous, order: Self.inOrder)
        XCTAssertEqual(place.copy?.rowID, "1", "back from the queued song")

        var jumped = try self.place("axbcxd", at: 0)
        jumped.move(to: "c", step: nil, order: Self.inOrder)
        jumped.move(to: "queued", step: nil, order: Self.inOrder)
        jumped.move(to: "x", step: nil, order: Self.inOrder)
        XCTAssertNil(jumped.copy)
    }

    func testRepeatGoesFromTheLastRowToTheFirst() throws {
        for (wraps, row) in [(true, "0"), (false, nil)] {
            var place = try place("xaxb", at: 3)
            place.move(to: "x", step: .next, order: .init(followsList: true, wraps: wraps, rows: [0, 1, 2, 3]))
            XCTAssertEqual(place.copy?.rowID, row)
        }
        var place = try place("axbx", at: 0)
        place.move(to: "x", step: .previous, order: .init(followsList: true, wraps: true, rows: [0, 1, 2, 3]))
        XCTAssertEqual(place.copy?.rowID, "3")
    }

    /// The player holds only some rows: repeat goes between the first and the last of those (#1461).
    func testRepeatStaysInTheRowsThePlayerHolds() throws {
        let fromThree = PlayingListPlace.Order(followsList: true, wraps: true, rows: [3, 4])
        var place = try place("xabxc", at: 4)
        place.move(to: "x", step: .next, order: fromThree)
        XCTAssertEqual(place.copy?.rowID, "3")
        place.move(to: "c", step: .previous, order: fromThree)
        place.move(to: "x", step: .previous, order: fromThree)
        XCTAssertEqual(place.copy?.rowID, "3")

        // Its last row is followed by its first one, not by the next one of the list.
        var middle = try self.place("xaxbx", at: 3)
        middle.move(to: "x", step: .next, order: .init(followsList: true, wraps: true, rows: [2, 3]))
        XCTAssertEqual(middle.copy?.rowID, "2")

        // The last song, the same as the first one, is the only one it holds.
        for step in [PlayingListPlace.Step.next, .previous, nil] {
            var alone = try self.place("xax", at: 2)
            alone.startOver(step: step, order: .init(followsList: true, wraps: true, rows: [2]))
            XCTAssertEqual(alone.copy?.rowID, "2")
        }
    }

    /// Which rows the player holds isn't known: with repeat on, no copy is certain (#1461).
    func testRepeatWithoutTheHeldRowsLeavesTheCopyOpen() throws {
        let unknown = PlayingListPlace.Order(followsList: true, wraps: true, rows: nil)
        var moved = try place("xabxc", at: 4)
        moved.move(to: "x", step: .next, order: unknown)
        XCTAssertNil(moved.copy)
        var again = try place("xax", at: 2)
        again.startOver(step: .next, order: unknown)
        XCTAssertNil(again.copy)

        let place = try place("xax", at: 2)
        XCTAssertEqual(place.rows(of: [.init(index: 2, uri: "x")]), [2])
        XCTAssertNil(place.rows(of: [.init(index: 1, uri: "x")]), "another list's songs")
        XCTAssertNil(place.rows(of: [.init(index: 3, uri: "x")]))
        XCTAssertNil(place.rows(of: nil))
    }

    func testASongStartingOverCanBeTheCopyRightAfterIt() throws {
        var next = try place("xxa", at: 0)
        next.startOver(step: .next, order: Self.inOrder)
        XCTAssertEqual(next.copy?.rowID, "1")
        next.startOver(step: .next, order: Self.inOrder)
        XCTAssertEqual(next.copy?.rowID, "1", "no copy after it")

        var unknown = try place("xxa", at: 0)
        unknown.startOver(step: nil, order: Self.inOrder)
        XCTAssertNil(unknown.copy)
        unknown.startOver(step: .next, order: Self.inOrder)
        XCTAssertNil(unknown.copy)

        var apart = try place("xax", at: 0)
        apart.startOver(step: nil, order: Self.inOrder)
        apart.startOver(step: nil, order: Self.shuffled)
        XCTAssertEqual(apart.copy?.rowID, "0")
        apart.startOver(step: .next, order: Self.shuffled)
        XCTAssertNil(apart.copy)
    }

    // MARK: - In the player

    /// Sixty songs with the third one again at 40, for Spotify.
    private static let rows: [TrackRowViewModel] = {
        var items = (1...60).map { PlaylistBrowsingTestFixtures.track(id: "t\($0)") }
        items[39] = MusicPlaylistTrackItem(id: "second-copy", content: items[2].content)
        return TrackRowViewModel.numberedPlaylistRows(items)
    }()

    private struct Player {
        let session: PlaybackSessionViewModel
        let api: MockPlaybackAPI
        let clock: ManualPlaybackClock

        /// Spotify's page reports `row`'s song.
        @MainActor func report(_ row: TrackRowViewModel, position: Int = 0) {
            session.handle(
                .stateChanged(
                    PlaybackNowPlaying(
                        name: row.title, artists: ["Artist"], albumName: nil, albumID: nil, albumArtURL: nil,
                        durationMilliseconds: 180_000, positionMilliseconds: position, uri: row.playableURI),
                    isPaused: false, nextTracks: []))
        }
    }

    private func makePlayer() async -> Player {
        let api = MockPlaybackAPI()
        let clock = ManualPlaybackClock()
        let session = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: api, webCommander: MockWebPlaybackCommander()),
            clock: clock, skipCommandMinimumSpacing: .zero)
        session.handle(.ready(deviceID: "device-1"))
        await session.syncTransportFromSpotify()
        return Player(session: session, api: api, clock: clock)
    }

    /// The rows shown as playing.
    private func marked(_ session: PlaybackSessionViewModel, in rows: [TrackRowViewModel] = rows) -> [Int] {
        let marks = TrackRowPlaybackSource(session: session).marks(in: rows)
        return rows.indices.filter { marks.mark(of: rows[$0]).isCurrent }
    }

    /// What a click on `row` does.
    private func click(_ row: TrackRowViewModel, _ session: PlaybackSessionViewModel) -> TrackRowPlaybackInvocation {
        TrackListRow.playbackInvocation(
            of: row, mark: TrackRowPlaybackSource(session: session).marks(in: Self.rows).mark(of: row))
    }

    /// The report: number 3 plays, number 40 is the same song, and a click on 40 paused it.
    func testClickingTheOtherCopyStartsThereWithSpotify() async {
        let rows = Self.rows
        let player = await makePlayer()
        await player.session.play(rows[2], in: rows)
        player.report(rows[2])
        XCTAssertEqual(marked(player.session), [2])
        XCTAssertEqual(click(rows[2], player.session), .toggle(action: .pause))
        XCTAssertEqual(click(rows[39], player.session), .play(uri: "spotify:track:t3"))

        // The rows on screen hear of it though the song stays the same.
        let marks = TrackRowPlaybackSource(session: player.session).marks(in: rows)
        XCTAssertTrue(marks.mark(of: rows[2]).isCurrent)
        var heard = 0
        let listener = player.session.playingCopyChanges.sink { heard += 1 }
        await player.session.play(rows[39], in: rows)
        listener.cancel()
        XCTAssertEqual(heard, 1)
        XCTAssertEqual(player.api.lastPlayedStartIndex, 39)
        XCTAssertFalse(marks.mark(of: rows[2]).isCurrent)
        XCTAssertTrue(marks.mark(of: rows[39]).isCurrent)

        // Spotify's page still at the old place, then at the start of the new copy.
        player.report(rows[2], position: 50_000)
        player.report(rows[39])
        XCTAssertEqual(marked(player.session), [39])
    }

    /// Spotify takes 100 songs of a list: from number 51 on for a click on number 101 of 150, and
    /// repeat goes back to 51, not to the same song at number 1 (#1461).
    func testRepeatMarksTheFirstCopySpotifyHolds() async {
        var items = (1...150).map { PlaylistBrowsingTestFixtures.track(id: "t\($0)") }
        items[50] = MusicPlaylistTrackItem(id: "held-copy", content: items[0].content)
        let long = TrackRowViewModel.numberedPlaylistRows(items)
        for (rows, expected) in [(long, [50]), (Array(long[..<100]), [0])] {
            let player = await makePlayer()
            player.session.repeatMode = .context
            let clicked = min(100, rows.count - 1)
            await player.session.play(rows[clicked], in: rows)
            for row in rows[clicked...] { player.report(row) }
            player.report(rows[expected[0]])
            XCTAssertEqual(marked(player.session, in: rows), expected)
        }

        // The answer to a second click got lost: Spotify can hold either part of the list.
        let player = await makePlayer()
        player.session.repeatMode = .context
        await player.session.play(long[100], in: long)
        for row in long[100...] { player.report(row) }
        player.clock.advance(by: .seconds(1))
        player.api.playErrors = [URLError(.timedOut)]
        await player.session.play(long[10], in: long)
        player.report(long[149], position: 1_000)
        player.report(long[50])
        XCTAssertEqual(marked(player.session, in: long), [0, 50])
    }

    /// Two plays at once: the rows are those of the last one, also when the first is answered later.
    func testALateAnswerFromSpotifyDoesNotBringBackTheEarlierRows() async throws {
        let api = MockPlaybackAPI()
        let provider = SpotifyPlaybackProvider(playbackAPI: api, webCommander: MockWebPlaybackCommander())
        let uris = (0..<200).map { "spotify:track:\($0)" }
        api.onPlay = { @MainActor uri in
            XCTAssertNil(provider.queuedListSongs, "not known until Spotify answers")
            guard uri == uris[0] else { return }
            try? await provider.play(.items(uris: uris, startIndex: 199), deviceID: "device-1")
            XCTAssertEqual(provider.queuedListSongs?.map(\.index), Array(100..<200))
        }
        try await provider.play(.items(uris: uris, startIndex: 0), deviceID: "device-1")
        XCTAssertEqual(provider.queuedListSongs?.map(\.index), Array(100..<200))
    }

    /// The issue's list: the same song at 1 and 4, and a click on 4 with repeat on.
    private func appleMusicAfterRepeat(
        _ setUp: (ScriptedAppleMusicPlayer) -> Void
    ) async -> (player: ScriptedAppleMusicPlayer, marked: [Int]) {
        var tracks = (1...6).map { Self.appleSong("applemusic:song:\($0)") }
        tracks[3] = tracks[0]
        let rows = TrackRowViewModel.numberedPlaylistRows(AppleMusicItemMapping.playlistItems(tracks))
        let player = ScriptedAppleMusicPlayer()
        setUp(player)
        player.setRepeat(.context)
        let session = PlaybackSessionViewModel(
            provider: AppleMusicPlaybackProvider(player: player), clock: ManualPlaybackClock(),
            skipCommandMinimumSpacing: .zero)
        session.deviceID = AppleMusicPlaybackProvider.deviceID
        session.setActivePlaybackDeviceID(AppleMusicPlaybackProvider.deviceID)
        await session.play(rows[3], in: rows)
        XCTAssertEqual(marked(session, in: rows), [3])
        await session.syncTransportFromSpotify()
        // Through the rest of the queue and on to its first song.
        for _ in 0...player.upcomingURIs.count {
            await session.next()
            player.advance(by: 1)
            await session.syncTransportFromSpotify()
        }
        XCTAssertEqual(session.currentNowPlayingURI, "applemusic:song:1")
        return (player, marked(session, in: rows))
    }

    func testRepeatMarksTheFirstCopyAppleMusicHolds() async {
        // The whole list is in the player: back to number 1.
        let whole = await appleMusicAfterRepeat { _ in }
        XCTAssertEqual(whole.marked, [0])

        // Refused, then taken from the clicked song on: back to number 4.
        let part = await appleMusicAfterRepeat { $0.takesQueueOnlyFromStart = true }
        XCTAssertEqual(part.player.queuedListSongs?.map(\.index), [3, 4, 5])
        XCTAssertEqual(part.marked, [3])

        // Without the last song, which it can't play.
        let left = await appleMusicAfterRepeat { $0.leftOutURIs = ["applemusic:song:2", "applemusic:song:6"] }
        XCTAssertEqual(left.player.queuedListSongs?.map(\.index), [0, 2, 3, 4])
        XCTAssertEqual(left.marked, [0])
    }

    /// Added songs aren't the list's, and a queue the rows don't match names none (#1461).
    func testTheAppleMusicQueueNamesTheListsSongs() {
        var book = AppleMusicQueueBook()
        book.replace(
            with: [.init(uri: "a", title: "A", place: 0), .init(uri: "b", title: "B", place: 1)])
        book.finishAdd(book.planAdd(.init(uri: "b", title: "B"), currentIndex: 0, entryCount: 2))
        XCTAssertEqual(book.listSongs(entryCount: 3), [.init(index: 0, uri: "a"), .init(index: 1, uri: "b")])
        XCTAssertNil(book.listSongs(entryCount: 2))
        let removal = book.remove(at: [2], entryCount: 3)
        XCTAssertEqual(book.listSongs(entryCount: 2), [.init(index: 0, uri: "a")])
        book.restore(removal, at: [2], entryCount: 2)
        XCTAssertEqual(book.listSongs(entryCount: 3)?.map(\.index), [0, 1])
        book.forgetPositions()
        XCTAssertNil(book.listSongs(entryCount: 3))
    }

    private static func appleSong(_ uri: String) -> MusicTrack {
        MusicTrack(
            id: uri, name: uri, artists: ["Artist"], albumArtworkURL: nil, albumName: nil,
            durationMilliseconds: 180_000, isExplicit: false, isPlayable: true, linkedFromID: nil, uri: uri)
    }

    func testClickingTheOtherCopyStartsThereWithAppleMusic() async throws {
        var tracks = (1...60).map { Self.appleSong("applemusic:song:\($0)") }
        tracks[39] = tracks[2]
        let rows = TrackRowViewModel.numberedPlaylistRows(AppleMusicItemMapping.playlistItems(tracks))
        let player = ScriptedAppleMusicPlayer()
        let session = PlaybackSessionViewModel(
            provider: AppleMusicPlaybackProvider(player: player), clock: ManualPlaybackClock(),
            skipCommandMinimumSpacing: .zero)
        session.deviceID = AppleMusicPlaybackProvider.deviceID
        session.setActivePlaybackDeviceID(AppleMusicPlaybackProvider.deviceID)

        await session.play(rows[2], in: rows)
        XCTAssertEqual(marked(session, in: rows), [2])
        let marks = TrackRowPlaybackSource(session: session).marks(in: rows)
        XCTAssertEqual(
            TrackListRow.playbackInvocation(of: rows[39], mark: marks.mark(of: rows[39])),
            .play(uri: "applemusic:song:3"))

        await session.play(rows[39], in: rows)
        XCTAssertEqual(player.upcomingURIs.first, "applemusic:song:41")
        XCTAssertEqual(marked(session, in: rows), [39])

        // On to 41 and back.
        player.advance(by: 1)
        await session.next()
        player.advance(by: 1)
        await session.syncTransportFromSpotify()
        XCTAssertEqual(marked(session, in: rows), [40])
        await session.previous()
        player.advance(by: 1)
        await session.syncTransportFromSpotify()
        XCTAssertEqual(marked(session, in: rows), [39])
        await session.disconnect()
        XCTAssertNil(session.playingList)
    }

    /// Up to the second copy, song by song.
    func testTheSecondCopyIsMarkedWhenTheListGetsThere() async {
        let rows = Self.rows
        let player = await makePlayer()
        await player.session.play(rows[37], in: rows)
        player.report(rows[37])
        player.report(rows[38])
        player.report(rows[39])
        XCTAssertEqual(marked(player.session), [39])

        // The same list sorted another way keeps its rows, so the mark goes with the row.
        XCTAssertEqual(marked(player.session, in: rows.reversed()), [20])
        // Another list with that song twice says nothing about which one plays.
        let other = [
            MusicPlaylistTrackItem(id: "x", content: PlaylistBrowsingTestFixtures.track(id: "t3").content),
            MusicPlaylistTrackItem(id: "y", content: PlaylistBrowsingTestFixtures.track(id: "t3").content),
        ]
        XCTAssertEqual(marked(player.session, in: TrackRowViewModel.numberedPlaylistRows(other)), [0, 1])
    }

    /// The same song right after itself: when the first copy ends, the second one plays.
    func testACopyRightAfterTheOneThatEndedIsMarked() async {
        let song = PlaylistBrowsingTestFixtures.track(id: "twice")
        let rows = TrackRowViewModel.numberedPlaylistRows([
            song, MusicPlaylistTrackItem(id: "again", content: song.content),
            PlaylistBrowsingTestFixtures.track(id: "last"),
        ])
        for (position, repeatMode, expected) in [
            (179_000, MusicRepeatMode.off, [1]), (179_000, .track, [0]), (90_000, .off, [0, 1]),
        ] {
            let player = await makePlayer()
            await player.session.play(rows[0], in: rows)
            player.report(rows[0], position: position)
            XCTAssertEqual(marked(player.session, in: rows), [0])
            player.session.repeatMode = repeatMode
            player.report(rows[0])
            XCTAssertEqual(marked(player.session, in: rows), expected, "\(position) \(repeatMode)")
        }
    }

    /// A click that failed leaves the copy that still plays marked.
    func testAFailedClickKeepsTheCopyThatPlays() async {
        let rows = Self.rows
        let player = await makePlayer()
        await player.session.play(rows[2], in: rows)
        player.report(rows[2])
        player.clock.advance(by: .seconds(1))
        player.api.playErrors = [SpotifyAPIError.invalidRequest("refused")]
        await player.session.play(rows[39], in: rows)
        XCTAssertNotNil(player.session.connectionStateError)
        player.report(rows[2], position: 20_000)
        XCTAssertEqual(marked(player.session), [2])
    }

    /// So does a failed play of the song by itself, or of a whole playlist.
    func testAFailedPlayFromElsewhereKeepsTheCopyThatPlays() async {
        let rows = Self.rows
        let plays: [@MainActor (PlaybackSessionViewModel) async -> Void] = [
            { await $0.play(uri: "spotify:track:t3") },
            { await $0.play(contextURI: "spotify:playlist:other") },
        ]
        for play in plays {
            let player = await makePlayer()
            await player.session.play(rows[39], in: rows)
            player.report(rows[39])
            player.clock.advance(by: .seconds(1))
            player.api.playErrors = [SpotifyAPIError.invalidRequest("refused")]
            await play(player.session)
            XCTAssertNotNil(player.session.connectionStateError)
            player.report(rows[39], position: 20_000)
            XCTAssertEqual(marked(player.session), [39])
        }
    }

    /// A click that fails late, with the old list two songs further by then, keeps the list's place.
    func testAClickThatFailsLateKeepsWhereTheListGotTo() async {
        let rows = Self.rows
        let player = await makePlayer()
        await player.session.play(rows[37], in: rows)
        player.report(rows[37])
        player.clock.advance(by: .seconds(1))
        player.api.playErrors = [SpotifyAPIError.invalidRequest("refused")]
        player.api.onPlay = { @MainActor _ in
            player.session.clearPendingPlay()
            player.report(rows[38])
            player.report(rows[39])
        }
        await player.session.play(rows[10], in: rows)
        XCTAssertNotNil(player.session.connectionStateError)
        player.report(rows[39], position: 20_000)
        XCTAssertEqual(marked(player.session), [39])
    }

    /// The song played by itself (search, the palette) comes from no list: both copies are marked.
    func testASongPlayedByItselfMarksEveryCopy() async {
        let rows = Self.rows
        let player = await makePlayer()
        await player.session.play(rows[2], in: rows)
        player.report(rows[2])
        await player.session.play(uri: "spotify:track:t3")
        player.report(rows[2])
        XCTAssertEqual(marked(player.session), [2, 39])
    }

    // MARK: - Play at the top of the playlist (#1454)

    /// Sixty songs with the first one again at 40.
    private static let topRows: [TrackRowViewModel] = {
        var items = (1...60).map { PlaylistBrowsingTestFixtures.track(id: "t\($0)") }
        items[39] = MusicPlaylistTrackItem(id: "second-copy", content: items[0].content)
        return TrackRowViewModel.numberedPlaylistRows(items)
    }()

    private func playAtTheTop(
        of rows: [TrackRowViewModel], _ session: PlaybackSessionViewModel, sorted: Bool = false,
        service: MusicService = .spotify
    ) async {
        let detail = PlaylistDetailViewModel(
            playlist: PlaylistRowViewModel(PlaylistBrowsingTestFixtures.playlist(id: "p", name: "Mix")), tracks: rows)
        await DetailHeaderPlayback.play(
            target: DetailHeaderPlayback.target(for: detail, inShownOrder: sorted, service: service),
            rows: rows, using: session)
    }

    /// The report: Play at the top, and the song that is in the playlist twice had both rows marked.
    func testPlayAtTheTopMarksOnlyTheCopyThatPlaysWithSpotify() async {
        let rows = Self.topRows
        let player = await makePlayer()
        await playAtTheTop(of: rows, player.session)
        player.report(rows[0])
        XCTAssertEqual(player.api.actions.last, "play-context:device-1:spotify:playlist:p")
        XCTAssertEqual(marked(player.session, in: rows), [0])
        let marks = TrackRowPlaybackSource(session: player.session).marks(in: rows)
        XCTAssertEqual(
            TrackListRow.playbackInvocation(of: rows[39], mark: marks.mark(of: rows[39])),
            .play(uri: "spotify:track:t1"))

        // On to the other copy, song by song.
        for row in rows[1...39] { player.report(row) }
        XCTAssertEqual(marked(player.session, in: rows), [39])

        // Play again while that copy plays: back at the first one.
        player.clock.advance(by: .seconds(30))
        await playAtTheTop(of: rows, player.session)
        XCTAssertEqual(marked(player.session, in: rows), [0])
    }

    /// The first play after launch: Apple Music's shuffle is unknown until its first read.
    func testPlayAtTheTopMarksOnlyTheCopyThatPlaysWithAppleMusic() async {
        var tracks = (1...10).map { Self.appleSong("applemusic:song:\($0)") }
        tracks[3] = tracks[0]
        let rows = TrackRowViewModel.numberedPlaylistRows(AppleMusicItemMapping.playlistItems(tracks))
        for shuffle in [false, true] {
            let player = ScriptedAppleMusicPlayer()
            player.playlists["p"] = tracks.map(\.uri)
            player.setShuffle(shuffle)
            let session = PlaybackSessionViewModel(
                provider: AppleMusicPlaybackProvider(player: player), clock: ManualPlaybackClock(),
                skipCommandMinimumSpacing: .zero)
            session.deviceID = AppleMusicPlaybackProvider.deviceID
            session.setActivePlaybackDeviceID(AppleMusicPlaybackProvider.deviceID)
            XCTAssertFalse(session.isTransportStateKnown)

            await playAtTheTop(of: rows, session, service: .appleMusic)
            await session.syncTransportFromSpotify()
            XCTAssertEqual(marked(session, in: rows), shuffle ? [0, 3] : [0])
            guard !shuffle else { continue }

            await session.play(rows[3], in: rows)
            XCTAssertEqual(player.upcomingURIs.first, "applemusic:song:5")
            XCTAssertEqual(marked(session, in: rows), [3])
        }
    }

    /// Spotify's page reports the first song before the first read tells whether shuffle is on.
    func testPlayAtTheTopWaitsForTheFirstReadOfShuffle() async {
        let rows = Self.topRows
        for shuffle in [false, true] {
            let player = await makePlayer()
            player.session.setTransportStateKnown(false)
            await playAtTheTop(of: rows, player.session)
            player.report(rows[0])
            XCTAssertEqual(marked(player.session, in: rows), [0, 39])
            player.session.shuffleEnabled = shuffle
            player.session.setTransportStateKnown(true)
            player.session.settleStartingList()
            XCTAssertEqual(marked(player.session, in: rows), shuffle ? [0, 39] : [0])
        }
    }

    /// Shuffle can start at either copy, a playlist whose rows aren't loaded names none, and
    /// another first song than the page's says the page isn't what plays.
    func testPlayAtTheTopMarksEveryCopyWhenTheRowIsNotKnown() async {
        let rows = Self.topRows
        let shuffled = await makePlayer()
        shuffled.session.shuffleEnabled = true
        await playAtTheTop(of: rows, shuffled.session)
        shuffled.report(rows[0])
        XCTAssertEqual(marked(shuffled.session, in: rows), [0, 39])

        let notLoaded = await makePlayer()
        await notLoaded.session.play(contextURI: "spotify:playlist:p", playlistID: "p")
        notLoaded.report(rows[0])
        XCTAssertEqual(marked(notLoaded.session, in: rows), [0, 39])

        let changed = await makePlayer()
        await playAtTheTop(of: rows, changed.session)
        changed.report(rows[5])
        changed.report(rows[0])
        XCTAssertEqual(marked(changed.session, in: rows), [0, 39])
    }

    /// A page sorted by a column plays its rows in that order, from the first one.
    func testPlayAtTheTopOfASortedPageMarksOnlyTheCopyThatPlays() async {
        let rows = Array(Self.topRows.reversed())
        let player = await makePlayer()
        await playAtTheTop(of: rows, player.session, sorted: true)
        for row in rows[0...20] { player.report(row) }
        XCTAssertEqual(player.api.lastPlayedStartIndex, 0)
        XCTAssertEqual(marked(player.session, in: rows), [20])
    }

    /// Play that failed leaves the copy that still plays marked.
    func testAFailedPlayAtTheTopKeepsTheCopyThatPlays() async {
        let rows = Self.topRows
        let player = await makePlayer()
        await player.session.play(rows[39], in: rows)
        player.report(rows[39])
        player.clock.advance(by: .seconds(1))
        player.api.playErrors = [SpotifyAPIError.invalidRequest("refused")]
        await playAtTheTop(of: rows, player.session)
        XCTAssertNotNil(player.session.connectionStateError)
        player.report(rows[39], position: 20_000)
        XCTAssertEqual(marked(player.session, in: rows), [39])
    }

    /// Play in the right-click menu of the open playlist starts the same playlist.
    func testPlayInTheMenuOfTheOpenPlaylistMarksOnlyTheCopyThatPlays() async throws {
        let rows = Self.topRows
        let player = await makePlayer()
        let browser = PlaylistBrowserViewModel(
            api: MockBrowsingAPI(playlistResults: [], trackResults: [:]), cache: MockBrowsingCache())
        let playlist = PlaylistBrowsingTestFixtures.playlist(id: "p", name: "Mix")
        let page = PlaylistDetailViewModel(
            playlist: PlaylistRowViewModel(playlist), tracks: Array(rows.prefix(20)))
        // Its first screen, a moment before the rest.
        browser.detailState = .loaded(.playlist(page))
        browser.completeRowsOnScreen = (browser.detailSession, "p", rows)
        XCTAssertNil(browser.loadedRows(ofList: "other"))

        let queue = QueueViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: player.api), playbackSession: player.session)
        let actions = CollectionPlaybackActions(browser: browser, playback: player.session, queue: queue)
        let started = expectation(description: "the playlist was sent")
        player.api.onPlay = { _ in started.fulfill() }
        let collection = try XCTUnwrap(CollectionMenuTarget.playlist(playlist).playableCollection)
        actions.perform(.play, on: collection)
        await fulfillment(of: [started], timeout: 10)
        player.report(rows[0])
        XCTAssertEqual(marked(player.session, in: rows), [0])
    }

    /// Another song than the clicked one started: the click no longer names the row.
    func testAClickThePlayerDidNotTakeIsForgotten() async {
        let rows = Self.rows
        let player = await makePlayer()
        player.report(rows[10])
        await player.session.play(rows[39], in: rows)
        player.session.clearPendingPlay()
        player.report(rows[20])
        player.report(rows[39])
        XCTAssertEqual(marked(player.session), [2, 39])
    }
}
