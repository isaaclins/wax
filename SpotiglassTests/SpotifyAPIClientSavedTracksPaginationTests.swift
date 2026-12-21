import XCTest

@testable import Spotiglass

final class SpotifyAPIClientSavedTracksPaginationTests: XCTestCase {
    func testCurrentUserSavedTracksDecodesMeTracksPage() async throws {
        let httpClient = QueueHTTPClient([
            .json(
                """
                {
                  "href": "https://api.spotify.com/v1/me/tracks",
                  "limit": 50,
                  "offset": 0,
                  "next": null,
                  "previous": null,
                  "total": 1,
                  "items": [
                    {
                      "added_at": "2020-01-01T00:00:00Z",
                      "track": {
                        "type": "track",
                        "id": "saved-1",
                        "name": "Liked Name",
                        "artists": [{ "id": "artist-1", "name": "Artist" }],
                        "album": { "name": "Album", "images": [] },
                        "duration_ms": 180000,
                        "explicit": false,
                        "uri": "spotify:track:saved-1",
                        "is_local": false
                      }
                    }
                  ]
                }
                """)
        ])
        let client = SpotifyAPIClient(
            tokenProvider: StaticSpotifyAccessTokenProvider(token: "token"), httpClient: httpClient)

        let result = try await client.currentUserSavedTracks(limit: 50, maxPages: 20)

        XCTAssertEqual(result.totalAvailable, 1)
        XCTAssertEqual(result.tracks.count, 1)
        guard case .track(let track) = result.tracks[0].content else {
            return XCTFail("Expected track")
        }
        XCTAssertEqual(track.id, "saved-1")
        XCTAssertEqual(track.name, "Liked Name")
        XCTAssertEqual(
            httpClient.requests.first?.url?.absoluteString, "https://api.spotify.com/v1/me/tracks?limit=50&offset=0")
    }

    func testCurrentUserSavedTracksFollowsAllContinuationPagesByDefault() async throws {
        let pages = (0..<21).map { pageIndex in
            let trackID = "saved-page-\(pageIndex)"
            let next: String
            if pageIndex < 20 {
                next = "\"https://api.spotify.com/v1/me/tracks?limit=50&offset=\((pageIndex + 1) * 50)\""
            } else {
                next = "null"
            }
            return QueueHTTPClient.Response.json(
                """
                {
                  "href": "https://api.spotify.com/v1/me/tracks",
                  "limit": 50,
                  "offset": \(pageIndex * 50),
                  "next": \(next),
                  "previous": null,
                  "total": 21,
                  "items": [
                    {
                      "added_at": "2020-01-01T00:00:00Z",
                      "track": {
                        "type": "track",
                        "id": "\(trackID)",
                        "name": "Page \(pageIndex)",
                        "artists": [{ "id": "artist-1", "name": "Artist" }],
                        "album": { "name": "Album", "images": [] },
                        "duration_ms": 180000,
                        "explicit": false,
                        "uri": "spotify:track:\(trackID)",
                        "is_local": false
                      }
                    }
                  ]
                }
                """)
        }
        let httpClient = QueueHTTPClient(pages)
        let client = SpotifyAPIClient(
            tokenProvider: StaticSpotifyAccessTokenProvider(token: "token"), httpClient: httpClient)

        let result = try await client.currentUserSavedTracks()

        XCTAssertEqual(result.tracks.count, 21)
        XCTAssertEqual(httpClient.requests.count, 21)
    }

    /// Spotify removed `GET /v1/me/tracks/contains` in February 2026: the hearts' state is
    /// asked with track URIs at `/v1/me/library/contains`,
    /// 40 per request (#1112).
    func testSavedTrackStatusesAskLibraryContainsWithTrackURIsFortyAtATime() async throws {
        let ids = (0..<41).map { "t\($0)" }
        let httpClient = QueueHTTPClient([
            .json("[" + (0..<40).map { $0 == 1 ? "false" : "true" }.joined(separator: ",") + "]"),
            .json("[false]"),
        ])
        let client = SpotifyAPIClient(
            tokenProvider: StaticSpotifyAccessTokenProvider(token: "token"),
            httpClient: httpClient
        )

        let statuses = try await client.savedTrackStatuses(ids: ids + ["t0"])

        XCTAssertEqual(statuses.count, 41)
        XCTAssertEqual(statuses[0], true)
        XCTAssertEqual(statuses[1], false)
        XCTAssertEqual(statuses[40], false)
        XCTAssertEqual(httpClient.requests.map(\.httpMethod), ["GET", "GET"])
        XCTAssertEqual(
            httpClient.requests.map { $0.url?.absoluteString },
            [
                "https://api.spotify.com/v1/me/library/contains?uris="
                    + ids.prefix(40).map { "spotify:track:\($0)" }.joined(separator: ","),
                "https://api.spotify.com/v1/me/library/contains?uris=spotify:track:t40",
            ]
        )
    }

