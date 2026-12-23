import Foundation
import MusicKit

/// Why an Apple Music library edit did not happen. Every case reads as one calm line, because
/// the browser shows `localizedDescription` as its toast.
enum AppleMusicLibraryEditError: LocalizedError, Equatable {
    /// The user said no to "Spotiglass wants to control Music" (or has not answered yet).
    case musicControlDenied
    /// The Music app did not start or did not answer.
    case musicUnavailable
    /// A change answered late and Music still didn't answer after a long wait, so the change
    /// may still go through (#411).
    case musicStillBusy
    /// Music quit or stopped answering while it moved a playlist's songs into a new order, after
    /// it may have moved some of them: the playlist's order is unknown until it is read (#1168).
    case musicStoppedPartway
    /// The item was changed through Apple Music moments ago and the Music app on this Mac has not
    /// received it yet, so Music can't find it to change it again.
    case notInMusicYet
    /// An album has no songs in the library on this Mac and wasn't saved from Spotiglass moments
    /// ago, so Music has nothing to remove (Sync Library off, or the album not synced, #1269).
    case albumNotOnThisMac
    /// Two editable playlists share the name Apple Music needs to tell them apart.
    case ambiguousPlaylist
    /// More than one song in the library matches (a duplicate copy), so Music can't tell which to remove.
    case ambiguousSong
    /// Neither route can change this item (a song without an Apple Music ID, Apple's own playlists).
    case notEditable
    /// Apple Music answered with an error.
    case requestFailed
    /// Apple Music answered 404: what was asked for isn't there. Told apart from
    /// `requestFailed` so a timeout or a server error never reads as "nothing there" (#595).
    case notFound
    /// Music lists the playlist differently than Spotiglass shows it: it changed elsewhere since
    /// it was read, so a new order counted from the screen would move the wrong songs (#543).
    case playlistChanged

    var errorDescription: String? {
        switch self {
        case .musicControlDenied:
            SpotiglassL10n.string("appleMusic.edit.error.musicControlDenied")
        case .musicUnavailable:
            SpotiglassL10n.string("appleMusic.edit.error.musicUnavailable")
        case .musicStoppedPartway:
            SpotiglassL10n.string("appleMusic.edit.error.musicStoppedPartway")
        case .musicStillBusy:
            SpotiglassL10n.string("appleMusic.edit.error.musicStillBusy")
        case .notInMusicYet:
            SpotiglassL10n.string("appleMusic.edit.error.notInMusicYet")
        case .albumNotOnThisMac:
            SpotiglassL10n.string("appleMusic.edit.error.albumNotOnThisMac")
        case .ambiguousPlaylist:
            SpotiglassL10n.string("appleMusic.edit.error.ambiguousPlaylist")
        case .ambiguousSong:
            SpotiglassL10n.string("appleMusic.edit.error.ambiguousSong")
        case .notEditable:
            SpotiglassL10n.string("appleMusic.edit.error.notEditable")
        case .requestFailed, .notFound:
            SpotiglassL10n.string("appleMusic.edit.error.requestFailed")
        case .playlistChanged:
            SpotiglassL10n.string("playlist.mutation.reorderChangedElsewhere")
        }
    }
}

/// A song with every ID the two edit routes need.
///
/// MusicKit shows a library song under one ID (a cloud library ID `i.…`, or the Music app's
/// persistent ID as a signed decimal), a catalog song under its catalog ID. The Apple Music API
/// wants catalog or cloud library IDs; the Music app wants its persistent ID.
struct AppleMusicSongReference: Equatable, Sendable {
    /// The ID the browser shows for the song.
    let itemID: String
    var catalogID: String?
    /// Cloud library ID (`i.…`), when the song is in the iCloud Music Library.
    var cloudLibraryID: String?
    /// The Music app's persistent ID, as the 16-digit hex string Music's scripting uses.
    var musicAppPersistentID: String?
    /// True when the song is in the library on this Mac.
    var isInLibrary: Bool
    var title: String?
    var artistName: String?
    var albumTitle: String?
    /// The Music app's persistent ID (hex) of the playlist the song was listed in, when it was.
    var sourcePlaylistPersistentID: String?
    /// The row as the browser listed it, for a song only the Music app can add: it then shows in
    /// the playlist it was added to before the library lists it there.
    var shownTrack: MusicTrack?
    /// When Spotiglass saved the song, for a song the Music app may not list under its persistent
    /// ID yet: the Music app then only matches tracks it added since.
    var savedAt: Date?

    init(
        itemID: String,
        catalogID: String? = nil,
        cloudLibraryID: String? = nil,
        musicAppPersistentID: String? = nil,
        isInLibrary: Bool,
        title: String? = nil,
        artistName: String? = nil,
        albumTitle: String? = nil
    ) {
        self.itemID = itemID
        self.catalogID = catalogID
        self.cloudLibraryID = cloudLibraryID
        self.musicAppPersistentID = musicAppPersistentID
        self.isInLibrary = isInLibrary
        self.title = title
        self.artistName = artistName
        self.albumTitle = albumTitle
    }

    /// The same song as another row lists it: a catalog album's row of a song saved from that
    /// album, which the saved copy doesn't name (#658). Its menu then knows the song is saved, and
    /// a removal finds the saved copy.
    func listed(as itemID: String) -> AppleMusicSongReference {
        var listed = AppleMusicSongReference(
            itemID: itemID,
            catalogID: catalogID ?? itemID,
            cloudLibraryID: cloudLibraryID,
            musicAppPersistentID: musicAppPersistentID,
            isInLibrary: isInLibrary,
            title: title,
            artistName: artistName,
            albumTitle: albumTitle
        )
        listed.sourcePlaylistPersistentID = sourcePlaylistPersistentID
        listed.shownTrack = shownTrack
        listed.savedAt = savedAt
        return listed
    }

    /// Every ID this song may be shown under, for matching it in later library reads.
    var matchKeys: Set<String> {
        Set([itemID, catalogID, cloudLibraryID, musicKitPersistentID].compactMap { $0 })
    }

    /// The persistent ID the way MusicKit shows it inside a library playlist: a signed decimal.
    var musicKitPersistentID: String? {
        musicAppPersistentID.flatMap { UInt64($0, radix: 16) }.map { String(Int64(bitPattern: $0)) }
    }

    /// How the Music app finds this song: its persistent ID when known, otherwise its title,
    /// artist and album (a song added through Apple Music seconds ago has no persistent ID here yet).
    var musicAppMatch: MusicAppTrackMatch? {
        if let musicAppPersistentID {
            return .persistentID(musicAppPersistentID)
        }
        guard let title, !title.isEmpty else { return nil }
        return .metadata(name: title, artist: artistName ?? "", album: albumTitle, addedSince: savedAt)
    }

    /// The song as the Apple Music API names it in a playlist's track list.
    var cloudSong: AppleMusicCloudSong? {
        if let catalogID {
            return AppleMusicCloudSong(id: catalogID, kind: .catalog)
        }
        if let cloudLibraryID {
            return AppleMusicCloudSong(id: cloudLibraryID, kind: .library)
        }
        return nil
    }
}

/// An album with what saving and removing it needs.
struct AppleMusicAlbumReference: Equatable, Sendable {
    let itemID: String
    var catalogID: String?
    var isInLibrary: Bool
    /// The album's songs in the library on this Mac; removing the album removes these.
    var librarySongs: [AppleMusicSongReference]
}

/// A catalog album's songs, mapped for display.
struct CatalogAlbumTracks: Equatable {
    let albumID: String
    /// `nil` when the catalog has the album but its songs couldn't be read (#923).
    let tracks: [MusicTrack]?
}

