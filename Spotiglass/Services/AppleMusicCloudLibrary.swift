import Foundation
import MusicKit

/// A song as the Apple Music API names it in a playlist's track list.
struct AppleMusicCloudSong: Equatable, Sendable {
    enum Kind: String, Sendable {
        case catalog = "songs"
        case library = "library-songs"
    }

    let id: String
    let kind: Kind
}

/// The two ratings Apple Music has. Love is what the Music app calls Favorite.
enum AppleMusicRating: Int, Sendable {
    case love = 1
    case dislike = -1
}

/// One editable playlist in the user's iCloud Music Library.
struct AppleMusicCloudPlaylist: Equatable, Sendable {
    let id: String
    let name: String
}

/// A playlist in the user's iCloud Music Library with the description its owner wrote, as the
/// Apple Music API lists it (`attributes.description`, #1178). The library on this Mac may not
/// carry the description at all.
struct AppleMusicCloudPlaylistText: Equatable, Sendable {
    let id: String
    let name: String
    let description: String?
}

/// The cloud library ID a playlist this Mac lists under the Music app's own ID was found under
/// by its name, for reading its description again (#1178). The most recent ones only, kept
/// with the account's pending edits (``AppleMusicPendingLibraryEdits``), so a sign-out or
/// another Apple Account forgets them (#1181).
///
/// A playlist no cloud playlist could be matched to by its name (another one shares it, or
/// none has it) is remembered as a miss for ``missLifetime`` under that name, so opening it
/// again doesn't read every playlist in the library again for nothing (#1183). A rename looks
/// again at once.
final class AppleMusicDescriptionCloudIDs: @unchecked Sendable {
    static let maxEntries = 500
    static let missLifetime: TimeInterval = 60 * 60

    private enum Entry {
        case match(String)
        case miss(name: String, until: Date)
    }

    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var entries = LRUDictionary<String, Entry>(capacity: AppleMusicDescriptionCloudIDs.maxEntries)

    init(now: @escaping @Sendable () -> Date = Date.init) {
        self.now = now
    }

    func cloudID(for playlistID: String) -> String? {
        lock.withLock {
            guard case .match(let cloudID) = entries.value(forKey: playlistID) else { return nil }
            return cloudID
        }
    }

    func remember(_ cloudID: String, for playlistID: String) {
        lock.withLock { entries.setValue(.match(cloudID), forKey: playlistID) }
    }

    func forget(_ playlistID: String) {
        lock.withLock { entries.removeValue(forKey: playlistID) }
    }

    /// Forgets the playlist's match only while it is still `cloudID`: a newer one stays (#1181).
    func forget(_ playlistID: String, ifStill cloudID: String) {
        lock.withLock {
            guard case .match(cloudID) = entries.peek(playlistID) else { return }
            entries.removeValue(forKey: playlistID)
        }
    }

    func forgetAll() {
        lock.withLock { entries = LRUDictionary(capacity: Self.maxEntries) }
    }

    /// No cloud playlist matched this one under `name`.
    func rememberMiss(for playlistID: String, name: String) {
        lock.withLock {
            entries.setValue(.miss(name: name, until: now() + Self.missLifetime), forKey: playlistID)
        }
    }

    /// Whether matching this playlist under `name` missed a short while ago.
    func isRecentMiss(_ playlistID: String, name: String) -> Bool {
        lock.withLock {
            guard case .miss(let missedName, let until) = entries.peek(playlistID) else { return false }
            return missedName == name && until > now()
        }
    }
}

