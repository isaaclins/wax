import AppKit
import SwiftUI
import ViewInspector
import XCTest

@testable import Spotiglass

/// Dragging songs to another place in Up next (#1059), on the Apple Music provider with the
/// scripted MusicKit player: the drag goes through the panel's own list move, and what counts
/// is the order that actually plays next, the list while the player still moves the songs, and
/// ⌘Z putting the old order back.
@MainActor
final class QueueMoveTests: XCTestCase {
    private let deviceID = AppleMusicPlaybackProvider.deviceID
    private let songs = (1...8).map { "applemusic:song:\($0)" }

    private struct Harness {
        let player: ScriptedAppleMusicPlayer
        let provider: AppleMusicPlaybackProvider
        let session: PlaybackSessionViewModel
        let queue: QueueViewModel
    }

    private func playing(_ uris: [String]) async throws -> Harness {
        let player = ScriptedAppleMusicPlayer()
        let provider = AppleMusicPlaybackProvider(player: player)
        let session = PlaybackSessionViewModel(provider: provider)
        session.deviceID = deviceID
        session.setActivePlaybackDeviceID(deviceID)
        let queue = QueueViewModel(provider: provider, playbackSession: session)
        try await provider.play(.items(uris: uris, startURI: nil), deviceID: deviceID)
        player.advance(by: 1)
        await session.syncTransportFromSpotify()
        queue.isPanelVisible = true
        await queue.requestQueueRefresh(trigger: .event, allowsHiddenPanel: false)
        return Harness(player: player, provider: provider, session: session, queue: queue)
    }

    private func next(_ h: Harness) async throws {
        try await h.provider.skipToNext(deviceID: deviceID)
        h.player.advance(by: 1)
    }

    private func panel(_ h: Harness) -> QueuePanelView {
        hostedPanel(h).view
    }

    private func hostedPanel(_ h: Harness) -> (view: QueuePanelView, host: NSHostingController<AnyView>) {
        let view = QueuePanelView(queueViewModel: h.queue, playbackViewModel: h.session, openArtist: { _ in })
        return (view, ViewTestHost.host(view, size: CGSize(width: 420, height: 640)))
    }

