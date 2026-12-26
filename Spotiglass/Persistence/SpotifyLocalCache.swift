import Foundation

struct CachedPlaylists: Codable, Equatable {
    let playlists: [MusicPlaylistSummary]
    let cachedAt: Date
}

struct CachedPlaylistTracks: Codable, Equatable {
    let playlistID: String
    let snapshotID: String
    let tracks: [MusicPlaylistTrackItem]
    let cachedAt: Date

    func isValid(forPlaylist playlistID: String, snapshotID: String, now: Date = Date(), maxAge: TimeInterval = 300)
        -> Bool
    {
        self.playlistID == playlistID && self.snapshotID == snapshotID && now.timeIntervalSince(cachedAt) <= maxAge
    }
}

private struct CachedGETResponsePayload: Codable, Equatable {
    let cachedAt: Date
    let ttlSeconds: TimeInterval
    let bodyBase64: String
}

enum SpotifyLocalCacheError: Error, Equatable {
    case applicationSupportUnavailable
}

/// Safe to use from several threads at once: the encoder and decoder are set up in `init` and not
/// changed after, each `encode` and `decode` call keeps its own state, and files are replaced as a
/// whole, so a read sees the old or the new one.
struct SpotifyLocalCache: Sendable {
    /// GET response files outlive their TTL so an offline or failing request can still show the
    /// last answer, but only this long after they were written (#381).
    static let getResponseRetention: TimeInterval = 7 * 24 * 60 * 60
    /// Past this size the least recently written GET responses are deleted first.
    static let maxGETResponseBytes: Int64 = 25 * 1024 * 1024

    struct CachedGETResponseRecord: Equatable {
        let data: Data
        let expiresAt: Date
        let isExpired: Bool
    }

    private let rootDirectory: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    /// The shared one, whose methods any thread may call; another instance promises that only
    /// without a delegate.
    private var fileManager: FileManager { .default }
    private let unknownPinKeys = UnknownJSONKeys()
    /// Which account's library this cache writes for: the clear count of its folder when it was
    /// opened. A library answer that arrives after the account's data was cleared (another
    /// account signed in meanwhile, #629) is dropped instead of written back under the new one.
    private let accountGeneration: UInt64