/// The library edits the Apple Music API offers. `MusicDataRequestCloudLibrary` is the live one.
protocol AppleMusicCloudLibrary: Sendable {
    func addToLibrary(songCatalogIDs: [String], albumCatalogIDs: [String]) async throws
    /// Creates a playlist with these songs in one request and returns its cloud library ID
    /// (`p.…`). One request, so a failure leaves no empty playlist behind.
    func createPlaylist(name: String, songs: [AppleMusicCloudSong]) async throws -> String
    func addToPlaylist(cloudPlaylistID: String, songs: [AppleMusicCloudSong]) async throws
    /// `nil` clears the rating.
    func setRating(_ rating: AppleMusicRating?, songID: String, isLibraryID: Bool) async throws
    /// Every playlist the user can edit, with its cloud library ID.
    func editablePlaylists() async throws -> [AppleMusicCloudPlaylist]
    /// A playlist's songs, read `maxPages` pages of ``AppleMusicCloudRequests/playlistTracksPageSize``
    /// at most. When more pages follow the first, `afterFirstPage` gets its songs before they are
    /// read.
    func playlistTracks(
        cloudPlaylistID: String, maxPages: Int, afterFirstPage: ([Song]) async throws -> Void
    ) async throws -> [Song]
    /// Every playlist in the user's iCloud Music Library with its description (#1178).
    func playlistTexts() async throws -> [AppleMusicCloudPlaylistText]
    /// One of them by its cloud library ID (`p.…`); `nil` when the library has none with it.
    func playlistText(cloudPlaylistID: String) async throws -> AppleMusicCloudPlaylistText?
    /// The cloud library IDs of the playlists the user can't edit, Favourite Songs among them
    /// (#1268). Those the user wrote no description for come first.
    func readOnlyPlaylistIDs() async throws -> [String]
    /// Which of these songs the user loved (liked). `libraryIDs` are cloud library IDs
    /// (`i.…`, `a.…`), `catalogIDs` catalog IDs; the answer holds IDs from either list.
    func lovedSongIDs(libraryIDs: [String], catalogIDs: [String]) async throws -> Set<String>
}

extension AppleMusicCloudLibrary {
    func playlistTracks(cloudPlaylistID: String, maxPages: Int) async throws -> [Song] {
        try await playlistTracks(cloudPlaylistID: cloudPlaylistID, maxPages: maxPages) { _ in }
    }

    /// All of a playlist's songs.
    func playlistTracks(cloudPlaylistID: String) async throws -> [Song] {
        try await playlistTracks(
            cloudPlaylistID: cloudPlaylistID, maxPages: MusicDataRequestCloudLibrary.maxPlaylistTrackPages)
    }
}

/// The Apple Music API through `MusicDataRequest`, which signs each request with the developer
/// token and the user token by itself. Requests are built by `AppleMusicCloudRequests` and sent
/// through `send`, so tests check them without a network.
struct MusicDataRequestCloudLibrary: AppleMusicCloudLibrary {
    typealias Send = @Sendable (URLRequest) async throws -> Data

    /// Upper bound for pages of library playlists, 100 each; only stops a runaway.
    static let maxPlaylistPages = 50
    /// Upper bound for pages of a playlist's songs, 100 each: Favourite Songs can be as long as
    /// Liked Songs (`AppleMusicBrowsingProvider.maxLibrarySongs`); only stops a runaway.
    static let maxPlaylistTrackPages = 100

    let send: Send

    init(send: @escaping Send = MusicDataRequestCloudLibrary.musicDataRequest) {
        self.send = send
    }

