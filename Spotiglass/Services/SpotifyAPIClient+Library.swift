import Foundation

extension SpotifyAPIClient {
    /// Spotify caps playlist item mutations at 100 URIs per request.
    static let playlistTracksMutationBatchSize = 100
    /// `PUT`/`DELETE /v1/me/library` and `GET /v1/me/library/contains` take up to 40 URIs per call,
    /// for songs and albums alike.
    /// Spotify removed the `/v1/me/tracks` writes and `/v1/me/tracks/contains` in February 2026
    /// and points to these instead (#1112).
    static let savedTracksMutationBatchSize = 40

    // MARK: - Saved Tracks ("Liked Songs")

    /// Saves the given catalog tracks to the user's Liked Songs, 40 per request.
    func saveTracks(ids: [String]) async throws {
        try await sendSavedTracksWrite(method: "PUT", ids: ids, step: "save to Liked Songs")
    }

    /// Removes the given catalog tracks from the user's Liked Songs.
    func removeSavedTracks(ids: [String]) async throws {
        try await sendSavedTracksWrite(method: "DELETE", ids: ids, step: "remove from Liked Songs")
    }

    /// Returns whether each catalog track is in the user's Liked Songs, in the order of the
    /// unique IDs asked for.
    func savedTrackStatuses(ids: [String]) async throws -> [Bool] {
        let unique = uniqueOrderedIDs(ids)
        guard !unique.isEmpty else { return [] }
        var statuses: [Bool] = []
        for chunk in unique.chunked(into: Self.savedTracksMutationBatchSize) {
            let result: [Bool] = try await send(
                path: "/v1/me/library/contains",
                queryItems: [Self.trackURIsQueryItem(chunk)]
            )
            statuses.append(contentsOf: result)
        }
        return statuses
    }

    private func sendSavedTracksWrite(method: String, ids: [String], step: String) async throws {
        let unique = uniqueOrderedIDs(ids)
        guard !unique.isEmpty else { return }
        let batches = unique.chunked(into: Self.savedTracksMutationBatchSize)
        try await MusicLibraryPartialEditError.sendingBatches(batches, step: step) { chunk in
            try await sendVoidWrite(
                method: method,
                path: "/v1/me/library",
                queryItems: [Self.trackURIsQueryItem(chunk)],
                jsonBody: nil
            )
        }
    }

    /// `uris=spotify:track:<id>,...`, the form `/v1/me/library` takes for songs.
    private static func trackURIsQueryItem(_ ids: [String]) -> URLQueryItem {
        libraryURIsQueryItem(ids, kind: "track")
    }

    /// `uris=spotify:<kind>:<id>,...`, the form `/v1/me/library` takes.
    private static func libraryURIsQueryItem(_ ids: [String], kind: String) -> URLQueryItem {
        URLQueryItem(name: "uris", value: ids.map { "spotify:\(kind):\($0)" }.joined(separator: ","))
    }

    // MARK: - Saved Albums

    /// Saves the given catalog albums to the user's library ("Your Library ▸ Albums"), through
    /// `/v1/me/library` with album URIs: Spotify removed the `/v1/me/albums` writes for
    /// development-mode apps in February 2026, and every Wax install is one (#1069).
    func saveAlbums(ids: [String]) async throws {
        try await sendSavedAlbumsWrite(method: "PUT", ids: ids, step: "save album to library")
    }

    /// Removes the given catalog albums from the user's library.
    func removeSavedAlbums(ids: [String]) async throws {
        try await sendSavedAlbumsWrite(method: "DELETE", ids: ids, step: "remove album from library")
    }

    /// Returns whether each catalog album is saved in the user's library.
    func savedAlbumStatuses(ids: [String]) async throws -> [Bool] {
        let unique = uniqueOrderedIDs(ids)
        guard !unique.isEmpty else { return [] }
        var statuses: [Bool] = []
        for chunk in unique.chunked(into: Self.savedTracksMutationBatchSize) {
            let result: [Bool] = try await send(
                path: "/v1/me/library/contains",
                queryItems: [Self.libraryURIsQueryItem(chunk, kind: "album")]
            )
            statuses.append(contentsOf: result)
        }
        return statuses
    }

