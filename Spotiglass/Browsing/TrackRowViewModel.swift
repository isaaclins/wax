import Foundation

struct TrackRowViewModel: Equatable, Identifiable {
    let id: String
    /// Canonical Spotify track ID. Playlist rows keep ``id`` occurrence-qualified
    /// for selection, so pinning and badge state use this separate identity.
    let spotifyTrackID: String?
    /// 1-based row index in playlist / artist track lists (for ``TrackListRow``).
    private(set) var listPosition: Int
    /// Text the row was built with. Fallbacks and badges are looked up when shown, so a row
    /// on screen follows a language switch (#548).
    private let titleText: LocalizedText
    private let subtitleText: LocalizedText
    private let badge: LocalizedText?
    var title: String { titleText.string }
    var subtitle: String { subtitleText.string }
    var badgeText: String? { badge?.string }
    let artworkURL: URL?
    let durationText: String
    /// Carried as a number so nothing has to read the length back out of its own
    /// display text (#159).
    let durationMilliseconds: Int
    /// The album the song is on, for sorting a playlist by album (#1052). `nil` for an episode,
    /// a local file or a row the service sent without one.
    let albumName: String?
    let isUnavailable: Bool
    /// Tracked alongside ``badgeText`` so pin/queue paths can recognise explicit
    /// tracks after the badge string is localized.
    let isExplicit: Bool
    let playableURI: String?
    let artistRefs: [MusicArtistRef]
    /// The artists as the service named them, for a song listed without ``artistRefs`` (an Apple
    /// Music saved song names only its credit): Go to Artist still has something to open (#1049).
    let artistNames: [String]
    /// The song's album, for Go to Album (#1049): `nil` for a song without one (an episode, a
    /// local file). Its ID may be missing (an Apple Music saved song names only the title).
    let album: AlbumTapTarget?
    /// Shows the "In your library" mark on an album page's saved songs (#658).
    private(set) var isInLibrary = false

    /// The row as a track keyed by its library ID, for a provider that lists a saved song before
    /// its library does (#596). `nil` for a row that can't be saved.
    var shownTrack: MusicTrack? {
        guard let uri = playableURI, let id = LibraryEditableTrackURI.trackID(uri) else { return nil }
        return MusicTrack(
            id: id,
            name: title,
            artists: artistRefs.isEmpty ? [subtitle] : artistRefs.map(\.name),
            artistRefs: artistRefs,
            albumArtworkURL: artworkURL,
            durationMilliseconds: durationMilliseconds,
            isExplicit: isExplicit,
            isPlayable: true,
            linkedFromID: nil,
            uri: uri
        )
    }

    /// The same row at another spot in its list, with the same ``id`` so the list keeps it (#543).
    func at(listPosition: Int) -> TrackRowViewModel {
        var moved = self
        moved.listPosition = listPosition
        return moved
    }

    /// The same row with its "In your library" mark set, after a save or removal (#668).
    func marked(inLibrary: Bool) -> TrackRowViewModel {
        var marked = self
        marked.isInLibrary = inLibrary
        return marked
    }

    /// Builds playlist rows with stable numbering without allocating `enumerated()` in SwiftUI bodies.
    static func numberedPlaylistRows(_ items: [MusicPlaylistTrackItem]) -> [TrackRowViewModel] {
        items.enumerated().map { index, item in
            TrackRowViewModel(item, listPosition: index + 1)
        }
    }

    /// Builds artist (or album) top-track rows with stable numbering.
    static func numberedTopTracks(_ tracks: [MusicTrack]) -> [TrackRowViewModel] {
        tracks.enumerated().map { index, track in
            TrackRowViewModel(topTrack: track, listPosition: index + 1)
        }
    }

