import XCTest

@testable import Spotiglass

final class SpotifyAPIClientPlaylistListPaginationTests: XCTestCase {
    func testPlaylistPaginationAndPartialDecoding() async throws {
        let httpClient = QueueHTTPClient([
            .json(
                """
                {
                  "href": "page-1",
                  "limit": 1,
                  "next": "https://api.spotify.com/v1/me/playlists?offset=1&limit=1",
                  "offset": 0,
                  "previous": null,
                  "total": 2,
                  "items": [
                    {
                      "id": "playlist-1",
                      "name": "One",
                      "description": "",
                      "owner": { "id": "owner-1", "display_name": null },
                      "images": [],
                      "items": { "total": 10 },
                      "public": null,
                      "collaborative": false,
                      "snapshot_id": "snapshot-1"
                    }
                  ]
                }
                """),
            .json(
                """
                {
                  "href": "page-2",
                  "limit": 1,
                  "next": null,
                  "offset": 1,
                  "previous": "https://api.spotify.com/v1/me/playlists?offset=0&limit=1",
                  "total": 2,
                  "items": [
                    {
                      "id": "playlist-2",
                      "name": "Two",
                      "description": "Second playlist",
                      "owner": { "id": "owner-2", "display_name": "Owner Two" },
                      "images": [{ "url": "https://example.com/300.png", "height": 300, "width": 300 }],
                      "items": { "total": 5 },
                      "public": true,
                      "collaborative": true,
                      "snapshot_id": "snapshot-2"
                    }
                  ]
                }
                """),
        ])
        let client = SpotifyAPIClient(
            tokenProvider: StaticSpotifyAccessTokenProvider(token: "token"), httpClient: httpClient)

        let playlists = try await client.currentUserPlaylists(limit: 1)

        XCTAssertEqual(playlists.map(\.id), ["playlist-1", "playlist-2"])
        XCTAssertEqual(playlists.map(\.trackCount), [10, 5])
        XCTAssertEqual(playlists[0].ownerName, "owner-1")
        XCTAssertEqual(playlists[1].ownerName, "Owner Two")
        XCTAssertEqual(httpClient.requests.count, 2)
        XCTAssertEqual(
            httpClient.requests[0].url?.absoluteString, "https://api.spotify.com/v1/me/playlists?limit=1&offset=0")
        XCTAssertEqual(
            httpClient.requests[1].url?.absoluteString, "https://api.spotify.com/v1/me/playlists?offset=1&limit=1")
    }

    func testPlaylistPaginationFailsWhenNextURLRepeats() async throws {
        let repeated = "https://api.spotify.com/v1/me/playlists?offset=1&limit=1"
        let httpClient = QueueHTTPClient([
            .json(
                """
                {
                  "href": "page-1",
                  "limit": 1,
                  "next": "\(repeated)",
                  "offset": 0,
                  "previous": null,
                  "total": 3,
                  "items": [
                    {
                      "id": "playlist-1",
                      "name": "One",
                      "owner": { "id": "owner-1" },
                      "images": [],
                      "items": { "total": 1 },
                      "snapshot_id": "snapshot-1"
                    }
                  ]
                }
                """),
            .json(
                """
                {
                  "href": "page-2",
                  "limit": 1,
                  "next": "\(repeated)",
                  "offset": 1,
                  "previous": null,
                  "total": 3,
                  "items": [
                    {
                      "id": "playlist-2",
                      "name": "Two",
                      "owner": { "id": "owner-2" },
                      "images": [],
                      "items": { "total": 1 },
                      "snapshot_id": "snapshot-2"
                    }
                  ]
                }
                """),
        ])
        let client = SpotifyAPIClient(
            tokenProvider: StaticSpotifyAccessTokenProvider(token: "token"), httpClient: httpClient)

        // Two of three playlists is not the list: it fails instead of passing as complete (#595).
        do {
            _ = try await client.currentUserPlaylists(limit: 1)
            XCTFail("a repeated next URL returned a partial list as a success")
        } catch let error as SpotifyAPIError {
            guard case .decoding = error else { return XCTFail("unexpected error \(error)") }
        }
        XCTAssertEqual(httpClient.requests.count, 2)
    }
}