    @Sendable static func musicDataRequest(_ request: URLRequest) async throws -> Data {
        do {
            return try await MusicKitContentSource.logged(
                "API \(request.httpMethod ?? "GET") \(request.url?.absoluteString ?? "")"
            ) {
                try await MusicDataRequest(urlRequest: request).response().data
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if let dataError = error as? MusicDataRequest.Error, dataError.status == 404 {
                throw AppleMusicLibraryEditError.notFound
            }
            throw AppleMusicLibraryEditError.requestFailed
        }
    }

    func addToLibrary(songCatalogIDs: [String], albumCatalogIDs: [String]) async throws {
        guard let request = AppleMusicCloudRequests.addToLibrary(songs: songCatalogIDs, albums: albumCatalogIDs) else {
            return
        }
        _ = try await send(request)
    }

    func createPlaylist(name: String, songs: [AppleMusicCloudSong]) async throws -> String {
        let data = try await send(AppleMusicCloudRequests.createPlaylist(name: name, songs: songs))
        guard let id = try JSONDecoder().decode(ResourceList.self, from: data).data.first?.id else {
            throw AppleMusicLibraryEditError.requestFailed
        }
        return id
    }

    func addToPlaylist(cloudPlaylistID: String, songs: [AppleMusicCloudSong]) async throws {
        guard !songs.isEmpty else { return }
        _ = try await send(AppleMusicCloudRequests.addToPlaylist(cloudPlaylistID: cloudPlaylistID, songs: songs))
    }

    func setRating(_ rating: AppleMusicRating?, songID: String, isLibraryID: Bool) async throws {
        _ = try await send(AppleMusicCloudRequests.rating(rating, songID: songID, isLibraryID: isLibraryID))
    }

    func editablePlaylists() async throws -> [AppleMusicCloudPlaylist] {
        var playlists: [AppleMusicCloudPlaylist] = []
        var next: String? = AppleMusicCloudRequests.libraryPlaylistsPath
        var pages = 0
        while let path = next, pages < Self.maxPlaylistPages {
            try Task.checkCancellation()
            let page = try JSONDecoder().decode(
                ResourceList.self, from: try await send(try Self.pageRequest(path)))
            playlists += page.data.compactMap { resource in
                guard resource.attributes?.canEdit == true, let name = resource.attributes?.name else { return nil }
                return AppleMusicCloudPlaylist(id: resource.id, name: name)
            }
            next = page.next
            pages += 1
        }
        return playlists
    }

    func playlistTexts() async throws -> [AppleMusicCloudPlaylistText] {
        var playlists: [AppleMusicCloudPlaylistText] = []
        var next: String? = AppleMusicCloudRequests.libraryPlaylistsPath
        var pages = 0
        while let path = next, pages < Self.maxPlaylistPages {
            try Task.checkCancellation()
            let page = try JSONDecoder().decode(
                ResourceList.self, from: try await send(try Self.pageRequest(path)))
            playlists += page.data.compactMap(Self.text(of:))
            next = page.next
            pages += 1
        }
        return playlists
    }

    func readOnlyPlaylistIDs() async throws -> [String] {
        var playlists: [ResourceList.Resource] = []
        var next: String? = AppleMusicCloudRequests.libraryPlaylistsPath
        var pages = 0
        while let path = next, pages < Self.maxPlaylistPages {
            try Task.checkCancellation()
            let page = try JSONDecoder().decode(
                ResourceList.self, from: try await send(try Self.pageRequest(path)))
            playlists += page.data.filter { $0.attributes?.canEdit == false }
            next = page.next
            pages += 1
        }
        // Favourite Songs has no description of its own, unlike Apple's mixes.
        return playlists.filter { $0.attributes?.description == nil }.map(\.id)
            + playlists.filter { $0.attributes?.description != nil }.map(\.id)
    }

    /// How many ratings requests run at once. One takes about half a second, and the first page of
    /// Liked Songs waits for four of them while Favourite Songs has to be found (#1291).
    static let ratingReadsAtOnce = 4

    func lovedSongIDs(libraryIDs: [String], catalogIDs: [String]) async throws -> Set<String> {
        var requests: [URLRequest] = []
        for (ids, isLibrary) in [(libraryIDs, true), (catalogIDs, false)] {
            for start in stride(from: 0, to: ids.count, by: AppleMusicCloudRequests.maxRatingIDs) {
                let batch = Array(ids[start..<min(start + AppleMusicCloudRequests.maxRatingIDs, ids.count)])
                requests.append(AppleMusicCloudRequests.ratings(songIDs: batch, isLibraryID: isLibrary))
            }
        }
        return try await withThrowingTaskGroup(of: [String].self) { group in
            var waiting = requests.makeIterator()
            for _ in 0..<Self.ratingReadsAtOnce {
                guard let request = waiting.next() else { break }
                group.addTask { try await lovedIDs(request) }
            }
            var loved = Set<String>()
            while let ids = try await group.next() {
                loved.formUnion(ids)
                if let request = waiting.next() { group.addTask { try await lovedIDs(request) } }
            }
            return loved
        }
    }

    private func lovedIDs(_ request: URLRequest) async throws -> [String] {
        try Task.checkCancellation()
        let data: Data
        do {
            data = try await send(request)
        } catch AppleMusicLibraryEditError.notFound {
            SpotiglassLog.debug(.api, "Apple Music ratings read: 404, read as none of them rated")
            return []
        }
        return try JSONDecoder().decode(RatingList.self, from: data).data
            .filter { $0.attributes?.value == AppleMusicRating.love.rawValue }.map(\.id)
    }

    func playlistText(cloudPlaylistID: String) async throws -> AppleMusicCloudPlaylistText? {
        let data: Data
        do {
            data = try await send(try Self.pageRequest(AppleMusicCloudRequests.playlistPath(cloudPlaylistID)))
        } catch AppleMusicLibraryEditError.notFound {
            // Deleted since it was matched, or never in this library: it has no text to show.
            SpotiglassLog.debug(.api, "Apple Music playlist read: 404, read as no such playlist")
            return nil
        }
        return try JSONDecoder().decode(ResourceList.self, from: data).data.first.flatMap(Self.text(of:))
    }

    private static func text(of resource: ResourceList.Resource) -> AppleMusicCloudPlaylistText? {
        guard let attributes = resource.attributes, let name = attributes.name else { return nil }
        let text = [attributes.description?.standard, attributes.description?.short].lazy.compactMap { $0 }
            .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return AppleMusicCloudPlaylistText(id: resource.id, name: name, description: text)
    }

    func playlistTracks(
        cloudPlaylistID: String, maxPages: Int, afterFirstPage: ([Song]) async throws -> Void
    ) async throws -> [Song] {
        let maxPages = min(maxPages, Self.maxPlaylistTrackPages)
        var songs: [Song] = []
        var next: String? = AppleMusicCloudRequests.playlistTracksPath(cloudPlaylistID)
        var pages = 0
        while let path = next, pages < maxPages {
            try Task.checkCancellation()
            let data: Data
            do {
                data = try await send(try Self.pageRequest(path))
            } catch AppleMusicLibraryEditError.notFound where pages == 0 {
                // A new, empty playlist answers 404 for its tracks. Any other failure is a
                // failure: a timeout or a 5xx must not read as an empty playlist (#595).
                SpotiglassLog.debug(
                    .api, "Apple Music playlist tracks: 404 on the first page, read as a new empty playlist")
                return []
            }
            let page = try JSONDecoder().decode(SongPage.self, from: data)
            songs += page.data
            next = page.next
            pages += 1
            if pages == 1, next != nil, maxPages > 1 {
                try await afterFirstPage(songs)
            }
        }
        return songs
    }

    /// A page's request; a `next` off the API's host fails like any other failed request here.
    private static func pageRequest(_ path: String) throws -> URLRequest {
        do {
            return try AppleMusicCloudRequests.get(path)
        } catch {
            throw AppleMusicLibraryEditError.requestFailed
        }
    }

    private struct ResourceList: Decodable {
        struct Resource: Decodable {
            struct Attributes: Decodable {
                struct Description: Decodable {
                    let standard: String?
                    let short: String?
                }

                let name: String?
                let canEdit: Bool?
                let description: Description?
            }

            let id: String
            let attributes: Attributes?
        }

        let data: [Resource]
        let next: String?
    }

    private struct RatingList: Decodable {
        struct Rating: Decodable {
            struct Attributes: Decodable {
                let value: Int?
            }

            let id: String
            let attributes: Attributes?
        }

        let data: [Rating]
    }

    private struct SongPage: Decodable {
        let data: [Song]
        let next: String?
    }
}

/// The Apple Music API requests behind library edits, as plain `URLRequest`s.
enum AppleMusicCloudRequests {
    static let baseURL = URL(string: "https://api.music.apple.com")!
    static let libraryPlaylistsPath = "/v1/me/library/playlists?limit=100"

