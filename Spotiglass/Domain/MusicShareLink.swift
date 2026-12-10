import AppKit
import Foundation

/// The public web link of a song, album, playlist or artist, as Copy Link puts it on the clipboard
/// (#1067): `open.spotify.com` for Spotify, `music.apple.com` for Apple Music.
enum MusicShareLink: Equatable {
    case link(URL)
    /// Only in my own library (an upload, an Apple Music library playlist, a Spotify local file):
    /// nobody else can open it, so the menu item says so instead of copying.
    case libraryOnly

    var url: URL? {
        if case .link(let url) = self { return url }
        return nil
    }

    /// The link of the item `uri` names; `nil` for what has no link at all (Liked Songs, an
    /// unknown URI), where Copy Link is left out.
    ///
    /// `catalogID` finds the catalog copy of an Apple Music library item, which is what its link
    /// names; `storefront` is the country the link opens in.
    static func forURI(
        _ uri: String?,
        catalogID: (PinnedItemKind, String) -> String? = MusicShareLink.knownCatalogID(kind:libraryID:),
        storefront: () -> String = { MusicShareLink.storefront }
    ) -> MusicShareLink? {
        guard let uri = MusicPlayableURI.canonical(uri) else { return nil }
        let parts = uri.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 3 else { return nil }
        switch parts[0] {
        case "spotify":
            return spotify(parts)
        case AppleMusicItemMapping.uriScheme:
            return appleMusic(
                kind: parts[1], id: parts[2...].joined(separator: ":"), catalogID: catalogID, storefront: storefront)
        default:
            return nil
        }
    }

    /// The link of a whole playlist, album or artist shown as a tile, row or header.
    static func forPin(
        _ item: PinnedItem,
        service: MusicService = MusicServiceSelection.current,
        catalogID: (PinnedItemKind, String) -> String? = MusicShareLink.knownCatalogID(kind:libraryID:),
        storefront: () -> String = { MusicShareLink.storefront }
    ) -> MusicShareLink? {
        // Built from the pin's ID, not its `spotifyURI`: a playlist pin writes `spotify:` there
        // for an Apple Music playlist too.
        guard item.kind != .likedSongs, let id = PinnedItem.itemID(ofPinID: item.id) else { return nil }
        let scheme = service == .appleMusic ? AppleMusicItemMapping.uriScheme : "spotify"
        let kind = service == .appleMusic && item.kind == .track ? "song" : item.kind.rawValue
        let pinCatalogID: (PinnedItemKind, String) -> String? = { kind, libraryID in
            // A pin may already know its catalog copy (#487).
            item.aliasIDs?.lazy.compactMap(PinnedItem.itemID(ofPinID:))
                .first { !AppleMusicPinAliasRegistry.isLibraryID($0) } ?? catalogID(kind, libraryID)
        }
        return forURI("\(scheme):\(kind):\(id)", catalogID: pinCatalogID, storefront: storefront)
    }

    /// One link per line for every item that has one, in the order given; `nil` when none has.
    static func clipboardText(for links: [MusicShareLink?]) -> String? {
        let urls = links.compactMap { $0?.url?.absoluteString }
        return urls.isEmpty ? nil : urls.joined(separator: "\n")
    }

    static func copy(_ text: String, to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    // MARK: - Spotify

    private static let spotifyKinds: Set<String> = ["track", "album", "playlist", "artist", "episode", "show"]

    private static func spotify(_ parts: [String]) -> MusicShareLink? {
        // A file on this Mac (`spotify:local:…`) is in nobody else's Spotify.
        if parts[1] == "local" { return .libraryOnly }
        // The old form of a playlist: `spotify:user:<owner>:playlist:<id>`.
        if parts[1] == "user", parts.count == 5, parts[3] == "playlist" {
            return spotifyLink(kind: "playlist", id: parts[4])
        }
        guard parts.count == 3, spotifyKinds.contains(parts[1]) else { return nil }
        return spotifyLink(kind: parts[1], id: parts[2])
    }

    private static func spotifyLink(kind: String, id: String) -> MusicShareLink? {
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
            let url = URL(string: "https://open.spotify.com/\(kind)/\(id)")
        else { return nil }
        return .link(url)
    }

    // MARK: - Apple Music

    private static func appleMusic(
        kind: String,
        id: String,
        catalogID: (PinnedItemKind, String) -> String?,
        storefront: () -> String
    ) -> MusicShareLink? {
        let path: String
        let pinKind: PinnedItemKind?
        switch kind {
        case "song", "track":
            path = "song"
            pinKind = .track
        case "album":
            path = "album"
            pinKind = .album
        case "playlist":
            path = "playlist"
            pinKind = .playlist
        case "artist":
            path = "artist"
            pinKind = .artist
        case "music-video":
            path = "music-video"
            pinKind = nil
        default:
            return nil
        }
        guard !id.isEmpty else { return nil }
        var catalog = id
        if AppleMusicPinAliasRegistry.isLibraryID(id) {
            guard let pinKind, let found = catalogID(pinKind, id), !AppleMusicPinAliasRegistry.isLibraryID(found)
            else { return .libraryOnly }
            catalog = found
        }
        // A playlist someone shared or a personal mix has a dash in its ID (`pl.u-…`, `pl.pm-…`).
        guard catalog.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-_".contains($0)) }),
            let url = URL(string: "https://music.apple.com/\(storefront())/\(path)/\(catalog)")
        else { return nil }
        return .link(url)
    }

    /// The catalog copy the app already knows of a library item: a saved song's or artist's own
    /// catalog ID, or a saved album matched to its release (#487). A song in a library playlist
    /// or saved album is listed under a persistent ID alone; its release is the one the library
    /// read found for it.
    static func knownCatalogID(kind: PinnedItemKind, libraryID: String) -> String? {
        let alias = AppleMusicPinAliasRegistry.shared.aliases(
            ofPinID: PinnedItem.id(forKind: kind, spotifyID: libraryID)
        )
        .compactMap(PinnedItem.itemID(ofPinID:))
        .filter { !AppleMusicPinAliasRegistry.isLibraryID($0) }
        .min()
        guard alias == nil, kind == .track else { return alias }
        return AppleMusicContentRatings.shared.catalogReleaseID(ofSongID: libraryID)
    }

    private static let storefrontLock = NSLock()
    nonisolated(unsafe) private static var readStorefront: String?

    /// The Apple Music country links open in: the account's own once it was read, else the
    /// Mac's region.
    static var storefront: String {
        if let read = storefrontLock.withLock({ readStorefront }) { return read }
        return Locale.current.region?.identifier.lowercased() ?? "us"
    }

    /// Kept each time the account's storefront is read.
    static func remember(storefront code: String) {
        let code = code.lowercased()
        guard code.count == 2, code.allSatisfy(\.isASCII) else { return }
        storefrontLock.withLock { readStorefront = code }
    }
}
