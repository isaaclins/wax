import Foundation

/// Sidebar selection and pinned-item activation extracted from ``PlaylistBrowserView`` for isolated unit tests.
@MainActor
enum PlaylistBrowserSidebarSelectionHandling {
    enum SelectionChangeAction: Equatable {
        case none
        case activatePinned(PinnedItem)
        case selectSidebar(SidebarSelection?)
    }

    /// What a newly selected row opens. That happens a moment after the row is selected, so a row
    /// picked in `sidebar`'s list since is the later choice, and this one opens nothing (#1341).
    /// The same goes for no row, which a pinned artist selects while its page loads (#1434).
    /// Nor does the row selected again after a pinned song: its page is on screen, or an album
    /// opened over it (#1367).
    static func selectionChangeAction(
        oldValue: SidebarSelection?,
        newValue: SidebarSelection?,
        pinnedItems: [PinnedItem],
        sidebar: BrowserSidebarState
    ) -> SelectionChangeAction {
        guard oldValue != newValue else { return .none }
        guard sidebar.isStillSelected(newValue) else { return .none }
        guard !sidebar.isBackOnPageRow else { return .none }
        if case .pinnedItem(let id) = newValue,
            let item = pinnedItems.first(where: { $0.id == id })
        {
            return .activatePinned(item)
        }
        if case .pinnedItem = newValue {
            return .selectSidebar(newValue)
        }
        return .selectSidebar(newValue)
    }

    /// A click on a sidebar row that is already highlighted. The list reports no change then, so
    /// a page opened from that row (an album from Home, an artist from a playlist) stayed on
    /// screen. Like Spotify's Home, the click goes back to the row's own page (#1056). A click
    /// that changes the highlight goes through ``selectionChangeAction(oldValue:newValue:pinnedItems:sidebar:)``
    /// instead, and a row whose page is already showing does nothing.
    static func clickAction(
        clicked: SidebarSelection,
        currentSelection: SidebarSelection?,
        currentTarget: BrowserNavigationTarget?,
        pinnedItems: [PinnedItem]
    ) -> SelectionChangeAction {
        guard clicked == currentSelection else { return .none }
        guard case .pinnedItem(let id) = clicked else {
            return currentTarget == .sidebar(clicked) ? .none : .selectSidebar(clicked)
        }
        guard let item = pinnedItems.first(where: { $0.id == id }), !item.isStale,
            let page = pinnedPage(of: item)
        else { return .none }
        return page.matches(currentTarget) ? .none : .activatePinned(item)
    }

    /// The page a pin opens, or nil for a pinned song (a click plays it; clicking again must not
    /// start it over).
    private static func pinnedPage(of item: PinnedItem) -> PinnedPage? {
        switch item.kind {
        case .playlist: return item.spotifyID.map { .sidebar(.playlist($0)) }
        case .likedSongs: return .sidebar(.likedSongs)
        case .artist: return item.spotifyID.map(PinnedPage.artist)
        case .album: return item.spotifyID.map(PinnedPage.album)
        case .track: return nil
        }
    }

    private enum PinnedPage {
        case sidebar(SidebarSelection)
        case artist(String)
        case album(String)

        func matches(_ target: BrowserNavigationTarget?) -> Bool {
            switch (self, target) {
            case (.sidebar(let selection), .sidebar(let current)): return selection == current
            case (.artist(let id), .artist(let current)): return id == current
            case (.album(let id), .album(let current, _, _, _)): return id == current
            default: return false
            }
        }
    }

    static func lastNonPinnedSelection(
        afterSelecting newValue: SidebarSelection?
    ) -> SidebarSelection? {
        switch newValue {
        case .pinnedItem:
            return nil
        default:
            return newValue
        }
    }

    struct ActivationCallbacks {
        var setSidebarSelection: (SidebarSelection?) -> Void
        /// Selects the row of the page on screen again, for a pin that opens no page.
        var goBackToPageRow: () -> Void
        var selectSidebarPlaylist: (MusicPlaylistSummary) async -> Void
        var selectArtist: (String, BrowserNavigationOrigin, String?) async -> Void
        var selectAlbum: (String, String, String, URL?, BrowserNavigationOrigin) async -> Void
        var playURI: (String) async -> Void
        var markStale: (String, Bool) -> Void
        var detailState: () -> BrowsingLoadState<BrowsingDetailContent>
        /// A playlist that left this Mac with the library (Sync Library off): its pin stays where
        /// it is instead of opening an error page (#1016).
        var playlistIsAwayFromThisMac: (String) -> Bool = { _ in false }
        /// Whether another row or page was chosen since the pin was, see ``hasMovedOn(from:in:)``.
        var hasMovedOn: () -> Bool = { false }
    }