/// A library playlist with what the two routes need to find it.
struct AppleMusicPlaylistReference: Equatable, Sendable {
    let name: String
    /// The Music app's persistent ID (hex), unknown for a playlist created through Apple Music
    /// that has not reached this Mac's library yet.
    var musicAppPersistentID: String?
}

/// Reads the library on this Mac to resolve the IDs above. `MusicKitLibraryLookup` is the live one.
protocol AppleMusicLibraryLookup: Sendable {
    /// One reference per ID, in order. IDs that are not in the library come back with
    /// `isInLibrary == false` and, when they look like catalog IDs, their catalog ID.
    func songs(ids: [String]) async throws -> [AppleMusicSongReference]
    /// Catalog songs mapped for display, for showing a just-saved song before the library has it.
    func catalogTracks(ids: [String]) async throws -> [MusicTrack]
    /// The songs of catalog albums, mapped for display and by album, for asking Music for the
    /// songs of an album added moments ago (#1269). Albums the catalog doesn't have are left out;
    /// an album whose songs alone couldn't be read has `nil` tracks, so one album doesn't fail
    /// the others.
    func catalogAlbumTracks(albumIDs: [String]) async throws -> [CatalogAlbumTracks]
    func albums(ids: [String]) async throws -> [AppleMusicAlbumReference]
    /// The library playlist with this ID, or `nil`.
    func playlist(id: String) async throws -> AppleMusicPlaylistReference?
    /// The IDs MusicKit keeps for a song it lists only under its persistent ID (a playlist row),
    /// found among the library's songs; `nil` when there is none.
    func libraryIdentity(of reference: AppleMusicSongReference) async throws -> AppleMusicSongIdentity?
}

/// Library edits for Apple Music, over two routes:
///
/// 1. **The Apple Music API** through MusicKit (`MusicDataRequest`, signed with the developer and
///    user token by MusicKit): saving songs and albums, creating playlists, adding songs to a
///    playlist, and the love rating that goes with a like. MusicKit's own library is read-only on
///    macOS, and the API has nothing for the rest.
/// 2. **The Music app on this Mac, through Apple Events**: removing songs from the library and
///    from playlists, renaming and deleting playlists. That costs the one-time "Spotiglass wants
///    to control Music" prompt.
///
/// Both change the user's iCloud Music Library, so the change reaches their other devices. The
/// library MusicKit reads on this Mac catches up later, so every edit is also recorded in
/// `AppleMusicPendingLibraryEdits`, which the provider lays over its reads until the library
/// shows the change.
struct AppleMusicLibraryEditor: Sendable {
    let lookup: any AppleMusicLibraryLookup
    let cloud: any AppleMusicCloudLibrary
    let musicApp: any MusicAppLibraryControlling
    let pending: AppleMusicPendingLibraryEdits
    /// Where playlist reads record the songs MusicKit lists under a persistent ID.
    let songReferences: AppleMusicSongReferenceRegistry

    init(
        lookup: any AppleMusicLibraryLookup = MusicKitLibraryLookup(),
        cloud: any AppleMusicCloudLibrary = MusicDataRequestCloudLibrary(),
        musicApp: any MusicAppLibraryControlling = MusicAppLibraryScripting(),
        pending: AppleMusicPendingLibraryEdits = .shared,
        songReferences: AppleMusicSongReferenceRegistry = .shared
    ) {
        self.lookup = lookup
        self.cloud = cloud
        self.musicApp = musicApp
        self.pending = pending
        self.songReferences = songReferences
    }

    // MARK: - Songs (Liked Songs)

    /// How many songs of a read-only playlist are checked for being loved to tell Favourite
    /// Songs from Apple's mixes (#1268).
    static let favouritesSample = 20

    /// Liked Songs in Apple Music mode are the user's Favourite Songs: the songs they loved, which
    /// is what the Music app's Favorite does and what Liked Songs is on Spotify (#1268). Songs that
    /// are only in the library, such as the songs of a saved album, aren't liked.
    ///
    /// Apple gives Favourite Songs no marker of its own: its name is in the account's language and
    /// it shares "can't edit" with Apple's mixes (Apple Developer Forums). So it is the read-only
    /// playlist whose songs are all loved, checked on its first ``favouritesSample`` songs; the
    /// one found is remembered for the account. With no such playlist nobody liked anything yet,
    /// and Liked Songs is empty.
    ///
    /// `firstPage` gets the first page of a longer Favourite Songs before the rest is read, once
    /// its songs tell that it is Favourite Songs (#1291).
    func favouriteSongs(firstPage: (([Song]) async -> Void)? = nil) async throws -> [Song] {
        let (lists, unlovedHead) = try await knownFavourites(firstPage: firstPage)
        guard let kept = try await stillFavourites(lists, unlovedHead: unlovedHead) else {
            let found = try await searchFavourites(alreadyRead: lists, firstPage: firstPage)
            if found.isEmpty {
                // Every loved song is in Favourite Songs, so while the remembered playlist holds
                // some, it is only far behind: shown, not an empty Liked Songs.
                for list in lists where try await holdsLovedSongs(list.songs) { return list.songs }
            }
            pending.recordFavourites(found)
            return found.first?.songs ?? []
        }
        // A like from here that it still doesn't list hints that it is a shorter playlist of loved
        // songs: compared with the others again, now and then, so a longer Favourite Songs wins.
        let overdue = pending.overdueLikes()
        guard !overdue.isEmpty else { return kept[0].songs }
        let listed = kept[0].songs.reduce(into: Set<String>()) {
            $0.formUnion(AppleMusicSongIdentity(encoding: $1).keys(itemID: $1.id.rawValue))
        }
        guard overdue.contains(where: { $0.isDisjoint(with: listed) }) else { return kept[0].songs }
        // No first page: the playlist found may still lose to the one kept.
        let found = try await searchFavourites(alreadyRead: lists, firstPage: nil)
        let winner = found.first.map { likedCount($0.songs) > likedCount(kept[0].songs) } ?? false ? found : kept
        pending.recordFavourites(winner)
        return winner[0].songs
    }

    /// The remembered playlists, read whole. A single one hands over its first page when that
    /// passes the check ``stillFavourites(_:unlovedHead:)`` makes; what the check read comes back
    /// too, so it isn't asked again. Several can only be told apart whole, and so can one that a
    /// like from here is overdue in.
    private func knownFavourites(
        firstPage: (([Song]) async -> Void)?
    ) async throws -> (lists: [AppleMusicFavouritesList], unlovedHead: Set<String>?) {
        let known = pending.knownFavouritesCloudIDs
        guard let firstPage, known.count == 1, pending.overdueLikes().isEmpty else {
            return (try await playlistSongs(known), nil)
        }
        var unlovedHead: Set<String>?
        let songs = try await cloud.playlistTracks(
            cloudPlaylistID: known[0], maxPages: MusicDataRequestCloudLibrary.maxPlaylistTrackPages
        ) { start in
            let head = start.prefix(Self.favouritesSample)
            let unloved = try await unlovedIDs(head)
            unlovedHead = unloved
            guard head.contains(where: { !unloved.contains($0.id.rawValue) }) else { return }
            guard unloved.isEmpty || pending.favouritesAreCatchingUp(unloved: unloved) else { return }
            await firstPage(start)
        }
        return ([AppleMusicFavouritesList(cloudID: known[0], songs: songs)], unlovedHead)
    }

