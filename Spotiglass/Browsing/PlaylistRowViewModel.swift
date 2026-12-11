import Foundation

struct PlaylistRowViewModel: Equatable, Identifiable {
    let id: String
    let title: String
    let owner: String
    /// Spotify user id for the playlist owner; empty for album rows where owner is artist text.
    let ownerID: String
    let trackCount: Int?
    let trackCountText: String
    let artworkURL: URL?
    private(set) var snapshotID: String
    /// The playlist has no name and ``title`` is the stand-in from when the row was built.
    let isUnnamed: Bool

    /// The name to build the playlist from again (for a pin, a menu, the palette): as the service
    /// sent it, so the stand-in from when the row was built isn't kept as a real name (#547).
    let playlistName: String

    /// An album page's artists, each linked to its page where the album's songs name it by ID
    /// (#1061). Empty for playlists, and for an album none of whose artists could be found:
    /// then the line stays plain text.
    private(set) var albumArtistCredits: [HomeArtistCredit] = []

    /// The description the playlist was listed with, when the listing gives one (Spotify's do,
    /// `""` for none): the page shows it without asking again (#1178). `nil`: the page asks.
    private(set) var listedDescription: String?

    var isAlbumDetail: Bool {
        snapshotID.hasPrefix("album-")
    }

    init(_ playlist: MusicPlaylistSummary) {
        self.id = playlist.id
        self.title = playlist.name
        self.owner = playlist.ownerName
        self.ownerID = playlist.ownerID
        self.trackCount = playlist.trackCount
        if let trackCount = playlist.trackCount {
            self.trackCountText = SpotiglassL10n.format("browser.trackCount", Int64(trackCount))
        } else if playlist.snapshotID == AppleMusicItemMapping.playlistSnapshotID {
            self.trackCountText = ""
        } else {
            self.trackCountText = SpotiglassL10n.string("browser.trackCountUnavailable")
        }
        self.artworkURL = playlist.imageURL
        self.snapshotID = playlist.snapshotID
        self.isUnnamed = playlist.isUnnamed
        self.playlistName = playlist.nameAsSent
        self.listedDescription = playlist.description
    }

    /// The same playlist at the snapshot an edit made from here returned (#543).
    func at(snapshotID: String) -> PlaylistRowViewModel {
        var moved = self
        moved.snapshotID = snapshotID
        return moved
    }

    /// Rows outlive a language switch, so a stand-in name is resolved when the row renders,
    /// like the Liked Songs title (#547).
    func localizedTitle(locale: Locale = SpotiglassL10n.locale) -> String {
        guard id == SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID else {
            if isUnnamed {
                return UnnamedMusicItem.playlist.placeholder(locale: locale)
            }
            return isAlbumDetail ? UnnamedMusicItem.displayName(title, kind: .album, locale: locale) : title
        }
        return SpotiglassL10n.string("browser.likedSongs.title", locale: locale)
    }