    private func sendSavedAlbumsWrite(method: String, ids: [String], step: String) async throws {
        let unique = uniqueOrderedIDs(ids)
        guard !unique.isEmpty else { return }
        let batches = unique.chunked(into: Self.savedTracksMutationBatchSize)
        try await MusicLibraryPartialEditError.sendingBatches(batches, step: step) { chunk in
            try await sendVoidWrite(
                method: method,
                path: "/v1/me/library",
                queryItems: [Self.libraryURIsQueryItem(chunk, kind: "album")],
                jsonBody: nil
            )
        }
    }

    // MARK: - Playlist track membership

    /// Appends the given tracks to a playlist, batched into ≤100-URI chunks. Returns the snapshot
    /// Spotify returned for the last batch (#893), nil when it returned none.
    @discardableResult
    func addTracksToPlaylist(playlistID: String, uris: [String]) async throws -> String? {
        let ordered = orderedURIs(uris)
        guard !ordered.isEmpty, !playlistID.isEmpty else { return nil }
        let batches = ordered.chunked(into: Self.playlistTracksMutationBatchSize)
        var returnedSnapshotID: String?
        do {
            try await MusicLibraryPartialEditError.sendingBatches(batches, step: "add to playlist") { chunk in
                let body: [String: Any] = ["uris": chunk]
                let responseData = try await sendDataWrite(
                    method: "POST",
                    path: "/v1/playlists/\(playlistID)/items",
                    queryItems: [],
                    jsonBody: body
                )
                // try?: the songs went in either way; without a snapshot the next edit names the old one.
                if let response = try? decoder.decode(SpotifyPlaylistMutationResponse.self, from: responseData),
                    let snapshotID = response.snapshotID, !snapshotID.isEmpty
                {
                    returnedSnapshotID = snapshotID
                }
            }
        } catch var partial as MusicLibraryPartialEditError {
            // The batches that went in made a new snapshot too.
            partial.snapshotID = returnedSnapshotID
            throw partial
        }
        return returnedSnapshotID
    }

    /// Removes the songs at the playlist positions supplied for each URI, batched into
    /// requests of at most 100 positions. The first request names a snapshot the positions hold
    /// in (`snapshotHolding`). Each request after it names the snapshot the one before it
    /// returned, and the last one Spotify returned comes back, so the next edit counts positions
    /// in the playlist as it is now (#893); nil when Spotify returned none.
    ///
    /// What Spotify does with a song that is in the playlist more than once (#1139): its reference
    /// for `DELETE /v1/playlists/{id}/items` lists only `uri` per item, and developers on its forum
    /// report that `positions` is ignored and every copy of the URI goes. I couldn't try it on a
    /// real account, so Wax doesn't rely on `positions` to pick a copy: the browser sends a removal
    /// only when every copy of the song is selected (`removalTakesOtherCopies`), and
    /// `snapshotHolding` refuses one where the playlist, read again, has another copy. `positions`
    /// still goes along, so a Spotify that honours it again takes out the rows on screen.
    @discardableResult
    func removeTracksFromPlaylist(
        playlistID: String,
        items: [MusicPlaylistTrackRemoval],
        snapshotID: String? = nil
    ) async throws -> String? {
        let removals = normalisedTrackRemovals(items)
        guard !removals.isEmpty, !playlistID.isEmpty else { return nil }
        var currentSnapshotID = try await snapshotHolding(removals, playlistID: playlistID, shownAt: snapshotID)
        var returnedSnapshotID: String?
        let batches = removals.chunkedByPositionCount(maximum: Self.playlistTracksMutationBatchSize)
        let removedRows: ([MusicPlaylistTrackRemoval]) -> Int = { $0.reduce(0) { $0 + $1.positions.count } }
        do {
            try await MusicLibraryPartialEditError.sendingBatches(
                batches,
                step: "remove from playlist",
                count: removedRows
            ) { chunk in
                var body: [String: Any] = [
                    "items": chunk.map {
                        [
                            "uri": $0.uri,
                            "positions": $0.positions,
                        ]
                    }
                ]
                if let currentSnapshotID, !currentSnapshotID.isEmpty {
                    body["snapshot_id"] = currentSnapshotID
                }
                let responseData = try await sendDataWrite(
                    method: "DELETE",
                    path: "/v1/playlists/\(playlistID)/items",
                    queryItems: [],
                    jsonBody: body
                )
                // try?: the songs are out either way; without a snapshot the next batch names the last one.
                if let response = try? decoder.decode(SpotifyPlaylistMutationResponse.self, from: responseData),
                    let nextSnapshotID = response.snapshotID,
                    !nextSnapshotID.isEmpty
                {
                    currentSnapshotID = nextSnapshotID
                    returnedSnapshotID = nextSnapshotID
                }
            }
        } catch var partial as MusicLibraryPartialEditError {
            // The batches that went out made a new snapshot too.
            partial.snapshotID = returnedSnapshotID
            throw partial
        }
        return returnedSnapshotID
    }

