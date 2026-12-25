import Foundation

/// How a browsing request may use a provider's response cache.
enum MusicRequestCacheMode: Equatable {
    /// Use a cached response only while it is still fresh.
    case freshOnly
    /// Accept an expired cached response and report it as stale.
    case allowStale
    /// Always go to the service.
    case bypassCache
}

/// A value plus whether it came from an expired cache entry.
struct MusicCachedResponse<Value> {
    let value: Value
    let isStale: Bool
}

/// Library edits a provider offers beyond the ones every provider has (rename, add to and move
/// between playlists, create, like). The browser shows the matching menu items only for these.
struct MusicLibraryEdits: OptionSet {
    let rawValue: Int

    /// "Remove from This Playlist" in the track menu.
    static let removeFromPlaylist = MusicLibraryEdits(rawValue: 1 << 0)
    /// "Delete Playlist…" in the playlist menus.
    static let deletePlaylist = MusicLibraryEdits(rawValue: 1 << 1)
    /// "Add Album to Library" / "Remove Album from Library" on an album.
    static let saveAlbums = MusicLibraryEdits(rawValue: 1 << 2)
    /// Removing an album from the library deletes its songs from the library, which also takes
    /// them out of every playlist on every device (Apple Music), so the browser asks first.
    /// Spotify's removal only leaves the library and goes through at once. An unlike never asks:
    /// in both services it only leaves Liked Songs (#1268).
    static let confirmLibraryRemoval = MusicLibraryEdits(rawValue: 1 << 3)
    /// Dragging rows to a new spot in a playlist the user may edit (#543).
    static let reorderPlaylistTracks = MusicLibraryEdits(rawValue: 1 << 4)
    /// An album page marks the songs in the library (#658), and Save or Remove moves the mark
    /// on the open page at once (#668). Spotify's album pages show no mark.
    static let markSavedSongs = MusicLibraryEdits(rawValue: 1 << 5)
    /// Removing one copy of a song that is in a playlist more than once leaves the other copies
    /// (Apple Music). Spotify's removal names songs by URI only and takes out every copy (#1139),
    /// so without this, Remove, Delete and Move skip a selection that leaves a copy behind.
    static let removeOneCopy = MusicLibraryEdits(rawValue: 1 << 6)

    static let all: MusicLibraryEdits = [
        .removeFromPlaylist, .deletePlaylist, .saveAlbums, .confirmLibraryRemoval, .reorderPlaylistTracks,
        .markSavedSongs, .removeOneCopy,
    ]
}

/// Whether the signed-in account may make a library edit, asked before the request goes out.
/// Each service maps its own rule into it (Spotify: OAuth scopes,
/// ``SpotifyLibraryEditPermissions``); the browser only sees the failure to show.
protocol MusicLibraryEditPermissions {
    /// The failure to show when the account may not make `operation`; `nil` lets it go ahead.
    func missingPermission(for operation: PlaylistMutationOperation) async -> Error?
}

/// One page of an artist's albums. `next` is an opaque continuation the same
/// provider understands; callers hand it back unchanged and never build one.
struct MusicArtistAlbumsPage {
    let items: [MusicArtistAlbum]
    let next: URL?
}

/// The parts of a library that can read empty while it is still arriving (#654).
enum MusicLibraryPart: Sendable {
    case playlists
    case songs
}

/// Why a part of the library read empty.
enum MusicLibraryEmptyRead: Sendable, Equatable {
    /// The library has none.
    case empty
    /// The service is still bringing the library to this Mac, e.g. right after signing in (#654).
    case stillArriving
    /// The library is in iCloud, but Sync Library is off in Music, so it never comes to this
    /// Mac (#661).
    case syncLibraryOff
    /// The library is in iCloud, but whether Sync Library is on couldn't be read (offline). The
    /// browser treats it as still arriving, but it doesn't confirm a setting turned back on.
    case syncLibraryUnknown
}

