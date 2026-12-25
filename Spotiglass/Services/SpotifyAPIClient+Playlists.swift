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

    /// Reads a page at a time, so a long playlist's first 50 songs are there after one request.
    func playlistTracks(
        playlistID: String,
        limit: Int,
        maxPages: Int,
        firstPage: @escaping @Sendable ([MusicPlaylistTrackItem]) async -> Void
    ) async throws -> [MusicPlaylistTrackItem] {
        guard !playlistID.isEmpty else {
            throw SpotifyAPIError.invalidRequest("Playlist ID is required.")
        }
        return try await collectPaged(
            path: "/v1/playlists/\(playlistID)/items", limit: limit, maxPages: max(1, maxPages),
            firstPage: firstPage, until: { _ in false }
        ) { (dto: SpotifyPlaylistTrackItemDTO, index) in
            dto.domainModel(position: index)
        }
        .items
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
        let read = try await collectPaged(
            path: "/v1/playlists/\(playlistID)/items", limit: limit, maxPages: max(1, maxPages), until: isEnough
        ) { (dto: SpotifyPlaylistTrackItemDTO, index) in
            dto.domainModel(position: index)
        }
        return MusicPlaylistTracksRead(items: read.items, reachedEnd: read.reachedEnd)
    }
}
