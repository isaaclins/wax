import Foundation

/// The open page's songs and the library's playlists, prepared for the palette's search: one list of
/// each, let go with the page (``keep(only:)``).
///
/// ``prepare(tracks:playlists:currentUserID:)`` builds them away from the main thread as the palette
/// opens. A letter that comes before that is done, or after the list changed, builds its own.
@MainActor
final class PaletteSearchIndex {
    /// A list's text, and what it was made from. Holding on to the rows keeps their storage from being
    /// changed or used again, so the same storage always means the same rows.
    private struct Prepared<Row> {
        let rows: [Row]
        /// Stand-in names, "You" and the song counts are in the app's language.
        let locale: String
        var userID: String?
        let text: PaletteSearchText

        func isFor(_ rows: [Row], userID: String? = nil) -> Bool {
            hasSameStorage(rows) && locale == SpotiglassL10n.locale.identifier && self.userID == userID
        }

        func hasSameStorage(_ other: [Row]) -> Bool {
            rows.count == other.count
                && rows.withUnsafeBufferPointer { mine in
                    other.withUnsafeBufferPointer { mine.baseAddress == $0.baseAddress }
                }
        }
    }

    private var tracks: Prepared<TrackRowViewModel>?
    private var playlists: Prepared<PlaylistRowViewModel>?
    private var preparation: Task<Void, Never>?

    func text(tracks rows: [TrackRowViewModel]) -> PaletteSearchText {
        if let tracks, tracks.isFor(rows) { return tracks.text }
        let made = Self.prepared(rows)
        tracks = made
        return made.text
    }

    func text(playlists rows: [PlaylistRowViewModel], currentUserID: String?) -> PaletteSearchText {
        if let playlists, playlists.isFor(rows, userID: currentUserID) { return playlists.text }
        let made = Self.prepared(rows, currentUserID: currentUserID)
        playlists = made
        return made.text
    }

    /// Whether ``text(tracks:)`` has this list ready.
    func isReady(for rows: [TrackRowViewModel]) -> Bool { tracks?.isFor(rows) == true }

    /// Builds what isn't there yet, off the main thread.
    func prepare(tracks rows: [TrackRowViewModel]?, playlists lists: [PlaylistRowViewModel], currentUserID: String?) {
        preparation?.cancel()
        let songs = rows.flatMap { isReady(for: $0) ? nil : $0 }
        let library = playlists?.isFor(lists, userID: currentUserID) == true ? nil : lists
        guard songs != nil || library != nil else { return }
        preparation = Task { [weak self] in
            let made = await Task.detached(priority: .userInitiated) {
                (songs.map { Self.prepared($0) }, library.map { Self.prepared($0, currentUserID: currentUserID) })
            }.value
            // The page changed meanwhile (``keep(only:)``), or the palette opened again.
            guard let self, !Task.isCancelled else { return }
            if let songs, let tracks = made.0, tracks.isFor(songs) { self.tracks = tracks }
            if let library, let playlists = made.1, playlists.isFor(library, userID: currentUserID) {
                self.playlists = playlists
            }
        }
    }

    /// The page shows `rows` now (`nil`: a page without songs): lets go of any other page's.
    func keep(only rows: [TrackRowViewModel]?) {
        if let rows, tracks?.hasSameStorage(rows) == true { return }
        preparation?.cancel()
        tracks = nil
        if rows == nil { playlists = nil }
    }

    // periphery:ignore
    internal func waitForPreparation() async {
        await preparation?.value
    }

    nonisolated private static func prepared(_ rows: [TrackRowViewModel]) -> Prepared<TrackRowViewModel> {
        Prepared(rows: rows, locale: SpotiglassL10n.locale.identifier, text: PaletteSearchText(tracks: rows))
    }

    nonisolated private static func prepared(
        _ rows: [PlaylistRowViewModel], currentUserID: String?
    ) -> Prepared<PlaylistRowViewModel> {
        Prepared(
            rows: rows, locale: SpotiglassL10n.locale.identifier, userID: currentUserID,
            text: PaletteSearchText(playlists: rows, currentUserID: currentUserID))
    }
}

extension PaletteSearchText {
    /// The songs that can play, by what their palette row is called.
    init(tracks: [TrackRowViewModel]) {
        self.init()
        for (index, row) in tracks.enumerated() where row.playableURI != nil {
            append(row: index, names: [row.title] + row.paletteNames)
        }
    }

    init(playlists: [PlaylistRowViewModel], currentUserID: String?) {
        self.init()
        for (index, row) in playlists.enumerated() {
            append(
                row: index, names: [row.title] + row.paletteKeywords,
                subtitle: row.ownerTracksLine(currentUserID: currentUserID))
        }
    }
}

extension TrackRowViewModel {
    /// What the palette finds the song by besides its title. Its subtitle is among them, so a match on
    /// the subtitle alone never counts for less.
    var paletteNames: [String] { [subtitle] + artistRefs.map(\.name) }
}

extension PlaylistRowViewModel {
    /// What the palette finds the playlist by besides its title and subtitle.
    var paletteKeywords: [String] { [localizedOwner(), title, id] }
}
