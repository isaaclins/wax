import Foundation
import MusicKit

/// Library edits made from Spotiglass that the library on this Mac does not show yet.
///
/// An edit reaches the user's iCloud Music Library right away, but `MusicLibraryRequest` reads a
/// copy of the library on this Mac that catches up minutes later. Until it does, the provider
/// lays these edits over its reads, so the browser shows the change at once and keeps showing it
/// after a reload. Each entry ends when a read shows the change, or after `maxAge` at the latest.
///
/// One instance is shared by every Apple Music provider in the app (the browser and the search
/// view each have one). It lives in memory only, bounded by `maxEntries` per kind, except for
/// album removals that wait for Music on this Mac: those are kept on disk for their account, so
/// quitting Wax doesn't undo a removal it already showed as done (#1269).
final class AppleMusicPendingLibraryEdits: @unchecked Sendable {
    static let shared = AppleMusicPendingLibraryEdits(defaults: sharedDefaults())
    /// Where the shared instance keeps album removals that wait for Music. The unit tests run
    /// inside Wax as their host, so `.standard` is the user's own Wax defaults there: a test that
    /// signs out or switches accounts on the shared instance would drop a removal the real app is
    /// still waiting to finish (#1281). Under the test host it keeps nothing on disk.
    static func sharedDefaults(runningUnitTests: Bool = AppMetadata.isRunningUnitTests) -> UserDefaults? {
        runningUnitTests ? nil : .standard
    }
    /// The library on this Mac took more than half an hour to show a playlist created through
    /// the API in testing (macOS 27), so entries live for a working day.
    static let maxAge: TimeInterval = 12 * 60 * 60
    /// How long Favourite Songs may take to show a like or unlike before that counts against the
    /// playlist being Favourite Songs (#1293).
    static let favouritesCatchUp: TimeInterval = 60 * 60
    static let maxEntries = 500
    static let albumRemovalsDefaultsKey = "appleMusicAlbumRemovalsWaitingForMusic"
    /// How long Music waits before it is asked again for the songs of an album whose removal waits
    /// for them, after the first try that didn't find them; each try that doesn't doubles it, up
    /// to ``albumRemovalLongestRetryDelay`` (#1284). Every album check and Liked Songs read asked
    /// Music for the same missing songs again before.
    static let albumRemovalFirstRetryDelay: TimeInterval = 60
    static let albumRemovalLongestRetryDelay: TimeInterval = 60 * 60
    /// A waiting removal Music still can't carry out this long after it was asked for is stuck:
    /// the album page says why (Music on this Mac doesn't have the album) and what helps (#1284).
    /// The cloud usually sends the songs within minutes; half an hour of a playlist was the
    /// longest seen (``maxAge``).
    static let albumRemovalStuckAfter: TimeInterval = 60 * 60

    /// Music's tries for a waiting album removal's songs (#1284).
    fileprivate struct AlbumRemovalTries {
        var count: Int
        var next: Date
        /// The last try that got an answer found Music doesn't have the songs (not some other
        /// failure, like Music not answering).
        var musicLacksSongs: Bool
    }

    private struct SavedSong {
        /// `nil` when the song's details could not be loaded: it still counts as saved, it just
        /// can't be listed until the library shows it.
        let track: MusicTrack?
        let keys: Set<String>
        let at: Date
        /// When the save was sent, for a song saved to the library: Music's `date added` is later.
        var requestedAt: Date?
    }

    /// How an edit reaches the library on this Mac. Each way keeps the order of its own edits,
    /// but the two don't wait for each other: the Music app changes this Mac's library at once,
    /// while an add through the Apple Music API comes back from the cloud, which took over half an
    /// hour in testing.
    enum EditRoute {
        case api
        case musicApp
    }

    /// Every add and remove made from Spotiglass in one playlist that the library may not show
    /// yet, in order, over the playlist as it showed before the first of them (#393).
    ///
    /// Each read lists the playlist after some of the API edits and some of the Music app's, the
    /// first ones of each in the order they were made (its step). A read is matched to the step it
    /// fits best and shown as the playlist after every edit: its rows in its order, without the
    /// ones the edits took out, then the copies it doesn't have yet.
    private struct PlaylistEdits {
        /// A row of the playlist after some of the edits.
        enum Entry: Hashable {
            /// A row the playlist showed before the first edit, by its place then.
            case listed(Int)
            /// A copy added from Spotiglass, by its index in `additions`.
            case added(Int)
        }

        /// One edit from the browser: everything one add or remove did at once.
        enum Edit {
            case add([Int], EditRoute)
            /// Removals always go through the Music app.
            case remove([Entry])

            var route: EditRoute {
                if case .add(_, let route) = self { return route }
                return .musicApp
            }
        }

        /// How many of each route's edits a read has.
        struct Step: Hashable {
            var api = 0
            var musicApp = 0

            func has(_ other: Step) -> Bool { api >= other.api && musicApp >= other.musicApp }
        }

        struct Addition {
            let track: MusicTrack
            let keys: Set<String>
        }

        /// A row of a view this record made.
        enum ViewRow {
            /// The read's row at this index.
            case read(Int)
            /// A copy added from Spotiglass that the read doesn't list yet, by its index in
            /// `additions`.
            case pending(Int)
        }

        /// A view this record made, so an edit can tell which row the browser showed where.
        struct View {
            let ids: [String]
            let rows: [ViewRow]
            /// The read it was made from: each row's keys and the entry it was paired with (`nil`
            /// for a row no step explains).
            let read: [(keys: Set<String>, entry: Entry?)]
            /// False when the read stopped at its limit: the playlist goes on past its last row.
            let isComplete: Bool
        }

        /// Each row's keys (its ID, title and artist) as the playlist showed them before the
        /// first edit.
        let listed: [Set<String>]
        var additions: [Addition] = []
        /// The order of the listed rows, with the added copies a read listed somewhere among
        /// them (`placed`) where that read had them. The other copies come after, in the order
        /// they were added.
        var layout: [Entry]
        var placed = Set<Int>()
        /// When a read first listed each added copy.
        var firstListed: [Int: Date] = [:]
        /// Added copies a read listed and a complete read that began after it no longer does:
        /// taken out on another device, so no read will list them again (#686).
        var removedElsewhere = Set<Int>()
        var edits: [Edit] = []
        /// The step the latest read showed: the library never goes back past it on either route.
        var shownStep = Step()
        var at: Date
        /// When a read showed every edit. The record stays a little longer for reads that started
        /// before it and finish after it.
        var settledAt: Date?
        /// The latest views, newest last.
        var views: [View] = []

        init(listed: [Set<String>], at: Date) {
            self.listed = listed
            self.at = at
            layout = listed.indices.map(Entry.listed)
        }

        var lastStep: Step {
            Step(api: edits.filter { $0.route == .api }.count, musicApp: edits.filter { $0.route == .musicApp }.count)
        }

        /// Every step, the ones that have `step` first, fewest edits first.
        func steps(from step: Step) -> [Step] {
            let last = lastStep
            let all = (0...last.api).flatMap { api in (0...last.musicApp).map { Step(api: api, musicApp: $0) } }
            return all.sorted { lhs, rhs in
                let (lhsLater, rhsLater) = (lhs.has(step), rhs.has(step))
                if lhsLater != rhsLater { return lhsLater }
                return lhs.api + lhs.musicApp < rhs.api + rhs.musicApp
            }
        }

        /// The edits a read at `step` has, in order.
        func edits(in step: Step) -> [Edit] {
            var done = Step()
            return edits.filter { edit in
                switch edit.route {
                case .api:
                    done.api += 1
                    return done.api <= step.api
                case .musicApp:
                    done.musicApp += 1
                    return done.musicApp <= step.musicApp
                }
            }
        }

        /// The playlist's rows after `step`: the listed rows left (with the placed copies added
        /// by then), then the other added copies left, in the order they were added (removing
        /// takes rows out, adding appends).
        func entries(after step: Step) -> [Entry] {
            var added = Set<Int>()
            var removed = Set<Entry>()
            for edit in edits(in: step) {
                switch edit {
                case .add(let indices, _): added.formUnion(indices)
                case .remove(let entries): removed.formUnion(entries)
                }
            }
            let appended = additions.indices.filter { !placed.contains($0) }.map(Entry.added)
            return (layout + appended).filter { entry in
                if removed.contains(entry) { return false }
                if case .added(let index) = entry { return added.contains(index) && !removedElsewhere.contains(index) }
                return true
            }
        }

        func keys(of entry: Entry) -> Set<String> {
            switch entry {
            case .listed(let index): listed[index]
            case .added(let index): additions[index].keys
            }
        }

