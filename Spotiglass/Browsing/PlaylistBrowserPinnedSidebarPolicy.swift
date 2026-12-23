import Foundation

/// Pure helpers for pinned-sidebar activation and stale detection in the playlist browser.
enum PlaylistBrowserPinnedSidebarPolicy {
    static func itemShouldBeMarkedStale(for detailState: BrowsingLoadState<BrowsingDetailContent>) -> Bool {
        switch detailState {
        case .error(let error):
            return isPermanentPinnedLoadError(error)
        case .staleCache(_, let error):
            if let error {
                return isPermanentPinnedLoadError(error)
            }
            return false
        case .loading, .loaded, .empty, .refreshing:
            return false
        }
    }

    static func isPermanentPinnedLoadError(_ error: DisplayError) -> Bool {
        error.isItemGone
    }
}