    init(rootDirectory: URL? = nil) throws {
        if let rootDirectory {
            self.rootDirectory = rootDirectory
        } else {
            guard
                let supportDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
                    .first
            else {
                throw SpotifyLocalCacheError.applicationSupportUnavailable
            }
            self.rootDirectory =
                supportDirectory
                .appendingPathComponent(AppMetadata.storageDirectoryName, isDirectory: true)
                .appendingPathComponent("SpotifyCache", isDirectory: true)
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
        accountGeneration = AccountDataClears.count(for: self.rootDirectory)
    }

    func savePlaylists(_ playlists: [MusicPlaylistSummary], cachedAt: Date = Date()) throws {
        guard isCurrentAccount else { return }
        try write(CachedPlaylists(playlists: playlists, cachedAt: cachedAt), to: playlistsURL)
    }

    /// Read saved playlists without a TTL filter; used to decide whether to skip a redundant `me/playlists` fetch on launch.
    func loadPlaylistsBundle(now: Date = Date()) throws -> (playlists: [MusicPlaylistSummary], age: TimeInterval)? {
        guard let cached: CachedPlaylists = try read(from: playlistsURL) else {
            return nil
        }
        return (cached.playlists, now.timeIntervalSince(cached.cachedAt))
    }

    func saveTracks(
        _ tracks: [MusicPlaylistTrackItem],
        playlistID: String,
        snapshotID: String,
        cachedAt: Date = Date()
    ) throws {
        guard isCurrentAccount else { return }
        try write(
            CachedPlaylistTracks(playlistID: playlistID, snapshotID: snapshotID, tracks: tracks, cachedAt: cachedAt),
            to: tracksURL(playlistID: playlistID)
        )
    }

    func loadTracks(
        playlistID: String,
        snapshotID: String,
        now: Date = Date(),
        maxAge: TimeInterval = 300
    ) throws -> [MusicPlaylistTrackItem]? {
        guard let cached: CachedPlaylistTracks = try read(from: tracksURL(playlistID: playlistID)),
            cached.isValid(forPlaylist: playlistID, snapshotID: snapshotID, now: now, maxAge: maxAge)
        else {
            return nil
        }
        return cached.tracks
    }

    /// Loads cached tracks without enforcing TTL; still validates `snapshotID`
    /// to avoid showing tracks from an old playlist revision.
    func loadTracksIgnoringAge(
        playlistID: String,
        snapshotID: String
    ) throws -> [MusicPlaylistTrackItem]? {
        guard let cached: CachedPlaylistTracks = try read(from: tracksURL(playlistID: playlistID)),
            cached.snapshotID == snapshotID
        else {
            return nil
        }
        return cached.tracks
    }

    func stageTracks(
        _ tracks: [MusicPlaylistTrackItem],
        playlistID: String,
        snapshotID: String,
        cachedAt: Date
    ) throws -> StagedCacheWrite {
        try stage(
            CachedPlaylistTracks(playlistID: playlistID, snapshotID: snapshotID, tracks: tracks, cachedAt: cachedAt),
            for: tracksURL(playlistID: playlistID)
        )
    }

    func invalidateTracks(playlistID: String) throws {
        try removeIfPresent(tracksURL(playlistID: playlistID))
    }

    func saveLibraryContinuationIndex(
        _ library: LibraryContinuationLibrary,
        cachedAt: Date = Date()
    ) throws {
        guard isCurrentAccount else { return }
        try write(
            LibraryContinuationCacheEntry(library: library, cachedAt: cachedAt),
            to: libraryContinuationURL
        )
    }

    func stageLibraryContinuationIndex(
        _ library: LibraryContinuationLibrary,
        cachedAt: Date
    ) throws -> StagedCacheWrite {
        try stage(
            LibraryContinuationCacheEntry(library: library, cachedAt: cachedAt),
            for: libraryContinuationURL
        )
    }

    func loadLibraryContinuationIndex() throws -> LibraryContinuationCacheEntry? {
        try read(from: libraryContinuationURL)
    }

    func invalidateLibraryContinuationIndex() throws {
        try removeIfPresent(libraryContinuationURL)
    }

    /// Persists a successful GET response body for `SpotifyGETResponseCache` (keyed by SHA256 hex `digest`).
    func saveGETResponse(digest: String, body: Data, ttl: TimeInterval, cachedAt: Date = Date()) throws {
        let payload = CachedGETResponsePayload(
            cachedAt: cachedAt,
            ttlSeconds: ttl,
            bodyBase64: body.base64EncodedString()
        )
        // A trim never deletes this file between checking it and deleting it.
        try DiskCacheTrim.write { try write(payload, to: getResponseURL(digest: digest)) }
    }

    func loadGETResponseRecord(
        digest: String,
        now: Date = Date(),
        allowExpired: Bool
    ) throws -> CachedGETResponseRecord? {
        guard let cached: CachedGETResponsePayload = try read(from: getResponseURL(digest: digest)) else {
            return nil
        }
        guard let data = Data(base64Encoded: cached.bodyBase64) else {
            return nil
        }
        let expiresAt = cached.cachedAt.addingTimeInterval(cached.ttlSeconds)
        let isExpired = expiresAt <= now
        guard allowExpired || !isExpired else {
            return nil
        }
        return CachedGETResponseRecord(data: data, expiresAt: expiresAt, isExpired: isExpired)
    }

    /// Deletes GET response files older than `retention` and, past `maxBytes`, the least recently
    /// written ones.
    func pruneGETResponses(
        now: Date = Date(),
        retention: TimeInterval = SpotifyLocalCache.getResponseRetention,
        maxBytes: Int64 = SpotifyLocalCache.maxGETResponseBytes
    ) {
        DiskCacheTrim.trim(
            directory: getResponsesDirectory,
            maxBytes: maxBytes,
            maxAge: retention,
            now: now,
            fileManager: fileManager
        )
    }

    /// Persist the per-account pinned-items list. The file lives under
    /// `pinned/<userID>.json` so multiple Spotify accounts on the same Mac
    /// keep their pins isolated.
    /// A field a newer build added to a pin is written back unchanged (#627).
    func savePinnedItems(_ items: [PinnedItem], userID: String) throws {
        let url = pinnedURL(userID: userID)
        let previous = fileManager.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
        let kept = unknownPinKeys.carryRows(
            from: previous,
            into: try encoder.encode(items),
            rowSchema: PinnedItem.jsonKeySchema,
            idKey: "id",
            encoder: encoder
        )
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try kept.data.write(to: url, options: [.atomic])
        let newlyKept = unknownPinKeys.namesToLog(kept.carried)
        if !newlyKept.isEmpty {
            SpotiglassLog.info(
                SpotiglassLog.pinning,
                "Pins in \(url.path) have fields this version doesn't read; kept them unchanged: \(newlyKept.joined(separator: ", "))."
            )
        }
    }

    func loadPinnedItems(userID: String) throws -> [PinnedItem] {
        try loadPinnedItemsRowByRow(userID: userID).items
    }

    /// One pin of a newer kind or a typo costs only that row (#597).
    func loadPinnedItemsRowByRow(userID: String) throws -> PinnedItemsLoad {
        let url = pinnedURL(userID: userID)
        guard fileManager.fileExists(atPath: url.path) else {
            return PinnedItemsLoad(items: [], fileURL: url)
        }
        let data = try Data(contentsOf: url)
        let rows = try decoder.decode([PinnedItemRow].self, from: data)
        var load = PinnedItemsLoad(items: [], fileURL: url)
        for (index, row) in rows.enumerated() {
            switch row.result {
            case .success(let item):
                load.items.append(item)
            case .failure(let error):
                load.unreadableRows.append("row \(index) skipped, \(UnreadableFileBackup.describe(error))")
            }
        }
        return load
    }

    func pinnedItemsFileURL(userID: String) -> URL? {
        pinnedURL(userID: userID)
    }

    func preservePinnedItemsFile(userID: String) throws -> UnreadableFileBackup.Copy? {
        let url = pinnedURL(userID: userID)
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        return try UnreadableFileBackup.keep(Data(contentsOf: url), of: url, fileManager: fileManager)
    }

    /// Clears account-bound library data while retaining public catalog GET
    /// responses and the separately persisted per-account pins.
    func clearPrivateAccountData() throws {
        // First, so an answer still on its way for the account being cleared can't be written
        // after its files are gone.
        AccountDataClears.increment(for: rootDirectory)
        try removeIfPresent(playlistsURL)
        try removeIfPresent(settingsURL)
        try removeIfPresent(libraryContinuationURL)
        let tracksDirectory = self.tracksDirectory
        if fileManager.fileExists(atPath: tracksDirectory.path) {
            try fileManager.removeItem(at: tracksDirectory)
        }
    }

    /// Whether no account data was cleared since this cache was opened.
    private var isCurrentAccount: Bool {
        AccountDataClears.count(for: rootDirectory) == accountGeneration
    }

    private var playlistsURL: URL {
        rootDirectory.appendingPathComponent("playlists.json")
    }

    private var settingsURL: URL {
        rootDirectory.appendingPathComponent("settings.json")
    }

    private var libraryContinuationURL: URL {
        rootDirectory.appendingPathComponent("library-continuation.json")
    }

    private var tracksDirectory: URL {
        rootDirectory.appendingPathComponent("tracks", isDirectory: true)
    }

    private var getResponsesDirectory: URL {
        rootDirectory.appendingPathComponent("get_responses", isDirectory: true)
    }

    private var pinnedDirectory: URL {
        rootDirectory.appendingPathComponent("pinned", isDirectory: true)
    }

    private func getResponseURL(digest: String) -> URL {
        getResponsesDirectory.appendingPathComponent("\(digest).json")
    }

    private func tracksURL(playlistID: String) -> URL {
        tracksDirectory.appendingPathComponent("\(playlistID.fileSafeCacheKey).json")
    }

    private func pinnedURL(userID: String) -> URL {
        pinnedDirectory.appendingPathComponent("\(userID.fileSafeCacheKey).json")
    }

    private func write<Value: Encodable>(_ value: Value, to url: URL) throws {
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try encoder.encode(value)
        try data.write(to: url, options: [.atomic])
    }

    /// Encodes `value` into a temporary folder on the same volume, so `commit` only has to rename
    /// the file. The account is checked there, after the encoding: a clear meanwhile wins (#629).
    private func stage<Value: Encodable>(_ value: Value, for url: URL) throws -> StagedCacheWrite {
        try fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        let folder = try fileManager.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: rootDirectory, create: true)
        let staged = folder.appendingPathComponent(url.lastPathComponent)
        let discard: @Sendable () -> Void = {
            // try?: a leftover in the system's temporary folder is macOS's to delete.
            try? FileManager.default.removeItem(at: folder)
        }
        do {
            try encoder.encode(value).write(to: staged)
        } catch {
            discard()
            throw error
        }
        return StagedCacheWrite(
            commit: {
                defer { discard() }
                guard isCurrentAccount else { return }
                try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                guard rename(staged.path, url.path) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            },
            discard: discard
        )
    }