    /// Liking and unliking go to `PUT`/`DELETE /v1/me/library` with track URIs in the query,
    /// 40 per request, never to the removed `/v1/me/tracks` writes (#1112).
    func testLikingAndUnlikingSendTrackURIsToTheLibraryFortyAtATime() async throws {
        let ids = (0..<41).map { "t\($0)" }
        let expectedURLs = [
            "https://api.spotify.com/v1/me/library?uris="
                + ids.prefix(40).map { "spotify:track:\($0)" }.joined(separator: ","),
            "https://api.spotify.com/v1/me/library?uris=spotify:track:t40",
        ]
        for method in ["PUT", "DELETE"] {
            let httpClient = QueueHTTPClient([.data(Data()), .data(Data())])
            let client = SpotifyAPIClient(
                tokenProvider: StaticSpotifyAccessTokenProvider(token: "token"),
                httpClient: httpClient
            )

            if method == "PUT" {
                try await client.saveTracks(ids: ids + [" t3 "])
            } else {
                try await client.removeSavedTracks(ids: ids + [" t3 "])
            }

            XCTAssertEqual(httpClient.requests.map(\.httpMethod), [method, method])
            XCTAssertEqual(httpClient.requests.map { $0.url?.absoluteString }, expectedURLs, method)
            XCTAssertEqual(httpClient.requests.map(\.httpBody), [nil, nil], method)
        }
    }

    /// The scope check knows the new endpoints, so a session without `user-library-modify` is
    /// stopped before an unlike goes out and a 403 there still names the scope (#1112).
    func testLibraryEndpointsCarryTheLikedSongsScopes() throws {
        let client = SpotifyAPIClient(
            tokenProvider: StaticSpotifyAccessTokenProvider(token: "token"),
            httpClient: QueueHTTPClient([])
        )
        func requirement(_ method: String, _ path: String) throws -> SpotifyScopeRequirement {
            var request = URLRequest(url: try XCTUnwrap(URL(string: "https://api.spotify.com" + path)))
            request.httpMethod = method
            return client.scopeRequirement(for: request)
        }
        let modify = SpotifyScopeRequirement(allOf: ["user-library-modify"])
        let read = SpotifyScopeRequirement(allOf: ["user-library-read"])
        XCTAssertEqual(try requirement("PUT", "/v1/me/library?uris=spotify:track:t1"), modify)
        XCTAssertEqual(try requirement("DELETE", "/v1/me/library?uris=spotify:track:t1"), modify)
        XCTAssertEqual(try requirement("GET", "/v1/me/library/contains?uris=spotify:track:t1"), read)
        XCTAssertEqual(try requirement("GET", "/v1/me/tracks?limit=50"), read)
        XCTAssertEqual(try requirement("GET", "/v1/me/albums?limit=50&offset=0"), read)
    }

    /// The sidebar's Albums section (#1268) lists "Your Library ▸ Albums": every page of
    /// `GET /v1/me/albums`, mapped like a search album.
    func testCurrentUserSavedAlbumsFollowsEveryPageOfMeAlbums() async throws {
        func page(_ ids: [String], next: String?) -> QueueHTTPClient.Response {
            let items = ids.map { id in
                """
                { "added_at": "2026-12-01T00:00:00Z", "album": {
                    "id": "\(id)", "name": "Album \(id)", "uri": "spotify:album:\(id)",
                    "artists": [{ "id": "artist-\(id)", "name": "Artist \(id)" }],
                    "images": [{ "url": "https://i.scdn.co/image/\(id)", "width": 640, "height": 640 }] } }
                """
            }
            return .json(
                """
                { "href": "https://api.spotify.com/v1/me/albums", "limit": 50, "offset": 0,
                  "next": \(next.map { "\"\($0)\"" } ?? "null"), "previous": null, "total": 3,
                  "items": [\(items.joined(separator: ","))] }
                """)
        }
        let httpClient = QueueHTTPClient([
            page(["a1", "a2"], next: "https://api.spotify.com/v1/me/albums?offset=2&limit=50"),
            page(["a3"], next: nil),
        ])
        let client = SpotifyAPIClient(
            tokenProvider: StaticSpotifyAccessTokenProvider(token: "token"), httpClient: httpClient)

        let albums = try await client.currentUserSavedAlbums()

        XCTAssertEqual(albums.map(\.id), ["a1", "a2", "a3"])
        XCTAssertEqual(albums.first?.name, "Album a1")
        XCTAssertEqual(albums.first?.artists, ["Artist a1"])
        XCTAssertEqual(albums.first?.artistRefs.first?.id, "artist-a1")
        XCTAssertEqual(albums.first?.imageURL?.absoluteString, "https://i.scdn.co/image/a1")
        XCTAssertEqual(albums.first?.uri, "spotify:album:a1")
        XCTAssertEqual(
            httpClient.requests.map { $0.url?.absoluteString },
            [
                "https://api.spotify.com/v1/me/albums?limit=50&offset=0",
                "https://api.spotify.com/v1/me/albums?limit=50&offset=2",
            ])
    }