    /// Saves a new order with `PUT /v1/playlists/{id}/items` (range_start, insert_before,
    /// range_length), one request per run of rows that move together. Spotify counts positions in
    /// the snapshot a request names and applies them even to a playlist changed since, so before
    /// the first move the playlist is read again: when it doesn't list the rows the order was
    /// counted in, nothing is sent and `MusicPlaylistChangedElsewhere` is thrown. Each request then
    /// carries the snapshot the one before it returned. `snapshotID` (the one the rows were shown
    /// at) is not needed for that. Returns the last snapshot ID. A request that fails after others
    /// went through throws `MusicPlaylistReorderPartialFailure` with the order they left.
    func reorderPlaylistTracks(
        playlistID: String,
        reorder: MusicPlaylistReorder,
        snapshotID: String?
    ) async throws -> String? {
        guard !playlistID.isEmpty else {
            throw SpotifyAPIError.invalidRequest("Playlist ID is required.")
        }
        let moves = PlaylistTrackReorder.rangeMoves(for: reorder.order)
        guard !moves.isEmpty else { return snapshotID }
        // Rows after the last one the order moves keep their places and aren't counted in.
        let rowsMoved = (reorder.order.indices.last { reorder.order[$0] != $0 } ?? -1) + 1
        var currentSnapshotID = try await snapshotListing(
            reorder.currentTrackIDs, upTo: rowsMoved, playlistID: playlistID)
        var orderSoFar = Array(reorder.order.indices)
        for (index, move) in moves.enumerated() {
            var body: [String: Any] = [
                "range_start": move.rangeStart,
                "insert_before": move.insertBefore,
                "range_length": move.rangeLength,
            ]
            if let currentSnapshotID, !currentSnapshotID.isEmpty {
                body["snapshot_id"] = currentSnapshotID
            }
            let responseData: Data
            do {
                responseData = try await sendDataWrite(
                    method: "PUT",
                    path: "/v1/playlists/\(playlistID)/items",
                    queryItems: [],
                    jsonBody: body
                )
            } catch  where index > 0 {
                throw MusicPlaylistReorderPartialFailure(
                    orderSoFar: orderSoFar, snapshotID: currentSnapshotID, underlying: error)
            }
            PlaylistTrackReorder.apply(move, to: &orderSoFar)
            // Without a snapshot in the reply the next request names none, so Spotify counts it in
            // the playlist as it is now: the old one would count it before this move.
            let response = try? decoder.decode(SpotifyPlaylistMutationResponse.self, from: responseData)
            currentSnapshotID = response?.snapshotID.flatMap { $0.isEmpty ? nil : $0 }
        }
        return currentSnapshotID
    }