/// Everything the browser reads from (and writes to) a music service's
/// catalog and the signed-in user's library: home feed, library playlists,
/// playlist / album / artist detail, liked tracks and search.
///
/// View models and views depend on this protocol only. Spotify is the first
/// implementation (`SpotifyAPIClient`, see
/// `Services/SpotifyAPIClient+MusicBrowsingProvider.swift`). The shape is meant
/// to fit Apple Music through MusicKit as well (`MusicLibraryRequest`,
/// `MusicCatalogSearchRequest`, `MusicRecentlyPlayedRequest`,
/// `MusicPersonalRecommendationsRequest`); requirements a service cannot serve
/// keep their default implementation: empty results for feeds, which the
/// browser shows as an empty section, or an "unsupported" error for edits.
protocol MusicBrowsingProvider {
    func currentUserPlaylists(limit: Int) async throws -> [MusicPlaylistSummary]
    /// Track counts for library playlists listed without one, keyed by playlist ID. The browser
    /// asks after the sidebar is on screen, a batch at a time; IDs without a known count are left
    /// out and their rows show no count. Spotify lists counts with the playlists, so its default
    /// is empty.
    func playlistTrackCounts(playlistIDs: [String]) async -> [String: Int]
    /// True when the playlist listing comes without track counts and the browser asks
    /// `playlistTrackCounts` for them (Apple Music). Spotify lists them, so nothing changes there.
    var listsPlaylistsWithoutTrackCounts: Bool { get }
    /// Why this part of the library read empty. While the service is still bringing the library
    /// to this Mac, e.g. right after signing in to Music (#654), the browser shows it loading and
    /// reads it again; with Sync Library off it says so (#661). Spotify reads its library from
    /// the server, so its default is `.empty`.
    func whyLibraryReadEmpty(_ part: MusicLibraryPart) async -> MusicLibraryEmptyRead
    /// Whether Sync Library is on in Music, read on this Mac without a network call; `nil` when
    /// it can't be read. The browser asks after an account change and on coming back to Wax, to
    /// tell Sync Library turned off (#882). Spotify has no such setting, so its default is `nil`.
    func syncsLibraryToThisMac() async -> Bool?
    /// Whether this playlist is the user's library's, which Music takes off this Mac with Sync
    /// Library off, rather than the catalog's, which opens either way (#1030). Spotify has no
    /// such setting, so its default is `false`.
    func playlistLeavesWithTheLibrary(_ playlistID: String) -> Bool
    func playlistTracks(playlistID: String, limit: Int, maxPages: Int) async throws -> [MusicPlaylistTrackItem]
    /// `playlistTracks`, handing the first page to `firstPage` as soon as it is read when more
    /// pages follow, so the page shows it while the rest loads. The default reads everything
    /// first and never calls it.
    func playlistTracks(
        playlistID: String,
        limit: Int,
        maxPages: Int,
        firstPage: @escaping @Sendable ([MusicPlaylistTrackItem]) async -> Void
    ) async throws -> [MusicPlaylistTrackItem]
    /// The description a playlist's owner wrote, for its page's header (#1178); `nil` when it has
    /// none. As the service sends it (Spotify's is HTML): ``CollectionDescriptionText`` makes it
    /// plain text. The default has none.
    func playlistDescription(playlistID: String) async throws -> String?
    /// An album's notes, the editorial text Apple Music has about it, for its page's header
    /// (#1178); `nil` when there are none. Spotify has no such text, so its default is `nil`.
    func albumNotes(albumID: String) async throws -> String?
    /// The playlist's tracks from its start, `limit` per page, read until `isEnough` says the
    /// ones read so far are enough, the playlist ends or `maxPages` were read (#1097). The
    /// default reads `firstPages` pages in one go, then twice as many each time until then;
    /// Spotify reads one page at a time and ignores `firstPages`.
    func playlistTracks(
        playlistID: String,
        limit: Int,
        maxPages: Int,
        firstPages: Int,
        until isEnough: ([MusicPlaylistTrackItem]) -> Bool
    ) async throws -> MusicPlaylistTracksRead
    /// A playlist's tracks as the provider last read them, possibly out of date, to show while
    /// `playlistTracks` reads the current ones; `nil` when it has none (#442). The default has none.
    func lastReadPlaylistTracks(playlistID: String) async -> [MusicPlaylistTrackItem]?
    func currentUserSavedTracks(limit: Int, maxPages: Int?) async throws -> MusicSavedTracksResult
    /// `currentUserSavedTracks`, handing the first page to `firstPage` as soon as it is read, so
    /// the list shows it while the rest loads (#442). The default reads everything first and
    /// never calls it.
    func currentUserSavedTracks(
        limit: Int,
        maxPages: Int?,
        firstPage: @escaping @Sendable (MusicSavedTracksResult) async -> Void
    ) async throws -> MusicSavedTracksResult
    /// The albums in the user's library, newest added first, for the sidebar's Albums section
    /// (#1268). Empty for a provider that has none.
    func currentUserSavedAlbums() async throws -> [MusicAlbum]
    func currentUserProfile() async throws -> MusicUserProfile
    func artist(id: String, cacheMode: MusicRequestCacheMode) async throws -> MusicArtistDetail
    func artistCached(id: String, cacheMode: MusicRequestCacheMode) async throws -> MusicCachedResponse<
        MusicArtistDetail
    >
    func artistAlbumsCached(
        id: String,
        includeGroups: [MusicArtistAlbumGroup],
        limit: Int,
        cacheMode: MusicRequestCacheMode
    ) async throws -> MusicCachedResponse<[MusicArtistAlbum]>
    func artistAlbumsPage(
        id: String,
        includeGroups: [MusicArtistAlbumGroup],
        limit: Int,
        offset: Int,
        nextURL: URL?,
        cacheMode: MusicRequestCacheMode
    ) async throws -> MusicArtistAlbumsPage
    func search(query: String, limit: Int) async throws -> MusicSearchResults
    /// Paged catalog search for the full Search view; `offset` pages past the first results.
    func search(query: String, limit: Int, offset: Int, cacheMode: MusicRequestCacheMode) async throws
        -> MusicSearchResults
    /// Home feed: recently played tracks.
    func recentlyPlayedTracks(limit: Int, cacheMode: MusicRequestCacheMode) async throws -> [MusicTrack]
    /// Home feed: the user's top tracks.
    func topTracks(limit: Int, timeRange: MusicTopItemsTimeRange, cacheMode: MusicRequestCacheMode) async throws
        -> [MusicTrack]
    /// The user's top artists, used as a ranking signal
    /// for tracks already present in the library.
    func topArtists(limit: Int, timeRange: MusicTopItemsTimeRange, cacheMode: MusicRequestCacheMode) async throws
        -> [MusicArtist]
    /// Artists followed by the current user.
    func followedArtists(limit: Int, maxPages: Int?) async throws -> [MusicArtist]
    /// Artist top tracks are optional breadth data. The continuation collector
    /// intersects them with the user's own tracks before ranking.
    func artistTopTracks(id: String, market: String?, cacheMode: MusicRequestCacheMode) async throws -> [MusicTrack]
    func albumTracks(albumID: String, market: String?, limit: Int) async throws -> [MusicTrack]
    /// Single-page album tracks fetch for the artist fallback. Default-implemented against
    /// `albumTracks` for mocks; the live client uses a true `maxPages: 1` call so each selected
    /// album contributes at most one HTTP request.
    func albumTracksFirstPage(albumID: String, market: String?, limit: Int) async throws -> [MusicTrack]
    /// Every song of the album, page after page until the service has no more (up to
    /// ``MusicBrowsingWholeAlbum/songLimit``): what a whole-album add puts in (#1136). The album
    /// page reads at most six pages. Default-implemented against `albumTracks` for mocks.
    func wholeAlbumTracks(albumID: String, market: String?) async throws -> [MusicTrack]
    /// What an artist page shows beyond its releases when the service has it: the artist's top
    /// songs and what the listener saved from them (#658). `nil` (the default, and Spotify) keeps
    /// the page as it was: songs found through search or the albums, and no library section.
    func artistPageExtras(id: String) async throws -> MusicArtistPageExtras?
    /// The next part of an artist page's "In your library" section, after `continuation` (#690):
    /// only its library fields are set. The default (Spotify, which has no section) has nothing.
    func moreArtistLibrary(id: String, after continuation: MusicArtistLibraryContinuation) async throws
        -> MusicArtistPageExtras
    /// Each song's own artists and album, with their IDs, for songs listed without them (#1049).
    /// Apple Music lists saved songs with only the credit text and the album's title, so a
    /// song's menu could open neither. Nothing (the default, and Spotify, whose songs always come
    /// with both) when the provider has nothing more to say about the song.
    ///
    /// Takes the songs of the rows on screen together, so a provider can read them in one batch
    /// (#1084). A song left out of the answer has nothing more to say; one the provider can't read
    /// yet answers incomplete, so it is read again later (#1051).
    func songLinks(uris: [String]) async throws -> [String: MusicSongLinks]
    // MARK: - Library write ops (mutating)