    func testAnEmptyPageEndsTheSavedAlbumsRead() async throws {
        let httpClient = QueueHTTPClient([
            .json(
                """
                { "href": "https://api.spotify.com/v1/me/albums", "limit": 50, "offset": 0,
                  "next": "https://api.spotify.com/v1/me/albums?offset=50&limit=50", "previous": null,
                  "total": 9, "items": [{ "added_at": "2026-12-01T00:00:00Z", "album": null }] }
                """),
            .json(
                """
                { "href": "https://api.spotify.com/v1/me/albums", "limit": 50, "offset": 1,
                  "next": "https://api.spotify.com/v1/me/albums?offset=99&limit=50", "previous": null,
                  "total": 9, "items": [] }
                """),
        ])
        let client = SpotifyAPIClient(
            tokenProvider: StaticSpotifyAccessTokenProvider(token: "token"), httpClient: httpClient)

        let albums = try await client.currentUserSavedAlbums()

        XCTAssertEqual(albums, [], "an item without an album is skipped")
        XCTAssertEqual(httpClient.requests.count, 2)
    }

    func testMissingLibraryModifyScopeStopsAnUnlikeBeforeHTTP() async throws {
        let httpClient = QueueHTTPClient([])
        let client = SpotifyAPIClient(
            tokenProvider: ScopedSpotifyAccessTokenProvider(token: "token", scopes: ["user-library-read"]),
            httpClient: httpClient
        )

        do {
            try await client.removeSavedTracks(ids: ["t1"])
            XCTFail("Expected the missing library-modify scope to stop the unlike")
        } catch let error as SpotifyAPIError {
            guard case .insufficientScope(let requiredScopes, _, _) = error else {
                return XCTFail("Expected insufficient scope, got \(error)")
            }
            XCTAssertEqual(requiredScopes, ["user-library-modify"])
        }
        XCTAssertTrue(httpClient.requests.isEmpty)
    }

    func testCurrentUserSavedTracksFailsWhenNextOffsetRepeats() async throws {
        let loopingPage = """
            {
              "href": "https://api.spotify.com/v1/me/tracks?limit=50&offset=0",
              "limit": 50,
              "offset": 0,
              "next": "https://api.spotify.com/v1/me/tracks?limit=50&offset=0",
              "previous": null,
              "total": 200,
              "items": [
                {
                  "added_at": "2020-01-01T00:00:00Z",
                  "track": {
                    "type": "track",
                    "id": "saved-loop",
                    "name": "Loop",
                    "artists": [{ "id": "artist-1", "name": "Artist" }],
                    "album": { "name": "Album", "images": [] },
                    "duration_ms": 180000,
                    "explicit": false,
                    "uri": "spotify:track:saved-loop",
                    "is_local": false
                  }
                }
              ]
            }
            """
        let httpClient = QueueHTTPClient([
            .json(loopingPage),
            .json(loopingPage),
        ])
        let client = SpotifyAPIClient(
            tokenProvider: StaticSpotifyAccessTokenProvider(token: "token"), httpClient: httpClient)

        // The list read so far is incomplete: it fails instead of passing as all of Liked Songs (#595).
        do {
            _ = try await client.currentUserSavedTracks(limit: 50, maxPages: 20)
            XCTFail("a repeated next offset returned a partial list as a success")
        } catch let error as SpotifyAPIError {
            guard case .decoding = error else { return XCTFail("unexpected error \(error)") }
        }
        XCTAssertEqual(
            httpClient.requests.count, 1, "A repeated next offset should break pagination before re-fetching page 1.")
    }
}