/// Next-page links come from the response, and the client attaches the user's token to whatever it
/// follows. Only links on the API's own scheme and host are followed; every paging loop is capped (#601).
final class SpotifyAPIClientNextLinkHostTests: XCTestCase {
    private func playlistPage(next: String?, offset: Int = 0) -> QueueHTTPClient.Response {
        let nextJSON = next.map { "\"\($0)\"" } ?? "null"
        return .json(
            #"{"href":"p","limit":1,"next":\#(nextJSON),"offset":\#(offset),"previous":null,"total":1,"items":[]}"#)
    }

    private func makeClient(_ http: QueueHTTPClient) -> SpotifyAPIClient {
        SpotifyAPIClient(
            baseURL: URL(string: "https://api.spotify.com")!,
            tokenProvider: StaticSpotifyAccessTokenProvider(token: "secret-token"),
            httpClient: http
        )
    }

    func testAPlaylistNextLinkToAnotherHostIsNotFollowed() async {
        for next in [
            "https://example.org/p", "http://api.spotify.com/v1/me/playlists?offset=1",
            "https://api.spotify.com.example.org/v1/me/playlists", "https://api.spotify.com:8443/v1/me/playlists",
        ] {
            let http = QueueHTTPClient([playlistPage(next: next), playlistPage(next: nil)])
            do {
                _ = try await makeClient(http).currentUserPlaylists(limit: 1)
                XCTFail("expected \(next) to end the paging with an error")
            } catch {}
            XCTAssertEqual(http.requests.map { $0.url?.host }, ["api.spotify.com"], next)
            XCTAssertEqual(http.requests.map { $0.url?.scheme }, ["https"], next)
        }
    }

    func testLikedSongsAndAlbumTracksDoNotFollowANextLinkToAnotherHost() async {
        let likedHTTP = QueueHTTPClient([playlistPage(next: "https://example.org/p?offset=1"), playlistPage(next: nil)])
        do {
            _ = try await makeClient(likedHTTP).currentUserSavedTracks(limit: 1)
            XCTFail("expected the foreign link to end the paging")
        } catch {}
        XCTAssertEqual(likedHTTP.requests.count, 1)

        let albumHTTP = QueueHTTPClient([playlistPage(next: "//example.org/p"), playlistPage(next: nil)])
        _ = try? await makeClient(albumHTTP).albumTracks(albumID: "a", market: nil, limit: 1, maxPages: 3)
        XCTAssertEqual(albumHTTP.requests.map { $0.url?.host }, ["api.spotify.com"])
    }

    func testAnArtistAlbumsNextURLToAnotherHostIsNeverSent() async {
        let http = QueueHTTPClient([playlistPage(next: nil)])
        do {
            _ = try await makeClient(http).artistAlbumsPage(id: "a", nextURL: URL(string: "https://example.org/p")!)
            XCTFail("expected the foreign link to be refused")
        } catch {}
        XCTAssertTrue(http.requests.isEmpty, "the token must not go to another host")
    }

    /// A response that keeps linking to new pages used to keep the playlist read going forever.
    func testPlaylistPagingWithoutACallerCapStopsAtTheLongestPaging() async throws {
        let cap = SpotifyAPIClient.longestPaging
        let http = QueueHTTPClient(
            (0..<(cap + 5)).map {
                playlistPage(next: "https://api.spotify.com/v1/me/playlists?offset=\($0 + 1)&limit=1", offset: $0)
            })
        _ = try await makeClient(http).currentUserPlaylists(limit: 1)
        XCTAssertEqual(http.requests.count, cap)
    }

    func testLikedSongsPagingWithoutACallerCapStopsAtTheLongestPaging() async throws {
        let cap = SpotifyAPIClient.longestPaging
        let http = QueueHTTPClient(
            (0..<(cap + 5)).map {
                playlistPage(next: "https://api.spotify.com/v1/me/tracks?offset=\($0 + 1)&limit=1", offset: $0)
            })
        _ = try await makeClient(http).currentUserSavedTracks(limit: 1, maxPages: nil)
        XCTAssertEqual(http.requests.count, cap)
    }
}