    /// Whole playlists, read at the same time, in the order asked.
    private func playlistSongs(_ cloudIDs: [String]) async throws -> [AppleMusicFavouritesList] {
        let cloud = cloud
        let lists = try await withThrowingTaskGroup(of: AppleMusicFavouritesList.self) { group in
            for cloudID in cloudIDs {
                group.addTask {
                    AppleMusicFavouritesList(
                        cloudID: cloudID, songs: try await cloud.playlistTracks(cloudPlaylistID: cloudID))
                }
            }
            return try await group.reduce(into: [:]) { $0[$1.cloudID] = $1 }
        }
        return cloudIDs.compactMap { lists[$0] }
    }

    /// The remembered playlist, or the remembered ones that can't be told apart, best first, when
    /// they still pass; `nil` when Favourite Songs has to be looked for. `unlovedHead`: which of
    /// the first ``favouritesSample`` songs aren't loved, when that was read already.
    private func stillFavourites(
        _ known: [AppleMusicFavouritesList], unlovedHead: Set<String>?
    ) async throws -> [AppleMusicFavouritesList]? {
        // One that is empty now (everything unliked, or gone) says nothing about the others.
        let lists = known.filter { !$0.songs.isEmpty }
        guard let first = lists.first else { return nil }
        // What only some of them list: one may be behind.
        let ids = lists.map { Set($0.songs.map(\.id.rawValue)) }
        var seen = ids.dropFirst().reduce(ids[0]) { $0.intersection($1) }
        let apart = lists.flatMap(\.songs).filter { seen.insert($0.id.rawValue).inserted }
        let head = first.songs.prefix(Self.favouritesSample)
        var unloved: Set<String>
        if let unlovedHead { unloved = unlovedHead } else { unloved = try await unlovedIDs(head) }
        unloved.formUnion(try await unlovedIDs(Self.spread(apart[...])))
        var holdsLovedSongs = head.contains { !unloved.contains($0.id.rawValue) }
        if !holdsLovedSongs {
            // Many unliked at once, or it isn't Favourite Songs: the songs after them tell.
            let rest = Self.restSample(first.songs)
            let unlovedRest = try await unlovedIDs(rest)
            holdsLovedSongs = unlovedRest.count < rest.count
            unloved.formUnion(unlovedRest)
        }
        // Unliked on another device, a song stays listed for a while after its love is gone. That
        // is no other playlist: a search now would settle on a shorter one of loved songs (#1293).
        let isCatchingUp = pending.favouritesAreCatchingUp(unloved: unloved)
        if !unloved.isEmpty { return holdsLovedSongs && isCatchingUp ? lists : nil }
        // One lists a loved song another doesn't: that tells them apart now, since Favourite Songs
        // holds every one. No search: it would pass over Favourite Songs for a song further down
        // that was unliked elsewhere. A song unliked here doesn't tell: one only drops it sooner.
        guard apart.allSatisfy({ setHere($0) == false }) else {
            let longest = Self.longest(lists.map { ($0, likedCount($0.songs)) })
            pending.recordFavourites(longest)
            return longest
        }
        guard apart.isEmpty else { return lists }
        return lists.count > 1 ? pending.recordTiedFavourites(lists) : lists
    }

    /// Looks through the read-only playlists for Favourite Songs. More than one comes back when
    /// they can't be told apart; none when nothing is liked. `firstPage` gets the first page of a
    /// long one before any is read whole, when no other can be Favourite Songs.
    private func searchFavourites(
        alreadyRead: [AppleMusicFavouritesList], firstPage: (([Song]) async -> Void)?
    ) async throws -> [AppleMusicFavouritesList] {
        let pageSize = AppleMusicCloudRequests.playlistTracksPageSize
        var starts: [(list: AppleMusicFavouritesList, isWhole: Bool)] = []
        var isOneBehind = false
        for cloudID in try await cloud.readOnlyPlaylistIDs() {
            let read = alreadyRead.first { $0.cloudID == cloudID }?.songs
            // Its first page tells: a long smart playlist that isn't it isn't read whole.
            let songs: [Song]
            if let read {
                songs = read
            } else {
                songs = try await cloud.playlistTracks(cloudPlaylistID: cloudID, maxPages: 1)
            }
            // An empty one can't be told apart; Liked Songs is empty either way until a like.
            guard !songs.isEmpty else { continue }
            let unloved = try await unlovedIDs(songs.prefix(Self.favouritesSample))
            guard unloved.isEmpty else {
                if songs.count >= pageSize, unloved.count * 2 < Self.favouritesSample { isOneBehind = true }
                continue
            }
            starts.append(
                (AppleMusicFavouritesList(cloudID: cloudID, songs: songs), read != nil || songs.count < pageSize))
        }
        if let firstPage, !isOneBehind, let page = try await onlyLovedPage(starts.map(\.list.songs)) {
            await firstPage(page)
        }
        var candidates: [AppleMusicFavouritesList] = []
        for (list, isWhole) in starts {
            let cloudID = list.cloudID
            let songs = isWhole ? list.songs : try await cloud.playlistTracks(cloudPlaylistID: cloudID)
            // Loved at the start isn't enough: a smart playlist of recent songs can begin with
            // loved ones. The rest is checked too: every song of a playlist of up to one page,
            // songs spread over a longer one, its last among them.
            guard try await unlovedIDs(Self.restSample(songs)).isEmpty else { continue }
            candidates.append(AppleMusicFavouritesList(cloudID: cloudID, songs: songs))
        }
        // A smart playlist of loved songs only ("Top 25 Most Played", all loved) passes as well,
        // but Favourite Songs holds every loved song, so it is the longest of them.
        let ranked = candidates.map { (list: $0, count: likedCount($0.songs)) }.sorted { $0.count > $1.count }
        for (index, candidate) in ranked.enumerated() {
            let shorter = ranked[(index + 1)...].map(\.list)
            guard try await holdsLovedSongsBeyond(shorter, candidate.list.songs) else { continue }
            // As long as another one holds just as many, they can't be told apart yet (a smart
            // playlist of loved songs that holds every one of them): all are remembered, and read
            // together until a favourite only Favourite Songs takes tells.
            return Self.longest(Array(ranked[index...]))
        }
        return []
    }

    /// The first page of the only playlist with a full one of loved songs: no other holds as many,
    /// so it is Favourite Songs. `nil` when another may be it: one whose page is mostly loved can
    /// be Favourite Songs behind an unlike made elsewhere, which only reading them whole tells.
    private func onlyLovedPage(_ playlists: [[Song]]) async throws -> [Song]? {
        var lovedPage: [Song]?
        for songs in playlists where songs.count >= AppleMusicCloudRequests.playlistTracksPageSize {
            let page = songs.prefix(AppleMusicCloudRequests.playlistTracksPageSize)
            let rest = page.dropFirst(Self.favouritesSample)
            let unloved = try await unlovedIDs(rest)
            guard unloved.count * 2 < rest.count else { continue }
            guard unloved.isEmpty, lovedPage == nil else { return nil }
            lovedPage = Array(page)
        }
        return lovedPage
    }

    /// The playlists that hold the most songs, in the order given.
    private static func longest(_ lists: [(list: AppleMusicFavouritesList, count: Int)]) -> [AppleMusicFavouritesList] {
        let most = lists.map(\.count).max()
        return lists.filter { $0.count == most }.map(\.list)
    }