    /// Starts a drag of Up next's row `index` the way the panel's table does: it asks the row for
    /// what goes on the drag pasteboard.
    private func startDrag(ofUpNextRow index: Int, in host: NSHostingController<AnyView>, upNext count: Int) throws {
        XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { Self.table(in: host.view) != nil }))
        let table = try XCTUnwrap(Self.table(in: host.view))
        // Up next's rows are the table's last ones.
        let row = table.numberOfRows - count + index
        let writer: (any NSPasteboardWriting)?
        if let outline = table as? NSOutlineView {
            let source = try XCTUnwrap(outline.dataSource)
            writer = outline.item(atRow: row).flatMap { source.outlineView?(outline, pasteboardWriterForItem: $0) }
        } else {
            writer = try XCTUnwrap(table.dataSource).tableView?(table, pasteboardWriterForRow: row)
        }
        let started = try XCTUnwrap(writer, "Up next's row \(index) can't be dragged")
        _ = started.writableTypes(for: NSPasteboard(name: .drag))
    }

    private static func table(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        return view.subviews.lazy.compactMap { table(in: $0) }.first
    }

    /// Lets the move's tasks run until `done`: the player moves the songs on its own turn.
    private func settled(_ h: Harness, _ done: () -> Bool) async throws {
        for _ in 0..<10_000 where !done() { await Task.yield() }
        XCTAssertTrue(done(), "the player never got there: \(h.player.upcomingURIs)")
    }

    /// The list's rows of Up next (a row's artists are a list of their own).
    private func upNextRows(_ view: QueuePanelView) throws -> InspectableView<ViewType.ForEach> {
        try view.inspect().find(ViewType.ForEach.self, where: { (try? $0.find(QueueRowView.self)) != nil })
    }

    /// The issue's case: a song further down dragged to the top of Up next in the panel plays
    /// right after the current one, and the list shows it there.
    func testDraggingASongToTheTopPlaysItNext() async throws {
        let h = try await playing(songs)
        let view = panel(h)
        let order = [songs[5], songs[1], songs[2], songs[3], songs[4], songs[6], songs[7]]

        // Up next lists songs 2-8; song 6 is its fifth row.
        try upNextRows(view).callOnMove(IndexSet(integer: 4), 0)
        XCTAssertEqual(h.queue.upcomingItems.map(\.uri), order, "the row sits at its new place at once")
        try await settled(h) { h.player.upcomingURIs == order }

        XCTAssertEqual(h.player.upcomingURIs, order)
        XCTAssertEqual(h.queue.upcomingItems.map(\.uri), order)
        try await next(h)
        XCTAssertEqual(h.player.readState().current?.uri, songs[5], "the dragged song plays next")
    }

    /// The case of #1104: I grab the sixth row of Up next, press Next while still holding it,
    /// and drop it at the top. The song I grabbed plays next, not the one that slid into its place.
    func testASkipDuringADragStillMovesTheGrabbedSong() async throws {
        let h = try await playing(songs)
        let (view, host) = hostedPanel(h)

        // Up next lists songs 2-8; its sixth row is song 7. The table starts the row's drag.
        try startDrag(ofUpNextRow: 5, in: host, upNext: songs.count - 1)
        try await next(h)
        await h.session.syncTransportFromSpotify()
        await h.queue.requestQueueRefresh(trigger: .event, allowsHiddenPanel: false)
        XCTAssertEqual(h.queue.upcomingItems[5].uri, songs[7], "song 8 slid into the grabbed row's place")

        // The list hands over the row's place from the start of the drag.
        try upNextRows(view).callOnMove(IndexSet(integer: 5), 0)
        let order = [songs[6], songs[2], songs[3], songs[4], songs[5], songs[7]]
        XCTAssertEqual(h.queue.upcomingItems.map(\.uri), order, "the grabbed song sits at the top at once")
        try await settled(h) { h.player.upcomingURIs == order }
        try await next(h)
        XCTAssertEqual(h.player.readState().current?.uri, songs[6], "the grabbed song plays next")
    }

    /// The song I grabbed started playing before I dropped it: nothing moves, rather than the song
    /// that took its row.
    func testADragWhoseSongStartedPlayingMovesNothing() async throws {
        let h = try await playing(songs)
        let view = panel(h)
        let before = Array(songs[2...])

        h.queue.noteDragStarted()
        try await next(h)
        await h.session.syncTransportFromSpotify()
        await h.queue.requestQueueRefresh(trigger: .event, allowsHiddenPanel: false)
        try upNextRows(view).callOnMove(IndexSet(integer: 0), 3)

        XCTAssertEqual(h.queue.upcomingItems.map(\.uri), before)
        XCTAssertEqual(h.player.upcomingURIs, before)
    }

    /// I press Previous while holding a row: Up next gains the song before at its top, and the
    /// grabbed song (one row further down now) is the one that moves.
    func testAPreviousDuringADragStillMovesTheGrabbedSong() async throws {
        let h = try await playing(songs)
        try await next(h)
        await h.session.syncTransportFromSpotify()
        await h.queue.requestQueueRefresh(trigger: .event, allowsHiddenPanel: false)
        let (view, host) = hostedPanel(h)

        // Up next lists songs 3-8; its fourth row is song 6.
        try startDrag(ofUpNextRow: 3, in: host, upNext: songs.count - 2)
        try await h.provider.skipToPrevious(deviceID: deviceID)
        h.player.advance(by: 1)
        await h.session.syncTransportFromSpotify()
        await h.queue.requestQueueRefresh(trigger: .event, allowsHiddenPanel: false)
        XCTAssertEqual(h.queue.upcomingItems[3].uri, songs[4], "song 5 slid into the grabbed row's place")

        try upNextRows(view).callOnMove(IndexSet(integer: 3), 0)
        let order = [songs[5], songs[1], songs[2], songs[3], songs[4], songs[6], songs[7]]
        XCTAssertEqual(h.queue.upcomingItems.map(\.uri), order, "the grabbed song sits at the top at once")
        try await settled(h) { h.player.upcomingURIs == order }
    }

    /// Several selected rows (not side by side) dragged down together land one after another in
    /// their order, and the rows between move up.
    func testDraggingASelectionKeepsItsOrderAtTheNewPlace() async throws {
        let h = try await playing(songs)

        // Rows 0 and 2 (songs 2 and 4) dropped after row 5 (song 7).
        let receipt = await h.queue.moveItems(fromOffsets: [0, 2], toOffset: 6)

        let order = [songs[2], songs[4], songs[5], songs[6], songs[1], songs[3], songs[7]]
        XCTAssertNotNil(receipt)
        XCTAssertEqual(h.player.upcomingURIs, order)
        XCTAssertEqual(h.queue.upcomingItems.map(\.uri), order)
    }

    /// The list takes the new order at once and keeps it while the player still has the songs
    /// out (Apple Music puts them back one at a time, #851): a read of the queue meanwhile must
    /// not show them missing and then back again.
    func testTheListKeepsTheNewOrderWhileThePlayerMovesTheSongs() async throws {
        let h = try await playing(songs)
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        h.player.moveGate = gate
        let order = [songs[1], songs[4], songs[5], songs[2], songs[3], songs[6], songs[7]]
        var shown: [[String?]] = []
        let watch = h.queue.$upcomingItems.dropFirst().sink { shown.append($0.map(\.uri)) }

        let move = Task { await h.queue.moveItems(fromOffsets: [1, 2], toOffset: 5) }
        // Both songs are out of the player's queue, waiting to go back in.
        while h.player.upcomingURIs.count != songs.count - 3 { await Task.yield() }
        XCTAssertEqual(h.queue.upcomingItems.map(\.uri), order, "the rows sit at their new place at once")
        await h.queue.requestQueueRefresh(trigger: .event, allowsHiddenPanel: false)
        XCTAssertEqual(h.queue.upcomingItems.map(\.uri), order, "a read meanwhile keeps the new order")

        open.yield()
        open.yield()
        let receipt = await move.value
        watch.cancel()

        XCTAssertNotNil(receipt)
        XCTAssertEqual(h.player.upcomingURIs, order)
        XCTAssertTrue(shown.allSatisfy { $0.count == songs.count - 1 }, "no row ever left the list: \(shown)")
    }

    /// ⌘Z right after the drop puts the old order back, also when it is pressed before the
    /// player answered the move.
    func testCommandZPutsTheOldOrderBack() async throws {
        let h = try await playing(songs)
        let manager = UndoManager()
        manager.groupsByEvent = false

        manager.beginUndoGrouping()
        let run = QueueMoveUndo.run(on: manager, queue: h.queue) {
            await h.queue.moveItems(fromOffsets: [5], toOffset: 1)
        }
        manager.endUndoGrouping()
        XCTAssertEqual(manager.undoActionName, SpotiglassL10n.string("queue.move.undoName"))
        let original = Array(songs.dropFirst())
        manager.undo()
        await run.value
        let moves = { h.player.commands.filter { $0.hasPrefix("move ") } }
        try await settled(h) {
            moves().count == 2 && h.player.upcomingURIs == original && h.queue.upcomingItems.map(\.uri) == original
        }

        XCTAssertEqual(moves().count, 2, "the song moved, then went back: \(moves())")
        XCTAssertEqual(h.player.upcomingURIs, original)
    }

    /// Undo after the song that was playing ended: the places are counted from the song playing
    /// now, so every moved song still goes back to the spot it had.
    func testUndoAfterASongEndedStillPutsTheSongsBack() async throws {
        let h = try await playing(songs)
        let moved = await h.queue.moveItems(fromOffsets: [6], toOffset: 1)
        let receipt = try XCTUnwrap(moved)
        XCTAssertEqual(h.player.upcomingURIs, [songs[1], songs[7], songs[2], songs[3], songs[4], songs[5], songs[6]])

        try await next(h)
        await h.session.syncTransportFromSpotify()
        await h.queue.requestQueueRefresh(trigger: .event, allowsHiddenPanel: false)
        await h.queue.undoMove(receipt)

        XCTAssertEqual(h.player.readState().current?.uri, songs[1])
        XCTAssertEqual(h.player.upcomingURIs, Array(songs.dropFirst(2)))
        XCTAssertEqual(h.queue.upcomingItems.map(\.uri), Array(songs.dropFirst(2)))
    }

    /// A drop on the row's own place, or right below it, moves nothing and leaves no ⌘Z.
    func testADropOnItsOwnPlaceMovesNothing() async throws {
        let h = try await playing(songs)
        let manager = UndoManager()
        manager.groupsByEvent = false
        let before = h.player.commands.count

        manager.beginUndoGrouping()
        let run = QueueMoveUndo.run(on: manager, queue: h.queue) {
            await h.queue.moveItems(fromOffsets: [3], toOffset: 4)
        }
        manager.endUndoGrouping()
        await run.value

        XCTAssertEqual(h.player.commands.count, before, "the player was not asked to move anything")
        XCTAssertFalse(manager.canUndo)
    }

    /// The song started playing between the drag and the player's turn: it stays playing and
    /// nothing else moves in its place.
    func testASongThatStartedPlayingIsNotMoved() async throws {
        let h = try await playing(songs)
        let seen = QueueSnapshot(current: songs[0], upcoming: Array(songs.dropFirst()))
        try await next(h)

        let receipt = try await h.provider.moveInQueue(
            [QueueRemoval(position: 0, uri: songs[1])], to: [3], seen: seen)

        XCTAssertNil(receipt)
        XCTAssertEqual(h.player.readState().current?.uri, songs[1])
        XCTAssertEqual(h.player.upcomingURIs, Array(songs.dropFirst(2)))
    }

    // MARK: - Spotify

    /// Spotify's Web API can't reorder the queue: its rows offer no drag, and a move asked for
    /// anyway changes nothing.
    func testSpotifyQueueHasNoDrag() async throws {
        let api = MockPlaybackAPI()
        let provider = SpotifyPlaybackProvider(playbackAPI: api)
        let session = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: api, webCommander: MockWebPlaybackCommander()))
        let queue = QueueViewModel(
            provider: provider, playbackSession: session, pollIntervalNanoseconds: 60_000_000_000)
        queue.upcomingItems = (0..<3).map { index in
            QueueItem(
                id: "queue:rest:occurrence:\(index)", name: "Song \(index)", subtitle: "Artist", albumArtURL: nil,
                durationMilliseconds: 1, uri: "spotify:track:\(index)")
        }
        let view = QueuePanelView(queueViewModel: queue, playbackViewModel: session, openArtist: { _ in })
        ViewTestHost.host(view, size: CGSize(width: 420, height: 640))

        XCTAssertThrowsError(
            try upNextRows(view).callOnMove(IndexSet(integer: 2), 0),
            "the rows can't be dragged")
        let receipt = await queue.moveItems(fromOffsets: [2], toOffset: 0)
        XCTAssertNil(receipt)
        XCTAssertEqual(queue.upcomingItems.map(\.uri), ["spotify:track:0", "spotify:track:1", "spotify:track:2"])
    }

    // MARK: - Planning a move

    func testADropCountsItsPlaceInTheListBeforeTheMove() {
        // One row down past two others.
        XCTAssertEqual(QueueMovePlan.drop([1], to: 4, count: 6)?.targets, [3])
        // Two rows up to the top.
        XCTAssertEqual(QueueMovePlan.drop([4, 2], to: 0, count: 6)?.sources, [2, 4])
        XCTAssertEqual(QueueMovePlan.drop([4, 2], to: 0, count: 6)?.targets, [0, 1])
        // To the very end.
        XCTAssertEqual(QueueMovePlan.drop([0], to: 6, count: 6)?.targets, [5])
        // Back onto its own place.
        XCTAssertNil(QueueMovePlan.drop([2], to: 2, count: 6))
        XCTAssertNil(QueueMovePlan.drop([2], to: 3, count: 6))
    }

    func testMovingReordersLikeTheList() {
        XCTAssertEqual(QueueViewModel.moving(Array("abcdef"), from: [1, 3], to: [3, 4]), Array("acebdf"))
        XCTAssertEqual(QueueViewModel.moving(Array("abcdef"), from: [5], to: [0]), Array("fabcde"))
    }

    func testAMoveLinesUpWithTheQueueAfterSongsEnded() {
        let seen = QueueSnapshot(current: "a", upcoming: ["b", "c", "d", "e"])
        let plan = QueueMovePlan.lineUp(
            [QueueRemoval(position: 3, uri: "e")], to: [1], upcomingURIs: ["c", "d", "e"], currentURI: "b",
            seen: seen)
        XCTAssertEqual(plan?.sources, [2])
        XCTAssertEqual(plan?.targets, [0])
    }

    func testAQueueThatChangedSomeOtherWayMovesNothing() {
        let seen = QueueSnapshot(current: "a", upcoming: ["b", "c", "d"])
        XCTAssertNil(
            QueueMovePlan.lineUp(
                [QueueRemoval(position: 2, uri: "d")], to: [0], upcomingURIs: ["x", "y", "z"], currentURI: "w",
                seen: seen))
    }
}

extension QueueViewModel {
    /// A drop and the player's move, as the panel runs them.
    @discardableResult
    fileprivate func moveItems(fromOffsets offsets: IndexSet, toOffset destination: Int) async -> QueueMoveReceipt? {
        guard let move = startMove(fromOffsets: offsets, toOffset: destination) else { return nil }
        return await move()
    }
}