    private func read<Value: Decodable>(from url: URL) throws -> Value? {
        guard fileManager.fileExists(atPath: url.path) else {
            return nil
        }
        let data = try Data(contentsOf: url)
        return try decoder.decode(Value.self, from: data)
    }

    private func removeIfPresent(_ url: URL) throws {
        guard fileManager.fileExists(atPath: url.path) else {
            return
        }
        try fileManager.removeItem(at: url)
    }
}

/// One element of a pins file, read on its own so a bad row doesn't fail the list.
private struct PinnedItemRow: Decodable {
    let result: Result<PinnedItem, Error>

    init(from decoder: Decoder) throws {
        result = Result { try PinnedItem(from: decoder) }
    }
}

extension String {
    fileprivate var fileSafeCacheKey: String {
        unicodeScalars.map { scalar in
            CharacterSet.alphanumerics.contains(scalar) ? String(scalar) : "_"
        }.joined()
    }
}

/// How often each cache folder's account data was cleared in this run of the app.
private enum AccountDataClears {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var counts: [String: UInt64] = [:]

    static func count(for root: URL) -> UInt64 {
        lock.withLock { counts[root.standardizedFileURL.path, default: 0] }
    }

    static func increment(for root: URL) {
        lock.withLock { counts[root.standardizedFileURL.path, default: 0] &+= 1 }
    }
}