    /// Whether `songs` can be Favourite Songs next to each shorter playlist. If a shorter one were
    /// Favourite Songs, no song it lacks would be loved, so a few of those songs tell, however
    /// long the lists are: one ratings read for each shorter playlist (#1293), and a second by
    /// catalog ID only for songs that don't read as loved. Most of them decide, since either
    /// playlist may be a song behind. Songs liked or unliked here moments ago have no say, so
    /// they don't count towards that majority either.
    private func holdsLovedSongsBeyond(
        _ shorter: [AppleMusicFavouritesList], _ songs: [Song]
    ) async throws -> Bool {
        for other in shorter {
            let theirs = Set(other.songs.map(\.id.rawValue))
            let sample = Self.spread(ratingsCanTell(songs.filter { !theirs.contains($0.id.rawValue) }[...])[...])
            let unloved = try await unlovedIDs(sample)
            guard unloved.isEmpty || unloved.count * 2 < sample.count else { return false }
        }
        return true
    }

    /// The songs after the first ``favouritesSample`` to check: all of them up to one page, else
    /// one ratings read's worth spread evenly from the first of them to the last song.
    static func restSample(_ songs: [Song]) -> ArraySlice<Song> {
        let rest = songs.dropFirst(favouritesSample)
        guard songs.count > AppleMusicCloudRequests.playlistTracksPageSize else { return rest }
        return spread(rest)
    }

    /// At most one ratings read's worth of `songs`, spread evenly from the first to the last.
    private static func spread(_ songs: ArraySlice<Song>) -> ArraySlice<Song> {
        let count = AppleMusicCloudRequests.maxRatingIDs
        guard songs.count > count else { return songs }
        let first = songs.startIndex
        let span = Double(songs.endIndex - 1 - first)
        return ArraySlice((0..<count).map { songs[first + Int((Double($0) * span / Double(count - 1)).rounded())] })
    }

    /// Which of these songs aren't loved, of those whose rating can tell.
    ///
    /// A song whose library rating doesn't say loved is asked about by its catalog song before it
    /// counts as not loved (#1295): a like from here sets the catalog song's rating.
    private func unlovedIDs(_ songs: ArraySlice<Song>) async throws -> Set<String> {
        let asked = ratingsCanTell(songs).map {
            (id: $0.id.rawValue, catalogID: AppleMusicSongIdentity(encoding: $0).catalogID)
        }
        guard !asked.isEmpty else { return [] }
        let loved = try await cloud.lovedSongIDs(libraryIDs: asked.map(\.id), catalogIDs: [])
        let unconfirmed = asked.filter { !loved.contains($0.id) }
        // A song with no catalog song has only the rating that was just read.
        let catalogIDs = unconfirmed.compactMap(\.catalogID)
        guard !catalogIDs.isEmpty else { return Set(unconfirmed.map(\.id)) }
        let lovedInCatalog = try await cloud.lovedSongIDs(libraryIDs: [], catalogIDs: catalogIDs)
        return Set(unconfirmed.filter { !($0.catalogID.map(lovedInCatalog.contains) ?? false) }.map(\.id))
    }

    /// The songs whose rating says something about the playlist they are in.
    ///
    /// A song liked or unliked here moments ago isn't asked about: its rating says what it was
    /// just set to, not whether the playlist is Favourite Songs. Favourite Songs drops an unliked
    /// song a little later (without this, Liked Songs read right after an unlike found no
    /// Favourite Songs and showed nothing), and a like is sent by the catalog song, which the
    /// library song's rating may not show yet.
    private func ratingsCanTell(_ songs: ArraySlice<Song>) -> [Song] {
        // Reading a song's IDs costs time with thousands of them; mostly nothing was set here.
        pending.hasSongEdits ? songs.filter { setHere($0) == nil } : Array(songs)
    }

    /// Whether this song was liked (`true`) or unliked (`false`) here moments ago; `nil` for neither.
    private func setHere(_ song: Song) -> Bool? {
        pending.isLoved(AppleMusicSongIdentity(encoding: song).keys(itemID: song.id.rawValue), readCanTell: false)
    }

    /// How many songs a playlist holds without those unliked here moments ago, which one playlist
    /// drops sooner than another.
    private func likedCount(_ songs: [Song]) -> Int {
        pending.hasSongEdits ? songs.count { setHere($0) != false } : songs.count
    }

    /// Whether any of the songs checked of this playlist is loved.
    private func holdsLovedSongs(_ songs: [Song]) async throws -> Bool {
        let asked = ratingsCanTell(songs.prefix(Self.favouritesSample) + Self.restSample(songs))
        return try await unlovedIDs(asked[...]).count < asked.count
    }

    /// A like loves the song, and saves it to the library first when it isn't there, the way the
    /// Music app's Favorite does.
    /// `shownTracks`: the rows the songs were listed as, keyed by their IDs. One stands in for its
    /// song in Liked Songs when the song's catalog details can't be read (#596).
    func saveSongs(ids: [String], shownTracks: [MusicTrack] = []) async throws {
        // A song removed moments ago can still read as in the library on this Mac; it needs the
        // save as much as one that never was.
        let needsSave: (AppleMusicSongReference) -> Bool = { reference in
            (!reference.isInLibrary || pending.isRemoved(reference.matchKeys)) && !pending.isSaved(reference.matchKeys)
        }
        var references: [AppleMusicSongReference] = []
        for reference in try await lookup.songs(ids: ids) {
            // The love names the song by its catalog or cloud library ID, which a playlist row
            // listed under its persistent ID doesn't carry (#401).
            references.append(try await withLibraryIDs(reference))
        }
        let toAdd = references.filter(needsSave)
        guard !references.isEmpty, toAdd.allSatisfy({ $0.catalogID != nil }),
            references.allSatisfy({ $0.catalogID != nil || $0.cloudLibraryID != nil })
        else {
            throw AppleMusicLibraryEditError.notEditable
        }
        let requestedAt = Date()
        if !toAdd.isEmpty {
            try await cloud.addToLibrary(songCatalogIDs: toAdd.compactMap(\.catalogID), albumCatalogIDs: [])
        }
        // A failed lookup of the songs' details must not leave their rows out of Liked Songs, so
        // the row the song was listed as stands in (#596).
        let catalogIDs = references.compactMap(\.catalogID)
        let tracks: [MusicTrack]
        do {
            tracks = try await lookup.catalogTracks(ids: catalogIDs)
        } catch {
            SpotiglassLog.error(
                .browsing,
                "Liked \(catalogIDs.count) songs but their catalog lookup failed; showing the rows as listed — \(SpotiglassLog.describe(error))"
            )
            tracks = []
        }
        let tracksByID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let track: (AppleMusicSongReference) -> MusicTrack? = { reference in
            reference.catalogID.flatMap { tracksByID[$0] }
                ?? reference.shownTrack
                ?? shownTracks.first { $0.id == reference.itemID }
        }
        for reference in toAdd {
            pending.recordSavedSong(track(reference), reference: reference, requestedAt: requestedAt)
        }
        for reference in references {
            pending.forgetRemovedSong(reference.matchKeys)
            rememberLibraryState(of: reference, isInLibrary: true)
            try await rate(reference, .love)
            pending.recordLovedSong(track(reference), keys: reference.matchKeys)
        }
    }

    /// An unlike clears the love. The song stays in the library and in its playlists, the way
    /// taking Favorite off a song does in the Music app.
    ///
    /// Each song goes on its own (#1270): one that can't be unliked stops none of the others. When
    /// some stay liked, the edit throws `MusicLibraryPartialEditError` naming them, or the reason
    /// itself when none changed.
    func removeSongs(ids: [String]) async throws {
        let listed = try await lookup.songs(ids: ids)
        guard !listed.isEmpty else { throw AppleMusicLibraryEditError.notEditable }
        var stayed: Set<String> = []
        var reason: Error?
        for (index, listedReference) in listed.enumerated() {
            do {
                // A row listed only under its persistent ID needs its catalog ID for the love (#401).
                let reference = try await withLibraryIDs(listedReference)
                guard reference.catalogID != nil || reference.cloudLibraryID != nil else {
                    throw AppleMusicLibraryEditError.notEditable
                }
                try await rate(reference, nil)
                pending.recordUnlovedSong(reference.matchKeys)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                SpotiglassLog.error(
                    .browsing, "Couldn't unlike a song; it stays liked — \(SpotiglassLog.describe(error))")
                reason = reason ?? error
                // `lookup.songs` answers each ID in turn, so this is the ID the song was asked by.
                stayed.insert(ids.indices.contains(index) ? ids[index] : listedReference.itemID)
            }
        }
        guard let reason else { return }
        let total = Set(ids).count
        guard stayed.count < total else { throw reason }
        throw MusicLibraryPartialEditError(
            step: "unlike", completed: total - stayed.count, total: total, underlying: reason, unchangedIDs: stayed)
    }

