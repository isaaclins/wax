import Foundation

/// The row of a list that plays, when the list holds its song more than once (#1441).
struct PlayingCopy: Equatable {
    let rowID: String
    let uri: String
    /// All rows of the played list with that song, to tell that list from another one.
    let copyIDs: Set<String>
}

/// Where the player is in a list that holds a song more than once (#1441). The player's reports
/// name the song, not its row, so this starts at the row that was clicked and follows the reports
/// from there. A move it can't tie to one row leaves the place open, and every copy is marked.
struct PlayingListPlace: Equatable {
    enum Step: Equatable {
        case next
        case previous
    }

    /// How the player goes through its queue.
    struct Order: Equatable {
        /// Shuffle is known to be off: the songs come in the list's order.
        var followsList: Bool
        /// The first song follows the last one.
        var wraps: Bool
        /// The rows the player holds, in its order: it can hold less than the list (#1461).
        /// `nil` when that isn't known.
        var rows: [Int]?

        /// Starting over goes to the first row the player holds, so without its rows a move
        /// says nothing about the row it went to.
        var namesRows: Bool { followsList && (rows != nil || !wraps) }
    }

    private enum Place: Equatable {
        case at(Int)
        /// The only row with this song, reached by a jump (shuffle, a queued song): the song after
        /// it says nothing about the row it is on.
        case jumped(Int)
        /// On a song that isn't in the list (Add to Queue), which left the list at this row.
        case away(from: Int)
        case unknown
    }

    private let rowIDs: [String]
    private let uris: [String]
    private var place: Place
    /// The song the place is for.
    private(set) var uri: String
    /// The row that plays, when its song is in the list more than once and the row is certain.
    private(set) var copy: PlayingCopy?

    /// `nil` for a list without repeats: there the song alone names the row.
    init?(rowIDs: [String], uris: [String], startIndex: Int) {
        guard rowIDs.count == uris.count, uris.indices.contains(startIndex), Set(uris).count < uris.count
        else { return nil }
        self.rowIDs = rowIDs
        self.uris = uris
        place = .at(startIndex)
        uri = uris[startIndex]
        updateCopy()
    }

    /// The rows of this list the player holds; `nil` when its songs aren't this list's.
    func rows(of songs: [QueuedListSong]?) -> [Int]? {
        guard let songs, songs.allSatisfy({ uris.indices.contains($0.index) && uris[$0.index] == $0.uri }) else {
            return nil
        }
        return songs.map(\.index)
    }

    /// The player went on to the song `newURI`. `step`: which way, when that is known.
    mutating func move(to newURI: String, step: Step?, order: Order) {
        place = placeAfterMove(to: newURI, step: step, order: order)
        uri = newURI
        updateCopy()
    }

    /// The song started from the beginning: the same row again, or a copy right next to it.
    mutating func startOver(step: Step?, order: Order) {
        guard case .at(let index) = place else { return }
        guard order.followsList else {
            // Shuffle can put any copy after this one.
            if step == .next, copy != nil { place = .unknown }
            updateCopy()
            return
        }
        guard order.namesRows else {
            if copy != nil { place = .unknown }
            updateCopy()
            return
        }
        let next = row(after: index, in: order)
        if step == .next {
            if let next, uris[next] == uri { place = .at(next) }
        } else if [next, row(before: index, in: order)].compactMap({ $0 })
            .contains(where: { $0 != index && uris[$0] == uri })
        {
            place = .unknown
        }
        updateCopy()
    }

    private func placeAfterMove(to newURI: String, step: Step?, order: Order) -> Place {
        let next: Int?
        let previous: Int?
        switch place {
        case .at(let index), .jumped(let index):
            next = row(after: index, in: order)
            previous = row(before: index, in: order)
        case .away(let index):
            next = row(after: index, in: order)
            previous = index
        case .unknown:
            next = nil
            previous = nil
        }
        let rows = uris.indices.filter { uris[$0] == newURI }
        if rows.isEmpty {
            switch place {
            case .at(let index), .away(let index): return .away(from: index)
            case .jumped, .unknown: return .unknown
            }
        }
        var reached = Set<Int>()
        if order.namesRows {
            if step != .previous, let next, rows.contains(next) { reached.insert(next) }
            if step != .next, let previous, rows.contains(previous) { reached.insert(previous) }
        }
        if rows.count == 1 {
            return reached.isEmpty ? .jumped(rows[0]) : .at(rows[0])
        }
        if case .jumped = place { return .unknown }
        return reached.count == 1 ? .at(reached.first ?? rows[0]) : .unknown
    }

    private func row(after index: Int, in order: Order) -> Int? {
        guard let rows = order.rows else { return index + 1 < uris.count ? index + 1 : nil }
        guard let at = rows.firstIndex(of: index) else { return nil }
        return at + 1 < rows.count ? rows[at + 1] : order.wraps ? rows.first : nil
    }

    private func row(before index: Int, in order: Order) -> Int? {
        guard let rows = order.rows else { return index > 0 ? index - 1 : nil }
        guard let at = rows.firstIndex(of: index) else { return nil }
        return at > 0 ? rows[at - 1] : order.wraps ? rows.last : nil
    }