    /// Whether the user chose another row or page while `pin` was opening. Its page can load for
    /// a while, and the end of that load must not bring the pin back (#1360).
    static func hasMovedOn(from pin: PinnedItem, in browser: PlaylistBrowserViewModel) -> Bool {
        // The list's row, which a pick on its way to the selection has already.
        let row = browser.navigation.sidebar.listSelection
        // A pinned song opens no page.
        guard let page = pinnedPage(of: pin) else { return row != .pinnedItem(pin.id) }
        // An album opened meanwhile leaves the sidebar on the pin's row.
        guard page.matches(browser.currentNavigationTarget) else { return true }
        switch row {
        case .pinnedItem(pin.id): return false
        // An artist's page selects no row while it loads.
        case nil: return pin.kind != .artist
        // The page's own row under Playlists.
        case .some(let row): return !page.matches(.sidebar(row))
        }
    }

    /// Whether `row` opens a page that is known to be gone: a pin marked so, or the row whose own
    /// page is on screen saying it. No pin remembers that for a playlist's row or a library album.
    static func pageIsGone(
        of row: SidebarSelection?, in browser: PlaylistBrowserViewModel, pinnedItems: [PinnedItem]
    ) -> Bool {
        guard let row else { return false }
        if pinnedItems.contains(where: { $0.isStale && row == .pinnedItem($0.id) }) { return true }
        // Clicking a row whose own page is on screen opens nothing.
        let isOnItsOwnPage =
            clickAction(
                clicked: row, currentSelection: row, currentTarget: browser.currentNavigationTarget,
                pinnedItems: pinnedItems) == .none
        return isOnItsOwnPage && PlaylistBrowserPinnedSidebarPolicy.itemShouldBeMarkedStale(for: browser.detailState)
    }

    static func activatePinnedItem(
        _ item: PinnedItem,
        previousSelection: SidebarSelection?,
        lastNonPinnedSelection: SidebarSelection?,
        callbacks: ActivationCallbacks
    ) async {
        guard
            let route = PlaylistBrowserPinnedItemActivation.route(
                for: item,
                isAwayFromThisMac: item.kind == .playlist
                    && item.spotifyID.map(callbacks.playlistIsAwayFromThisMac) == true
            )
        else { return }

        switch route {
        case .stale:
            callbacks.goBackToPageRow()
        case .selectPlaylist(let summary):
            await callbacks.selectSidebarPlaylist(summary)
            guard !callbacks.hasMovedOn() else { return }
            syncPinnedStaleState(
                item: item, fallbackSelection: previousSelection ?? lastNonPinnedSelection, callbacks: callbacks)
        case .selectArtist(let id, let displayName):
            await callbacks.selectArtist(id, .reset, displayName)
            guard !callbacks.hasMovedOn() else { return }
            syncPinnedStaleState(
                item: item, fallbackSelection: previousSelection ?? lastNonPinnedSelection, callbacks: callbacks)
            if let selection = PlaylistBrowserPinnedItemActivation.sidebarSelectionAfterActivation(
                item: item,
                detailState: callbacks.detailState()
            ) {
                callbacks.setSidebarSelection(selection)
            }
        case .selectAlbum(let id, let title, let subtitle, let artworkURL):
            await callbacks.selectAlbum(id, title, subtitle, artworkURL, .reset)
            guard !callbacks.hasMovedOn() else { return }
            syncPinnedStaleState(
                item: item, fallbackSelection: previousSelection ?? lastNonPinnedSelection, callbacks: callbacks)
            if let selection = PlaylistBrowserPinnedItemActivation.sidebarSelectionAfterActivation(
                item: item,
                detailState: callbacks.detailState()
            ) {
                callbacks.setSidebarSelection(selection)
            }
        case .likedSongs:
            callbacks.setSidebarSelection(.likedSongs)
        case .playTrack(let uri):
            await callbacks.playURI(uri)
            guard !callbacks.hasMovedOn() else { return }
            callbacks.goBackToPageRow()
        }
    }

    private static func syncPinnedStaleState(
        item: PinnedItem,
        fallbackSelection: SidebarSelection?,
        callbacks: ActivationCallbacks
    ) {
        let shouldMarkStale = PlaylistBrowserPinnedSidebarPolicy.itemShouldBeMarkedStale(for: callbacks.detailState())
        callbacks.markStale(item.id, shouldMarkStale)
        // An artist's page has no row to go back to, and selecting none shows the empty page. The
        // pin's page stays instead: it says the item is gone, and Back goes to the artist (#1373).
        guard shouldMarkStale, let fallbackSelection else { return }
        callbacks.setSidebarSelection(fallbackSelection)
    }
}
