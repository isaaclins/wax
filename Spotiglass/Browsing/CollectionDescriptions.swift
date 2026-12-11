import Foundation

/// The descriptions of the playlists and album notes the pages have shown (#1178), as plain text
/// by playlist or album ID. Observed only by the header line that shows them, so an answer
/// arriving doesn't draw the page and its song list again (#797).
///
/// A page shows the text it showed last time at once and reads it again as it opens (unless its
/// listing already gave it), so an edit made elsewhere shows on the next open without the header
/// moving on every open. A page whose text came with the playlist list takes the text a refresh
/// of that list brings while it is open (#1183).
@MainActor
final class CollectionDescriptions: ObservableObject {
    /// How many pages' texts are kept for the session: far more than anyone goes back through.
    static let capacity = 200

    @Published private(set) var texts: LRUDictionary<String, String>
    /// The pages a text was set for, also when it was none: a refreshed listing updates these.
    private var shown: LRUDictionary<String, Bool>

    init(capacity: Int = CollectionDescriptions.capacity) {
        texts = LRUDictionary(capacity: capacity)
        shown = LRUDictionary(capacity: capacity)
    }

    func text(for id: String) -> String? {
        texts.peek(id)
    }

    /// The text the service gave, made plain; none removes what was shown.
    func set(_ raw: String?, for id: String) {
        shown.setValue(true, forKey: id)
        let text = CollectionDescriptionText.plain(raw)
        guard texts.peek(id) != text else { return }
        if let text {
            texts.setValue(text, forKey: id)
        } else {
            texts.removeValue(forKey: id)
        }
    }

    /// A refreshed listing's descriptions, for the pages that showed one of these playlists: an
    /// edited or deleted description shows on a page that is open (#1183). Playlists listed
    /// without a description (`nil`, unknown) are left as they are.
    func refresh(listed playlists: [MusicPlaylistSummary]) {
        for playlist in playlists {
            guard let description = playlist.description, shown.peek(playlist.id) != nil else { continue }
            set(description, for: playlist.id)
        }
    }

    func removeAll() {
        shown = LRUDictionary(capacity: shown.capacity)
        guard !texts.isEmpty else { return }
        texts = LRUDictionary(capacity: texts.capacity)
    }
}

extension PlaylistBrowserViewModel {
    /// The playlist an empty page is for, whose description it shows (#1178): only the page of
    /// an empty playlist opened from the sidebar. An album opened from a playlist keeps the
    /// sidebar on that playlist, so the sidebar alone can't tell.
    func playlistShownEmpty(_ text: LocalizedText) -> PlaylistRowViewModel? {
        guard text.string == SpotiglassL10n.string("browser.noTracks.emptyPlaylist"),
            case .sidebar(.playlist(let id))? = currentNavigationTarget,
            let summary = playlistsByID[id] ?? knownPlaylistSummariesByID[id]
        else { return nil }
        return PlaylistRowViewModel(summary)
    }

    /// Reads the description of the playlist or the notes of the album the page shows (#1178).
    /// Liked Songs is the app's own list and has none. A read that fails keeps what the page
    /// shows, and the next open tries again.
    func loadDescription(for playlist: PlaylistRowViewModel) async {
        let id = playlist.id
        guard !id.isEmpty, id != SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID else { return }
        // Listed with it (Spotify's sidebar, Home and search): no request of its own. The list is
        // read again on a refresh, which brings an edit made elsewhere; the latest list's text
        // wins over the one the page was built with, which may be from before it (#1183).
        let latest = playlist.isAlbumDetail ? nil : (playlistsByID[id] ?? knownPlaylistSummariesByID[id])?.description
        if let listed = latest ?? playlist.listedDescription {
            collectionDescriptions.set(listed, for: id)
            return
        }
        let raw: String?
        do {
            raw =
                playlist.isAlbumDetail
                ? try await api.albumNotes(albumID: id)
                : try await api.playlistDescription(playlistID: id)
        } catch {
            guard !Task.isCancelled else { return }
            SpotiglassLog.info(
                .browsing, "Reading a page's description failed: \(SpotiglassLog.describe(error))")
            return
        }
        // The page closed, or the account went, while it was read.
        guard !Task.isCancelled else { return }
        collectionDescriptions.set(raw, for: id)
    }
}