    init(_ item: MusicPlaylistTrackItem, listPosition: Int) {
        self.listPosition = listPosition
        self.id = item.id

        switch item.content {
        case .track(let track):
            self.spotifyTrackID = PinnedItem.canonicalTrackID(for: track)
            self.titleText = .musicName(track.name, kind: .track)
            self.subtitleText = .musicNames(track.artists, kind: .artist)
            self.artworkURL = track.albumArtworkURL
            self.durationText = TrackDuration.text(milliseconds: track.durationMilliseconds)
            self.durationMilliseconds = max(0, track.durationMilliseconds)
            self.albumName = track.albumName
            self.badge =
                track.isPlayable == false
                ? LocalizedText(
                    SpotiglassL10n.string("browser.trackBadge.unavailable"),
                    comparedByKey: "browser.trackBadge.unavailable")
                : (track.isExplicit
                    ? LocalizedText(
                        SpotiglassL10n.string("browser.trackBadge.explicit"),
                        comparedByKey: "browser.trackBadge.explicit") : nil)
            self.isUnavailable = track.isPlayable == false
            self.isExplicit = track.isExplicit
            self.playableURI = track.isPlayable == false ? nil : track.uri
            self.artistRefs = track.artistRefs
            self.artistNames = track.artists
            self.album = Self.album(name: track.albumName, id: track.albumID)
        case .episode(let episode):
            self.spotifyTrackID = nil
            self.titleText = .musicName(episode.name, kind: .episode)
            self.subtitleText =
                episode.showName.map { name in LocalizedText(verbatim: name) }
                ?? LocalizedText(
                    SpotiglassL10n.string("browser.trackBadge.podcastEpisode"),
                    comparedByKey: "browser.trackBadge.podcastEpisode")
            self.artworkURL = episode.artworkURL
            self.durationText = TrackDuration.text(milliseconds: episode.durationMilliseconds)
            self.durationMilliseconds = max(0, episode.durationMilliseconds)
            self.albumName = nil
            self.badge =
                episode.isPlayable == false
                ? LocalizedText(
                    SpotiglassL10n.string("browser.trackBadge.unavailableEpisode"),
                    comparedByKey: "browser.trackBadge.unavailableEpisode")
                : LocalizedText(
                    SpotiglassL10n.string("browser.trackBadge.episode"), comparedByKey: "browser.trackBadge.episode")
            self.isUnavailable = episode.isPlayable == false
            self.isExplicit = false
            self.playableURI = episode.isPlayable == false ? nil : episode.uri
            self.artistRefs = []
            self.artistNames = []
            self.album = nil
        case .localTrack(let track):
            self.spotifyTrackID = nil
            self.titleText = .musicName(track.name, kind: .track)
            self.subtitleText =
                track.artists.isEmpty
                ? LocalizedText(
                    SpotiglassL10n.string("browser.trackBadge.localTrack"),
                    comparedByKey: "browser.trackBadge.localTrack")
                : .musicNames(track.artists, kind: .artist)
            self.artworkURL = nil
            self.durationText = TrackDuration.text(milliseconds: track.durationMilliseconds)
            self.durationMilliseconds = max(0, track.durationMilliseconds)
            self.albumName = nil
            self.badge = LocalizedText(
                SpotiglassL10n.string("browser.trackBadge.local"), comparedByKey: "browser.trackBadge.local")
            self.isUnavailable = false
            self.isExplicit = false
            self.playableURI = nil
            self.artistRefs = []
            self.artistNames = []
            self.album = nil
        case .unavailable(let reason):
            self.spotifyTrackID = nil
            self.titleText = LocalizedText(
                SpotiglassL10n.string("browser.trackBadge.unavailableItem"),
                comparedByKey: "browser.trackBadge.unavailableItem")
            self.subtitleText = LocalizedText(Self.text(for: reason), comparedBy: reason)
            self.artworkURL = nil
            self.durationText = TrackDuration.unknownText
            self.durationMilliseconds = 0
            self.albumName = nil
            self.badge = LocalizedText(
                SpotiglassL10n.string("browser.trackBadge.unavailable"), comparedByKey: "browser.trackBadge.unavailable"
            )
            self.isUnavailable = true
            self.isExplicit = false
            self.playableURI = nil
            self.artistRefs = []
            self.artistNames = []
            self.album = nil
        }
    }

    init(topTrack track: MusicTrack, listPosition: Int) {
        self.listPosition = listPosition
        self.id = track.id
        self.spotifyTrackID = PinnedItem.canonicalTrackID(for: track)
        self.titleText = .musicName(track.name, kind: .track)
        self.subtitleText = .musicNames(track.artists, kind: .artist)
        self.artworkURL = track.albumArtworkURL
        self.durationText = TrackDuration.text(milliseconds: track.durationMilliseconds)
        self.durationMilliseconds = max(0, track.durationMilliseconds)
        self.albumName = track.albumName
        self.badge =
            track.isPlayable == false
            ? LocalizedText(
                SpotiglassL10n.string("browser.trackBadge.unavailable"), comparedByKey: "browser.trackBadge.unavailable"
            )
            : (track.isExplicit
                ? LocalizedText(
                    SpotiglassL10n.string("browser.trackBadge.explicit"), comparedByKey: "browser.trackBadge.explicit")
                : nil)
        self.isUnavailable = track.isPlayable == false
        self.isExplicit = track.isExplicit
        self.playableURI = track.isPlayable == false ? nil : track.uri
        self.artistRefs = track.artistRefs
        self.artistNames = track.artists
        self.album = Self.album(name: track.albumName, id: track.albumID)
        self.isInLibrary = track.isInLibrary
    }

