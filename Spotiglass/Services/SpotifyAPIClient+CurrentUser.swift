import Foundation

extension SpotifyAPIClient {
    func currentUserProfile() async throws -> MusicUserProfile {
        let dto: SpotifyUserProfileDTO = try await send(path: "/v1/me")
        return dto.domainModel()
    }

    func currentUserPlaylists(limit: Int = 50) async throws -> [MusicPlaylistSummary] {
        // Follow Spotify's continuation links to completion. `collectPaged` stops
        // when a continuation URL repeats, and after `longestPaging` pages, so a
        // malformed chain can't run forever (#601).
        try await collectPaged(path: "/v1/me/playlists", limit: limit) { (dto: SpotifyPlaylistDTO, _) in
            dto.domainModel()
        }
    }

    /// Liked Songs (`GET /v1/me/tracks`). Follows Spotify's continuation links to
    /// completion, up to the caller's page cap or `longestPaging` (#601).
    func currentUserSavedTracks(limit: Int = 50, maxPages: Int? = nil) async throws -> MusicSavedTracksResult {
        try await savedTracks(limit: limit, maxPages: maxPages, firstPage: nil)
    }

    func currentUserSavedTracks(
        limit: Int,
        maxPages: Int?,
        firstPage: @escaping @Sendable (MusicSavedTracksResult) async -> Void
    ) async throws -> MusicSavedTracksResult {
        try await savedTracks(limit: limit, maxPages: maxPages, firstPage: firstPage)
    }

    /// `firstPage` gets the first page before the second one is asked for, when one follows.
    private func savedTracks(
        limit: Int,
        maxPages: Int?,
        firstPage: (@Sendable (MusicSavedTracksResult) async -> Void)?
    ) async throws -> MusicSavedTracksResult {
        let pageLimit = min(max(1, limit), 50)
        let pageCap = Self.pageCap(maxPages)
        var results: [MusicPlaylistTrackItem] = []
        var nextURL: URL?
        var offset = 0
        var totalAvailable = 0
        var pagesFetched = 0
        // Guards against a server that hands back a continuation pointing at a
        // page already fetched. Seeded with the first page's offset, because
        // that page is requested by path rather than by continuation URL and a
        // self-referential `next` would otherwise be followed once.
        var seenOffsets: Set<Int> = [0]
        var seenNextURLs: Set<String> = []

        repeat {
            try Task.checkCancellation()
            let page: SpotifyPagingDTO<SpotifyPlaylistTrackItemDTO>
            if let nextURL {
                page = try await send(url: nextURL)
            } else {
                page = try await send(
                    path: "/v1/me/tracks",
                    queryItems: [
                        URLQueryItem(name: "limit", value: String(pageLimit)),
                        URLQueryItem(name: "offset", value: String(offset)),
                    ]
                )
            }
            if pagesFetched == 0 {
                totalAvailable = page.total
            }
            let startIndex = results.count
            results.append(
                contentsOf: page.items.enumerated().map { index, item in
                    item.domainModel(position: startIndex + index)
                })
            nextURL = page.next
            if let nextURL {
                if let nextOffset = Self.offset(from: nextURL) {
                    if seenOffsets.contains(nextOffset) {
                        throw Self.repeatedPageError(path: "/v1/me/tracks")
                    }
                    seenOffsets.insert(nextOffset)
                }
                let key = nextURL.absoluteString
                if seenNextURLs.contains(key) {
                    throw Self.repeatedPageError(path: "/v1/me/tracks")
                }
                seenNextURLs.insert(key)
            }
            offset += page.limit
            pagesFetched += 1
            if pagesFetched >= pageCap {
                Self.logPageCapIfMore(nextURL, path: "/v1/me/tracks", maxPages: maxPages)
                break
            }
            if pagesFetched == 1, nextURL != nil {
                await firstPage?(MusicSavedTracksResult(tracks: results, totalAvailable: totalAvailable))
            }
        } while nextURL != nil

        return MusicSavedTracksResult(tracks: results, totalAvailable: totalAvailable)
    }

    /// Upper bound for pages of saved albums, 50 each; only stops a runaway.
    static let maxSavedAlbumPages = 100

    /// The albums in "Your Library" (`GET /v1/me/albums`), newest saved first as Spotify lists
    /// them, for the sidebar's Albums section (#1268).
    func currentUserSavedAlbums() async throws -> [MusicAlbum] {
        var albums: [MusicAlbum] = []
        var offset = 0
        for _ in 0..<Self.maxSavedAlbumPages {
            try Task.checkCancellation()
            let page: SpotifyPagingDTO<SpotifySavedAlbumDTO> = try await send(
                path: "/v1/me/albums",
                queryItems: [
                    URLQueryItem(name: "limit", value: "50"),
                    URLQueryItem(name: "offset", value: String(offset)),
                ]
            )
            albums += page.items.compactMap { $0.album?.domainModel() }
            guard page.next != nil, !page.items.isEmpty else { break }
            offset += page.items.count
        }
        return albums
    }

    /// Artists followed by the current user (`GET /v1/me/following`). The
    /// endpoint uses an `after` cursor rather than offset pagination, so each
    /// page is followed defensively up to the caller's cap or `longestPaging`.
    func followedArtists(limit: Int = 50, maxPages: Int? = nil) async throws -> [MusicArtist] {
        let pageLimit = min(max(1, limit), 50)
        let pageCap = Self.pageCap(maxPages)
        var results: [MusicArtist] = []
        var after: String?
        var pagesFetched = 0
        var seenNextURLs: Set<String> = []

        repeat {
            try Task.checkCancellation()
            var queryItems = [
                URLQueryItem(name: "type", value: "artist"),
                URLQueryItem(name: "limit", value: String(pageLimit)),
            ]
            if let after {
                queryItems.append(URLQueryItem(name: "after", value: after))
            }
            let response: SpotifyFollowedArtistsResponseDTO = try await send(
                path: "/v1/me/following",
                queryItems: queryItems
            )
            results.append(contentsOf: response.artists.items.map { $0.domainModel() })
            pagesFetched += 1
            if pagesFetched >= pageCap {
                Self.logPageCapIfMore(response.artists.next, path: "/v1/me/following", maxPages: maxPages)
                break
            }
            guard let next = response.artists.next else { break }
            guard seenNextURLs.insert(next.absoluteString).inserted else {
                throw Self.repeatedPageError(path: "/v1/me/following")
            }
            after = Self.after(from: next)
            guard after != nil else { break }
        } while true

        return results
    }
}

extension SpotifyAPIClient {
    fileprivate static func after(from url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "after" }?.value
    }

    fileprivate static func offset(from url: URL) -> Int? {
        guard let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
            let offsetValue = queryItems.first(where: { $0.name == "offset" })?.value
        else {
            return nil
        }
        return Int(offsetValue)
    }
}