        /// The record laid out as the read `view` was made from: its rows are the listed ones, in
        /// its order, with the copies of mine it lists placed where it has them. Every edit stays,
        /// so a read that started earlier and finishes later still gets the edits it doesn't have
        /// (#570). Listed rows the read doesn't have and no edit took out were taken out
        /// elsewhere and go; rows I took out stay where they were, for those older reads.
        /// Also returns the entry of each row of the view.
        func rebased(on view: View, at now: Date) -> (PlaylistEdits, [Entry]) {
            var removedByEdits = Set<Entry>()
            for case .remove(let entries) in edits {
                removedByEdits.formUnion(entries)
            }
            let inRead = Set(view.read.compactMap(\.entry))
            // Rows the read no longer has that stay: each goes before the next row of the old
            // order that the read has, or at the end.
            var kept: [Entry] = []
            var keptBefore: [Entry: [Entry]] = [:]
            for entry in layout {
                if inRead.contains(entry) {
                    if !kept.isEmpty { keptBefore[entry] = kept }
                    kept = []
                } else if removedByEdits.contains(entry) || isPlaced(entry) {
                    kept.append(entry)
                }
            }
            var listedKeys: [Set<String>] = []
            var layout: [Entry] = []
            var placed = Set<Int>()
            var additions = additions
            var newListed: [Int: Int] = [:]
            func keep(_ entry: Entry) {
                switch entry {
                case .listed(let index):
                    newListed[index] = listedKeys.count
                    layout.append(.listed(listedKeys.count))
                    listedKeys.append(listed[index])
                case .added(let index):
                    layout.append(entry)
                    placed.insert(index)
                }
            }
            var readEntries: [Entry] = []
            for row in view.read {
                row.entry.flatMap { keptBefore[$0] }?.forEach(keep)
                if case .added(let index) = row.entry {
                    // The library may list it under an ID the add didn't know.
                    additions[index] = Addition(
                        track: additions[index].track, keys: additions[index].keys.union(row.keys))
                    keep(.added(index))
                } else {
                    if case .listed(let index) = row.entry { newListed[index] = listedKeys.count }
                    layout.append(.listed(listedKeys.count))
                    listedKeys.append(row.keys)
                }
                readEntries.append(layout[layout.count - 1])
            }
            kept.forEach(keep)
            var record = PlaylistEdits(listed: listedKeys, at: now)
            record.layout = layout
            record.placed = placed
            record.additions = additions
            record.firstListed = firstListed
            record.removedElsewhere = removedElsewhere
            record.shownStep = shownStep
            // The same edits in the same order, so steps count as before.
            record.edits = edits.map { edit in
                guard case .remove(let entries) = edit else { return edit }
                return .remove(
                    entries.compactMap { entry in
                        guard case .listed(let index) = entry else { return entry }
                        return newListed[index].map(Entry.listed)
                    })
            }
            let rows = view.rows.map { row -> Entry in
                switch row {
                case .read(let index): readEntries[index]
                case .pending(let index): .added(index)
                }
            }
            return (record, rows)
        }

        func isPlaced(_ entry: Entry) -> Bool {
            if case .added(let index) = entry { return placed.contains(index) }
            return false
        }
    }

    private let lock = NSLock()
    private let now: @Sendable () -> Date

    private var savedSongs: [SavedSong] = []
    private var removedSongs: [Set<String>: Date] = [:]
    /// By album ID, when the save went out (when it was recorded, for an album saved without a
    /// request).
    private var savedAlbums: [String: Date] = [:]
    /// By album ID, when the save request went out, for albums saved with a request: only those
    /// have songs Music adds after that moment (#1269).
    private var savedAlbumRequests: [String: Date] = [:]
    private var removedAlbums: [String: Date] = [:]
    /// Songs liked moments ago that Favourite Songs, which is Liked Songs in Apple Music mode,
    /// may not list yet (#1268).
    private var lovedSongs: [SavedSong] = []
    /// Songs unliked moments ago that Favourite Songs may still list.
    private var unlovedSongs: [Set<String>: Date] = [:]
    /// Every key of the songs the last read of Favourite Songs listed; `nil` before the first.
    private var favouriteKeys: Set<String>?
    /// The cloud library ID (`p.…`) Favourite Songs was found under; several while other playlists
    /// hold the same songs, the likeliest first (#1293).
    private var favouritesCloudIDs: [String] = []
    /// The songs those tied playlists held at the last read, to notice a new favourite.
    private var tiedFavouriteIDs: Set<String> = []
    /// When Favourite Songs was last looked for among all playlists.
    private var favouritesComparedAt = Date.distantPast
    /// Songs Favourite Songs lists that aren't loved, by when that was first seen.
    private var unlovedFavourites: [String: Date] = [:]
    /// Albums removed in Spotiglass before Music on this Mac had their songs, by album ID: the
    /// removal is finished through Music once it has them (#1269). Their songs stay in
    /// `removedSongs` until then.
    private var albumsAwaitingRemoval: [String: AlbumAwaitingRemoval] = [:]
    /// How often Music was asked for each waiting album's songs and when to ask next, by album ID
    /// (#1284). In memory only: after a launch each one is asked for once more.
    private var albumRemovalTries: [String: AlbumRemovalTries] = [:]
    /// Where waiting album removals are kept across launches; `nil` keeps them in memory only.
    private let defaults: UserDefaults?
    /// Whether the waiting album removals kept on disk were read back for the account.
    private var restoredAlbumRemovals = false
    /// The waiting album whose songs Music is removing right now, and the saves of it that wait
    /// for that to end.
    private var albumRemovalInFlight: String?
    /// Counts the times every edit was forgotten (a sign-out, another account), so a cancelled
    /// album removal is never put back into the next account's edits.
    private var forgottenAccounts = 0
    private var waitingForAlbumRemoval: [CheckedContinuation<Void, Never>] = []
    private var createdPlaylists: [(summary: MusicPlaylistSummary, existingIDsWithSameName: Set<String>, at: Date)] = []
    /// The playlists (ID and name as sent) the last library read listed, for a create whose own
    /// read fails: those are the playlists it knows were there (#596).
    private var lastListedPlaylists: [(id: String, name: String)]?
    /// Counts the times an account's playlists were forgotten, so a read that began before
    /// doesn't bring them back when it finishes (#712).
    private var forgottenListings = 0
    /// The Apple Account the edits here were made in, once it is known (#898).
    private var account: String?
    private var renamedPlaylists: [String: (name: String, at: Date)] = [:]
    private var deletedPlaylists: [String: Date] = [:]
    /// Cloud library IDs (`p.…`) learned for library playlists, by the playlist's MusicKit ID.
    private var cloudPlaylistIDs: [String: (cloudID: String, at: Date)] = [:]
    /// The cloud ID each playlist's description was found under by its name (#1178), and the
    /// ones no name matched (#1183), by the playlist's MusicKit ID. Only for descriptions: an edit
    /// finds its playlist its own way. Kept with the account's edits, so a sign-out or another
    /// account forgets them too (#1181).
    private let descriptionCloudIDs: AppleMusicDescriptionCloudIDs
    private var playlistEdits: [String: PlaylistEdits] = [:]
    /// The latest read of each playlist with no record, by the playlist's MusicKit ID (#569).
    private var lastReads: [String: LastRead] = [:]

    /// A read of a playlist with no record. Music takes a song removed from the library out of
    /// every playlist, but only records hear of it: an edit made from what the browser showed
    /// after the removal starts its record from the read that still had the song, so a read
    /// from before the removal doesn't show it where it was (#569).
    private struct LastRead {
        /// Each row's ID, and its keys when the read had them (not for a read made with nothing
        /// pending).
        let ids: [String]
        let keys: [Set<String>]?
        /// The rows a removal from the library took out, with the removal's keys and time.
        var leftOut: [Int: (keys: Set<String>, at: Date)] = [:]
        var at: Date

        func keys(at index: Int) -> Set<String> { keys?[index] ?? [ids[index]] }

        /// The rows the browser shows: the ones no removal took out.
        var shownIDs: [String] { ids.indices.filter { leftOut[$0] == nil }.map { ids[$0] } }
    }

    init(now: @escaping @Sendable () -> Date = Date.init, defaults: UserDefaults? = nil) {
        self.now = now
        self.defaults = defaults
        descriptionCloudIDs = AppleMusicDescriptionCloudIDs(now: now)
    }

    // MARK: - Ending an account

    /// Music on this Mac was signed out, access was taken away, or Apple Music was removed from
    /// Wax: every edit here was made in that account, so none of it may be laid over the library
    /// of the account that comes next (#712).
    func forgetAccount() {
        locked { forgetEverything() }
    }

    /// Music is signed in to `account` (``AppleMusicAuthorizing/accountIdentity()``). When the
    /// edits here were made in another Apple Account, Music switched accounts without ever
    /// showing signed out, so they are forgotten like at a sign-out; a change that leaves the same
    /// account (its subscription, Sync Library) keeps them (#898).
    func belong(toAccount account: String) {
        locked {
            if let known = self.account, known != account {
                forgetEverything()
            }
            self.account = account
            restoreAlbumRemovals()
        }
    }

    /// Call with the lock held.
    private func forgetEverything() {
        savedSongs = []
        removedSongs = [:]
        savedAlbums = [:]
        savedAlbumRequests = [:]
        removedAlbums = [:]
        albumsAwaitingRemoval = [:]
        albumRemovalTries = [:]
        // Made in that account: the next one must never have them carried out in its library.
        defaults?.removeObject(forKey: Self.albumRemovalsDefaultsKey)
        forgottenAccounts += 1
        lovedSongs = []
        unlovedSongs = [:]
        favouriteKeys = nil
        favouritesCloudIDs = []
        tiedFavouriteIDs = []
        favouritesComparedAt = .distantPast
        unlovedFavourites = [:]
        createdPlaylists = []
        lastListedPlaylists = nil
        forgottenListings += 1
        renamedPlaylists = [:]
        deletedPlaylists = [:]
        cloudPlaylistIDs = [:]
        descriptionCloudIDs.forgetAll()
        playlistEdits = [:]
        lastReads = [:]
        account = nil
    }

    /// The account may have changed (MusicKit announced a change): the playlists the last read
    /// listed may be another account's, so a create whose own read fails can't lean on them
    /// (#712). The next read lists them again.
    func forgetListedPlaylists() {
        locked {
            lastListedPlaylists = nil
            forgottenListings += 1
        }
    }

    /// Taken before a playlists read starts and handed to ``applied(toPlaylists:readSince:)``.
    var playlistsReadMark: Int {
        locked { forgottenListings }
    }

    // MARK: - Recording

    /// `requestedAt` is when the save request went out.
    func recordSavedSong(_ track: MusicTrack?, reference: AppleMusicSongReference, requestedAt: Date? = nil) {
        locked {
            let keys = reference.matchKeys.union(track.map { [$0.id, Self.metadataKey($0)] } ?? [])
            removedSongs = removedSongs.filter { $0.key.isDisjoint(with: keys) }
            savedSongs.removeAll { !$0.keys.isDisjoint(with: keys) }
            savedSongs.insert(SavedSong(track: track, keys: keys, at: now(), requestedAt: requestedAt), at: 0)
            savedSongs = Array(savedSongs.prefix(Self.maxEntries))
        }
    }