    /// The playlist's snapshot, once Spotify lists `trackIDs` (as the rows show them) at the start
    /// of it and the snapshot didn't change while they were read. Only the rows up to the last one
    /// the order moves are read: the moves count positions there and nowhere after, so a drag near
    /// the top of a long playlist doesn't read all of it.
    private func snapshotListing(_ trackIDs: [String?], upTo count: Int, playlistID: String) async throws -> String? {
        let pageSize = 50
        let before = try await playlistSnapshotID(playlistID)
        let items = try await playlistTracks(
            playlistID: playlistID, limit: pageSize, maxPages: max(1, (count + pageSize - 1) / pageSize))
        let listed = TrackRowViewModel.numberedPlaylistRows(items).map(\.spotifyTrackID)
        let after = try await playlistSnapshotID(playlistID)
        guard count <= trackIDs.count, listed.count >= count,
            listed.prefix(count) == trackIDs.prefix(count), before == after
        else { throw MusicPlaylistChangedElsewhere() }
        return after
    }

    /// A snapshot the positions of `removals` hold in. `snapshotID` is the one the rows they were
    /// counted in came with; when Spotify's playlist still has it, that's the one. Otherwise the
    /// rows may have been read under a newer one than they came with (a playlist opened after it
    /// changed elsewhere, #1138), or the playlist changed after they were read: it is read again,
    /// and when each position still lists its song, no other row lists one of them (Spotify would
    /// take that copy too, #1139) and the snapshot didn't change meanwhile, the current snapshot
    /// is named. If not, nothing is sent and
    /// `MusicPlaylistChangedElsewhere` is thrown, as for a reorder.
    private func snapshotHolding(
        _ removals: [MusicPlaylistTrackRemoval], playlistID: String, shownAt snapshotID: String?
    ) async throws -> String? {
        let before = try await playlistSnapshotID(playlistID)
        if let snapshotID, !snapshotID.isEmpty, snapshotID == before { return before }
        // The whole playlist: a copy of a removed song further down would go too (#1139).
        let items = try await playlistTracks(playlistID: playlistID, limit: 50, maxPages: 200)
        let listed = TrackRowViewModel.numberedPlaylistRows(items).map(\.playableURI)
        let after = try await playlistSnapshotID(playlistID)
        let stillListed = removals.allSatisfy { removal in
            removal.positions.allSatisfy { $0 < listed.count && listed[$0] == removal.uri }
        }
        let positionsByURI = Dictionary(
            removals.map { ($0.uri, Set($0.positions)) }, uniquingKeysWith: { $0.union($1) })
        let leavesACopy = listed.enumerated().contains { position, uri in
            guard let uri, let removing = positionsByURI[uri] else { return false }
            return !removing.contains(position)
        }
        guard stillListed, !leavesACopy, before == after else { throw MusicPlaylistChangedElsewhere() }
        return after
    }

    private func playlistSnapshotID(_ playlistID: String) async throws -> String? {
        let response: SpotifyPlaylistMutationResponse = try await send(
            path: "/v1/playlists/\(playlistID)",
            queryItems: [URLQueryItem(name: "fields", value: "snapshot_id")]
        )
        return response.snapshotID
    }

    // MARK: - Create playlist