    /// A playlist or album row remembers whether its song was in the library when it was read;
    /// a like or unlike changes that, and the pending edit that covers it ends once the library
    /// shows the change, before the row is read again.
    private func rememberLibraryState(of reference: AppleMusicSongReference, isInLibrary: Bool) {
        songReferences.update(matching: reference.matchKeys) { listed in
            listed.isInLibrary = isInLibrary
            listed.catalogID = listed.catalogID ?? reference.catalogID
            listed.cloudLibraryID = listed.cloudLibraryID ?? reference.cloudLibraryID
        }
    }

    /// Whether each song is liked, counting likes and unlikes Favourite Songs doesn't show yet.
    /// What the last read of Favourite Songs listed answers without asking; the rest asks Apple
    /// Music for the songs' ratings.
    func songStatuses(ids: [String]) async throws -> [Bool] {
        var references: [AppleMusicSongReference] = []
        for reference in try await lookup.songs(ids: ids) {
            guard knownLove(of: reference) == nil else {
                references.append(reference)
                continue
            }
            // try?: without its other IDs the song is asked about by the ones it has.
            let detailed = (try? await withLibraryIDs(reference)) ?? reference
            // The row keeps them, so the next check of it answers without a lookup.
            rememberIDs(of: detailed)
            references.append(detailed)
        }
        let unknown = references.filter { knownLove(of: $0) == nil }
        let loved =
            unknown.isEmpty
            ? []
            : try await cloud.lovedSongIDs(
                libraryIDs: unknown.filter { $0.catalogID == nil }.compactMap(\.cloudLibraryID),
                catalogIDs: unknown.compactMap(\.catalogID)
            )
        return references.map { reference in
            knownLove(of: reference) ?? !reference.matchKeys.isDisjoint(with: loved)
        }
    }

    /// Whether a song is liked, known without asking anyone: a like or unlike from moments ago,
    /// or the last read of Favourite Songs. `nil` before that read, which only a lookup answers.
    func knownSongStatus(id: String) -> Bool? {
        knownLove(
            of: songReferences.reference(for: id)
                ?? AppleMusicSongReference(
                    itemID: id,
                    catalogID: MusicKitLibraryLookup.isCatalogID(id) ? id : nil,
                    cloudLibraryID: id.hasPrefix("i.") ? id : nil,
                    isInLibrary: false
                ))
    }

    /// The last read of Favourite Songs lists songs by their catalog and cloud library IDs. A
    /// library playlist's row known only by its Music ID (a song with no catalog ID, or one whose
    /// other IDs aren't looked up yet) isn't among them even when it is loved, so only a like or
    /// unlike from moments ago answers for it; otherwise a lookup does.
    private func knownLove(of reference: AppleMusicSongReference) -> Bool? {
        pending.isLoved(
            reference.matchKeys, readCanTell: reference.catalogID != nil || reference.cloudLibraryID != nil)
    }

    private func rememberIDs(of reference: AppleMusicSongReference) {
        guard reference.catalogID != nil || reference.cloudLibraryID != nil else { return }
        songReferences.update(matching: reference.matchKeys) { listed in
            listed.catalogID = listed.catalogID ?? reference.catalogID
            listed.cloudLibraryID = listed.cloudLibraryID ?? reference.cloudLibraryID
        }
    }

    // MARK: - Albums

    func saveAlbums(ids: [String]) async throws {
        let references = try await lookup.albums(ids: ids)
        // A removal still waiting for Music ends first (#1269): Music must not take out what this
        // adds, and the album has to be added again even when the library still lists it.
        var removalsEnded: [CancelledAlbumRemoval] = []
        for reference in references {
            if let removal = await pending.cancelAlbumRemoval(reference.itemID) { removalsEnded.append(removal) }
        }
        let endedIDs = Set(removalsEnded.map(\.removal.albumID))
        let catalogIDs = references.filter {
            !$0.isInLibrary || pending.isRemovedAlbum($0.itemID) || endedIDs.contains($0.itemID)
        }
        .compactMap(\.catalogID)
        var saveRequestedAt: Date?
        if !catalogIDs.isEmpty {
            let requestedAt = Date()
            saveRequestedAt = requestedAt
            do {
                try await cloud.addToLibrary(songCatalogIDs: [], albumCatalogIDs: catalogIDs)
            } catch {
                // The album stays removed, so its removal waits for Music again.
                for removal in removalsEnded { pending.restoreCancelledAlbumRemoval(removal) }
                throw error
            }
        } else if references.contains(where: { !$0.isInLibrary }) {
            throw AppleMusicLibraryEditError.notEditable
        }
        for reference in references {
            pending.recordSavedAlbum(reference.itemID, requestedAt: saveRequestedAt)
        }
    }

    /// Removes the album's songs from the library through the Music app. A song of the album that
    /// is only in a playlist isn't in the library, so Music couldn't find it there, unless it was
    /// liked moments ago.
    ///
    /// An album saved from Spotiglass moments ago has no songs in the library on this Mac yet, and
    /// Music on this Mac may not get them for a long time while it stays open (#1269). The Apple
    /// Music API can't remove from the library, so Music is asked for the songs by title, artist
    /// and album, added since the save; when it doesn't have them yet, the removal counts as done
    /// here and is finished through Music once it has them (`finishAlbumRemovals()`).
    func removeAlbums(ids: [String]) async throws {
        let references = try await lookup.albums(ids: ids)
        var removals: [AlbumAwaitingRemoval] = []
        var songs: [AppleMusicSongReference] = []
        var justSaved: [(reference: AppleMusicAlbumReference, catalogID: String, savedAt: Date)] = []
        for reference in references {
            // Removed already; it only waits for Music to have the songs.
            if pending.isAlbumRemovalAwaitingMusic(reference.itemID) { continue }
            // A song liked moments ago counts too: the library on this Mac just doesn't show it yet.
            let albumSongs = reference.librarySongs
                .filter { $0.isInLibrary || pending.isSaved($0.matchKeys) }
                .filter { $0.musicAppMatch != nil }
            if !albumSongs.isEmpty {
                songs += albumSongs
                removals.append(
                    AlbumAwaitingRemoval(
                        albumID: reference.itemID,
                        songs: albumSongs.compactMap(\.musicAppMatch),
                        keys: albumSongs.map(\.matchKeys),
                        at: Date()
                    ))
            } else if let catalogID = reference.catalogID,
                let savedAt = pending.savedAlbumRequestedAt(reference.itemID)
                    ?? pending.savedAlbumRequestedAt(catalogID)
            {
                justSaved.append((reference, catalogID, savedAt))
            } else {
                throw AppleMusicLibraryEditError.albumNotOnThisMac
            }
        }
        removals += try await justSavedAlbumSongs(justSaved)
        // Each album on its own: one Music doesn't have yet waits without holding up the others.
        var waitingForMusic: [AlbumAwaitingRemoval] = []
        for removal in removals {
            do {
                try await musicApp.removeFromLibrary(removal.songs)
            } catch AppleMusicLibraryEditError.notInMusicYet {
                SpotiglassLog.info(
                    .browsing,
                    "Music on this Mac doesn't have the \(removal.songs.count) songs of an album yet; its removal is finished once it has them"
                )
                waitingForMusic.append(removal)
            }
        }
        for song in songs {
            rememberLibraryState(of: song, isInLibrary: false)
        }
        // The waiting ones first: their songs and albums are then never what makes room for the
        // removals recorded next, however many those are (#1282).
        for removal in waitingForMusic {
            pending.recordAlbumAwaitingRemoval(removal)
        }
        for keys in removals.flatMap(\.keys) {
            pending.recordRemovedSong(keys)
        }
        for reference in references {
            pending.recordRemovedAlbum(reference.itemID)
        }
    }