    private mutating func updateCopy() {
        copy = nil
        guard case .at(let index) = place else { return }
        let copyIDs = Set(uris.indices.lazy.filter { [uris, uri] in uris[$0] == uri }.map { [rowIDs] in rowIDs[$0] })
        guard copyIDs.count > 1 else { return }
        copy = PlayingCopy(rowID: rowIDs[index], uri: uri, copyIDs: copyIDs)
    }
}

@MainActor
extension PlaybackSessionViewModel {
    /// A song that begins less than this far in started over; one that changes this close to its
    /// end ended by itself.
    private static let songEdgeMilliseconds = 3_000
    /// How long a next or previous explains the next song change.
    private static let skipStepLifetime: Duration = .seconds(5)

    /// The clicked row plays as soon as the player is on its song. The song may be playing
    /// already, from another row: then the mark moves with the click.
    /// `rowIDs` is `nil` for a play that names no rows.
    func startPlayingList(rowIDs: [String]?, uris: [String], startIndex: Int) {
        let started = rowIDs.flatMap { PlayingListPlace(rowIDs: $0, uris: uris, startIndex: startIndex) }
        guard let started, started.uri != currentNowPlayingURI else {
            setPlayingList(started)
            return
        }
        startingList = started
        startingListAwaitsShuffle = false
    }

    /// A whole playlist or album starts at its first row that can play, unless shuffle is on
    /// (#1454). `rows` is `nil` when they aren't loaded.
    func startPlayingContext(rows: [TrackRowViewModel]?) {
        setPlayingList(nil)
        guard let playable = rows?.filter({ $0.playableURI != nil }), !shuffleEnabled,
            let started = PlayingListPlace(
                rowIDs: playable.map(\.id), uris: playable.compactMap(\.playableURI), startIndex: 0)
        else { return }
        if isTransportStateKnown, started.uri == currentNowPlayingURI {
            setPlayingList(started)
        } else {
            startingList = started
            startingListAwaitsShuffle = !isTransportStateKnown
        }
    }

    /// The player's shuffle was read, after the first song of a playlist may have been reported.
    func settleStartingList() {
        guard startingListAwaitsShuffle, isTransportStateKnown, startingList?.uri == currentNowPlayingURI
        else { return }
        setPlayingList(shuffleEnabled ? nil : startingList)
    }

    /// Something else plays now, or a play failed and `place` is where the player still is.
    func setPlayingList(_ place: PlayingListPlace?) {
        startingList = nil
        startingListAwaitsShuffle = false
        let copyBefore = playingList?.copy
        playingList = place
        if playingList?.copy != copyBefore { playingCopyChanges.send() }
    }

    func notePlayingListSkip(_ kind: SkipCommandDispatch.Kind) {
        playingListSkip = (kind == .next ? .next : .previous, clock.now)
    }

    /// Follows a new state of the player. Called before the state is stored: the position of the
    /// song before still says whether that song ended by itself.
    func followPlayingList(to state: PlaybackConnectionState) {
        guard playingList != nil || startingList != nil,
            let nowPlaying = state.currentTrack, let uri = nowPlaying.uri
        else { return }
        if let started = startingList, started.uri == uri || uri != currentNowPlayingURI {
            // Its first song, but shuffle may have picked it: ``settleStartingList()`` decides.
            if started.uri == uri, startingListAwaitsShuffle, !isTransportStateKnown { return }
            let isShuffled = startingListAwaitsShuffle && shuffleEnabled
            startingList = nil
            startingListAwaitsShuffle = false
            // Another song than the click's: the play didn't take, so the old list goes on.
            if started.uri == uri, !isShuffled {
                playingList = started
                playingListSkip = nil
                return
            }
        }
        guard var place = playingList else { return }
        let position = currentPositionMilliseconds ?? 0
        let isAtEnd =
            currentNowPlaying.map {
                $0.durationMilliseconds > 0 && position >= $0.durationMilliseconds - Self.songEdgeMilliseconds
            } ?? false
        let skip = playingListSkip.flatMap { clock.now < $0.at.advanced(by: Self.skipStepLifetime) ? $0.step : nil }
        // Read only when the song changed or started over: the list can be long.
        func order() -> PlayingListPlace.Order {
            PlayingListPlace.Order(
                followsList: isTransportStateKnown && !shuffleEnabled, wraps: repeatMode == .context,
                rows: place.rows(of: provider.queuedListSongs))
        }
        if uri != place.uri {
            place.move(to: uri, step: skip ?? (isAtEnd ? .next : nil), order: order())
        } else {
            // A play still on its way starts its own song over; the click named the row.
            guard inFlightPlayCommandID == nil, pendingPlayTransition == nil,
                nowPlaying.positionMilliseconds < min(position, Self.songEdgeMilliseconds),
                position >= Self.songEdgeMilliseconds || skip != nil
            else { return }
            // Repeat one plays the same row again.
            if isAtEnd, skip == nil, repeatMode == .track { return }
            place.startOver(step: skip ?? (isAtEnd ? .next : nil), order: order())
        }
        playingListSkip = nil
        playingList = place
    }
}