    /// The signed-in user's profile name is raw data. An empty name is the
    /// virtual Liked Songs row's fallback, which must be resolved at render
    /// time so an in-app language switch updates cached rows too.
    func localizedOwner(locale: Locale = SpotiglassL10n.locale) -> String {
        // An album's line is its artists, or "Album" for a pin without a year, in the language of
        // the moment (#571).
        if isAlbumDetail { return AlbumLine.shown(owner, locale: locale) }
        guard id == SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID,
            owner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return AppleMusicItemMapping.localizedOwnerName(owner, ownerID: ownerID, locale: locale) }
        return SpotiglassL10n.string("browser.likedSongs.owner.you", locale: locale)
    }

    func localizedTrackCountText(locale: Locale = SpotiglassL10n.locale) -> String {
        let translated: String
        if id == SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID, trackCount == nil {
            translated = SpotiglassL10n.string("browser.likedSongs.savedTracks", locale: locale)
        } else if let trackCount {
            translated = SpotiglassL10n.format("browser.trackCount", locale: locale, Int64(trackCount))
        } else if snapshotID == AppleMusicItemMapping.playlistSnapshotID {
            // Apple Music lists library playlists without their tracks and the count arrives a
            // moment later; until then, or if it never does, the row says nothing rather than
            // calling every playlist broken (#407).
            translated = ""
        } else {
            translated = SpotiglassL10n.string("browser.trackCountUnavailable", locale: locale)
        }
        // Keep the legacy cached property useful to callers while preferring
        // the explicitly requested locale after a language switch.
        return trackCountText == translated ? trackCountText : translated
    }

    func ownerTracksLine(currentUserID: String?, locale: Locale = SpotiglassL10n.locale) -> String {
        PlaylistOwnerDisplay.ownerTracksLine(
            ownerName: localizedOwner(locale: locale),
            ownerID: ownerID,
            trackCountText: localizedTrackCountText(locale: locale),
            currentUserID: currentUserID,
            locale: locale
        )
    }

    /// Virtual library row for Liked Songs (sidebar and detail header). Pass `totalTrackCount: nil` for the sidebar before counts are known (`trackCountText` becomes “Saved tracks”).
    init(likedSongsOwnerDisplay: String, totalTrackCount: Int?, artworkURL: URL?) {
        self.id = SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID
        self.title = SpotiglassL10n.string("browser.likedSongs.title")
        self.owner = likedSongsOwnerDisplay
        self.ownerID = ""
        self.trackCount = totalTrackCount
        if let totalTrackCount {
            self.trackCountText = SpotiglassL10n.format("browser.trackCount", Int64(totalTrackCount))
        } else {
            self.trackCountText = SpotiglassL10n.string("browser.likedSongs.savedTracks")
        }
        self.artworkURL = artworkURL
        self.snapshotID = SpotiglassSidebarLibrary.likedSongsCacheSnapshotID
        self.isUnnamed = false
        self.playlistName = title
    }

    /// Virtual Liked Songs row that retains the raw profile name. `nil` uses
    /// the locale-aware fallback owner at render time.
    init(likedSongsOwnerName: String?, totalTrackCount: Int?, artworkURL: URL?) {
        self.init(
            likedSongsOwnerDisplay: likedSongsOwnerName ?? "",
            totalTrackCount: totalTrackCount,
            artworkURL: artworkURL
        )
    }

    /// Pinned-album header rendered through the existing playlist detail UI.
    /// `albumID` is used as the row id so playback's `activePlaylistID` and the
    /// click-source identification stay consistent with how the rest of the
    /// app keys "currently shown collection".
    init(
        albumDisplayName: String,
        artistsDisplay: String,
        totalTrackCount: Int,
        artworkURL: URL?,
        albumID: String,
        artistCredits: [HomeArtistCredit] = []
    ) {
        self.id = albumID
        self.title = albumDisplayName
        self.owner = artistsDisplay
        self.ownerID = ""
        self.trackCount = totalTrackCount
        self.trackCountText = SpotiglassL10n.format("browser.trackCount", Int64(totalTrackCount))
        self.artworkURL = artworkURL
        self.snapshotID = "album-\(albumID)"
        self.isUnnamed = false
        self.playlistName = title
        self.albumArtistCredits = artistCredits
    }
}

struct PlaylistDetailViewModel: Equatable {
    let playlist: PlaylistRowViewModel
    let tracks: [TrackRowViewModel]
}

enum BrowsingDetailContent: Equatable {
    case playlist(PlaylistDetailViewModel)
    case artist(ArtistDetailViewModel)
    /// Home surface marker. The home feed renders from the dedicated
    /// `home*` published sections on ``PlaylistBrowserViewModel`` (each loads
    /// independently), so the content payload here is just a routing token.
    case home
    /// Catalog search surface marker. Results live on ``CatalogSearchViewModel``,
    /// so like ``home`` this payload is only a routing token.
    case search
}

/// The line under an album page's title is its artists, as text. When it is the app's own word
/// ("Album" for an album pinned without a year) it travels as ``yearlessMarker`` instead and is
/// looked up when shown, so it follows a language switch (#571). The marker is never saved, and
/// no artist is called that, so a blank line or an artist called "Album" keep meaning what they did.
enum AlbumLine {
    static let yearlessKey = "pin.album.default"
    static let yearlessMarker = "\u{E000}" + yearlessKey

    /// The album's artists as links, found on its own songs (#1061). The page is opened with
    /// the artist line as text only (a pin, Home, search, the back stack), but its songs name
    /// their artists by ID. A song credited exactly like the album gives every artist in order;
    /// otherwise each name on the line is looked for among all the songs' artists. A name not
    /// found ("Various Artists", a local file's artist) stays plain text; with none found the
    /// whole line does.
    static func artistCredits(for line: String, tracks: [MusicTrack]) -> [HomeArtistCredit] {
        guard line != yearlessMarker, !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }
        // Spotify names each artist and the line joins them with ", "; Apple Music names all
        // of them in one string ("A & B") and lists them apart by ID.
        if let credited = tracks.first(where: {
            !$0.artistRefs.isEmpty && ($0.artists.joined(separator: ", ") == line || $0.artists == [line])
        }) {
            let credits = HomeArtistCredit.credits(names: credited.artists, refs: credited.artistRefs)
            if credits.contains(where: \.isLink) { return credits }
        }
        var refsByName: [String: MusicArtistRef] = [:]
        for ref in tracks.flatMap(\.artistRefs) where refsByName[ref.name] == nil {
            refsByName[ref.name] = ref
        }
        let credits = line.components(separatedBy: ", ").map { name in
            refsByName[name].map(HomeArtistCredit.link) ?? .name(name)
        }
        return credits.contains(where: \.isLink) ? credits : []
    }

    static func shown(_ line: String, locale: Locale = SpotiglassL10n.locale) -> String {
        line == yearlessMarker
            ? SpotiglassL10n.string(yearlessKey, locale: locale)
            : UnnamedMusicItem.displayArtistList(line, locale: locale)
    }
}