    /// The songs of albums saved from Spotiglass moments ago, as Music finds them once it has
    /// them: by title, artist and album, added since the save.
    private func justSavedAlbumSongs(
        _ albums: [(reference: AppleMusicAlbumReference, catalogID: String, savedAt: Date)]
    ) async throws -> [AlbumAwaitingRemoval] {
        guard !albums.isEmpty else { return [] }
        let read = try await lookup.catalogAlbumTracks(albumIDs: albums.map(\.catalogID))
        let tracksByAlbum = Dictionary(read.map { ($0.albumID, $0.tracks) }, uniquingKeysWith: { $0 ?? $1 })
        return try albums.map { album in
            // Without its songs Music can't be asked for them, now or later.
            guard let tracks = tracksByAlbum[album.catalogID] ?? nil, !tracks.isEmpty else {
                throw AppleMusicLibraryEditError.requestFailed
            }
            return AlbumAwaitingRemoval(
                albumID: album.reference.itemID,
                songs: tracks.map { track in
                    .metadata(
                        name: track.name,
                        artist: track.artists.first ?? "",
                        album: track.albumName,
                        addedSince: pending.savedSong(matching: [track.id])?.at ?? album.savedAt
                    )
                },
                keys: tracks.map { [$0.id, AppleMusicPendingLibraryEdits.metadataKey($0)] },
                at: Date()
            )
        }
    }

    /// Finishes the removals of albums Music on this Mac didn't have yet (#1269): each one whose
    /// songs Music has now is removed, the others keep waiting. Only while Music is open, so a
    /// read never opens it; once it opens again it has the songs the cloud sent meanwhile.
    /// Music is asked about each album only when its next try is due: the tries back off, so the
    /// reads that call this don't ask it for the same missing songs every time (#1284).
    func finishAlbumRemovals() async {
        let waiting = pending.albumRemovalsDueForATry
        guard !waiting.isEmpty, musicApp.isRunning, pending.beginFinishingAlbumRemovals() else { return }
        defer { pending.endFinishingAlbumRemovals() }
        for album in waiting {
            // Added back meanwhile: Music must not take out what was just added again. A save of
            // the album waits while Music removes it.
            guard pending.beginRemovingWaitingAlbum(album.albumID) else { continue }
            var removed = false
            defer { pending.endRemovingWaitingAlbum(album.albumID, removed: removed) }
            do {
                try await musicApp.removeFromLibrary(album.songs)
                removed = true
                SpotiglassLog.info(.browsing, "Finished removing an album once Music on this Mac had its songs")
            } catch AppleMusicLibraryEditError.notInMusicYet {
                pending.recordAlbumRemovalTry(album.albumID, musicLacksSongs: true)
                SpotiglassLog.info(.browsing, "Music on this Mac still doesn't have a removed album's songs; it waits")
            } catch {
                pending.recordAlbumRemovalTry(album.albumID, musicLacksSongs: false)
                SpotiglassLog.error(
                    .browsing,
                    "Finishing an album's removal through Music failed; it tries again — \(SpotiglassLog.describe(error))"
                )
            }
        }
    }

    /// Starts `finishAlbumRemovals()` without waiting for it, when an album removal is due a try.
    func finishAlbumRemovalsAlongside() {
        guard !pending.albumRemovalsDueForATry.isEmpty else { return }
        Task { [self] in await finishAlbumRemovals() }
    }

    /// Whether the album's removal waits for Music on this Mac to have its songs.
    func albumRemovalIsWaitingForMusic(id: String) -> Bool {
        pending.isAlbumRemovalAwaitingMusic(id)
    }

    /// Whether the album's removal has waited long for Music on this Mac, which still doesn't have
    /// its songs (#1284).
    func albumRemovalIsStuck(id: String) -> Bool {
        pending.isAlbumRemovalStuck(id)
    }

    /// Also finishes, alongside, the album removals that wait for Music (#1269); the check
    /// doesn't wait for that.
    func albumStatuses(ids: [String]) async throws -> [Bool] {
        finishAlbumRemovalsAlongside()
        return try await lookup.albums(ids: ids).map { reference in
            if pending.isRemovedAlbum(reference.itemID) || pending.isAlbumRemovalAwaitingMusic(reference.itemID) {
                return false
            }
            return reference.isInLibrary || pending.isSavedAlbum(reference.itemID)
        }
    }

    // MARK: - Playlists

    /// Creates a library playlist with these songs. It is one step on either route, so a song
    /// that can't be added leaves no empty playlist behind (#395):
    /// - Songs the Apple Music API knows (catalog or cloud library ID) go into the create request
    ///   itself. The playlist's ID is then its cloud library ID (`p.…`) until the library on this
    ///   Mac has it.
    /// - Library songs MusicKit shows only under a persistent ID go through the Music app, which
    ///   creates the playlist and deletes it again if a song can't be added. The ID is then the
    ///   new playlist's persistent ID, the way MusicKit shows it.
    /// `existingIDsWithSameName` are the playlists already called `name`; only a new one with
    /// that name ends the pending entry.
    func createPlaylist(
        name: String,
        ownerName: String,
        songIDs: [String] = [],
        existingIDsWithSameName: Set<String> = []
    ) async throws -> MusicPlaylistSummary {
        let references = try await songReferences(ids: songIDs)
        let id: String
        let route = try Self.route(for: references)
        switch route {
        case .cloud(let songs):
            id = try await cloud.createPlaylist(name: name, songs: songs)
        case .musicApp(let tracks):
            let persistentID = try await musicApp.createPlaylist(name: name, tracks: tracks)
            guard let value = UInt64(persistentID, radix: 16) else { throw AppleMusicLibraryEditError.requestFailed }
            id = String(Int64(bitPattern: value))
        }
        let summary = MusicPlaylistSummary(
            id: id,
            name: name,
            ownerID: AppleMusicBrowsingProvider.libraryUserID,
            ownerName: ownerName,
            imageURL: nil,
            trackCount: references.count,
            snapshotID: AppleMusicItemMapping.playlistSnapshotID
        )
        pending.recordCreatedPlaylist(summary, existingIDsWithSameName: existingIDsWithSameName)
        // Like an add, a new playlist puts its songs back into the library.
        for reference in references {
            pending.forgetRemovedSong(reference.matchKeys)
        }
        await recordAdditions(references, route: route, playlistID: id, shownTracks: [])
        return summary
    }

