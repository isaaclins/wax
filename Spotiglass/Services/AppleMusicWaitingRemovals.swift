import Foundation

/// Songs taken out of Liked Songs moments after Wax saved them, before the Music app on this Mac
/// had them (#1270). The save went to the iCloud library at once, but only the Music app can
/// remove a song, and it gets new songs from the cloud later (about 20 seconds in one test, over
/// a minute in another). So the removal shows at once (`AppleMusicPendingLibraryEdits`) and these
/// ask Music again every `retryInterval` until it has the songs, for up to `maxWait`.
///
/// A song liked again meanwhile stops waiting. One Music still doesn't have after `maxWait`, or
/// has twice, stays in the library: its pending removal ends, so the next read lists it again,
/// and `musicNeverGotThem` tells the browser how many, which says so. Memory only: a song still
/// waiting when Wax quits stays in the library.
actor AppleMusicWaitingRemovals {
    struct Song: Sendable {
        let match: MusicAppTrackMatch
        /// The song's IDs, as `AppleMusicSongReference.matchKeys`.
        let keys: Set<String>
    }

    static let shared = AppleMusicWaitingRemovals()
    static let retryInterval: Duration = .seconds(15)
    static let maxWait: Duration = .seconds(10 * 60)
    /// Posted on the main queue; `userInfo[countKey]` is how many songs stayed in the library.
    static let musicNeverGotThem = Notification.Name("AppleMusicWaitingRemovals.musicNeverGotThem")
    static let countKey = "count"

    private struct Entry {
        let id = UUID()
        let song: Song
        let until: ContinuousClock.Instant
    }

    private let clock: any PlaybackClock
    private var waiting: [Entry] = []
    private var task: Task<Void, Never>?

    init(clock: any PlaybackClock = ContinuousClock()) {
        self.clock = clock
    }

    func add(_ songs: [Song], musicApp: any MusicAppLibraryControlling, pending: AppleMusicPendingLibraryEdits) {
        guard !songs.isEmpty else { return }
        let until = clock.now.advanced(by: Self.maxWait)
        waiting += songs.map { Entry(song: $0, until: until) }
        SpotiglassLog.info(
            .browsing, "\(songs.count) removed songs wait for Music on this Mac to have them (\(waiting.count) waiting)"
        )
        guard task == nil else { return }
        task = Task { await self.askMusicUntilDone(musicApp: musicApp, pending: pending) }
    }

    private func askMusicUntilDone(musicApp: any MusicAppLibraryControlling, pending: AppleMusicPendingLibraryEdits)
        async
    {
        while !waiting.isEmpty {
            // try?: a cancelled wait ends the waiting; nothing else stops the sleep.
            guard (try? await clock.sleep(until: clock.now.advanced(by: Self.retryInterval), tolerance: nil)) != nil
            else { break }
            await askMusic(musicApp: musicApp, pending: pending)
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
        let gaveUp = asked.indices.filter {
            left.ambiguous.contains($0) || (left.missing.contains($0) && asked[$0].until <= now)
        }
        let done = Set(asked.indices.filter { !left.left.contains($0) }.map { asked[$0].id })
        let ended = done.union(gaveUp.map { asked[$0].id })
        waiting.removeAll { ended.contains($0.id) }
        for index in asked.indices where done.contains(asked[index].id) {
            pending.musicRemovedSong(asked[index].song.keys)
        }
        if !done.isEmpty {
            SpotiglassLog.info(.browsing, "Music had \(done.count) removed songs now and removed them")
        }
        guard !gaveUp.isEmpty else { return }
        for index in gaveUp {
            pending.forgetRemovedSong(asked[index].song.keys)
        }
        SpotiglassLog.error(
            .browsing,
            "\(gaveUp.count) removed songs stay in the library: Music on this Mac didn't have them once in \(Self.maxWait)"
        )
        let count = gaveUp.count
        await MainActor.run {
            NotificationCenter.default.post(name: Self.musicNeverGotThem, object: nil, userInfo: [Self.countKey: count])
        }
    }
}
