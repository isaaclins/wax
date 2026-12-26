import Combine
import SwiftUI

/// Shows `content` with one value read from the player, and runs it again only when that value
/// changes.
///
/// Observing the whole player session re-ran every observer on each play/pause and each new
/// track: the browser, the sidebar, the detail column and every visible track and playlist row,
/// though only the playing rows looked any different (#422). A row reads its own value through
/// this instead, so a change of the player re-runs only the rows whose value changed.
struct PlaybackValueReader<Value: Equatable, Content: View>: View {
    private let value: () -> Value
    private let changes: AnyPublisher<Value, Never>
    private let content: (Value) -> Content
    /// The value the body last drew. A reference, so the body can note it without running again.
    @State private var drawn = DrawnValue<Value>()
    /// Bumped when a change differs from what was drawn, which runs the body again.
    @State private var revision = 0

    /// - Parameters:
    ///   - value: The value now.
    ///   - changes: The value after each change of the player; repeats are ignored.
    init(
        value: @escaping () -> Value,
        changes: AnyPublisher<Value, Never>,
        @ViewBuilder content: @escaping (Value) -> Content
    ) {
        self.value = value
        self.changes = changes
        self.content = content
    }

    var body: some View {
        // Read fresh, so a parent that hands in new rows is never one change behind. Reading
        // `revision` is what ties this body to the player.
        let _ = revision
        let current = value()
        // Compared against what was drawn, not against the first value this view was built with:
        // a view kept across pages (a page header going from one playlist to the next) was built
        // for the first one, and a change back to that value was dropped (#834).
        let _ = drawn.note(current)
        content(current)
            .onReceive(changes) { newValue in
                if newValue != drawn.value { revision &+= 1 }
            }
    }
}

/// What a ``PlaybackValueReader`` last drew. Not observed: noting it must not run the body again.
private final class DrawnValue<Value> {
    private(set) var value: Value?

    func note(_ value: Value) {
        self.value = value
    }
}

/// Whether a track row is the one playing, and whether it plays or is paused.
struct TrackRowPlaybackMark: Equatable {
    var isCurrent: Bool
    var isPlaying: Bool

    static let notPlaying = TrackRowPlaybackMark(isCurrent: false, isPlaying: false)

    /// The mark of `track`, given the URI its list marks as playing, and the row when the list
    /// has that song more than once and it is known which one plays (#1441). Only the playing row
    /// carries the play state: a row that isn't playing looks the same whether the player plays or
    /// not, so play/pause leaves it alone.
    static func resolve(
        track: TrackRowViewModel,
        markedURI: String?,
        markedRowID: String? = nil,
        connectionState: PlaybackConnectionState
    ) -> TrackRowPlaybackMark {
        guard let uri = track.playableURI, uri == markedURI, markedRowID == nil || markedRowID == track.id else {
            return .notPlaying
        }
        return TrackRowPlaybackMark(
            isCurrent: true,
            isPlaying: PlaylistBrowserPlaybackHelpers.isCurrentlyPlaying(connectionState: connectionState)
        )
    }
}

/// Where track rows read the player's state from (#422).
@MainActor
struct TrackRowPlaybackSource {
    private let connectionState: @MainActor () -> PlaybackConnectionState
    private let connectionStateChanges: AnyPublisher<PlaybackConnectionState, Never>
    private let playingCopy: @MainActor () -> PlayingCopy?
    /// The player session the marks follow.
    let sessionID: ObjectIdentifier

    init(session: PlaybackSessionViewModel) {
        sessionID = ObjectIdentifier(session)
        connectionState = { [weak session] in session?.connectionState ?? .disconnected }
        connectionStateChanges = session.connectionStatePublisher
            .merge(with: session.playingCopyChanges.compactMap { [weak session] in session?.connectionState })
            .eraseToAnyPublisher()
        playingCopy = { [weak session] in session?.playingList?.copy }
    }

    /// The marks of the rows of one list. Build it once per list and hand it to each of its rows.
    func marks(in rows: [TrackRowViewModel]) -> TrackListPlaybackMarks {
        TrackListPlaybackMarks(
            rows: rows, connectionState: connectionState, connectionStateChanges: connectionStateChanges,
            playingCopy: playingCopy)
    }
}

/// One ``TrackListPlaybackMarks`` per list, kept while its rows stay the same (#683). A list that
/// keeps the rows it doesn't build again holds on to the marks those rows were built with; a new
/// marks per body would leave several on screen, each looking for the playing row on every pause.
@MainActor
final class TrackListPlaybackMarksCache {
    private var rows: [TrackRowViewModel] = []
    private var sessionID: ObjectIdentifier?
    private var cached: TrackListPlaybackMarks?

    func marks(in rows: [TrackRowViewModel], from source: TrackRowPlaybackSource) -> TrackListPlaybackMarks {
        if let cached, source.sessionID == sessionID, rows == self.rows { return cached }
        let marks = source.marks(in: rows)
        self.rows = rows
        sessionID = source.sessionID
        cached = marks
        return marks
    }
}