    /// Projects a queue item into the row shape used by the shared Spotify
    /// mutation menu. Queue occurrences have their own IDs, so the catalog
    /// track ID is derived from the URI instead.
    init(queueItem item: QueueItem, listPosition: Int = 1) {
        self.listPosition = listPosition
        self.id = item.id
        let uri = item.playableURI
        if let uri, uri.hasPrefix("spotify:track:") {
            let trackID = String(uri.dropFirst("spotify:track:".count))
            self.spotifyTrackID = trackID.isEmpty ? nil : trackID
        } else {
            self.spotifyTrackID = nil
        }
        self.titleText = .musicName(item.name, kind: .track)
        self.subtitleText = LocalizedText(item.subtitleInAppLanguage, comparedBy: item.subtitle)
        self.artworkURL = item.albumArtURL
        self.durationText = TrackDuration.text(milliseconds: item.durationMilliseconds)
        self.durationMilliseconds = max(0, item.durationMilliseconds)
        self.albumName = item.albumName
        self.badge =
            uri?.hasPrefix("spotify:episode:") == true
            ? LocalizedText(
                SpotiglassL10n.string("browser.trackBadge.episode"), comparedByKey: "browser.trackBadge.episode")
            : nil
        self.isUnavailable = uri == nil
        self.isExplicit = false
        self.playableURI = uri
        self.artistRefs = item.artistTapTargets.compactMap { target in
            guard let id = target.id else { return nil }
            return MusicArtistRef(id: id, name: target.name)
        }
        self.artistNames = item.artistTapTargets.map(\.name)
        self.album = uri?.contains(":episode:") == true ? nil : Self.album(name: item.albumName, id: item.albumID)
    }

    /// The album a song names, when it names one by title or ID.
    private static func album(name: String?, id: String?) -> AlbumTapTarget? {
        let title = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let id = id.flatMap { $0.isEmpty ? nil : $0 }
        guard !title.isEmpty || id != nil else { return nil }
        return AlbumTapTarget(id: id, name: title)
    }

    /// What Go to Artist lists for this song (#1049): its artists with their IDs, else the names
    /// it came with, which a click looks up as the player bar's links do (#637).
    var artistTargets: [ArtistTapTarget] {
        QueueItem.artistTapTargets(artistRefs: artistRefs, fallbackNames: artistNames)
    }

    /// The row's Spotify track, the seed for a library continuation; `nil` for Apple Music
    /// songs, episodes, locals, and unavailable rows.
    func spotifyTrackForPinning() -> MusicTrack? {
        guard let playableURI, playableURI.hasPrefix("spotify:track:") else { return nil }
        return pinnableTrack()
    }

    /// The row's track as pins store it: a Spotify track or an Apple Music song. `nil` for
    /// episodes, locals, and unavailable rows. Every row pin path (context menu, Playback
    /// menu, drag) goes through here, so an Apple Music song pins and unpins from its row the
    /// same way the palette pins it.
    private func pinnableTrack() -> MusicTrack? {
        guard let spotifyTrackID,
            let playableURI,
            Self.pinnableURIPrefixes.contains(where: playableURI.hasPrefix)
        else { return nil }
        let names: [String] =
            artistRefs.map(\.name).isEmpty
            ? subtitle.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter {
                !$0.isEmpty
            }
            : artistRefs.map(\.name)
        return MusicTrack(
            id: spotifyTrackID,
            name: title,
            artists: names,
            artistRefs: artistRefs,
            albumArtworkURL: artworkURL,
            durationMilliseconds: durationMilliseconds,
            isExplicit: isExplicit,
            isPlayable: !isUnavailable,
            linkedFromID: nil,
            uri: playableURI
        )
    }

    private static func text(for reason: MusicUnavailableReason) -> String {
        switch reason {
        case .track: SpotiglassL10n.string("browser.unavailableReason.track")
        case .episode: SpotiglassL10n.string("browser.unavailableReason.episode")
        case .noPlayableContent: SpotiglassL10n.string("browser.unavailableReason.noPlayableContent")
        }
    }

    private static let pinnableURIPrefixes = ["spotify:track:", "applemusic:song:"]

    func pinnedTrackItem() -> PinnedItem? {
        guard let track = pinnableTrack() else { return nil }
        return .track(track)
    }
}