    static func playlistPath(_ cloudPlaylistID: String) -> String {
        "/v1/me/library/playlists/\(pathComponent(cloudPlaylistID))"
    }

    /// Songs per page of a playlist's songs, the most the API gives.
    static let playlistTracksPageSize = 100

    static func playlistTracksPath(_ cloudPlaylistID: String) -> String {
        "/v1/me/library/playlists/\(pathComponent(cloudPlaylistID))/tracks?limit=\(playlistTracksPageSize)"
    }

    /// `POST /v1/me/library?ids[songs]=…&ids[albums]=…`; `nil` when there is nothing to add.
    static func addToLibrary(songs: [String], albums: [String]) -> URLRequest? {
        guard !songs.isEmpty || !albums.isEmpty else { return nil }
        var components = URLComponents(
            url: baseURL.appendingPathComponent("/v1/me/library"), resolvingAgainstBaseURL: false)!
        var items: [URLQueryItem] = []
        if !songs.isEmpty { items.append(URLQueryItem(name: "ids[songs]", value: songs.joined(separator: ","))) }
        if !albums.isEmpty { items.append(URLQueryItem(name: "ids[albums]", value: albums.joined(separator: ","))) }
        components.queryItems = items
        return request(components.url!, method: "POST")
    }

    /// The songs go into the same request (`relationships.tracks`), so the playlist is created
    /// with them or not at all.
    static func createPlaylist(name: String, songs: [AppleMusicCloudSong] = []) -> URLRequest {
        var body: [String: Any] = ["attributes": ["name": name, "description": ""]]
        if !songs.isEmpty {
            body["relationships"] = ["tracks": ["data": songs.map { ["id": $0.id, "type": $0.kind.rawValue] }]]
        }
        return request(baseURL.appendingPathComponent("/v1/me/library/playlists"), method: "POST", json: body)
    }