    func updatePlaylist(playlistID: String, name: String) async throws
    /// The add and remove calls return the playlist's new snapshot ID when the service has one
    /// (Spotify), so the next edit names the playlist as it is after this one (#893).
    @discardableResult
    func addTracksToPlaylist(playlistID: String, uris: [String]) async throws -> String?
    @discardableResult
    func removeTracksFromPlaylist(
        playlistID: String,
        items: [MusicPlaylistTrackRemoval],
        snapshotID: String?
    ) async throws -> String?
    /// Saves a new order for a playlist's rows (`MusicLibraryEdits.reorderPlaylistTracks`).
    /// Returns the playlist's new snapshot ID when the service has one (Spotify).
    func reorderPlaylistTracks(
        playlistID: String,
        reorder: MusicPlaylistReorder,
        snapshotID: String?
    ) async throws -> String?
    func createPlaylist(userID: String, name: String, isPublic: Bool) async throws -> MusicPlaylistSummary
    /// Creates a playlist with these tracks. The default creates it, then adds them; a provider
    /// that can do both in one step overrides it, so a failed add leaves no empty playlist.
    func createPlaylist(userID: String, name: String, isPublic: Bool, trackURIs: [String]) async throws
        -> MusicPlaylistSummary
    func saveTracks(ids: [String]) async throws
    /// `shown`: the rows the songs were listed as. A provider whose library shows a save only
    /// later lists these meanwhile, when it can't read the songs' own details (#596).
    func saveTracks(ids: [String], shown: [MusicTrack]) async throws
    func removeSavedTracks(ids: [String]) async throws
    func savedTrackStatuses(ids: [String]) async throws -> [Bool]
    /// Whether a track is saved, when the provider knows it without a request (an Apple Music
    /// song listed from the library is in the library). `nil` asks `savedTrackStatuses`.
    func knownSavedTrackStatus(id: String) -> Bool?
    /// The other IDs this provider knows each song by (Apple Music lists one song under its
    /// catalog ID and its library ID), so a like under one and a like under another are one
    /// song's (#989). A song it knows no other ID for is left out.
    func otherSavedTrackIDs(ids: [String]) -> [String: Set<String>]
    /// A playlist's rows for the check of which songs it has before an add (#1137), with every
    /// other ID its songs go by (Apple Music: a library playlist lists a song under its persistent
    /// ID, and the song is also known by its catalog and library IDs). Reading doesn't make the
    /// provider forget the songs `adding` names, which are about to go in.
    func playlistRowsForAdd(playlistID: String, limit: Int, maxPages: Int, adding: [String]) async throws
        -> (rows: [MusicPlaylistTrackItem], otherIDs: Set<String>)
    /// The playlist's snapshot as the service has it now, in one small request, so saved rows can
    /// be checked against it before a whole read (#1137). `nil` when the provider has no snapshot
    /// that changes with the playlist (Apple Music).
    func currentSnapshotID(playlistID: String) async throws -> String?
    /// The optional edits this provider supports; the browser hides the others.
    var supportedLibraryEdits: MusicLibraryEdits { get }
    func deletePlaylist(playlistID: String) async throws
    func saveAlbums(ids: [String]) async throws
    func removeSavedAlbums(ids: [String]) async throws
    func savedAlbumStatuses(ids: [String]) async throws -> [Bool]
    /// Whether a removal of this album the provider accepted still waits for the service on this
    /// Mac to carry it out (Apple Music: Music doesn't have the album's songs yet, #1269).
    func albumRemovalIsWaiting(id: String) -> Bool
    /// Whether such a waiting removal has made no progress for long: Apple Music's Music on this
    /// Mac still doesn't have the album's songs an hour later (#1284).
    func albumRemovalIsStuck(id: String) -> Bool
}

