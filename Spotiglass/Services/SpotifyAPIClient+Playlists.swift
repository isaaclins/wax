import Foundation

extension SpotifyAPIClient {
    /// Renames a playlist owned by the current user.
    func updatePlaylist(playlistID: String, name: String) async throws {
        guard !playlistID.isEmpty else {
            throw SpotifyAPIError.invalidRequest("Playlist ID is required.")
        }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw SpotifyAPIError.invalidRequest("Playlist name is required.")
        }
        try await sendVoidWrite(
            method: "PUT",
            path: "/v1/playlists/\(playlistID)",
            queryItems: [],
            jsonBody: ["name": trimmedName]
        )
    }

    func playlistTracks(playlistID: String, limit: Int = 50, maxPages: Int = 200) async throws
        -> [MusicPlaylistTrackItem]
    {
        guard !playlistID.isEmpty else {
            throw SpotifyAPIError.invalidRequest("Playlist ID is required.")
        }
        let pageCap = max(1, maxPages)
        return try await collectPaged(path: "/v1/playlists/\(playlistID)/items", limit: limit, maxPages: pageCap) {
            (dto: SpotifyPlaylistTrackItemDTO, index) in
            dto.domainModel(position: index)
        }
    }

    /// Reads only as many pages as `isEnough` needs: one request per page, none read twice, so
    /// `firstPages` isn't needed (#1097).
    func playlistTracks(
        playlistID: String,
        limit: Int,
        maxPages: Int,
        firstPages _: Int,
        until isEnough: ([MusicPlaylistTrackItem]) -> Bool
    ) async throws -> MusicPlaylistTracksRead {
        guard !playlistID.isEmpty else {
            throw SpotifyAPIError.invalidRequest("Playlist ID is required.")
        }
        let cap = Self.pageCap(max(1, maxPages))
        var pagesRead = 0
        var enough = false
        func countingPages(_ read: [MusicPlaylistTrackItem]) -> Bool {
            pagesRead += 1
            enough = isEnough(read)
            return enough
        }
        let items = try await collectPaged(
            path: "/v1/playlists/\(playlistID)/items", limit: limit, maxPages: cap, until: countingPages
        ) { (dto: SpotifyPlaylistTrackItemDTO, index) in
            dto.domainModel(position: index)
        }
        // A page shorter than asked for is the last one, and running out of pages before having
        // enough or reaching the cap is the end too. A full page that had enough leaves it open.
        let lastPageShort = items.count < limit * pagesRead
        return MusicPlaylistTracksRead(items: items, reachedEnd: lastPageShort || (!enough && pagesRead < cap))
    }
}