    static func addToPlaylist(cloudPlaylistID: String, songs: [AppleMusicCloudSong]) -> URLRequest {
        let body: [String: Any] = ["data": songs.map { ["id": $0.id, "type": $0.kind.rawValue] }]
        return request(
            baseURL.appendingPathComponent("/v1/me/library/playlists/\(pathComponent(cloudPlaylistID))/tracks"),
            method: "POST",
            json: body
        )
    }

    /// The most songs one ratings read asks about.
    static let maxRatingIDs = 25

    /// `GET /v1/me/ratings/{library-songs|songs}?ids=…`: the ratings these songs have.
    static func ratings(songIDs: [String], isLibraryID: Bool) -> URLRequest {
        var components = URLComponents(
            url: baseURL.appendingPathComponent("/v1/me/ratings/\(isLibraryID ? "library-songs" : "songs")"),
            resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "ids", value: songIDs.joined(separator: ","))]
        return request(components.url!, method: "GET")
    }

    /// `PUT` sets a rating, `DELETE` clears it.
    static func rating(_ rating: AppleMusicRating?, songID: String, isLibraryID: Bool) -> URLRequest {
        let url = baseURL.appendingPathComponent(
            "/v1/me/ratings/\(isLibraryID ? "library-songs" : "songs")/\(pathComponent(songID))"
        )
        guard let rating else { return request(url, method: "DELETE") }
        return request(url, method: "PUT", json: ["type": "rating", "attributes": ["value": rating.rawValue]])
    }

    /// A `GET` for a path the API returned (`next`) or built above. `MusicDataRequest` signs it
    /// with the user's tokens, so a `next` that resolves anywhere but `https://api.music.apple.com`
    /// (an absolute or `//host` link) is refused with a logged error instead of sent (#601).
    static func get(_ path: String) throws -> URLRequest {
        guard let url = URL(string: path, relativeTo: baseURL)?.absoluteURL, isOnAPIHost(url) else {
            SpotiglassLog.error(
                .api, "Apple Music sent a next-page link off \(baseURL.host ?? "its API"); not followed")
            throw ForeignHostError()
        }
        return request(url, method: "GET")
    }

    /// A link the Apple Music API returned that points away from its own host.
    struct ForeignHostError: Error {}

    static func isOnAPIHost(_ url: URL) -> Bool {
        url.scheme?.lowercased() == baseURL.scheme && url.host?.lowercased() == baseURL.host && url.port == nil
            && url.user == nil
    }

    static func pathComponent(_ id: String) -> String {
        id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: ".-_"))) ?? id
    }

    private static func request(_ url: URL, method: String, json: [String: Any]? = nil) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
        }
        return request
    }
}