extension MusicBrowsingProvider {
    /// Providers without paged search serve the first page only.
    func search(query: String, limit: Int, offset: Int, cacheMode: MusicRequestCacheMode) async throws
        -> MusicSearchResults
    {
        guard offset == 0 else {
            return MusicSearchResults(tracks: [], artists: [], albums: [], playlists: [])
        }
        return try await search(query: query, limit: limit)
    }

    func albumTracksFirstPage(albumID: String, market: String?, limit: Int) async throws -> [MusicTrack] {
        try await albumTracks(albumID: albumID, market: market, limit: limit)
    }

    func wholeAlbumTracks(albumID: String, market: String?) async throws -> [MusicTrack] {
        try await albumTracks(albumID: albumID, market: market, limit: MusicBrowsingWholeAlbum.pageSize)
    }

    func artistPageExtras(id: String) async throws -> MusicArtistPageExtras? { nil }

    func songLinks(uris: [String]) async throws -> [String: MusicSongLinks] { [:] }

    func moreArtistLibrary(id: String, after continuation: MusicArtistLibraryContinuation) async throws
        -> MusicArtistPageExtras
    { MusicArtistPageExtras() }

    // Default empty home-feed implementations so preview/test mocks that don't
    // exercise the home surface compile without overrides. Real providers
    // override what their service offers.
    func recentlyPlayedTracks(limit: Int, cacheMode: MusicRequestCacheMode) async throws -> [MusicTrack] { [] }
    func topTracks(limit: Int, timeRange: MusicTopItemsTimeRange, cacheMode: MusicRequestCacheMode) async throws
        -> [MusicTrack]
    { [] }
    func topArtists(limit: Int, timeRange: MusicTopItemsTimeRange, cacheMode: MusicRequestCacheMode) async throws
        -> [MusicArtist]
    { [] }
    func followedArtists(limit: Int, maxPages: Int?) async throws -> [MusicArtist] { [] }
    func artistTopTracks(id: String, market: String?, cacheMode: MusicRequestCacheMode) async throws -> [MusicTrack] {
        []
    }