/// Which row of one list is playing, worked out once per change of the player and shared by all
/// of the list's rows. An Apple Music song started from another list is found by title, artists
/// and length among all the rows (#396); done by each row, one pause on a list of 1000 songs
/// cost about 0.3 to 0.5 s on the main thread.
@MainActor
final class TrackListPlaybackMarks {
    private let rows: [TrackRowViewModel]
    private let connectionState: @MainActor () -> PlaybackConnectionState
    private let connectionStateChanges: AnyPublisher<PlaybackConnectionState, Never>
    private let playingCopy: @MainActor () -> PlayingCopy?
    /// The song and row marked as playing.
    private struct Marked {
        let uri: String?
        /// Set when the list has that song more than once and it is known which one plays.
        let rowID: String?
    }
    /// What the rows mark as playing, and what it was worked out for.
    private var resolved: (state: PlaybackConnectionState, copy: PlayingCopy?, marked: Marked)?

    fileprivate init(
        rows: [TrackRowViewModel],
        connectionState: @escaping @MainActor () -> PlaybackConnectionState,
        connectionStateChanges: AnyPublisher<PlaybackConnectionState, Never>,
        playingCopy: @escaping @MainActor () -> PlayingCopy?
    ) {
        self.rows = rows
        self.connectionState = connectionState
        self.connectionStateChanges = connectionStateChanges
        self.playingCopy = playingCopy
    }

    /// Whether `track` is the one playing now.
    func mark(of track: TrackRowViewModel) -> TrackRowPlaybackMark {
        mark(of: track, connectionState: connectionState())
    }

    /// The row for `track`, built with its mark and built again only when the mark changes.
    func row<Row: View>(
        for track: TrackRowViewModel,
        @ViewBuilder content: @escaping (TrackRowPlaybackMark) -> Row
    ) -> PlaybackValueReader<TrackRowPlaybackMark, Row> {
        PlaybackValueReader(
            value: { [self] in mark(of: track) },
            changes:
                connectionStateChanges
                .map { [self] in mark(of: track, connectionState: $0) }
                .eraseToAnyPublisher(),
            content: content
        )
    }

    private func mark(of track: TrackRowViewModel, connectionState: PlaybackConnectionState) -> TrackRowPlaybackMark {
        #if DEBUG
            // Each row the list built listens to the player, so this runs once per such row and
            // change: a test can tell whether a press reached every song or only those on screen (#662).
            ViewBodyTally.record("TrackListPlaybackMarks.rowMark")
        #endif
        let marked = marked(connectionState: connectionState)
        return TrackRowPlaybackMark.resolve(
            track: track,
            markedURI: marked.uri,
            markedRowID: marked.rowID,
            connectionState: connectionState
        )
    }

    private func marked(connectionState: PlaybackConnectionState) -> Marked {
        // The position doesn't change which row plays.
        let state = connectionState.ignoringPosition
        let copy = playingCopy()
        if let resolved, resolved.state == state, resolved.copy == copy { return resolved.marked }
        #if DEBUG
            ViewBodyTally.record("TrackListPlaybackMarks.markedURI")
        #endif
        // An Apple Music song started from another list carries that list's id (#396).
        let uri = PlaylistBrowserPlaybackHelpers.rowURI(
            markedAs: PlaylistBrowserPlaybackHelpers.currentPlaybackURI(connectionState: state),
            connectionState: state,
            rows: rows
        )
        let marked = Marked(uri: uri, rowID: copy.flatMap { rowID(of: $0, markedURI: uri) })
        resolved = (state, copy, marked)
        return marked
    }

    /// The row of the copy that plays, when this is the list it was started from, in any order.
    /// Another list, or that list changed since, has the song in other rows: then every copy is
    /// marked.
    private func rowID(of copy: PlayingCopy, markedURI: String?) -> String? {
        guard copy.uri == markedURI else { return nil }
        let rowIDs = Set(rows.lazy.filter { $0.playableURI == markedURI }.map(\.id))
        return rowIDs == copy.copyIDs ? copy.rowID : nil
    }
}

/// Whether a sidebar playlist is the one playing, and whether it plays or is paused.
struct PlaylistRowPlaybackMark: Equatable {
    var isActive: Bool
    var isPlaying: Bool

    static func resolve(
        playlistID: String,
        activePlaylistID: String?,
        connectionState: PlaybackConnectionState
    ) -> PlaylistRowPlaybackMark {
        let isActive = playlistID == activePlaylistID
        return PlaylistRowPlaybackMark(
            isActive: isActive,
            isPlaying: isActive && PlaylistBrowserPlaybackHelpers.isCurrentlyPlaying(connectionState: connectionState)
        )
    }
}

extension PlaybackSessionViewModel {
    /// The sidebar row for `playlistID`, built with its mark and built again only when the mark
    /// changes (#422).
    func playlistRow<Row: View>(
        _ playlistID: String,
        @ViewBuilder content: @escaping (PlaylistRowPlaybackMark) -> Row
    ) -> PlaybackValueReader<PlaylistRowPlaybackMark, Row> {
        PlaybackValueReader(
            value: { [weak self] in
                PlaylistRowPlaybackMark.resolve(
                    playlistID: playlistID,
                    activePlaylistID: self?.activePlaylistID,
                    connectionState: self?.connectionState ?? .disconnected
                )
            },
            // `$activePlaylistID` announces the new id before storing it, so the mark is built
            // from what the publishers deliver, not read back from the session.
            changes: Publishers.CombineLatest($activePlaylistID, connectionStatePublisher)
                .map { activePlaylistID, connectionState in
                    PlaylistRowPlaybackMark.resolve(
                        playlistID: playlistID,
                        activePlaylistID: activePlaylistID,
                        connectionState: connectionState
                    )
                }
                .eraseToAnyPublisher(),
            content: content
        )
    }
}
