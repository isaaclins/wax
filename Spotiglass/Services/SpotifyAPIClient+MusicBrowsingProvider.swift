import Foundation

/// Spotify is the first `MusicBrowsingProvider`. The client's Web API methods
/// already match the protocol's requirements, so the conformance only declares it.
/// Keeping it here (next to the client) instead of in `Browsing/` keeps the
/// browsing layer free of Spotify types.
extension SpotifyAPIClient: MusicBrowsingProvider {
    /// Spotify's own edits beyond the shared ones: removing songs from a playlist (#1091), the
    /// reorder endpoint (#543) and saving albums (#1069). Deleting playlists stays Apple Music only.
    var supportedLibraryEdits: MusicLibraryEdits { [.removeFromPlaylist, .reorderPlaylistTracks, .saveAlbums] }

    func currentSnapshotID(playlistID: String) async throws -> String? {
        try await playlistSnapshotID(playlistID)
    }

    /// Only the description, for the page's header (#1178): the playlist's other fields come with
    /// its listing and its songs. Spotify sends it as HTML, or blank when there is none.
    func playlistDescription(playlistID: String) async throws -> String? {
        let response: SpotifyPlaylistDescriptionDTO = try await send(
            path: "/v1/playlists/\(playlistID)",
            queryItems: [URLQueryItem(name: "fields", value: "description")]
        )
        return response.description
    }
}