    // Default implementations for library mutations. Mocks/previews that never
    // exercise the menu can ignore these; a provider that supports library edits
    // overrides them. The failure belongs to no service, so it never reads as
    // Spotify's or Apple Music's (#388).
    func updatePlaylist(playlistID: String, name: String) async throws {
        throw MusicBrowsingError(unsupportedOperation: "Playlist rename")
    }
    func addTracksToPlaylist(playlistID: String, uris: [String]) async throws -> String? {
        throw MusicBrowsingError(unsupportedOperation: "Playlist mutation")
    }
    func removeTracksFromPlaylist(
        playlistID: String,
        items: [MusicPlaylistTrackRemoval],
        snapshotID: String?
    ) async throws -> String? {
        throw MusicBrowsingError(unsupportedOperation: "Playlist mutation")
    }
    func reorderPlaylistTracks(
        playlistID: String,
        reorder: MusicPlaylistReorder,
        snapshotID: String?
    ) async throws -> String? {
        throw MusicBrowsingError(unsupportedOperation: "Playlist reorder")
    }
    func createPlaylist(userID: String, name: String, isPublic: Bool) async throws -> MusicPlaylistSummary {
        throw MusicBrowsingError(unsupportedOperation: "Playlist creation")
    }
    func createPlaylist(userID: String, name: String, isPublic: Bool, trackURIs: [String]) async throws
        -> MusicPlaylistSummary
    {
        let created = try await createPlaylist(userID: userID, name: name, isPublic: isPublic)
        if !trackURIs.isEmpty {
            do {
                if let snapshotID = try await addTracksToPlaylist(playlistID: created.id, uris: trackURIs) {
                    return created.with(snapshotID: snapshotID)
                }
            } catch {
                // The playlist exists now; it is passed on so the browser shows it (#596).
                let partial = error as? MusicLibraryPartialEditError
                throw MusicPlaylistCreatedWithMissingTracksError(
                    // The songs that went in made a new snapshot (#893).
                    playlist: partial?.snapshotID.map { created.with(snapshotID: $0) } ?? created,
                    added: partial?.completed ?? 0,
                    total: partial?.total ?? trackURIs.count,
                    underlying: partial?.underlying ?? error
                )
            }
        }
        return created
    }
    func knownSavedTrackStatus(id: String) -> Bool? { nil }
    func otherSavedTrackIDs(ids: [String]) -> [String: Set<String>] { [:] }
    func currentSnapshotID(playlistID _: String) async throws -> String? { nil }
    func playlistDescription(playlistID _: String) async throws -> String? { nil }
    func albumNotes(albumID _: String) async throws -> String? { nil }
    func playlistRowsForAdd(playlistID: String, limit: Int, maxPages: Int, adding _: [String]) async throws
        -> (rows: [MusicPlaylistTrackItem], otherIDs: Set<String>)
    {
        (try await playlistTracks(playlistID: playlistID, limit: limit, maxPages: maxPages), [])
    }
    func saveTracks(ids: [String]) async throws {
        throw MusicBrowsingError(unsupportedOperation: "Library save")
    }
    func saveTracks(ids: [String], shown: [MusicTrack]) async throws {
        try await saveTracks(ids: ids)
    }
    func removeSavedTracks(ids: [String]) async throws {
        throw MusicBrowsingError(unsupportedOperation: "Library unsave")
    }
    func savedTrackStatuses(ids: [String]) async throws -> [Bool] {
        throw MusicBrowsingError(unsupportedOperation: "Saved-track status lookup")
    }

