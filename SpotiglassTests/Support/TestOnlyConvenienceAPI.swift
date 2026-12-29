import Foundation

@testable import Spotiglass

// Convenience wrappers that only tests need. They used to live in the app
// target, where the dead-code scan correctly flagged them once production
// stopped calling them. Keeping them here preserves the terse call sites
// without leaving unreferenced declarations in shipped code.

extension PlaybackSessionViewModel {
    /// Unwraps the display error carried by ``connectionState``.
    var connectionStateError: DisplayError? {
        guard case .error(let error) = connectionState else { return nil }
        return error
    }

    /// Presses play / pause and waits until the command went out.
    func togglePlayPause() async {
        await requestTogglePlayPause()?.value
    }

    /// Delivers a bridge event stamped with the current host generation.
    func handle(_ event: MusicPlaybackEvent) {
        handle(MusicPlaybackEventEnvelope(event: event, hostGeneration: playbackHostGeneration))
    }
}

extension SpotifyGETResponseCache {
    /// Unfenced store. Production always writes through a write-ownership
    /// token so a slow response cannot overwrite a newer one; tests that only
    /// seed the cache do not care about that ordering.
    func store(body: Data, cacheKey key: String, ttl: TimeInterval) {
        store(body: body, cacheKey: key, ttl: ttl, ownership: beginWrite(forCacheKey: key))
    }
}

// Most tests name the song a list starts at; the app always says its place (#1437).
extension MusicPlaybackRequest {
    static func items(uris: [String], startURI: String?) -> Self {
        .items(uris: uris, startIndex: startURI.flatMap { uris.firstIndex(of: $0) })
    }
}

extension AppleMusicQueueRequest {
    static func items(uris: [String], startURI: String?) -> Self {
        .items(uris: uris, startIndex: startURI.flatMap { uris.firstIndex(of: $0) })
    }
}

extension MusicBrowsingCache {
    /// Saved songs no older than `maxAge`; the app asks for the age and decides itself.
    func loadTracks(playlistID: String, snapshotID: String, now: Date, maxAge: TimeInterval) throws
        -> [MusicPlaylistTrackItem]?
    {
        guard let saved = try loadTracksBundle(playlistID: playlistID, snapshotID: snapshotID, now: now),
            saved.age <= maxAge
        else { return nil }
        return saved.tracks
    }
}