    /// Adds songs to a library playlist: through the Apple Music API when it knows every song,
    /// otherwise through the Music app (library songs MusicKit lists only under a persistent ID,
    /// #395). `shownTracks` is the playlist as the browser lists it before the edit, so a second
    /// copy of a song already in it stays shown until the library lists both.
    func addToPlaylist(playlistID: String, songIDs: [String], shownTracks: [MusicTrack] = []) async throws {
        let references = try await songReferences(ids: songIDs)
        guard !references.isEmpty else { throw AppleMusicLibraryEditError.notEditable }
        let route = try Self.route(for: references)
        switch route {
        case .cloud(let songs):
            let cloudID = try await cloudPlaylistID(for: playlistID)
            try await cloud.addToPlaylist(cloudPlaylistID: cloudID, songs: songs)
        case .musicApp(let tracks):
            try await musicApp.addToPlaylist(try await musicAppPlaylist(for: playlistID), tracks: tracks)
        }
        // Adding to a playlist puts the song back into the library.
        for reference in references {
            pending.forgetRemovedSong(reference.matchKeys)
        }
        pending.adjustCreatedPlaylistTrackCount(playlistID, by: references.count)
        await recordAdditions(references, route: route, playlistID: playlistID, shownTracks: shownTracks)
    }

    /// How a set of songs gets into a playlist. One route for all of them, so an edit never
    /// stops halfway between the two.
    enum PlaylistAddRoute: Equatable {
        case cloud([AppleMusicCloudSong])
        case musicApp([MusicAppTrackMatch])
    }

    static func route(for references: [AppleMusicSongReference]) throws -> PlaylistAddRoute {
        let songs = references.compactMap(\.cloudSong)
        if songs.count == references.count {
            return .cloud(songs)
        }
        // The Music app adds what its library has, or what the playlist it was listed in has.
        let tracks = references.compactMap { reference -> MusicAppTrackMatch? in
            if let persistentID = reference.musicAppPersistentID, let playlistID = reference.sourcePlaylistPersistentID
            {
                return .playlistEntry(persistentID: persistentID, playlistPersistentID: playlistID)
            }
            return reference.isInLibrary ? reference.musicAppMatch : nil
        }
        guard tracks.count == references.count else { throw AppleMusicLibraryEditError.notEditable }
        return .musicApp(tracks)
    }

    private func songReferences(ids: [String]) async throws -> [AppleMusicSongReference] {
        guard !ids.isEmpty else { return [] }
        return try await lookup.songs(ids: ids).map(withPendingDetails)
    }

    /// Lays the added songs over later reads of the playlist until the library lists them.
    private func recordAdditions(
        _ references: [AppleMusicSongReference],
        route: PlaylistAddRoute,
        playlistID: String,
        shownTracks: [MusicTrack]
    ) async {
        let catalogIDs = references.compactMap(\.catalogID)
        let tracks = catalogIDs.isEmpty ? [] : ((try? await lookup.catalogTracks(ids: catalogIDs)) ?? [])
        let tracksByCatalogID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // A song MusicKit lists only under a persistent ID has no catalog track; the row it was
        // listed as stands in for it.
        let added = references.compactMap { reference in
            (reference.catalogID.flatMap { tracksByCatalogID[$0] } ?? reference.shownTrack).map {
                (track: $0, reference: reference)
            }
        }
        let editRoute: AppleMusicPendingLibraryEdits.EditRoute
        switch route {
        case .cloud: editRoute = .api
        case .musicApp: editRoute = .musicApp
        }
        pending.recordPlaylistAdditions(added, route: editRoute, playlistID: playlistID, shown: shownTracks)
    }

    /// Removes the given occurrences of songs from a playlist through the Music app.
    /// `positions` are zero-based, as the browser lists them. `shownTracks` is the playlist as
    /// the browser lists it before the edit (pending edits included), so the view hides the
    /// copies that were picked until the library shows the removal.
    func removeFromPlaylist(
        playlistID: String,
        removals: [(songID: String, positions: [Int])],
        shownTracks: [MusicTrack]
    ) async throws {
        let references = try await lookup.songs(ids: removals.map(\.songID)).map(withPendingDetails)
        var scripted: [MusicAppPlaylistRemoval] = []
        var picked = Set<Int>()
        for (reference, removal) in zip(references, removals) {
            guard let match = reference.musicAppMatch else {
                throw AppleMusicLibraryEditError.notInMusicYet
            }
            // A copy added from Spotiglass shows under another of the song's IDs than the
            // library's rows do: every one of them counts as the song.
            let isSong: (MusicTrack) -> Bool = { $0.id == removal.songID || reference.matchKeys.contains($0.id) }
            let rows = Self.rows(removal.positions, of: shownTracks, where: isSong, besides: picked)
            picked.formUnion(rows)
            // The rows picked, where they sit in the Music app's own playlist: the browser's
            // positions count copies on their way from the cloud, which it doesn't have yet.
            let positions =
                rows.isEmpty
                ? nil : pending.musicAppPositions(rows.sorted(), playlistID: playlistID, shown: shownTracks)
            // Where the Music app has it can't be known yet: it would fall back to another copy.
            if let positions, positions.contains(nil) {
                throw AppleMusicLibraryEditError.notInMusicYet
            }
            scripted.append(
                MusicAppPlaylistRemoval(track: match, positions: positions?.compactMap { $0 } ?? removal.positions))
        }
        guard !scripted.isEmpty else { return }
        // The Music app would take another copy of the song than the one picked.
        if pending.isOnItsWayFromTheCloud(Array(picked), playlistID: playlistID, shown: shownTracks) {
            throw AppleMusicLibraryEditError.notInMusicYet
        }
        try await musicApp.removeFromPlaylist(try await musicAppPlaylist(for: playlistID), removals: scripted)
        pending.adjustCreatedPlaylistTrackCount(playlistID, by: -removals.reduce(0) { $0 + $1.positions.count })
        pending.recordPlaylistRemoval(at: Array(picked), playlistID: playlistID, shown: shownTracks)
    }

    /// The rows of `shown` that removing a song at `positions` takes: each position that lists
    /// the song, and for the rest (the list moved since) the song's last copies not yet taken.
    static func rows(
        _ positions: [Int], of shown: [MusicTrack], where isSong: (MusicTrack) -> Bool, besides taken: Set<Int>
    ) -> [Int] {
        var rows = positions.filter { shown.indices.contains($0) && isSong(shown[$0]) && !taken.contains($0) }
        let others = shown.indices.reversed().filter { isSong(shown[$0]) && !taken.contains($0) && !rows.contains($0) }
        rows += others.prefix(max(0, Set(positions).count - Set(rows).count))
        return Array(Set(rows))
    }

    /// Saves a new order through the Music app (#543): the Apple Music API has no reorder. Every
    /// row must be one Music knows by its persistent ID, as rows read from the library on this
    /// Mac are; a song added moments ago that the library doesn't list yet can't be placed.
    func reorderPlaylist(playlistID: String, reorder: MusicPlaylistReorder) async throws {
        let moves = PlaylistTrackReorder.moveToEndSequence(for: reorder.order)
        guard !moves.isEmpty else { return }
        // Songs added or removed through Apple Music moments ago are shown before Music lists
        // them (an added one under its catalog ID, which reads like a persistent ID): Music's
        // playlist can't match the screen until the library has them.
        guard !pending.hasPendingTracks(playlistID: playlistID) else {
            throw AppleMusicLibraryEditError.notInMusicYet
        }
        let expected = try reorder.currentTrackIDs.map { id -> String in
            guard let id, let persistentID = Self.musicAppPersistentID(fromMusicKitID: id) else {
                throw AppleMusicLibraryEditError.notInMusicYet
            }
            return persistentID
        }
        // Music not finding the playlist yet (synced moments ago) is not Music refusing it as one
        // it can't edit (a smart playlist): the browser stops offering dragging only for that.
        let playlist: MusicAppPlaylistMatch
        do {
            playlist = try await musicAppPlaylist(for: playlistID)
        } catch AppleMusicLibraryEditError.notEditable {
            throw AppleMusicLibraryEditError.notInMusicYet
        }
        try await musicApp.reorderPlaylist(playlist, expectedPersistentIDs: expected, moveToEnd: moves)
        // A record a read showed in full moments ago would lay the old order over the next reads.
        pending.endPlaylistEdits(playlistID)
    }

