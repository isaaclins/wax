import Foundation

/// How a playlist page lists its songs (#1052): in the playlist's saved order, or by one of its
/// columns, either way round. Only the page changes: the playlist keeps its saved order, and the
/// rows keep their playlist number.
struct PlaylistTrackSort: Hashable {
    enum Key: String, CaseIterable, Identifiable {
        case title
        case artist
        case album
        case duration

        var id: String { rawValue }

        /// Literal keys, so the localization audit finds each one in use.
        var titleKey: String {
            switch self {
            case .title: "playlist.sort.title"
            case .artist: "playlist.sort.artist"
            case .album: "playlist.sort.album"
            case .duration: "playlist.sort.duration"
            }
        }
    }

    /// `nil` lists the songs in the playlist's saved order.
    var key: Key?
    var ascending = true

    static let playlistOrder = PlaylistTrackSort()

    var isPlaylistOrder: Bool { key == nil }

    /// The rows in this order. Rows that compare the same keep their playlist order, and a row
    /// without the value (a song with no album, an item with no length) goes last either way
    /// round, the way the Music app lists them.
    func apply(to tracks: [TrackRowViewModel]) -> [TrackRowViewModel] {
        guard let key else { return tracks }
        let ascending = ascending
        let keyed = tracks.map { (row: $0, value: Self.value(of: $0, for: key)) }
        return keyed.sorted { lhs, rhs in
            switch (lhs.value, rhs.value) {
            case (nil, nil):
                return lhs.row.listPosition < rhs.row.listPosition
            case (nil, _):
                return false
            case (_, nil):
                return true
            case (.some(let left), .some(let right)):
                let order = left.compare(to: right)
                if order == .orderedSame { return lhs.row.listPosition < rhs.row.listPosition }
                return ascending ? order == .orderedAscending : order == .orderedDescending
            }
        }.map(\.row)
    }

    private enum Value {
        case text(String)
        case number(Int)

        func compare(to other: Value) -> ComparisonResult {
            switch (self, other) {
            case (.text(let left), .text(let right)):
                // Finder's order: case and accents were folded away and numbers padded once per
                // row, so "Track 2" comes before "Track 10" with a plain compare. A locale-aware
                // compare per pair took 37 ms for 2,000 songs, most of the 50 ms a pick may take (#656).
                return left == right ? .orderedSame : (left < right ? .orderedAscending : .orderedDescending)
            case (.number(let left), .number(let right)):
                return left == right ? .orderedSame : (left < right ? .orderedAscending : .orderedDescending)
            default:
                return .orderedSame
            }
        }
    }

    private static func value(of row: TrackRowViewModel, for key: Key) -> Value? {
        switch key {
        case .title:
            return text(row.title)
        case .artist:
            return text(row.subtitle)
        case .album:
            return row.albumName.flatMap(text)
        case .duration:
            return row.durationMilliseconds > 0 ? .number(row.durationMilliseconds) : nil
        }
    }

    /// `string` without case and accents, each run of digits padded to the same width.
    static func sortKey(_ string: String) -> String {
        let folded = string.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        var key = ""
        key.reserveCapacity(folded.utf8.count + 8)
        var digits = ""
        func flushDigits() {
            guard !digits.isEmpty else { return }
            let trimmed = digits.drop { $0 == "0" }
            key += String(repeating: "0", count: max(0, 12 - trimmed.count)) + trimmed
            digits = ""
        }
        for character in folded {
            if character.isASCII, character.isNumber {
                digits.append(character)
            } else {
                flushDigits()
                key.append(character)
            }
        }
        flushDigits()
        return key
    }

    private static func text(_ string: String) -> Value? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return .text(sortKey(trimmed))
    }
}

/// The sorted rows of one page, worked out again only when its rows or its sort change: the page's
/// body runs on many changes that touch neither, and a 2,000-song playlist shouldn't be sorted
/// again for each of them.
///
/// Right after the sort changes it hands out only the first ``firstSongCount`` songs, which fill
/// any window, and calls `listInFull` once that frame is on screen to list the rest. The page
/// shows a new sort in a new list: with all of a 1,000-song playlist in it the pick took 70 ms to
/// show, with the first 100 61 ms (#656, #1077).
@MainActor
final class PlaylistTrackSortCache {
    static let firstSongCount = 100

    private var tracks: [TrackRowViewModel] = []
    private var sort = PlaylistTrackSort.playlistOrder
    private var sorted: [TrackRowViewModel] = []
    /// The playlist and sort the page listed last, to tell a new pick from a new page.
    private var listed: (playlistID: String, sort: PlaylistTrackSort)?
    /// Set from a new pick until the frame that shows its first songs is on screen.
    private var listsFirstSongsOnly = false

    func rows(
        _ tracks: [TrackRowViewModel],
        sortedBy sort: PlaylistTrackSort,
        inPlaylist playlistID: String? = nil,
        listInFull: (@MainActor () -> Void)? = nil
    ) -> [TrackRowViewModel] {
        let rows = sortedRows(tracks, sortedBy: sort)
        if let playlistID, let listInFull {
            let previous = listed
            listed = (playlistID, sort)
            if let previous, previous.playlistID == playlistID, previous.sort != sort, !listsFirstSongsOnly {
                listsFirstSongsOnly = true
                MainRunLoop.afterThisFrame { [weak self] in
                    self?.listsFirstSongsOnly = false
                    listInFull()
                }
            }
        }
        return listsFirstSongsOnly ? Array(rows.prefix(Self.firstSongCount)) : rows
    }

    private func sortedRows(_ tracks: [TrackRowViewModel], sortedBy sort: PlaylistTrackSort) -> [TrackRowViewModel] {
        guard !sort.isPlaylistOrder else { return tracks }
        if sort == self.sort, tracks == self.tracks { return sorted }
        self.tracks = tracks
        self.sort = sort
        sorted = sort.apply(to: tracks)
        return sorted
    }
}

/// How each playlist page lists its songs, by playlist ID (#1052). A playlist without an entry
/// lists them in its saved order. Kept for the session, like the page's scroll spot. Observed only
/// by the playlist page, through ``PlaylistTrackSortReader``.
@MainActor
final class PlaylistTrackSorts: ObservableObject {
    @Published private(set) var byPlaylist: [String: PlaylistTrackSort] = [:]

    func sort(forPlaylist playlistID: String) -> PlaylistTrackSort {
        byPlaylist[playlistID] ?? .playlistOrder
    }

    func set(_ sort: PlaylistTrackSort, forPlaylist playlistID: String) {
        guard self.sort(forPlaylist: playlistID) != sort else { return }
        byPlaylist[playlistID] = sort.isPlaylistOrder ? nil : sort
    }
}

extension PlaylistBrowserViewModel {
    func trackSort(forPlaylist playlistID: String) -> PlaylistTrackSort {
        trackSorts.sort(forPlaylist: playlistID)
    }

    func setTrackSort(_ sort: PlaylistTrackSort, forPlaylist playlistID: String) {
        trackSorts.set(sort, forPlaylist: playlistID)
    }

    /// The page's rows in the order it shows them, for playing from it: a double-click or Play
    /// goes on through the songs in the order on screen, as in the Spotify and Music apps.
    func shownOrder(of detail: PlaylistDetailViewModel) -> PlaylistDetailViewModel {
        let sort = trackSort(forPlaylist: detail.playlist.id)
        guard !sort.isPlaylistOrder, !detail.playlist.isAlbumDetail else { return detail }
        return PlaylistDetailViewModel(playlist: detail.playlist, tracks: sort.apply(to: detail.tracks))
    }
}