    /// A song removed from the library: Music also takes it out of every playlist, so pending
    /// playlist edits leave it out too.
    func recordRemovedSong(_ keys: Set<String>) {
        locked {
            savedSongs.removeAll { !$0.keys.isDisjoint(with: keys) }
            removedSongs[keys] = now()
            trim(&removedSongs, keeping: songKeysAwaitingRemoval)
            // A playlist with no record: the last read that lists the song knows where it was.
            for (id, var read) in lastReads {
                for index in read.ids.indices
                where read.leftOut[index] == nil && !read.keys(at: index).isDisjoint(with: keys) {
                    read.leftOut[index] = (keys, now())
                }
                lastReads[id] = read
            }
            // Music takes it out of every playlist: an edit of each record, so adding the song
            // back later doesn't bring its old copies back.
            for (id, var playlist) in playlistEdits {
                let copies = playlist.entries(after: playlist.lastStep).filter {
                    !playlist.keys(of: $0).isDisjoint(with: keys)
                }
                guard !copies.isEmpty else { continue }
                playlist.edits.append(.remove(copies))
                playlist.settledAt = nil
                playlistEdits[id] = playlist
            }
        }
    }

    func forgetRemovedSong(_ keys: Set<String>) {
        locked { removedSongs = removedSongs.filter { $0.key.isDisjoint(with: keys) } }
    }

    /// `requestedAt` is when the save request went out.
    func recordSavedAlbum(_ id: String, requestedAt: Date? = nil) {
        locked {
            removedAlbums[id] = nil
            if albumsAwaitingRemoval.removeValue(forKey: id) != nil { storeAlbumRemovals() }
            albumRemovalTries[id] = nil
            savedAlbums[id] = requestedAt ?? now()
            savedAlbumRequests[id] = requestedAt
            trim(&savedAlbums)
        }
    }

    /// When the request that saved the album from Spotiglass went out, while that save is
    /// pending; `nil` for an album that was in the library already.
    func savedAlbumRequestedAt(_ id: String) -> Date? {
        locked {
            expire()
            return savedAlbums[id] == nil ? nil : savedAlbumRequests[id]
        }
    }

    /// An album removed before Music on this Mac had its songs (#1269). Its songs stay out of the
    /// lists they were removed from until Music has removed them, also once the library on this
    /// Mac lists them.
    /// Music was asked once already, when the removal was made, and didn't have the songs: it is
    /// asked again only after ``albumRemovalFirstRetryDelay``.
    func recordAlbumAwaitingRemoval(_ album: AlbumAwaitingRemoval) {
        locked {
            albumsAwaitingRemoval[album.albumID] = album
            albumRemovalTries[album.albumID] = AlbumRemovalTries(
                count: 1, next: now().addingTimeInterval(Self.albumRemovalRetryDelay(afterTries: 1)),
                musicLacksSongs: true)
            if albumsAwaitingRemoval.count > Self.maxEntries {
                for (key, _) in albumsAwaitingRemoval.sorted(by: { $0.value.at < $1.value.at })
                    .prefix(albumsAwaitingRemoval.count - Self.maxEntries)
                {
                    albumsAwaitingRemoval[key] = nil
                    albumRemovalTries[key] = nil
                }
            }
            storeAlbumRemovals()
        }
    }

    func isAlbumRemovalAwaitingMusic(_ id: String) -> Bool {
        locked {
            expire()
            return albumsAwaitingRemoval[id] != nil
        }
    }

    /// The waiting album removals Music is due to be asked about again, oldest first (#1284): the
    /// ones it was never asked about since launch, and the ones whose wait after the last try is
    /// over.
    var albumRemovalsDueForATry: [AlbumAwaitingRemoval] {
        locked {
            expire()
            let now = now()
            return albumsAwaitingRemoval.values
                .filter { albumRemovalTries[$0.albumID].map { $0.next <= now } ?? true }
                .sorted { $0.at < $1.at }
        }
    }

    /// Music was asked for a waiting album's songs and still couldn't remove them: the next try
    /// waits twice as long as the last, up to ``albumRemovalLongestRetryDelay``.
    /// `musicLacksSongs`: Music answered it doesn't have them; `false` for another failure.
    func recordAlbumRemovalTry(_ id: String, musicLacksSongs: Bool) {
        locked {
            guard albumsAwaitingRemoval[id] != nil else { return }
            let count = (albumRemovalTries[id]?.count ?? 0) + 1
            albumRemovalTries[id] = AlbumRemovalTries(
                count: count, next: now().addingTimeInterval(Self.albumRemovalRetryDelay(afterTries: count)),
                musicLacksSongs: musicLacksSongs || albumRemovalTries[id]?.musicLacksSongs == true)
        }
    }

    /// Whether the album's removal has waited ``albumRemovalStuckAfter`` and Music still didn't
    /// have its songs the last time it was asked (#1284).
    /// The album page reads this while it draws; waiting album removals never expire, so it
    /// doesn't run `expire()`.
    func isAlbumRemovalStuck(_ id: String) -> Bool {
        locked {
            guard let album = albumsAwaitingRemoval[id], albumRemovalTries[id]?.musicLacksSongs == true else {
                return false
            }
            return now().timeIntervalSince(album.at) >= Self.albumRemovalStuckAfter
        }
    }

    static func albumRemovalRetryDelay(afterTries tries: Int) -> TimeInterval {
        let doublings = Double(min(max(tries - 1, 0), 16))
        return min(albumRemovalFirstRetryDelay * pow(2, doublings), albumRemovalLongestRetryDelay)
    }

    /// Whether a pass that finishes these removals is running: only one at a time, so Music isn't
    /// asked twice for the same songs.
    private var finishingAlbumRemovals = false

    /// Starts a pass over the waiting album removals; `false` when one runs already.
    func beginFinishingAlbumRemovals() -> Bool {
        locked {
            guard !finishingAlbumRemovals else { return false }
            finishingAlbumRemovals = true
            return true
        }
    }

    func endFinishingAlbumRemovals() {
        locked { finishingAlbumRemovals = false }
    }

    /// Starts Music's removal of a waiting album; `false` when it no longer waits (saved again).
    /// A save of the album waits until ``endRemovingWaitingAlbum(_:removed:)``.
    func beginRemovingWaitingAlbum(_ id: String) -> Bool {
        locked {
            guard albumsAwaitingRemoval[id] != nil else { return false }
            albumRemovalInFlight = id
            return true
        }
    }

    /// Music's removal of a waiting album ended. `removed`: Music took the songs out, so nothing
    /// waits any more; the library on this Mac shows that minutes later, so its songs stay left
    /// out until then.
    func endRemovingWaitingAlbum(_ id: String, removed: Bool) {
        let waiting = locked {
            albumRemovalInFlight = nil
            if removed, let album = albumsAwaitingRemoval.removeValue(forKey: id) {
                albumRemovalTries[id] = nil
                for keys in album.keys { removedSongs[keys] = now() }
                trim(&removedSongs, keeping: songKeysAwaitingRemoval)
                removedAlbums[id] = now()
                storeAlbumRemovals()
            }
            defer { waitingForAlbumRemoval = [] }
            return waitingForAlbumRemoval
        }
        for save in waiting { save.resume() }
    }

