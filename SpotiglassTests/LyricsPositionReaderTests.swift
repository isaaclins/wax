import SwiftUI
import XCTest

@testable import Spotiglass

/// The lyrics are drawn again when their next line starts, not on every refresh of the display.
@MainActor
final class LyricsPositionReaderTests: XCTestCase {
    override func tearDown() async throws {
        ViewTestHost.tearDownAll()
        try await super.tearDown()
    }

    // MARK: The schedule

    /// At every millisecond of a song the lyrics drawn last are those of now, for timed and plain
    /// lyrics and every direction of the timing shift.
    func testTheScheduleMissesNoLine() {
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000.123_4)
        let timed = [0, 700, 701, 701, 2_345, 5_999, 9_000].enumerated().map {
            SyncedLyricLine(id: $0, startTimeMs: $1, words: "line \($0)")
        }
        let songs: [FetchedLyrics] = [
            .synced(timed), .synced([]), .unsyncedPlain(["one"]), .unsyncedPlain((0..<7).map { "line \($0)" }),
            .unsyncedPlain((0..<61).map { "line \($0)" }), .instrumental,
        ]
        let durationMs = 6_007
        for lyrics in songs {
            for offsetMs in [0, 850, -1_300] {
                for positionMs in [0, 699, 3_000] {
                    let anchor = PlaybackProgressAnchor(
                        positionMilliseconds: positionMs, anchorDate: start, durationMilliseconds: durationMs,
                        isAdvancing: true)
                    let entries = Array(
                        LyricsLineSchedule(
                            anchor: anchor, changesMs: lyrics.lineChangesMs(trackDurationMs: durationMs),
                            offsetMs: offsetMs, isHeld: false
                        ).entries(from: start, mode: .normal))
                    func model(at date: Date) -> ImmersiveLyricsReadyContentModel {
                        .renderModel(
                            for: lyrics,
                            positionMs: LrcLineParser.effectivePositionMs(
                                positionMs: anchor.interpolatedPositionMs(at: date), offsetMs: offsetMs),
                            trackDurationMs: durationMs)
                    }
                    let name = "\(lyrics) shifted \(offsetMs) from \(positionMs)"
                    XCTAssertEqual(entries.first, start, name)
                    XCTAssertEqual(entries, entries.sorted(), name)
                    var next = 0
                    var drawn = model(at: start)
                    var late = 0
                    for ms in 0...(durationMs - positionMs + 5) {
                        let now = start.addingTimeInterval((Double(ms) + 0.5) / 1_000)
                        while next < entries.count, entries[next] <= now {
                            drawn = model(at: entries[next])
                            next += 1
                        }
                        // The line may come up to 2 ms after its moment, never later.
                        late = drawn == model(at: now) ? 0 : late + 1
                        XCTAssertLessThanOrEqual(late, 2, "\(name): an old line at \(ms) ms")
                        if late > 2 { return }
                    }
                }
            }
        }
    }

    func testNothingFollowsASongThatStandsStill() {
        let start = Date()
        let schedule = LyricsLineSchedule(anchor: nil, changesMs: [0, 100, 200], offsetMs: 0, isHeld: true)
        XCTAssertEqual(Array(schedule.entries(from: start, mode: .normal)), [start])
    }

    /// A held line's label counts on in tenths of a second (#640).
    func testAHeldLineKeepsCounting() {
        let start = Date()
        let schedule = LyricsLineSchedule(anchor: anchor(at: 0, date: start), changesMs: [], offsetMs: 0, isHeld: true)
        let entries = Array(schedule.entries(from: start, mode: .normal).prefix(31))
        XCTAssertEqual(entries[30].timeIntervalSince(start), 1, accuracy: 0.001)
    }

    // MARK: On screen

    /// The next line shows when it starts, and in between nothing is drawn.
    func testTheLyricsAreDrawnWhenALineStartsAndNotInBetween() {
        let playback = makePlayback(positionMs: 10_000)
        let seen = Drawn()
        host(playback: playback, changesMs: [10_000, 11_000, 12_000, 500_000], seen: seen)
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: { (seen.positions.last ?? 0) >= 12_000 }), "\(seen.positions)")
        // 60 refreshes a second drew about 120 of them.
        XCTAssertLessThan(seen.positions.count, 15, "\(seen.positions)")
    }

    /// A jump in the song shows its line at once and the lines after it follow from there.
    func testASeekFollowsFromTheNewPosition() {
        let playback = makePlayback(positionMs: 10_000)
        let seen = Drawn()
        host(playback: playback, changesMs: [10_000, 200_000, 500_000], seen: seen)
        XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { !seen.positions.isEmpty }))
        playback.reanchorProgress(from: song(positionMs: 200_000), isAdvancing: true)
        XCTAssertTrue(
            // No line starts there for minutes: the jump itself drew it.
            AppKitTestSupport.pumpRunLoop(until: { (seen.positions.last ?? 0) >= 200_000 }), "\(seen.positions)")
        playback.reanchorProgress(from: song(positionMs: 499_700), isAdvancing: true)
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: { (seen.positions.last ?? 0) >= 500_000 }), "\(seen.positions)")
    }

    /// Paused, the lyrics stand still, and playing again they go on.
    func testTheLyricsGoOnAfterAPause() {
        let playback = makePlayback(positionMs: 10_000)
        let seen = Drawn()
        host(playback: playback, changesMs: [10_000, 10_200, 10_400], seen: seen)
        playback.reanchorProgress(from: song(positionMs: 10_100), isAdvancing: false)
        XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { seen.positions.last == 10_100 }), "\(seen.positions)")
        playback.reanchorProgress(from: song(positionMs: 10_100), isAdvancing: true)
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: { (seen.positions.last ?? 0) >= 10_400 }), "\(seen.positions)")
    }

    // MARK: Helpers

    private final class Drawn { var positions: [Int] = [] }

    private func anchor(at positionMs: Int, date: Date) -> PlaybackProgressAnchor {
        PlaybackProgressAnchor(
            positionMilliseconds: positionMs, anchorDate: date, durationMilliseconds: 600_000, isAdvancing: true)
    }

    private func song(positionMs: Int) -> PlaybackNowPlaying {
        PlaybackNowPlaying(
            name: "Song", artists: ["Artist"], albumName: "Album", albumID: nil, albumArtURL: nil,
            durationMilliseconds: 600_000, positionMilliseconds: positionMs, uri: "spotify:track:reader")
    }

    private func makePlayback(positionMs: Int) -> PlaybackSessionViewModel {
        let playback = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: MockPlaybackAPI(), webCommander: MockWebPlaybackCommander()))
        playback.handle(.ready(deviceID: "device-1"))
        playback.handle(.stateChanged(song(positionMs: positionMs), isPaused: false, nextTracks: []))
        return playback
    }

    private func host(playback: PlaybackSessionViewModel, changesMs: [Int], seen: Drawn) {
        ViewTestHost.host(
            LyricsPositionReader(playbackViewModel: playback, songID: "spotify:track:reader", changesMs: changesMs) {
                positionMs in
                let _ = seen.positions.append(positionMs)
                Color.clear
            },
            size: CGSize(width: 200, height: 100))
    }
}