    func currentUserSavedTracks(
        limit: Int,
        maxPages: Int?,
        firstPage: @escaping @Sendable (MusicSavedTracksResult) async -> Void
    ) async throws -> MusicSavedTracksResult {
        try await currentUserSavedTracks(limit: limit, maxPages: maxPages)
    }

    func playlistTracks(
        playlistID: String,
        limit: Int,
        maxPages: Int,
        firstPage: @escaping @Sendable ([MusicPlaylistTrackItem]) async -> Void
    ) async throws -> [MusicPlaylistTrackItem] {
        try await playlistTracks(playlistID: playlistID, limit: limit, maxPages: maxPages)
    }

    func lastReadPlaylistTracks(playlistID: String) async -> [MusicPlaylistTrackItem]? { nil }

    func currentUserSavedAlbums() async throws -> [MusicAlbum] { [] }

    func playlistTracks(
        playlistID: String,
        limit: Int,
        maxPages: Int,
        firstPages: Int,
        until isEnough: ([MusicPlaylistTrackItem]) -> Bool
    ) async throws -> MusicPlaylistTracksRead {
        try await MusicPlaylistTracksRead.growing(
            limit: limit, maxPages: maxPages, firstPages: firstPages, until: isEnough
        ) { pages in
            let items = try await playlistTracks(playlistID: playlistID, limit: limit, maxPages: pages)
            return (items, items.count)
        }
    }