    /// Ends the album's waiting removal before the album is saved again. A removal of it Music is
    /// carrying out right now finishes first, so it can't take out what the save adds. Returns the
    /// removal that was waiting, to put back with ``restoreCancelledAlbumRemoval(_:)`` if the save
    /// fails.
    func cancelAlbumRemoval(_ id: String) async -> CancelledAlbumRemoval? {
        while true {
            let outcome: (waited: Bool, removal: CancelledAlbumRemoval?) = locked {
                guard albumRemovalInFlight != id else { return (true, nil) }
                guard let removal = albumsAwaitingRemoval.removeValue(forKey: id) else { return (false, nil) }
                let tries = albumRemovalTries.removeValue(forKey: id)
                storeAlbumRemovals()
                return (
                    false,
                    CancelledAlbumRemoval(removal: removal, tries: tries, forgottenAccounts: forgottenAccounts)
                )
            }
            if !outcome.waited { return outcome.removal }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let waits = locked {
                    guard albumRemovalInFlight == id else { return false }
                    waitingForAlbumRemoval.append(continuation)
                    return true
                }
                if !waits { continuation.resume() }
            }
        }
    }

    /// The save that cancelled the removal failed: the album stays removed, with its songs, and
    /// its removal waits for Music again. Not when the account's edits were forgotten meanwhile:
    /// the removal belongs to that account.
    func restoreCancelledAlbumRemoval(_ cancelled: CancelledAlbumRemoval) {
        locked {
            let removal = cancelled.removal
            guard cancelled.forgottenAccounts == forgottenAccounts, albumsAwaitingRemoval[removal.albumID] == nil
            else { return }
            albumsAwaitingRemoval[removal.albumID] = removal
            // Its tries too: it keeps its wait for the next one, and says it's stuck if it was (#1284).
            albumRemovalTries[removal.albumID] = cancelled.tries
            savedAlbums[removal.albumID] = nil
            savedAlbumRequests[removal.albumID] = nil
            removedAlbums[removal.albumID] = now()
            trim(&removedAlbums, keeping: Set(albumsAwaitingRemoval.keys))
            for keys in removal.keys { removedSongs[keys] = now() }
            trim(&removedSongs, keeping: songKeysAwaitingRemoval)
            storeAlbumRemovals()
        }
    }

    /// Call with the lock held. Keeps the waiting album removals for the account they were made
    /// in; nothing while the account isn't known yet, so a launch doesn't drop the kept ones
    /// before they are read back.
    private func storeAlbumRemovals() {
        guard let defaults, let account else { return }
        guard !albumsAwaitingRemoval.isEmpty else {
            defaults.removeObject(forKey: Self.albumRemovalsDefaultsKey)
            return
        }
        let kept = KeptAlbumRemovals(account: account, removals: Array(albumsAwaitingRemoval.values))
        do {
            defaults.set(try JSONEncoder().encode(kept), forKey: Self.albumRemovalsDefaultsKey)
        } catch {
            // They still wait in memory; only a quit before Music has the albums loses them.
            SpotiglassLog.error(
                .browsing, "Waiting album removals could not be kept — \(SpotiglassLog.describe(error))")
        }
    }

    /// Call with the lock held, once the account is known: reads back the waiting album
    /// removals kept for it, and keeps the ones made before the account was known. Ones kept for
    /// another account are dropped.
    private func restoreAlbumRemovals() {
        guard let defaults, !restoredAlbumRemovals, let account else { return }
        restoredAlbumRemovals = true
        guard let data = defaults.data(forKey: Self.albumRemovalsDefaultsKey),
            // try?: unreadable (kept by another build): nothing it could finish, so it is dropped.
            let kept = try? JSONDecoder().decode(KeptAlbumRemovals.self, from: data), kept.account == account
        else {
            storeAlbumRemovals()
            return
        }
        for removal in kept.removals where albumsAwaitingRemoval[removal.albumID] == nil {
            albumsAwaitingRemoval[removal.albumID] = removal
            // Kept because Music didn't have the album's songs: it still says it's stuck while Music
            // stays closed, and Music is asked again as soon as it is open (#1284).
            albumRemovalTries[removal.albumID] = AlbumRemovalTries(
                count: 0, next: .distantPast, musicLacksSongs: true)
            removedAlbums[removal.albumID] = removedAlbums[removal.albumID] ?? removal.at
            for keys in removal.keys where removedSongs[keys] == nil { removedSongs[keys] = removal.at }
        }
        expire()
        storeAlbumRemovals()
    }

    func recordRemovedAlbum(_ id: String) {
        locked {
            savedAlbums[id] = nil
            savedAlbumRequests[id] = nil
            removedAlbums[id] = now()
            trim(&removedAlbums, keeping: Set(albumsAwaitingRemoval.keys))
        }
    }

    // MARK: - Favourite Songs (Liked Songs)

    /// A song liked moments ago: it shows on top of Liked Songs until Favourite Songs lists it.
    func recordLovedSong(_ track: MusicTrack?, keys: Set<String>) {
        locked {
            let keys = keys.union(track.map { [$0.id, Self.metadataKey($0)] } ?? [])
            unlovedSongs = unlovedSongs.filter { $0.key.isDisjoint(with: keys) }
            lovedSongs.removeAll { !$0.keys.isDisjoint(with: keys) }
            lovedSongs.insert(SavedSong(track: track, keys: keys, at: now()), at: 0)
            lovedSongs = Array(lovedSongs.prefix(Self.maxEntries))
        }
    }

    /// A song unliked moments ago: it stays out of Liked Songs until Favourite Songs drops it.
    func recordUnlovedSong(_ keys: Set<String>) {
        locked {
            lovedSongs.removeAll { !$0.keys.isDisjoint(with: keys) }
            unlovedSongs[keys] = now()
            trim(&unlovedSongs)
        }
    }

    /// Whether a song with these keys is liked: a like or unlike from moments ago first, then the
    /// last read of Favourite Songs. `nil` before the first read, and when `readCanTell` is false:
    /// the read lists songs by their catalog and cloud library IDs, so it can't tell about keys
    /// that hold neither.
    func isLoved(_ keys: Set<String>, readCanTell: Bool = true) -> Bool? {
        locked {
            expire()
            if lovedSongs.contains(where: { !$0.keys.isDisjoint(with: keys) }) { return true }
            if unlovedSongs.keys.contains(where: { !$0.isDisjoint(with: keys) }) { return false }
            guard readCanTell else { return nil }
            return favouriteKeys.map { !$0.isDisjoint(with: keys) }
        }
    }

    /// Whether any song was liked or unliked here moments ago.
    var hasSongEdits: Bool {
        locked {
            expire()
            return !lovedSongs.isEmpty || !unlovedSongs.isEmpty
        }
    }

    /// Where Favourite Songs was found; more than one while they can't be told apart.
    var knownFavouritesCloudIDs: [String] {
        locked { favouritesCloudIDs }
    }

    /// What a search through all playlists found; empty when Favourite Songs isn't known.
    func recordFavourites(_ lists: [AppleMusicFavouritesList]) {
        locked {
            // Ones that were known already, kept after a comparison: an unloved song's hour goes on.
            if !Set(lists.map(\.cloudID)).isSubset(of: favouritesCloudIDs) { unlovedFavourites = [:] }
            favouritesCloudIDs = lists.map(\.cloudID)
            tiedFavouriteIDs = Set(lists.count > 1 ? lists[0].songs.map(\.id.rawValue) : [])
            favouritesComparedAt = now()
        }
    }

    /// Playlists that still hold the same songs, the likeliest Favourite Songs first: it lists
    /// newest first, so one with the songs favourited since the last read on top goes before one
    /// that has them elsewhere (a smart playlist sorted its own way).
    func recordTiedFavourites(_ lists: [AppleMusicFavouritesList]) -> [AppleMusicFavouritesList] {
        locked {
            let ids = Set(lists[0].songs.map(\.id.rawValue))
            let added = ids.subtracting(tiedFavouriteIDs)
            let startsWithAdded: (AppleMusicFavouritesList) -> Bool = {
                Set($0.songs.prefix(added.count).map(\.id.rawValue)) == added
            }
            let ordered = lists.filter(startsWithAdded) + lists.filter { !startsWithAdded($0) }
            // An account that ended meanwhile forgot them; they aren't the next one's.
            if favouritesCloudIDs == lists.map(\.cloudID) {
                favouritesCloudIDs = ordered.map(\.cloudID)
                tiedFavouriteIDs = ids
            }
            return ordered
        }
    }

    /// Whether the songs Favourite Songs lists without their love can be Apple Music catching up
    /// with an unlike made elsewhere: each was first seen that way under ``favouritesCatchUp`` ago.
    func favouritesAreCatchingUp(unloved: Set<String>) -> Bool {
        locked {
            let time = now()
            unlovedFavourites = Dictionary(uniqueKeysWithValues: unloved.map { ($0, unlovedFavourites[$0] ?? time) })
            return unlovedFavourites.values.allSatisfy { time.timeIntervalSince($0) < Self.favouritesCatchUp }
        }
    }

    /// The keys of likes from over ``favouritesCatchUp`` ago that no read listed yet; none when the
    /// playlists were compared since then, so a like that never shows costs one comparison an hour.
    func overdueLikes() -> [Set<String>] {
        locked {
            expire()
            let cutoff = now().addingTimeInterval(-Self.favouritesCatchUp)
            guard favouritesComparedAt <= cutoff else { return [] }
            return lovedSongs.filter { $0.at <= cutoff }.map(\.keys)
        }
    }

    /// `existingIDsWithSameName`: playlists that already had this name, which don't count as
    /// the library showing the new one.
    func recordCreatedPlaylist(_ summary: MusicPlaylistSummary, existingIDsWithSameName: Set<String> = []) {
        locked {
            createdPlaylists.removeAll { $0.summary.id == summary.id }
            createdPlaylists.insert((summary, existingIDsWithSameName, now()), at: 0)
            createdPlaylists = Array(createdPlaylists.prefix(Self.maxEntries))
        }
    }

    /// Keeps a created playlist's track count in step with songs added to or removed from it
    /// before the library lists it, so the sidebar doesn't show the count it was created with.
    func adjustCreatedPlaylistTrackCount(_ id: String, by delta: Int) {
        guard delta != 0 else { return }
        locked {
            guard let index = createdPlaylists.firstIndex(where: { $0.summary.id == id }) else { return }
            let summary = createdPlaylists[index].summary
            createdPlaylists[index].summary = summary.with(trackCount: max(0, (summary.trackCount ?? 0) + delta))
        }
    }

    func recordRenamedPlaylist(_ id: String, name: String) {
        locked {
            if let index = createdPlaylists.firstIndex(where: { $0.summary.id == id }) {
                createdPlaylists[index].summary = createdPlaylists[index].summary.renamed(name)
            }
            renamedPlaylists[id] = (name, now())
            if renamedPlaylists.count > Self.maxEntries,
                let oldest = renamedPlaylists.min(by: { $0.value.at < $1.value.at })
            {
                renamedPlaylists[oldest.key] = nil
            }
        }
    }

    func recordCloudPlaylistID(_ cloudID: String, for playlistID: String) {
        locked {
            cloudPlaylistIDs[playlistID] = (cloudID, now())
            if cloudPlaylistIDs.count > Self.maxEntries,
                let oldest = cloudPlaylistIDs.min(by: { $0.value.at < $1.value.at })
            {
                cloudPlaylistIDs[oldest.key] = nil
            }
        }
    }

    func recordDeletedPlaylist(_ id: String) {
        locked {
            cloudPlaylistIDs[id] = nil
            descriptionCloudIDs.forget(id)
            createdPlaylists.removeAll { $0.summary.id == id }
            renamedPlaylists[id] = nil
            playlistEdits[id] = nil
            lastReads[id] = nil
            deletedPlaylists[id] = now()
            trim(&deletedPlaylists)
        }
    }

    /// Records adding these songs at the end of a playlist. `shown` is the playlist as the
    /// browser showed it before the edit (pending edits included).
    func recordPlaylistAdditions(
        _ songs: [(track: MusicTrack, reference: AppleMusicSongReference)],
        route: EditRoute,
        playlistID: String,
        shown: [MusicTrack]
    ) {
        guard !songs.isEmpty else { return }
        locked {
            editPlaylist(playlistID, shown: shown) { playlist, _ in
                let first = playlist.additions.count
                playlist.additions += songs.map { song in
                    .init(
                        track: song.track,
                        keys: song.reference.matchKeys.union([song.track.id, Self.metadataKey(song.track)]))
                }
                let added = Array(first..<playlist.additions.count)
                // One API request adds every song at once; the Music app adds them one by one, so
                // a read can list some of them.
                switch route {
                case .api: playlist.edits.append(.add(added, .api))
                case .musicApp: playlist.edits += added.map { .add([$0], .musicApp) }
                }
            }
        }
    }

    /// Records removing the rows at `positions` of `shown`, the playlist as the browser showed
    /// it before the edit (pending edits included).
    func recordPlaylistRemoval(at positions: [Int], playlistID: String, shown: [MusicTrack]) {
        guard !positions.isEmpty else { return }
        locked {
            editPlaylist(playlistID, shown: shown) { playlist, rows in
                // A view the record didn't make can't say which rows these are; the library
                // shows the removal when it catches up.
                guard let rows else { return }
                // The Music app deletes them one by one, from the last row to the first, so a read
                // can list some of them still (#570).
                let picked = Set(positions).filter(rows.indices.contains).sorted(by: >).map { rows[$0] }
                playlist.edits += picked.map { .remove([$0]) }
            }
        }
    }

    /// True when one of the rows at `positions` of `shown` is a copy added through the Apple
    /// Music API that no read has listed yet: the Music app doesn't have it, so removing it
    /// there would take another copy of the song instead.
    func isOnItsWayFromTheCloud(_ positions: [Int], playlistID: String, shown: [MusicTrack]) -> Bool {
        locked {
            let ids = shown.map(\.id)
            guard let playlist = playlistEdits[playlistID], let view = playlist.views.last(where: { $0.ids == ids })
            else {
                return false
            }
            var fromTheAPI = Set<Int>()
            for case .add(let indices, .api) in playlist.edits {
                fromTheAPI.formUnion(indices)
            }
            return positions.contains { position in
                guard view.rows.indices.contains(position), case .pending(let index) = view.rows[position] else {
                    return false
                }
                return fromTheAPI.contains(index)
            }
        }
    }

    /// Drops the playlist's record, once nothing is pending in it and its rows changed in a way
    /// the record doesn't follow (a new order).
    func endPlaylistEdits(_ playlistID: String) {
        locked { playlistEdits[playlistID] = nil }
    }

    /// Where the rows at `positions` of `shown` sit in the Music app's own playlist: the rows the
    /// read lists in its order, without the ones the edits took out, then the copies added
    /// through the Music app that no read lists yet. Copies on their way from the cloud aren't
    /// there. `nil` when the record didn't make that view. A position is `nil` when it can't be
    /// known (#570): a copy the Music app appended after a read that stopped at its limit sits
    /// past rows the read didn't list, and one an older view doesn't list sits where a newer
    /// read had it, not at the end.
    func musicAppPositions(_ positions: [Int], playlistID: String, shown: [MusicTrack]) -> [Int?]? {
        locked {
            let ids = shown.map(\.id)
            guard let playlist = playlistEdits[playlistID], let view = playlist.views.last(where: { $0.ids == ids })
            else {
                return nil
            }
            let final = Set(playlist.entries(after: playlist.lastStep))
            var inMusic: [Int: Int] = [:]
            var count = 0
            for (index, row) in view.read.enumerated() where row.entry.map(final.contains) ?? true {
                inMusic[index] = count
                count += 1
            }
            let pending = Set(
                view.rows.compactMap { row -> Int? in
                    if case .pending(let index) = row { return index }
                    return nil
                })
            var addedInMusic: [Int: Int] = [:]
            for case .add(let indices, .musicApp) in playlist.edits {
                for index in indices where pending.contains(index) {
                    addedInMusic[index] = count
                    count += 1
                }
            }
            return positions.map { position -> Int? in
                guard view.rows.indices.contains(position) else { return position }
                switch view.rows[position] {
                case .read(let index): return inMusic[index] ?? position
                case .pending(let index):
                    guard view.isComplete, !playlist.placed.contains(index) else { return nil }
                    return addedInMusic[index] ?? position
                }
            }
        }
    }

    /// Adds edits to the playlist's record, with the entry of each row of `shown` when the
    /// record made that view. Rows of it no step explains move the record onto the read the view
    /// was made from first.
    private func editPlaylist(
        _ id: String,
        shown: [MusicTrack],
        _ edit: (inout PlaylistEdits, [PlaylistEdits.Entry]?) -> Void
    ) {
        let ids = shown.map(\.id)
        var playlist: PlaylistEdits
        var rows: [PlaylistEdits.Entry]?
        if let existing = playlistEdits[id] {
            playlist = existing
            if let view = existing.views.last(where: { $0.ids == ids }) {
                let entries = view.rows.map { row -> PlaylistEdits.Entry? in
                    switch row {
                    case .read(let index): view.read[index].entry
                    case .pending(let index): .added(index)
                    }
                }
                if entries.allSatisfy({ $0 != nil }) {
                    rows = entries.compactMap { $0 }
                } else {
                    let rebased = existing.rebased(on: view, at: now())
                    playlist = rebased.0
                    rows = rebased.1
                }
            } else {
                // Edits made one after another with no read between show the record's own rows.
                let final = existing.entries(after: existing.lastStep).filter { entry in
                    let keys = existing.keys(of: entry)
                    return !removedSongs.keys.contains { !$0.isDisjoint(with: keys) }
                }
                if final.count == shown.count { rows = final }
            }
        } else if let read = lastReads[id], !read.leftOut.isEmpty, read.shownIDs == ids {
            // The last read lists songs removed from the library that the browser left out: the
            // record starts from that read, with each removal as the Music app's edit, so a read
            // from before a removal doesn't show the song where it was (#569).
            // The rows shown are the read's other rows, in order: their title and artist too.
            var shownRows = shown.makeIterator()
            let listed = read.ids.indices.map { index -> Set<String> in
                if let removal = read.leftOut[index] { return read.keys(at: index).union(removal.keys) }
                guard let track = shownRows.next() else { return read.keys(at: index) }
                return read.keys(at: index).union([track.id, Self.metadataKey(track)])
            }
            playlist = PlaylistEdits(listed: listed, at: now())
            // One edit per removal, in the order they were made, like `recordRemovedSong`.
            var byRemoval: [Set<String>: (at: Date, rows: [Int])] = [:]
            for (index, removal) in read.leftOut.sorted(by: { $0.key < $1.key }) {
                byRemoval[removal.keys, default: (removal.at, [])].rows.append(index)
            }
            playlist.edits = byRemoval.values
                .sorted { ($0.at, $0.rows[0]) < ($1.at, $1.rows[0]) }
                .map { .remove($0.rows.map(PlaylistEdits.Entry.listed)) }
            rows = read.ids.indices.filter { read.leftOut[$0] == nil }.map(PlaylistEdits.Entry.listed)
        } else {
            playlist = PlaylistEdits(listed: shown.map { [$0.id, Self.metadataKey($0)] }, at: now())
            rows = shown.indices.map(PlaylistEdits.Entry.listed)
        }
        lastReads[id] = nil
        playlist.at = now()
        playlist.settledAt = nil
        edit(&playlist, rows)
        playlistEdits[id] = playlist
        if playlistEdits.count > Self.maxEntries, let oldest = playlistEdits.min(by: { $0.value.at < $1.value.at }) {
            playlistEdits[oldest.key] = nil
        }
    }

    // MARK: - Questions

    func isSaved(_ keys: Set<String>) -> Bool {
        locked {
            expire()
            return savedSongs.contains { !$0.keys.isDisjoint(with: keys) }
        }
    }

    /// How many of these tracks (each by its keys) are not removed from the library, in one go.
    func countNotRemoved(_ tracks: [Set<String>]) -> Int {
        locked {
            expire()
            return tracks.filter { keys in !removedSongs.keys.contains { !$0.isDisjoint(with: keys) } }.count
        }
    }

    func isRemoved(_ keys: Set<String>) -> Bool {
        locked {
            expire()
            return removedSongs.keys.contains { !$0.isDisjoint(with: keys) }
        }
    }

    /// The pending save for these keys, with when it was sent.
    func savedSong(matching keys: Set<String>) -> (track: MusicTrack?, at: Date)? {
        locked {
            expire()
            return savedSongs.first { !$0.keys.isDisjoint(with: keys) }.map { ($0.track, $0.requestedAt ?? $0.at) }
        }
    }

    func isSavedAlbum(_ id: String) -> Bool {
        locked {
            expire()
            return savedAlbums[id] != nil
        }
    }

    func isRemovedAlbum(_ id: String) -> Bool {
        locked {
            expire()
            return removedAlbums[id] != nil
        }
    }

    func renamedName(for playlistID: String) -> String? {
        locked {
            expire()
            return renamedPlaylists[playlistID]?.name
        }
    }

    func cloudPlaylistID(for playlistID: String) -> String? {
        locked {
            expire()
            return cloudPlaylistIDs[playlistID]?.cloudID
        }
    }

    /// The cloud ID to read a playlist's description by: the one an earlier open found by its
    /// name, else the one an edit learned (#1178).
    func descriptionCloudID(for playlistID: String) -> String? {
        locked {
            expire()
            return descriptionCloudIDs.cloudID(for: playlistID) ?? cloudPlaylistIDs[playlistID]?.cloudID
        }
    }

    /// `mark` is ``playlistsReadMark`` from before the read that found it: when the account's
    /// playlists were forgotten meanwhile (a sign-out, another account), the ID may be the old
    /// account's and isn't kept (#1181).
    func recordDescriptionCloudID(_ cloudID: String, for playlistID: String, readSince mark: Int) {
        locked {
            guard forgottenListings == mark else { return }
            descriptionCloudIDs.remember(cloudID, for: playlistID)
        }
    }

    /// No cloud playlist matched this one under `name` (#1183). Like a match, not kept when the
    /// account's playlists were forgotten since `mark`: the next account may have it.
    func recordDescriptionMiss(for playlistID: String, name: String, readSince mark: Int) {
        locked {
            guard forgottenListings == mark else { return }
            descriptionCloudIDs.rememberMiss(for: playlistID, name: name)
        }
    }

    /// Whether matching this playlist under `name` missed a short while ago (#1183).
    func isRecentDescriptionMiss(_ playlistID: String, name: String) -> Bool {
        locked { descriptionCloudIDs.isRecentMiss(playlistID, name: name) }
    }

    /// The API has no playlist under `cloudID` any more: whichever map it came from forgets it,
    /// so the next look finds the playlist by its name again (#1181). A newer ID learned for the
    /// playlist meanwhile stays.
    func forgetCloudPlaylistID(_ cloudID: String, for playlistID: String) {
        locked {
            descriptionCloudIDs.forget(playlistID, ifStill: cloudID)
            if cloudPlaylistIDs[playlistID]?.cloudID == cloudID {
                cloudPlaylistIDs[playlistID] = nil
            }
        }
    }

    /// The playlists that already had the name when this one was created.
    func existingIDsWithSameName(asCreated id: String) -> Set<String> {
        locked {
            expire()
            return createdPlaylists.first { $0.summary.id == id }?.existingIDsWithSameName ?? []
        }
    }

    /// The playlists named `name` the last library read listed; `nil` before any read.
    func lastListedPlaylistIDs(named name: String) -> Set<String>? {
        locked {
            lastListedPlaylists.map { listed in
                Set(listed.filter { AppleMusicLibraryEditor.isSamePlaylistName($0.name, name) }.map(\.id))
            }
        }
    }

    func createdPlaylist(id: String) -> MusicPlaylistSummary? {
        locked {
            expire()
            return createdPlaylists.first { $0.summary.id == id }?.summary
        }
    }

    // MARK: - Laying edits over reads

    /// Liked Songs: the songs of Favourite Songs (with every ID each is known by). Songs liked
    /// moments ago go on top, songs unliked moments ago are left out; a like the read lists, or an
    /// unlike it no longer lists, has reached it and ends. `isComplete` is false for the first
    /// page of a longer list, which ends no edit: the whole read follows.
    func applied(
        toFavourites songs: [(track: MusicTrack, keys: Set<String>)], isComplete: Bool = true
    ) -> [MusicTrack] {
        locked {
            expire()
            let shownKeys = songs.reduce(into: Set<String>()) { $0.formUnion($1.keys) }
            let stillToShow = lovedSongs.filter { $0.keys.isDisjoint(with: shownKeys) }
            if isComplete {
                favouriteKeys = shownKeys
                lovedSongs = stillToShow
                unlovedSongs = unlovedSongs.filter { !$0.key.isDisjoint(with: shownKeys) }
            }
            let kept = songs.filter { song in
                !unlovedSongs.keys.contains { !$0.isDisjoint(with: song.keys) }
            }
            return stillToShow.compactMap(\.track) + kept.map(\.track)
        }
    }

    /// Library playlists: created ones on top until a new playlist with the same name shows up
    /// (one that didn't have the name before), renamed ones under their new name, deleted ones
    /// left out. `mark` is ``playlistsReadMark`` from before the read: when the account's
    /// playlists were forgotten since, the read may list the old account's, so it is shown but
    /// neither remembered nor taken as the library catching up with an edit (#712).
    func applied(toPlaylists playlists: [MusicPlaylistSummary], readSince mark: Int? = nil) -> [MusicPlaylistSummary] {
        locked {
            expire()
            if mark == nil || mark == forgottenListings {
                let shownIDs = Set(playlists.map(\.id))
                lastListedPlaylists = playlists.map { ($0.id, $0.nameAsSent) }
                deletedPlaylists = deletedPlaylists.filter { shownIDs.contains($0.key) }
                let (ended, claimed) = Self.endedCreates(
                    createdPlaylists.map { ($0.summary, $0.existingIDsWithSameName) }, by: playlists)
                createdPlaylists.removeAll { ended.contains($0.summary.id) }
                // A playlist that ended a create is a namesake that was already there for every
                // create still pending, in this read and the next ones.
                for index in createdPlaylists.indices {
                    let name = createdPlaylists[index].summary.nameAsSent
                    createdPlaylists[index].existingIDsWithSameName.formUnion(
                        playlists.filter {
                            claimed.contains($0.id) && AppleMusicLibraryEditor.isSamePlaylistName($0.nameAsSent, name)
                        }.map(\.id))
                }
                for playlist in playlists where renamedPlaylists[playlist.id]?.name == playlist.nameAsSent {
                    renamedPlaylists[playlist.id] = nil
                }
            }
            let shown =
                playlists
                .filter { deletedPlaylists[$0.id] == nil }
                .map { playlist in renamedPlaylists[playlist.id].map { playlist.renamed($0.name) } ?? playlist }
            return createdPlaylists.map(\.summary) + shown
        }
    }

    /// One playlist's tracks: songs added from Spotiglass at the end, removed copies left out,
    /// and songs removed from the library left out (Music takes them out of every playlist).
    /// `isComplete` is false when the read stopped at its limit, so rows past it prove nothing.
    /// `startedAt` is when the read began (`readStart()`), `nil` when that isn't known (a read
    /// kept from earlier): only a read that began after one listed a copy of mine can show the
    /// copy was removed elsewhere (#686).
    func applied(
        toPlaylistTracks tracks: [(track: MusicTrack, keys: Set<String>)],
        playlistID: String,
        isComplete: Bool = true,
        startedAt: Date? = nil
    ) -> [MusicTrack] {
        locked {
            expire()
            let result = tracks.filter { track in
                !removedSongs.keys.contains { !$0.isDisjoint(with: track.keys) }
            }
            guard var playlist = playlistEdits[playlistID] else {
                rememberRead(of: tracks, playlistID: playlistID)
                return result.map(\.track)
            }
            if let settledAt = playlist.settledAt, now().timeIntervalSince(settledAt) > Self.settledGrace {
                playlistEdits[playlistID] = nil
                rememberRead(of: tracks, playlistID: playlistID)
                return result.map(\.track)
            }
            if isComplete, let startedAt {
                markRemovedElsewhere(in: &playlist, rows: result, readStartedAt: startedAt)
            }
            let fit = fitting(result, to: playlist, isComplete: isComplete)
            let final = fit.entries(playlist.lastStep)
            let paired = fit.pairs(fit.step)
            let read = Set(paired.compactMap { $0 })
            for case .added(let index) in read where playlist.firstListed[index] == nil {
                playlist.firstListed[index] = now()
            }
            let rawView = PlaylistEdits.View(
                ids: result.map(\.track.id),
                rows: result.indices.map(PlaylistEdits.ViewRow.read),
                read: result.indices.map { (result[$0].keys, paired[$0]) },
                isComplete: isComplete
            )
            if fit.step.has(playlist.shownStep) {
                playlist.shownStep = fit.step
                // The read has every copy added, and every step from this one on lists the rows
                // the edits leave: nothing is left to lay over a read.
                let settled =
                    final.allSatisfy { entry in
                        if case .added = entry { return read.contains(entry) }
                        return true
                    }
                    && playlist.steps(from: fit.step).filter { $0.has(fit.step) }.allSatisfy {
                        fit.entries($0) == final
                    }
                if settled {
                    if playlist.settledAt == nil { playlist.settledAt = now() }
                    playlist.views = Array((playlist.views + [rawView]).suffix(Self.keptViews))
                    playlistEdits[playlistID] = playlist
                    return result.map(\.track)
                }
                playlist.settledAt = nil
            }
            // The read's rows in its order, without the ones the edits took out, then the copies
            // it doesn't have yet. The row of a copy the edits took out stands in for one of the
            // same song, so a read that already has it looks the same as one that doesn't.
            let kept = Set(final)
            var rows: [PlaylistEdits.ViewRow] = []
            var shown: [MusicTrack] = []
            var standIns: [Int] = []
            for index in result.indices {
                if let entry = paired[index], !kept.contains(entry) {
                    standIns.append(index)
                } else {
                    rows.append(.read(index))
                    shown.append(result[index].track)
                }
            }
            for entry in final where !read.contains(entry) {
                guard case .added(let index) = entry else { continue }
                let group = fit.group(of: entry)
                rows.append(.pending(index))
                if let standIn = standIns.firstIndex(where: { fit.group(ofRow: $0) == group }) {
                    shown.append(result[standIns.remove(at: standIn)].track)
                } else {
                    shown.append(playlist.additions[index].track)
                }
            }
            playlist.views = Array(
                (playlist.views + [.init(ids: shown.map(\.id), rows: rows, read: rawView.read, isComplete: isComplete)])
                    .suffix(Self.keptViews))
            playlistEdits[playlistID] = playlist
            return shown
        }
    }

    /// Marks the copies of mine that a read listed before this complete read began, and that it no
    /// longer has, as removed elsewhere (#686): the library had them when it began. Each copy
    /// needs a row of its song of its own, after the listed rows of that song no edit of mine
    /// took out have theirs; other rows of the song count for a copy too, so it isn't taken for
    /// removed while the read still has a row that could be it.
    private func markRemovedElsewhere(
        in playlist: inout PlaylistEdits,
        rows: [(track: MusicTrack, keys: Set<String>)],
        readStartedAt: Date
    ) {
        var removedByEdits = Set<PlaylistEdits.Entry>()
        for case .remove(let entries) in playlist.edits { removedByEdits.formUnion(entries) }
        let confirmed = playlist.firstListed.keys.sorted().filter { index in
            guard let listedAt = playlist.firstListed[index], listedAt < readStartedAt,
                !playlist.removedElsewhere.contains(index), !removedByEdits.contains(.added(index))
            else { return false }
            let keys = playlist.additions[index].keys
            return !removedSongs.keys.contains { !$0.isDisjoint(with: keys) }
        }
        guard !confirmed.isEmpty else { return }
        let songs = confirmed.map { playlist.additions[$0].keys }
        var used = Set<Int>()
        func takeRow(_ keys: Set<String>) -> Bool {
            guard let row = rows.indices.first(where: { !used.contains($0) && !rows[$0].keys.isDisjoint(with: keys) })
            else { return false }
            used.insert(row)
            return true
        }
        for (index, keys) in playlist.listed.enumerated() where !removedByEdits.contains(.listed(index)) {
            if songs.contains(where: { !$0.isDisjoint(with: keys) }) { _ = takeRow(keys) }
        }
        for index in confirmed where !takeRow(playlist.additions[index].keys) {
            playlist.removedElsewhere.insert(index)
        }
    }

    /// When a read that starts now began, for `applied(toPlaylistTracks:)`.
    func readStart() -> Date { now() }

    /// Remembers a read of a playlist made with nothing pending (each row by its ID), for a later
    /// removal of one of its songs from the library (#569).
    func rememberPlaylistRead(trackIDs: [String], playlistID: String) {
        locked { remember(LastRead(ids: trackIDs, keys: nil, at: now()), playlistID: playlistID) }
    }

    /// Remembers a read of a playlist with no record, for an edit made from what it showed and
    /// for a later removal of one of its songs from the library (#569).
    private func rememberRead(of tracks: [(track: MusicTrack, keys: Set<String>)], playlistID: String) {
        var read = LastRead(ids: tracks.map(\.track.id), keys: tracks.map(\.keys), at: now())
        for (index, track) in tracks.enumerated() {
            if let removal = removedSongs.first(where: { !$0.key.isDisjoint(with: track.keys) }) {
                read.leftOut[index] = (removal.key, removal.value)
            }
        }
        remember(read, playlistID: playlistID)
    }

    private func remember(_ read: LastRead, playlistID: String) {
        guard playlistEdits[playlistID] == nil else { return }
        var read = read
        // A read that already lacks the songs an earlier read listed and a removal took out is
        // the playlist after the removal, maybe with rows changed elsewhere since: keep where
        // those songs were, so an edit made from it still knows (#821).
        if read.leftOut.isEmpty, let last = lastReads[playlistID], let merged = Self.read(read, keepingLeftOutOf: last)
        {
            read = merged
        }
        // A read too long to keep doesn't push out the others.
        guard read.ids.count <= Self.rememberedRows else {
            lastReads[playlistID] = nil
            return
        }
        lastReads[playlistID] = read
        // The playlists read most recently, up to a number of playlists and of rows in all; reads
        // that know about a removal go last.
        while lastReads.count > Self.rememberedReads
            || lastReads.values.reduce(0, { $0 + $1.ids.count }) > Self.rememberedRows,
            let oldest = lastReads.min(by: {
                ($0.value.leftOut.isEmpty ? 0 : 1, $0.value.at) < ($1.value.leftOut.isEmpty ? 0 : 1, $1.value.at)
            })
        {
            lastReads[oldest.key] = nil
        }
    }

    /// `read` with the rows of `last` that a removal from the library took out put back where
    /// `last` had them: each before the next row of `last` that `read` still has, or at the end.
    /// `nil` when `last` knows of no removal, or `read` still lists one of those songs (a read
    /// from before the removal).
    private static func read(_ read: LastRead, keepingLeftOutOf last: LastRead) -> LastRead? {
        guard !last.leftOut.isEmpty else { return nil }
        let removedIDs = Set(last.leftOut.keys.map { last.ids[$0] })
        let removedKeys = last.leftOut.values.reduce(into: Set<String>()) { $0.formUnion($1.keys) }
        guard
            !read.ids.indices.contains(where: {
                removedIDs.contains(read.ids[$0]) || !read.keys(at: $0).isDisjoint(with: removedKeys)
            })
        else { return nil }
        // The left-out rows of `last` that go before each row of `read`, matched in order. Each
        // ID's rows in `read`, with how many lie before the next row to match: one pass over each
        // read, however much changed between them.
        var rowsByID: [String: (rows: [Int], passed: Int)] = [:]
        for (index, id) in read.ids.enumerated() { rowsByID[id, default: ([], 0)].rows.append(index) }
        var before: [Int: [Int]] = [:]
        var waiting: [Int] = []
        var next = read.ids.startIndex
        for index in last.ids.indices {
            if last.leftOut[index] != nil {
                waiting.append(index)
                continue
            }
            guard var found = rowsByID[last.ids[index]] else { continue }
            while found.passed < found.rows.count, found.rows[found.passed] < next { found.passed += 1 }
            rowsByID[last.ids[index]] = found
            guard found.passed < found.rows.count else { continue }
            let match = found.rows[found.passed]
            if !waiting.isEmpty { before[match, default: []] += waiting }
            waiting = []
            next = match + 1
        }
        var ids: [String] = []
        var keys: [Set<String>] = []
        var leftOut: [Int: (keys: Set<String>, at: Date)] = [:]
        func keepLeftOut(_ index: Int) {
            leftOut[ids.count] = last.leftOut[index]
            ids.append(last.ids[index])
            keys.append(last.keys(at: index))
        }
        for index in read.ids.indices {
            before[index]?.forEach(keepLeftOut)
            ids.append(read.ids[index])
            keys.append(read.keys(at: index))
        }
        waiting.forEach(keepLeftOut)
        var merged = LastRead(ids: ids, keys: keys, at: read.at)
        merged.leftOut = leftOut
        return merged
    }

    /// How many playlists' last reads are kept, and how many of their rows in all.
    private static let rememberedReads = 50
    private static let rememberedRows = 20_000

    /// How long a record that a read showed in full stays for reads that started before it.
    static let settledGrace: TimeInterval = 60
    /// Views kept per record, for edits made from one the browser shows.
    private static let keptViews = 4

    /// A read against a record: which song each row and entry is, and the step it fits best.
    private struct Fit {
        let playlist: PlaylistEdits
        let visible: (PlaylistEdits.Entry) -> Bool
        /// Rows and entries of one song share a group.
        let entryGroups: [PlaylistEdits.Entry: Int]
        let rowGroups: [Int]
        var step = PlaylistEdits.Step()

        func group(of entry: PlaylistEdits.Entry) -> Int { entryGroups[entry] ?? -1 }
        func group(ofRow index: Int) -> Int { rowGroups[index] }

        func entries(_ step: PlaylistEdits.Step) -> [PlaylistEdits.Entry] {
            playlist.entries(after: step).filter(visible)
        }

        /// The entry each row is at `step`: the next one of its song, in order.
        func pairs(_ step: PlaylistEdits.Step) -> [PlaylistEdits.Entry?] {
            var queues: [Int: ArraySlice<PlaylistEdits.Entry>] = [:]
            for entry in entries(step) {
                queues[group(of: entry), default: []].append(entry)
            }
            return rowGroups.map { group in queues[group]?.popFirst() }
        }
    }

    /// The step a read fits best. Each step is counted per song first (cheap); among the ones
    /// that leave the fewest rows and entries unpaired, the first whose paired rows are in the
    /// read's order (for a read that stops early, the step's first rows) wins, else the first of
    /// them.
    private func fitting(_ rows: [(track: MusicTrack, keys: Set<String>)], to playlist: PlaylistEdits, isComplete: Bool)
        -> Fit
    {
        // Songs: every key of a row or entry joins its group.
        var parent: [String: String] = [:]
        func root(_ key: String) -> String {
            var key = key
            while let next = parent[key], next != key { key = next }
            return key
        }
        func join(_ keys: Set<String>) {
            guard let first = keys.first else { return }
            let target = root(first)
            parent[target] = target
            for key in keys.dropFirst() {
                let other = root(key)
                if other != target { parent[other] = target }
            }
        }
        let allEntries =
            playlist.listed.indices.map(PlaylistEdits.Entry.listed)
            + playlist.additions.indices.map(PlaylistEdits.Entry.added)
        for entry in allEntries { join(playlist.keys(of: entry)) }
        for row in rows { join(row.keys) }
        var groupNumbers: [String: Int] = [:]
        func number(_ keys: Set<String>) -> Int {
            guard let first = keys.first else { return -1 }
            let key = root(first)
            if let number = groupNumbers[key] { return number }
            groupNumbers[key] = groupNumbers.count
            return groupNumbers.count - 1
        }
        let hidden = Set(
            allEntries.filter { entry in
                if case .added(let index) = entry, playlist.removedElsewhere.contains(index) { return true }
                let keys = playlist.keys(of: entry)
                return removedSongs.keys.contains { !$0.isDisjoint(with: keys) }
            })
        var fit = Fit(
            playlist: playlist,
            visible: { !hidden.contains($0) },
            entryGroups: Dictionary(uniqueKeysWithValues: allEntries.map { ($0, number(playlist.keys(of: $0))) }),
            rowGroups: rows.map { number($0.keys) }
        )
        // How often the read and the listed rows have each song.
        var inRead: [Int: Int] = [:]
        for group in fit.rowGroups { inRead[group, default: 0] += 1 }
        var inListed: [Int: Int] = [:]
        for index in playlist.listed.indices where !hidden.contains(.listed(index)) {
            inListed[fit.group(of: .listed(index)), default: 0] += 1
        }
        let listedPaired = inListed.reduce(0) { $0 + min($1.value, inRead[$1.key] ?? 0) }
        let listedCount = inListed.values.reduce(0, +)
        // Each step's misses, counted one edit at a time from the step before it: a multi-row
        // removal through the Music app is an edit per row, so a big one makes many steps (#570).
        var apiEdits: [PlaylistEdits.Edit] = []
        var musicAppEdits: [PlaylistEdits.Edit] = []
        /// Each copy's add, by route and how many edits of that route it took to make it.
        var addedBy: [Int: (route: EditRoute, count: Int)] = [:]
        for edit in playlist.edits {
            switch edit.route {
            case .api: apiEdits.append(edit)
            case .musicApp: musicAppEdits.append(edit)
            }
            if case .add(let indices, let route) = edit {
                let count = route == .api ? apiEdits.count : musicAppEdits.count
                for index in indices { addedBy[index] = (route, count) }
            }
        }
        var missesByStep: [PlaylistEdits.Step: Int] = [:]
        for api in 0...apiEdits.count {
            var change: [Int: Int] = [:]
            var paired = listedPaired
            var count = listedCount
            func move(_ entry: PlaylistEdits.Entry, by delta: Int) {
                let group = fit.group(of: entry)
                let read = inRead[group] ?? 0
                let listed = inListed[group] ?? 0
                let before = change[group] ?? 0
                paired += min(read, listed + before + delta) - min(read, listed + before)
                change[group] = before + delta
                count += delta
            }
            func apply(_ edit: PlaylistEdits.Edit) {
                switch edit {
                case .add(let indices, _):
                    for index in indices where !hidden.contains(.added(index)) {
                        move(.added(index), by: 1)
                    }
                case .remove(let entries):
                    for entry in entries where !hidden.contains(entry) {
                        // A copy whose add this step doesn't have isn't there to take out.
                        if case .added(let index) = entry, let add = addedBy[index], add.route == .api, add.count > api
                        {
                            continue
                        }
                        move(entry, by: -1)
                    }
                }
            }
            apiEdits.prefix(api).forEach(apply)
            for musicApp in 0...musicAppEdits.count {
                if musicApp > 0 { apply(musicAppEdits[musicApp - 1]) }
                missesByStep[PlaylistEdits.Step(api: api, musicApp: musicApp)] =
                    (rows.count - paired) + (isComplete ? count - paired : 0)
            }
        }
        let steps = playlist.steps(from: playlist.shownStep).map { (step: $0, misses: missesByStep[$0] ?? .max) }
        // Among the steps with the fewest misses, the first whose paired rows are in the read's
        // order: a read missing a row from elsewhere still fits the step it was made at (#821).
        let fewest = steps.map(\.misses).min()
        let inOrder = steps.first { candidate in
            guard candidate.misses == fewest else { return false }
            let entries = fit.entries(candidate.step)
            let position = Dictionary(entries.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            let positions = fit.pairs(candidate.step).compactMap { $0.flatMap { position[$0] } }
            guard zip(positions, positions.dropFirst()).allSatisfy({ $0 < $1 }) else { return false }
            // A read that stops early lists the start of the playlist: a row of this step it
            // skips before its last one means the read was made at another step.
            return isComplete || positions.last.map { $0 == positions.count - 1 } ?? true
        }
        fit.step = (inOrder ?? steps.min { $0.misses < $1.misses })?.step ?? playlist.shownStep
        return fit
    }

    /// True when `playlistID` has edits a read of its tracks has to account for.
    func hasPendingTracks(playlistID: String) -> Bool {
        locked {
            expire()
            return playlistEdits[playlistID].map { $0.settledAt == nil } ?? false
        }
    }

    /// True when reads of `playlistID` go through `applied(toPlaylistTracks:)`: it has pending
    /// edits, or a read showed them all moments ago and one that started before may still finish.
    func laysEditsOver(playlistID: String) -> Bool {
        locked {
            expire()
            return playlistEdits[playlistID] != nil
        }
    }

    /// True when Liked Songs has edits a read has to account for.
    /// True when a song removed from the library may still be listed, in the library or in a
    /// playlist.
    var hasRemovedSongs: Bool {
        locked {
            expire()
            return !removedSongs.isEmpty
        }
    }

    var hasPendingSongs: Bool {
        locked {
            expire()
            return !savedSongs.isEmpty || !removedSongs.isEmpty
        }
    }

    // MARK: - Helpers

    /// The created playlists (newest first, as recorded) a read shows: one listed under its own
    /// ID, or a new playlist with its name (names as sent, not the stand-in two different names
    /// may both show, #547). A new namesake shows one create, the oldest still pending: a second
    /// "Mix" created before the first was listed counts the first as already there, so the
    /// first showing up doesn't end the second's row (#760). `claimed`: the listed playlists
    /// that ended them.
    static func endedCreates(
        _ created: [(summary: MusicPlaylistSummary, existingIDsWithSameName: Set<String>)],
        by playlists: [MusicPlaylistSummary]
    ) -> (ended: Set<String>, claimed: Set<String>) {
        let shownIDs = Set(playlists.map(\.id))
        var ended = Set(created.map(\.summary.id).filter(shownIDs.contains))
        var claimed = ended
        for entry in created.reversed() where !ended.contains(entry.summary.id) {
            let match = playlists.first { playlist in
                !claimed.contains(playlist.id)
                    && AppleMusicLibraryEditor.isSamePlaylistName(playlist.nameAsSent, entry.summary.nameAsSent)
                    && !entry.existingIDsWithSameName.contains(playlist.id)
            }
            guard let match else { continue }
            claimed.insert(match.id)
            ended.insert(entry.summary.id)
        }
        return (ended, claimed)
    }

    /// Title and first artist, as a last way to recognise a saved or added song in a read: the
    /// library may list it under an ID this Mac learns only later (a playlist entry's persistent
    /// ID, or a new cloud library ID). Used to end a pending edit and to tell which rows of a
    /// playlist read are the same song, never to change the library.
    static func metadataKey(_ track: MusicTrack) -> String {
        metadataKey(name: track.name, artist: track.artists.first)
    }

    static func metadataKey(name: String, artist: String?) -> String {
        "meta:\(name.lowercased())|\((artist ?? "").lowercased())"
    }

    private func locked<Value>(_ body: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func expire() {
        let cutoff = now().addingTimeInterval(-Self.maxAge)
        savedSongs.removeAll { $0.at < cutoff }
        // An album removal waiting for Music doesn't expire: it keeps its album and songs removed
        // until Music has carried it out or the album is added again (#1269).
        let waitingSongs = songKeysAwaitingRemoval
        removedSongs = removedSongs.filter { $0.value >= cutoff || waitingSongs.contains($0.key) }
        savedAlbums = savedAlbums.filter { $0.value >= cutoff }
        savedAlbumRequests = savedAlbumRequests.filter { savedAlbums[$0.key] != nil }
        removedAlbums = removedAlbums.filter { $0.value >= cutoff || albumsAwaitingRemoval[$0.key] != nil }
        lovedSongs.removeAll { $0.at < cutoff }
        unlovedSongs = unlovedSongs.filter { $0.value >= cutoff }
        createdPlaylists.removeAll { $0.at < cutoff }
        renamedPlaylists = renamedPlaylists.filter { $0.value.at >= cutoff }
        deletedPlaylists = deletedPlaylists.filter { $0.value >= cutoff }
        cloudPlaylistIDs = cloudPlaylistIDs.filter { $0.value.at >= cutoff }
        playlistEdits = playlistEdits.filter { $0.value.at >= cutoff }
        lastReads = lastReads.filter { $0.value.at >= cutoff }
    }

    /// Keeps at most `maxEntries` entries besides the ones in `kept`, dropping the oldest: the songs
    /// and albums of a removal waiting for Music stay removed until Music carries it out, however
    /// many other edits come after them, and don't take the room of newer edits either (#1282).
    /// The kept ones are bounded by the waiting removals' own `maxEntries`.
    private func trim<Key>(_ entries: inout [Key: Date], keeping kept: Set<Key> = []) {
        guard entries.count > Self.maxEntries else { return }
        let droppable = entries.filter { !kept.contains($0.key) }
        guard droppable.count > Self.maxEntries else { return }
        for (key, _) in droppable.sorted(by: { $0.value < $1.value }).prefix(droppable.count - Self.maxEntries) {
            entries[key] = nil
        }
    }

    /// Call with the lock held. The keys of every song an album removal waiting for Music has.
    private var songKeysAwaitingRemoval: Set<Set<String>> {
        guard !albumsAwaitingRemoval.isEmpty else { return [] }
        return Set(albumsAwaitingRemoval.values.flatMap(\.keys))
    }
}

/// A playlist that may be Favourite Songs, by its cloud library ID (`p.…`), with its songs.
struct AppleMusicFavouritesList: Sendable {
    let cloudID: String
    let songs: [Song]
}

/// An album removal a save ended, with the account it belongs to (#1269).
struct CancelledAlbumRemoval {
    let removal: AlbumAwaitingRemoval
    /// Music's tries for the album's songs so far (#1284).
    fileprivate let tries: AppleMusicPendingLibraryEdits.AlbumRemovalTries?
    /// ``AppleMusicPendingLibraryEdits`` forgot this many accounts' edits when it was cancelled.
    fileprivate let forgottenAccounts: Int
}

/// The album removals waiting for Music, kept on disk with the account they were made in.
private struct KeptAlbumRemovals: Codable {
    let account: String
    let removals: [AlbumAwaitingRemoval]
}

extension MusicPlaylistSummary {
    func renamed(_ name: String) -> MusicPlaylistSummary {
        MusicPlaylistSummary(
            id: id,
            name: name,
            ownerID: ownerID,
            ownerName: ownerName,
            imageURL: imageURL,
            trackCount: trackCount,
            snapshotID: snapshotID,
            isCollaborative: isCollaborative,
            description: description
        )
    }
}

/// An album removed in Spotiglass that Music on this Mac didn't have yet (#1269). The Apple Music
/// API can add to the library but not remove from it, so only Music can, once it has the songs.
struct AlbumAwaitingRemoval: Codable, Equatable, Sendable {
    let albumID: String
    /// How Music finds each of the album's songs.
    let songs: [MusicAppTrackMatch]
    /// Every ID each song may be listed under, to keep it out of the library's lists meanwhile.
    let keys: [Set<String>]
    /// When the removal was asked for, for expiry.
    let at: Date
}