    /// Creates an empty playlist owned by the given user and returns it as a
    /// summary suitable for inserting into the sidebar.
    func createPlaylist(
        userID: String,
        name: String,
        isPublic: Bool = false
    ) async throws -> MusicPlaylistSummary {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw SpotifyAPIError.invalidRequest("Playlist name is required.")
        }
        guard !userID.isEmpty else {
            throw SpotifyAPIError.invalidRequest("User ID is required to create a playlist.")
        }
        let body: [String: Any] = [
            "name": trimmedName,
            "public": isPublic,
        ]
        let data = try await sendDataWrite(
            method: "POST",
            path: "/v1/me/playlists",
            queryItems: [],
            jsonBody: body
        )
        let dto = try decoder.decode(SpotifyPlaylistDTO.self, from: data)
        return dto.domainModel()
    }

    // MARK: - Internals

    private func uniqueOrderedIDs(_ ids: [String]) -> [String] {
        var seen: Set<String> = []
        var out: [String] = []
        out.reserveCapacity(ids.count)
        for id in ids {
            let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            out.append(trimmed)
        }
        return out
    }

    /// Deduplicates removals and orders every position from the end of the
    /// playlist backwards.
    ///
    /// Ordering is not cosmetic. A removal larger than one batch is sent as
    /// several requests, and each request shifts every position after the ones
    /// it deleted. Descending order means a batch only ever removes positions
    /// later than the ones still queued, so the remaining positions stay valid
    /// against the snapshot returned by the previous batch. Ascending order
    /// would make every batch after the first delete the wrong occurrences,
    /// which is the exact failure this endpoint change exists to prevent.
    private func normalisedTrackRemovals(_ removals: [MusicPlaylistTrackRemoval]) -> [MusicPlaylistTrackRemoval] {
        var positionsByURI: [String: Set<Int>] = [:]
        for removal in removals {
            let uri = removal.uri.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !uri.isEmpty else { continue }
            for position in removal.positions where position >= 0 {
                positionsByURI[uri, default: []].insert(position)
            }
        }

        let descendingPairs =
            positionsByURI
            .flatMap { uri, positions in positions.map { (uri: uri, position: $0) } }
            .sorted { $0.position > $1.position }

        return descendingPairs.map { MusicPlaylistTrackRemoval(uri: $0.uri, positions: [$0.position]) }
    }

    private func orderedURIs(_ uris: [String]) -> [String] {
        uris.compactMap { uri in
            let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
    }

    /// Issues a writing (POST/PUT/DELETE) request that returns no decodable body.
    func sendVoidWrite(
        method: String,
        path: String,
        queryItems: [URLQueryItem],
        jsonBody: Any?
    ) async throws {
        _ = try await sendDataWrite(
            method: method,
            path: path,
            queryItems: queryItems,
            jsonBody: jsonBody
        )
    }

    /// Issues a writing request and returns the raw response body. Single
    /// 401-retry-with-fresh-token and 429-cooldown semantics mirror `send`.
    private func sendDataWrite(
        method: String,
        path: String,
        queryItems: [URLQueryItem],
        jsonBody: Any?
    ) async throws -> Data {
        var request: URLRequest?
        do {
            let accessToken = try await tokenProvider.accessToken()
            let builtRequest = try makeWriteRequest(
                method: method,
                path: path,
                queryItems: queryItems,
                jsonBody: jsonBody,
                accessToken: accessToken
            )
            request = builtRequest
            try await enforceScopeRequirement(for: builtRequest)
            return try await performWrite(request: builtRequest, didRetryAuth: false, rateRetryCount: 0)
        } catch {
            let target = request?.url?.absoluteString ?? path
            SpotiglassLog.error(
                .api,
                "Spotify API failure: \(method) \(target) — \(SpotiglassLog.describe(error))"
            )
            throw error
        }
    }

    private func makeWriteRequest(
        method: String,
        path: String,
        queryItems: [URLQueryItem],
        jsonBody: Any?,
        accessToken: String
    ) throws -> URLRequest {
        // Reuse the GET request builder for path/query encoding, then mutate
        // method + body so write helpers don't duplicate URL-component logic.
        var request = try makeRequest(path: path, queryItems: queryItems, accessToken: accessToken)
        request.httpMethod = method
        if let body = jsonBody {
            let data = try JSONSerialization.data(withJSONObject: body, options: [])
            request.httpBody = data
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func performWrite(
        request: URLRequest,
        didRetryAuth: Bool,
        rateRetryCount: Int
    ) async throws -> Data {
        let (data, response) = try await httpClient.data(for: request)
        if !(200..<300).contains(response.statusCode) {
            let details = diagnosticDetails(
                statusCode: response.statusCode,
                data: data,
                headers: response.allHeaderFields,
                request: request
            )
            SpotiglassLog.error(
                .api,
                "Spotify API failure: \(request.httpMethod ?? "GET") \(request.url?.absoluteString ?? "<missing URL>") HTTP \(response.statusCode), headers and body: \(SpotiglassLog.personal(details))"
            )
        }
        if response.statusCode == 401 && !didRetryAuth {
            let refreshedToken = try await tokenProvider.refreshAccessTokenAfterUnauthorized(
                rejectedToken: request.bearerToken
            )
            var refreshed = request
            refreshed.setValue("Bearer \(refreshedToken)", forHTTPHeaderField: "Authorization")
            return try await performWrite(request: refreshed, didRetryAuth: true, rateRetryCount: rateRetryCount)
        }
        // Same reader and the same inline budget as GETs: a cooldown longer than the inline
        // ceiling comes back as `.rateLimited` below instead of being retried early (#601).
        if response.statusCode == 429 {
            let retryAfter = SpotifyRetryAfter.seconds(from: response.allHeaderFields)
            if Self.retriesInline(retryAfter: retryAfter, retryCount: rateRetryCount) {
                try await sleepBeforeRateLimitRetry(retryAfter: retryAfter, retryCount: rateRetryCount)
                return try await performWrite(
                    request: request,
                    didRetryAuth: didRetryAuth,
                    rateRetryCount: rateRetryCount + 1
                )
            }
        }
        guard (200..<300).contains(response.statusCode) else {
            throw mapHTTPError(
                statusCode: response.statusCode,
                data: data,
                headers: response.allHeaderFields,
                request: request
            )
        }
        return data
    }

    private func diagnosticDetails(
        statusCode: Int,
        data: Data,
        headers: [AnyHashable: Any],
        request: URLRequest
    ) -> String {
        let body = String(data: data, encoding: .utf8) ?? "<non-UTF8 response body>"
        let headerDump = headers.map { key, value in
            "\(String(describing: key)): \(String(describing: value))"
        }.sorted().joined(separator: "\n")
        // Redacted like the read path's dump (#974): Spotify's cookies stay out of the log.
        return SpotiglassLog.redactSecrets(
            """
            \(request.httpMethod ?? "GET") \(request.url?.absoluteString ?? "<missing URL>")
            HTTP \(statusCode)

            Response headers:
            \(headerDump.isEmpty ? "<none>" : headerDump)

            Response body:
            \(body)
            """)
    }
}

private struct SpotifyPlaylistMutationResponse: Decodable {
    let snapshotID: String?

    enum CodingKeys: String, CodingKey {
        case snapshotID = "snapshot_id"
    }
}

extension Array where Element == MusicPlaylistTrackRemoval {
    /// Splits a position-descending list into requests of at most `maximum`
    /// positions, merging entries that share a URI inside a single request.
    /// Merging is safe within one request because Spotify applies it against a
    /// single snapshot; merging across requests is not, so batch boundaries
    /// always follow the descending order.
    fileprivate func chunkedByPositionCount(maximum: Int) -> [[Element]] {
        guard maximum > 0 else { return [self] }
        var batches: [[Element]] = []
        var current: [Element] = []
        var currentPositionCount = 0

        func flush() {
            guard !current.isEmpty else { return }
            batches.append(current)
            current = []
            currentPositionCount = 0
        }

        for removal in self {
            for position in removal.positions {
                if currentPositionCount == maximum {
                    flush()
                }
                if let index = current.firstIndex(where: { $0.uri == removal.uri }) {
                    current[index] = MusicPlaylistTrackRemoval(
                        uri: removal.uri,
                        positions: current[index].positions + [position]
                    )
                } else {
                    current.append(MusicPlaylistTrackRemoval(uri: removal.uri, positions: [position]))
                }
                currentPositionCount += 1
            }
        }
        flush()
        return batches
    }
}

extension Array {
    fileprivate func chunked(into size: Int) -> [[Element]] {
        guard size > 0 else { return [self] }
        return stride(from: 0, to: count, by: size).map {
            Array(self[$0..<Swift.min($0 + size, count)])
        }
    }
}