    func renamePlaylist(playlistID: String, name: String) async throws {
        // Learn the cloud ID while the old name still finds it; adds after the rename use it.
        if !Self.isCloudPlaylistID(playlistID), pending.cloudPlaylistID(for: playlistID) == nil {
            _ = try? await cloudPlaylistID(for: playlistID)
        }
        try await musicApp.renamePlaylist(try await musicAppPlaylist(for: playlistID), to: name)
        pending.recordRenamedPlaylist(playlistID, name: name)
    }

    func deletePlaylist(playlistID: String) async throws {
        try await musicApp.deletePlaylist(try await musicAppPlaylist(for: playlistID))
        pending.recordDeletedPlaylist(playlistID)
    }

    /// The songs of a playlist created through Apple Music that the library on this Mac does
    /// not show yet, read back from the API.
    func cloudPlaylistTracks(playlistID: String) async throws -> [Song]? {
        guard Self.isCloudPlaylistID(playlistID) else { return nil }
        return try await cloud.playlistTracks(cloudPlaylistID: playlistID)
    }

    // MARK: - Helpers

    /// Playlist names compared the way AppleScript compares them in Music: case is ignored, so
    /// "Mix" and "mix" are the same name to the script.
    static func isSamePlaylistName(_ lhs: String, _ rhs: String) -> Bool {
        lhs.compare(rhs, options: .caseInsensitive) == .orderedSame
    }

    static func isCloudPlaylistID(_ id: String) -> Bool {
        id.hasPrefix("p.")
    }

    /// MusicKit shows a library item under the Music app's persistent ID as a signed decimal;
    /// Music's scripting wants the same 64 bits as 16 hex digits.
    static func musicAppPersistentID(fromMusicKitID id: String) -> String? {
        guard let value = Int64(id) else { return nil }
        return String(format: "%016llX", UInt64(bitPattern: value))
    }

    /// A playlist row MusicKit lists only under its persistent ID has no catalog ID, which a save
    /// needs; the song's library entry has it (#401).
    private func withLibraryIDs(_ reference: AppleMusicSongReference) async throws -> AppleMusicSongReference {
        guard reference.catalogID == nil, let identity = try await lookup.libraryIdentity(of: reference) else {
            return reference
        }
        var detailed = reference
        detailed.catalogID = identity.catalogID
        detailed.cloudLibraryID = reference.cloudLibraryID ?? identity.cloudLibraryID
        return detailed
    }

    /// A song saved moments ago is not in the library on this Mac yet; the pending edit still
    /// knows its title, artist and album, which is how the Music app finds it.
    private func withPendingDetails(_ reference: AppleMusicSongReference) -> AppleMusicSongReference {
        guard reference.musicAppPersistentID == nil, reference.title == nil,
            let saved = pending.savedSong(matching: reference.matchKeys), let track = saved.track
        else { return reference }
        var detailed = reference
        detailed.title = track.name
        detailed.artistName = track.artists.first
        detailed.albumTitle = track.albumName
        detailed.savedAt = saved.at
        return detailed
    }

    private func rate(_ reference: AppleMusicSongReference, _ rating: AppleMusicRating?) async throws {
        if let catalogID = reference.catalogID {
            try await cloud.setRating(rating, songID: catalogID, isLibraryID: false)
        } else if let cloudLibraryID = reference.cloudLibraryID {
            try await cloud.setRating(rating, songID: cloudLibraryID, isLibraryID: true)
        }
    }

    /// The API names playlists by cloud library ID (`p.…`), MusicKit on macOS by persistent ID.
    /// Nothing maps one to the other, so a playlist from the library is found among the
    /// user's editable cloud playlists by its name, which must be unique. A match is remembered,
    /// so a later rename can't send the edit to another playlist with the new name.
    private func cloudPlaylistID(for playlistID: String) async throws -> String {
        if Self.isCloudPlaylistID(playlistID) { return playlistID }
        if let known = pending.cloudPlaylistID(for: playlistID) { return known }
        let listedName: String
        let createdMomentsAgo: Bool
        if let playlist = try await lookup.playlist(id: playlistID) {
            listedName = playlist.name
            createdMomentsAgo = false
        } else if let created = pending.createdPlaylist(id: playlistID) {
            // Created through the Music app moments ago: this Mac's library doesn't list it yet,
            // the cloud may already. Only its name can find it there, and only without a namesake.
            guard pending.existingIDsWithSameName(asCreated: playlistID).isEmpty else {
                throw AppleMusicLibraryEditError.ambiguousPlaylist
            }
            // Renamed since: an older playlist may already have the new name, and the cloud list
            // can't tell the two apart. Wait until this Mac lists it under its own ID.
            guard pending.renamedName(for: playlistID) == nil else {
                throw AppleMusicLibraryEditError.notInMusicYet
            }
            listedName = created.nameAsSent
            createdMomentsAgo = true
        } else {
            throw AppleMusicLibraryEditError.notEditable
        }
        let editable = try await cloud.editablePlaylists()
        let renamed = pending.renamedName(for: playlistID)
        // Renamed moments ago and the cloud list still shows the old name: the new name may
        // belong to another playlist there, so wait instead of guessing.
        if let renamed, !Self.isSamePlaylistName(renamed, listedName),
            editable.contains(where: { Self.isSamePlaylistName($0.name, listedName) })
        {
            throw AppleMusicLibraryEditError.notInMusicYet
        }
        let matches = editable.filter { Self.isSamePlaylistName($0.name, renamed ?? listedName) }
        guard matches.count <= 1 else { throw AppleMusicLibraryEditError.ambiguousPlaylist }
        guard let match = matches.first else {
            throw createdMomentsAgo ? AppleMusicLibraryEditError.notInMusicYet : AppleMusicLibraryEditError.notEditable
        }
        pending.recordCloudPlaylistID(match.id, for: playlistID)
        return match.id
    }

    /// The Music app finds a library playlist by persistent ID; one created through Apple Music
    /// moments ago only by its name.
    private func musicAppPlaylist(for playlistID: String) async throws -> MusicAppPlaylistMatch {
        if let persistentID = Self.musicAppPersistentID(fromMusicKitID: playlistID) {
            return .persistentID(persistentID)
        }
        if let playlist = try await lookup.playlist(id: playlistID), let persistentID = playlist.musicAppPersistentID {
            return .persistentID(persistentID)
        }
        guard let name = pending.renamedName(for: playlistID) ?? pending.createdPlaylist(id: playlistID)?.nameAsSent
        else {
            throw AppleMusicLibraryEditError.notEditable
        }
        // Music finds this playlist only by name. If another playlist has the name, the one Music
        // finds may be that one, so the edit stops instead.
        let namesakeAtCreate =
            pending.createdPlaylist(id: playlistID).map { Self.isSamePlaylistName($0.nameAsSent, name) } == true
            && !pending.existingIDsWithSameName(asCreated: playlistID).isEmpty
        let namesakeInCloud = try await cloud.editablePlaylists().contains {
            Self.isSamePlaylistName($0.name, name) && $0.id != playlistID
        }
        if namesakeAtCreate || namesakeInCloud {
            throw AppleMusicLibraryEditError.ambiguousPlaylist
        }
        return .name(name)
    }
}
