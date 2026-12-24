import Foundation

enum SidebarSelection: Hashable {
    case home
    /// Dedicated full-window catalog search surface (sidebar row above Home).
    case search
    case likedSongs
    case playlist(String)
    /// Pinned-area row identified by ``PinnedItem.id``. The browser view
    /// routes the click through ``PinnedItemsStore`` to dispatch the right
    /// detail loader (or playback for pinned tracks).
    case pinnedItem(String)

    /// The playlist this row opens: its own row under Playlists, or its pin.
    var playlistID: String? {
        switch self {
        case .playlist(let id): return id
        case .pinnedItem(let pinID) where PinnedItem.kind(ofPinID: pinID) == .playlist:
            return PinnedItem.itemID(ofPinID: pinID)
        case .home, .search, .likedSongs, .pinnedItem: return nil
        }
    }

    /// The row its page belongs to once this pin is removed: a playlist's own row, or none for an
    /// album or artist. A song's pin opens no page, so nothing changes for the page on screen.
    var rowWithoutPin: SidebarSelection? {
        guard case .pinnedItem(let pinID) = self else { return self }
        switch PinnedItem.kind(ofPinID: pinID) {
        case .playlist: return playlistID.map(SidebarSelection.playlist)
        case .album, .artist: return nil
        case .track, .likedSongs, nil: return self
        }
    }
}

enum BrowserNavigationTarget: Equatable {
    case sidebar(SidebarSelection)
    case artist(String)
    case album(id: String, title: String, subtitle: String, artworkURL: URL?)
}

/// A place Back can go to, and the sidebar row that was selected on it.
struct BackNavigationEntry {
    let target: BrowserNavigationTarget
    var row: SidebarSelection?
}

/// Logical drill-in path shown in the window toolbar (separate from ``backNavigationStack``).
struct BrowserBreadcrumb: Equatable, Identifiable {
    enum Kind: Equatable {
        case search
        case likedSongs
        case playlist(id: String)
        case artist(id: String)
        case album(id: String, title: String, subtitle: String, artworkURL: URL?)
    }

    let id: UUID
    let label: String
    let systemImage: String
    let kind: Kind
    /// Set when ``label`` is the app's own fallback ("Playlist", "Artist") rather than a name
    /// the service sent, so it reads in the current language and a real playlist called
    /// "Playlist" keeps its name (#548).
    var fallbackKey: String?
}

enum BrowserNavigationOrigin {
    /// New navigation started from sidebar, palette, pins, or lyrics overlay — replaces the trail root.
    case reset
    /// In-page drill-in (track artist tap, album card, related artist) — appends one segment.
    case extend
    /// Replay navigation without mutating ``breadcrumbPath`` (back button, crumb tap, refresh-in-place).
    case backStackReplay
}

enum PlaylistRefreshTrigger {
    case automatic
    case userInitiated
}
