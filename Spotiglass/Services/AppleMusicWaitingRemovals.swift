import Foundation

/// Songs taken out of Liked Songs moments after Wax saved them, before the Music app on this Mac
/// had them (#1270). The save went to the iCloud library at once, but only the Music app can
/// remove a song, and it gets new songs from the cloud later (about 20 seconds in one test, over
/// a minute in another). So the removal shows at once (`AppleMusicPendingLibraryEdits`) and these
/// ask Music again every `retryInterval` until it has the songs, for up to `maxWait`.
///
/// A song liked again meanwhile stops waiting; a save holds the asking (`pause()`) so a delete
/// can't land after it. One Music still doesn't have after `maxWait`, or has twice, stays in the
/// library: its pending removal ends and its pending save comes back, so Liked Songs lists it
/// again, and `musicNeverGotThem` tells the app how many. Memory only: a song still waiting when
/// Wax quits stays in the library.
actor AppleMusicWaitingRemovals {
    struct Song: Sendable {
        /// The ID the removal was asked with, as the browser's rows and hearts know the song.
        let id: String
        let match: MusicAppTrackMatch
        /// The song's IDs, as `AppleMusicSongReference.matchKeys`.
        let keys: Set<String>
        /// The pending save the removal ended (`AppleMusicPendingLibraryEdits.savedSong`): it
        /// shows the song in Liked Songs again if the removal never goes through.
        var savedTrack: MusicTrack?
        var savedAt: Date?
    }

    static let shared = AppleMusicWaitingRemovals()
    static let retryInterval: Duration = .seconds(15)
    static let maxWait: Duration = .seconds(10 * 60)
    /// Posted on the main queue; `userInfo[countKey]` is how many songs stayed in the library,
    /// `userInfo[idsKey]` their IDs (`Song.id`), so album pages show them as in the library again.
    static let musicNeverGotThem = Notification.Name("AppleMusicWaitingRemovals.musicNeverGotThem")
    /// Posted on the main queue when Music removed waiting songs: it takes them out of every
    /// playlist too, so playlist counts and track lists are read again.
    static let musicRemovedThem = Notification.Name("AppleMusicWaitingRemovals.musicRemovedThem")
    static let countKey = "count"
    static let idsKey = "ids"

    private struct Entry {
        let id = UUID()
        let song: Song
        let until: ContinuousClock.Instant
    }

    private let clock: any PlaybackClock
    private var waiting: [Entry] = []
    private var task: Task<Void, Never>?
    /// Saves on their way (`pause()`): Music isn't asked while there are any.
    private var pauses = 0
    /// How many times Music removed waiting songs; playlist caches compare it (`musicRemovedThem`).
    private(set) var musicRemovals = 0
    private var asking = false
    private var askEnded: [CheckedContinuation<Void, Never>] = []

    init(clock: any PlaybackClock = ContinuousClock()) {
        self.clock = clock
    }

    func add(_ songs: [Song], musicApp: any MusicAppLibraryControlling, pending: AppleMusicPendingLibraryEdits) {
        guard !songs.isEmpty else { return }
        let until = clock.now.advanced(by: Self.maxWait)
        // Removed again after a like: the new removal replaces the old one, deadline and all.
        let keys = songs.reduce(into: Set<String>()) { $0.formUnion($1.keys) }
        waiting.removeAll { !$0.song.keys.isDisjoint(with: keys) }
        waiting += songs.map { Entry(song: $0, until: until) }
        SpotiglassLog.info(
            .browsing, "\(songs.count) removed songs wait for Music on this Mac to have them (\(waiting.count) waiting)"
        )
        guard task == nil else { return }
        task = Task { await self.askMusicUntilDone(musicApp: musicApp, pending: pending) }
    }

    /// Holds the asking while a save goes out, and waits for an ask already on its way: a song
    /// liked again must not be deleted after its save. Pair with `resume()`.
    func pause() async {
        pauses += 1
        guard asking else { return }
        await withCheckedContinuation { askEnded.append($0) }
    }

    func resume() {
        pauses = max(0, pauses - 1)
    }

    private func askMusicUntilDone(musicApp: any MusicAppLibraryControlling, pending: AppleMusicPendingLibraryEdits)
        async
    {
        while !waiting.isEmpty {
            // try?: a cancelled wait ends the waiting; nothing else stops the sleep.
            guard (try? await clock.sleep(until: clock.now.advanced(by: Self.retryInterval), tolerance: nil)) != nil
            else { break }
            guard pauses == 0 else { continue }
            asking = true
            await askMusic(musicApp: musicApp, pending: pending)
            asking = false
            let ended = askEnded
            askEnded = []
            for waiter in ended { waiter.resume() }
        }
        task = nil
    }

    private func askMusic(musicApp: any MusicAppLibraryControlling, pending: AppleMusicPendingLibraryEdits) async {
        // Liked again since (or the account was forgotten): the removal no longer stands. A read
        // doesn't end these removals while they wait (`recordRemovedSong(_:awaitingMusic:)`).
        waiting.removeAll { !pending.isRemoved($0.song.keys) }
        let asked = waiting
        guard !asked.isEmpty else { return }
        var left = MusicAppLibraryRemoval(missing: Set(asked.indices))
        do {
            left = try await musicApp.removeFromLibrary(present: asked.map(\.song.match))
        } catch {
            // Music didn't answer or isn't allowed: the songs keep waiting until their time is up.
            SpotiglassLog.error(
                .browsing, "Removing songs Music didn't have yet failed — \(SpotiglassLog.describe(error))")
        }
        let now = clock.now
        // The account may have been forgotten while Music was asked (a like waits for the ask,
        // `pause()`): what no longer stands is nobody's now, so it brings nothing back.
        let stands = asked.indices.filter { pending.isRemoved(asked[$0].song.keys) }
        let gaveUp = stands.filter {
            left.ambiguous.contains($0) || (left.missing.contains($0) && asked[$0].until <= now)
        }
        let done = asked.indices.filter { !left.left.contains($0) }
        let ended = Set((done + gaveUp).map { asked[$0].id })
        waiting.removeAll { ended.contains($0.id) || !pending.isRemoved($0.song.keys) }
        // Every change to the pending edits happens here, before anything waits: an account
        // forgotten in between would get them otherwise.
        for index in done {
            pending.musicRemovedSong(asked[index].song.keys)
        }
        // Only the ones whose removal still stands, each checked as it ends.
        let account = pending.playlistsReadMark
        let stayedIDs = gaveUp.filter { index in
            let song = asked[index].song
            return pending.endRemovalMusicNeverGot(song.keys, restoring: song.savedTrack, requestedAt: song.savedAt)
        }.map { asked[$0].song.id }
        let stayed = stayedIDs.count
        if !done.isEmpty {
            musicRemovals += 1
            SpotiglassLog.info(.browsing, "Music had \(done.count) removed songs now and removed them")
        }
        if stayed > 0 {
            SpotiglassLog.error(
                .browsing,
                "\(stayed) removed songs stay in the library: Music on this Mac didn't have them once in \(Self.maxWait)"
            )
        }
        let removed = !done.isEmpty
        guard removed || stayed > 0 else { return }
        await MainActor.run {
            if removed {
                NotificationCenter.default.post(name: Self.musicRemovedThem, object: nil)
            }
            // An account forgotten since isn't told about the old one's songs.
            if stayed > 0, pending.playlistsReadMark == account {
                NotificationCenter.default.post(
                    name: Self.musicNeverGotThem, object: nil,
                    userInfo: [Self.countKey: stayed, Self.idsKey: stayedIDs])
            }
        }
    }
}