    func playlistTrackCounts(playlistIDs: [String]) async -> [String: Int] { [:] }
    var listsPlaylistsWithoutTrackCounts: Bool { false }
    func whyLibraryReadEmpty(_ part: MusicLibraryPart) async -> MusicLibraryEmptyRead { .empty }
    func syncsLibraryToThisMac() async -> Bool? { nil }
    func playlistLeavesWithTheLibrary(_ playlistID: String) -> Bool { false }

    var supportedLibraryEdits: MusicLibraryEdits { [] }
    func deletePlaylist(playlistID: String) async throws {
        throw MusicBrowsingError(unsupportedOperation: "Playlist deletion")
    }
    func saveAlbums(ids: [String]) async throws {
        throw MusicBrowsingError(unsupportedOperation: "Album save")
    }
    func removeSavedAlbums(ids: [String]) async throws {
        throw MusicBrowsingError(unsupportedOperation: "Album unsave")
    }
    func savedAlbumStatuses(ids: [String]) async throws -> [Bool] {
        throw MusicBrowsingError(unsupportedOperation: "Saved-album status lookup")
    }
    func albumRemovalIsWaiting(id: String) -> Bool { false }
    func albumRemovalIsStuck(id: String) -> Bool { false }
}

/// A song's own artists and album, as ``MusicBrowsingProvider/songLinks(uris:)`` reads them (#1049).
struct MusicSongLinks: Equatable {
    /// One per artist; an artist the provider can't open by its ID comes by name alone, to be
    /// looked up as the player bar's links are (#637).
    let artists: [ArtistTapTarget]
    let album: AlbumTapTarget?
    /// `false` when part of the read failed (offline, say): what it has is used, and the song is
    /// read again later instead of keeping this answer (#1060).
    var isComplete = true

    static let none = MusicSongLinks(artists: [], album: nil)
}

/// What an artist named without an ID opens, once looked up by name (#1060): `id` is `nil` when
/// no artist page has that name.
struct ArtistPageLookup: Equatable {
    let id: String?
}

/// A playlist read from its start that may have stopped before its end (#1097).
struct MusicPlaylistTracksRead {
    let items: [MusicPlaylistTrackItem]
    /// True only when the read got to the playlist's end, so `items` is all of it.
    let reachedEnd: Bool

    /// Reads `firstPages` pages in one go, then twice as many each time, until `isEnough`, the
    /// playlist's end or `maxPages`. `read` returns the rows and how many the service listed:
    /// rows can be fewer (Apple Music leaves out songs removed moments ago), and only fewer
    /// listed than asked for shows the end was reached.
    static func growing(
        limit: Int,
        maxPages: Int,
        firstPages: Int,
        until isEnough: ([MusicPlaylistTrackItem]) -> Bool,
        read: (_ pages: Int) async throws -> (items: [MusicPlaylistTrackItem], listed: Int)
    ) async throws -> MusicPlaylistTracksRead {
        let cap = max(1, maxPages)
        var pages = min(max(1, firstPages), cap)
        while true {
            let (items, listed) = try await read(pages)
            let reachedEnd = listed < limit * pages
            if reachedEnd || isEnough(items) || pages >= cap {
                return MusicPlaylistTracksRead(items: items, reachedEnd: reachedEnd)
            }
            try Task.checkCancellation()
            pages = min(pages * 2, cap)
        }
    }
}

/// How a whole album is read for an add (#1136).
enum MusicBrowsingWholeAlbum {
    static let pageSize = 50
    /// Only a guard against a service that never says it is done: no real album comes close.
    static let songLimit = 10_000
}
