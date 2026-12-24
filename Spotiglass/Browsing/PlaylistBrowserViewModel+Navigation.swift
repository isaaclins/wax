import Foundation

extension PlaylistBrowserViewModel {
    /// When viewing an artist page (no playlist selection), refresh reloads that artist.
    var artistIDForRefreshingDetail: String? {
        switch detailState {
        case .loaded(let content), .staleCache(let content, _), .refreshing(let content):
            if case .artist(let vm) = content {
                return vm.artist.id
            }
            return nil
        case .error:
            // A failed artist page has no artist to read the ID from; Retry and Refresh load
            // the one it was opened for (#465).
            if case .artist(let id) = currentNavigationTarget {
                return id
            }
            return nil
        case .loading, .empty:
            return nil
        }
    }

    func navigateBack() async {
        guard let entry = popPreviousNavigationEntry() else {
            syncCanNavigateBack()
            return
        }
        let target = entry.target
        if !breadcrumbPath.isEmpty {
            breadcrumbPath.removeLast()
        }
        isPerformingBackNavigation = true
        defer {
            isPerformingBackNavigation = false
            syncCanNavigateBack()
        }
        currentNavigationTarget = target
        // Not the row of the page just left, which an artist's page would keep.
        currentPageRow = entry.row
        switch target {
        case .sidebar(let selection):
            await selectSidebar(selection, origin: .backStackReplay, openedFrom: entry.row)
        case .artist(let id):
            await selectArtist(id: id, forceRefresh: false, origin: .backStackReplay, displayName: nil)
            // Once the page is there, as when its pin opened it, unless something else was picked.
            // Its pin can be removed while the page loads, which takes it out of `currentPageRow`.
            if let row = currentPageRow, currentNavigationTarget == target, navigation.sidebar.listSelection == nil {
                navigation.sidebar.select(rowOfOpenPage: row)
            }
        case .album(let id, let title, let subtitle, let artworkURL):
            var row = entry.row
            // A playlist deleted elsewhere: its row is gone, and the next refresh would open Home over the album.
            if let id = row?.playlistID, playlistsByID[id] == nil, knownPlaylistSummariesByID[id] == nil {
                row = .home
            }
            navigation.sidebar.select(rowOfOpenPage: row)
            await selectAlbum(
                id: id,
                displayTitle: title,
                displaySubtitle: subtitle,
                artworkURL: artworkURL,
                origin: .backStackReplay
            )
        }
        reconcileBreadcrumbAfterNavigateBack(to: target)
    }

    func registerNavigationTransition(to target: BrowserNavigationTarget) {
        let rowBefore = currentPageRow
        if case .album = target {
            currentPageRow = navigation.sidebar.pageRow
        } else if target != currentNavigationTarget {
            // An artist's page has a row only once its pin selected it.
            currentPageRow = nil
        }
        if isPerformingBackNavigation {
            currentNavigationTarget = target
            syncCanNavigateBack()
            return
        }
        if currentNavigationTarget == nil {
            currentNavigationTarget = navigationTargetFromCurrentState()
        }
        guard currentNavigationTarget != target else {
            syncCanNavigateBack()
            return
        }
        if let currentNavigationTarget {
            backNavigationEntries.append(BackNavigationEntry(target: currentNavigationTarget, row: rowBefore))
            if backNavigationEntries.count > maxBackNavigationDepth {
                backNavigationEntries.removeFirst(backNavigationEntries.count - maxBackNavigationDepth)
            }
        }
        currentNavigationTarget = target
        syncCanNavigateBack()
    }

    /// Where ``navigateBack()`` goes next, without going there. The toolbar's
    /// back button names it, so the label always matches what a click does.
    var backDestination: BrowserNavigationTarget? {
        backNavigationEntries.last { $0.target != currentNavigationTarget }?.target
    }

    /// The name of a place the browser can go back to, in the words the
    /// sidebar and the window title use for it (#443).
    func displayName(
        for target: BrowserNavigationTarget,
        locale: Locale = SpotiglassL10n.locale
    ) -> String {
        switch target {
        case .sidebar(.home):
            return SpotiglassL10n.string("browser.home", locale: locale)
        case .sidebar(.search):
            return SpotiglassL10n.string("browser.search", locale: locale)
        case .sidebar(.likedSongs):
            return SpotiglassL10n.string("browser.likedSongs.title", locale: locale)
        case .sidebar(.playlist(let id)):
            return (playlistsByID[id] ?? knownPlaylistSummariesByID[id])?.name
                ?? SpotiglassL10n.string("browser.breadcrumb.playlistFallback", locale: locale)
        case .sidebar(.pinnedItem):
            // Pinned rows open an artist or album, which is what gets recorded,
            // so this target never lands on the back stack.
            return SpotiglassL10n.string("browser.home", locale: locale)
        case .artist(let id):
            if let crumb = breadcrumbPath.last(where: { $0.kind == .artist(id: id) }) {
                return BrowserToolbarPresentation.localizedLabel(for: crumb, locale: locale)
            }
            if let name = cachedArtistSnapshots[id]?.snapshot.artistDetail.name ?? backNavigationArtistNames[id] {
                return UnnamedMusicItem.displayName(name, kind: .artist, locale: locale)
            }
            return SpotiglassL10n.string("browser.breadcrumb.artistFallback", locale: locale)
        case .album(_, let title, _, _):
            return UnnamedMusicItem.displayName(title, kind: .album, locale: locale)
        }
    }

    private func popPreviousNavigationEntry() -> BackNavigationEntry? {
        while let previous = backNavigationEntries.popLast() {
            if previous.target != currentNavigationTarget {
                return previous
            }
        }
        return nil
    }

    func syncCanNavigateBack() {
        // The same test ``navigateBack()`` uses: entries equal to the current
        // place are skipped, so they alone give back nowhere to go.
        canNavigateBack = backDestination != nil
    }

    /// Keeps an artist's name for the back button once the breadcrumb that
    /// held it is gone. Only artists still in the history are kept.
    func rememberArtistNameForBack(_ name: String?, artistID: String) {
        if let name, !name.isEmpty {
            backNavigationArtistNames[artistID] = name
        }
        let inHistory = Set(
            (backNavigationStack + [currentNavigationTarget].compactMap { $0 }).compactMap { target in
                if case .artist(let id) = target { return id }
                return nil
            })
        backNavigationArtistNames = backNavigationArtistNames.filter { inHistory.contains($0.key) }
    }

    /// Takes a deleted playlist out of the history and out of the title's
    /// trail, so back neither names it nor opens an empty page, and going back
    /// from a page opened in it doesn't leave its name in the title. An album opened in it goes
    /// to Home's row, like the sidebar when its selected playlist is gone.
    func forgetDeletedPlaylist(id: String) {
        backNavigationEntries.removeAll { $0.target == .sidebar(.playlist(id)) }
        for index in backNavigationEntries.indices where backNavigationEntries[index].row?.playlistID == id {
            backNavigationEntries[index].row = .home
        }
        breadcrumbPath.removeAll { $0.kind == .playlist(id: id) }
        syncCanNavigateBack()
    }

    /// For pins that were removed, and albums that left the library: the page on screen, and the
    /// places Back can go to, leave their rows. A playlist belongs to its own row again, an album
    /// or artist to none (#1399). Runs before the sidebar takes the rows away; `savedAlbums` is
    /// the list about to be stored, when that is what changed.
    func leaveRowsOfRemovedPins(isPinned: (String) -> Bool, savedAlbums: [MusicAlbum]? = nil) {
        let savedIDs = Set((savedAlbums ?? self.savedAlbums).map { PinnedItem.album($0).id })
        func hasRow(_ pinID: String) -> Bool { savedIDs.contains(pinID) || isPinned(pinID) }
        func rowNow(_ row: SidebarSelection?) -> SidebarSelection? {
            guard case .pinnedItem(let pinID) = row, !hasRow(pinID) else { return row }
            return row?.rowWithoutPin
        }
        navigation.sidebar.leavePinnedPageRow(unless: hasRow)
        currentPageRow = rowNow(currentPageRow)
        for index in backNavigationEntries.indices {
            backNavigationEntries[index].row = rowNow(backNavigationEntries[index].row)
        }
    }

    /// Whether the sidebar still lists `row`: a pin can be removed while its page loads.
    func isInSidebar(_ row: SidebarSelection?, isPinned: (String) -> Bool) -> Bool {
        guard case .pinnedItem(let pinID) = row else { return true }
        return isPinned(pinID) || savedAlbums.contains { PinnedItem.album($0).id == pinID }
    }

    /// An artist or album is open that no row of the sidebar belongs to.
    var showsPageWithoutRow: Bool {
        switch currentNavigationTarget {
        case .artist, .album: return sidebarSelection == nil
        case .sidebar, nil: return false
        }
    }

    func applyBreadcrumbForSidebar(_ selection: SidebarSelection, origin: BrowserNavigationOrigin) {
        switch origin {
        case .backStackReplay:
            return
        case .reset, .extend:
            switch selection {
            case .home:
                breadcrumbPath = []
            case .search:
                breadcrumbPath = [
                    BrowserBreadcrumb(
                        id: UUID(),
                        label: SpotiglassL10n.string("browser.search"),
                        systemImage: "magnifyingglass",
                        kind: .search
                    )
                ]
            case .likedSongs:
                breadcrumbPath = [
                    BrowserBreadcrumb(
                        id: UUID(),
                        label: SpotiglassL10n.string("browser.likedSongs.title"),
                        systemImage: "heart.fill",
                        kind: .likedSongs
                    )
                ]
            case .playlist(let id):
                let summary = playlistsByID[id] ?? knownPlaylistSummariesByID[id]
                breadcrumbPath = [
                    BrowserBreadcrumb(
                        id: UUID(),
                        label: summary?.name ?? SpotiglassL10n.string("browser.breadcrumb.playlistFallback"),
                        systemImage: "music.note.list",
                        kind: .playlist(id: id),
                        fallbackKey: Self.playlistCrumbFallbackKey(for: summary)
                    )
                ]
            case .pinnedItem:
                break
            }
        }
    }

    func applyBreadcrumbForArtist(id: String, displayName: String?, origin: BrowserNavigationOrigin) {
        switch origin {
        case .backStackReplay:
            return
        case .reset:
            let name = resolvedArtistLabel(id: id, displayName: displayName)
            breadcrumbPath = [
                BrowserBreadcrumb(
                    id: UUID(),
                    label: name ?? SpotiglassL10n.string("browser.breadcrumb.artistFallback"),
                    systemImage: "person.wave.2",
                    kind: .artist(id: id),
                    fallbackKey: name == nil ? "browser.breadcrumb.artistFallback" : nil
                )
            ]
        case .extend:
            let name = resolvedArtistLabel(id: id, displayName: displayName)
            appendOrTrimBreadcrumb(
                BrowserBreadcrumb(
                    id: UUID(),
                    label: name ?? SpotiglassL10n.string("browser.breadcrumb.artistFallback"),
                    systemImage: "person.wave.2",
                    kind: .artist(id: id),
                    fallbackKey: name == nil ? "browser.breadcrumb.artistFallback" : nil
                )
            )
        }
    }

    func applyBreadcrumbForAlbum(
        id: String,
        title: String,
        subtitle: String,
        artworkURL: URL?,
        origin: BrowserNavigationOrigin
    ) {
        switch origin {
        case .backStackReplay:
            return
        case .reset:
            breadcrumbPath = [
                BrowserBreadcrumb(
                    id: UUID(),
                    label: title,
                    systemImage: "opticaldisc",
                    kind: .album(id: id, title: title, subtitle: subtitle, artworkURL: artworkURL)
                )
            ]
        case .extend:
            appendOrTrimBreadcrumb(
                BrowserBreadcrumb(
                    id: UUID(),
                    label: title,
                    systemImage: "opticaldisc",
                    kind: .album(id: id, title: title, subtitle: subtitle, artworkURL: artworkURL)
                )
            )
        }
    }

    /// Prevents duplicate loops in the toolbar trail by collapsing to an
    /// already-visited page when users navigate to the same destination again.
    private func appendOrTrimBreadcrumb(_ crumb: BrowserBreadcrumb) {
        if let existingIndex = breadcrumbPath.lastIndex(where: { existing in
            breadcrumbRepresentsSamePage(existing.kind, crumb.kind)
        }) {
            breadcrumbPath = Array(breadcrumbPath.prefix(existingIndex + 1))
            return
        }
        breadcrumbPath.append(crumb)
    }

    /// Matches logical destination identity (IDs), not display metadata.
    private func breadcrumbRepresentsSamePage(_ lhs: BrowserBreadcrumb.Kind, _ rhs: BrowserBreadcrumb.Kind) -> Bool {
        switch (lhs, rhs) {
        case (.search, .search):
            return true
        case (.likedSongs, .likedSongs):
            return true
        case (.playlist(let leftID), .playlist(let rightID)):
            return leftID == rightID
        case (.artist(let leftID), .artist(let rightID)):
            return leftID == rightID
        case (.album(let leftID, _, _, _), .album(let rightID, _, _, _)):
            return leftID == rightID
        default:
            return false
        }
    }

    /// The artist's name as far as it is known, or `nil` when the crumb has to say "Artist".
    private func resolvedArtistLabel(id: String, displayName: String?) -> String? {
        if let displayName {
            let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        if let cached = cachedArtistSnapshots[id] {
            return cached.snapshot.artistDetail.name
        }
        // Going back to an artist whose page never loaded still knows the name
        // the link showed, so the title and the next back don't say "Artist".
        if let remembered = backNavigationArtistNames[id] {
            return remembered
        }
        return nil
    }

    /// "Playlist" before the playlist is known, and "Untitled Playlist" for one that loaded
    /// without a name: both are the app's words, so they read in the current language. The
    /// stand-in can't be told from Music's own "Untitled Playlist" by its text, so it is marked (#571).
    static func playlistCrumbFallbackKey(for summary: MusicPlaylistSummary?) -> String? {
        guard let summary else { return "browser.breadcrumb.playlistFallback" }
        return summary.isUnnamed ? UnnamedMusicItem.playlist.key : nil
    }

    func refineLastBreadcrumbArtistLabelIfNeeded(artistID: String, resolvedName: String) {
        rememberArtistNameForBack(resolvedName, artistID: artistID)
        guard let idx = breadcrumbPath.indices.last,
            case .artist(let aid) = breadcrumbPath[idx].kind,
            aid == artistID,
            breadcrumbPath[idx].label != resolvedName || breadcrumbPath[idx].fallbackKey != nil
        else { return }
        let old = breadcrumbPath[idx]
        breadcrumbPath[idx] = BrowserBreadcrumb(
            id: old.id,
            label: resolvedName,
            systemImage: old.systemImage,
            kind: old.kind
        )
    }

    /// After ``navigateBack()`` pops the leaf crumb, the path can be empty while the replayed
    /// destination still needs a single segment (e.g. switching playlists resets the trail to one crumb).
    private func reconcileBreadcrumbAfterNavigateBack(to target: BrowserNavigationTarget) {
        guard breadcrumbPath.isEmpty else { return }
        switch target {
        case .sidebar(let selection):
            applyBreadcrumbForSidebar(selection, origin: .reset)
        case .artist(let id):
            applyBreadcrumbForArtist(id: id, displayName: nil, origin: .reset)
        case .album(let id, let title, let subtitle, let artworkURL):
            applyBreadcrumbForAlbum(
                id: id,
                title: title,
                subtitle: subtitle,
                artworkURL: artworkURL,
                origin: .reset
            )
        }
    }

    /// Whether the page `selection` names is the one on screen, not only the sidebar's row: an
    /// album opened from Home (⌘L, a card) leaves Home's row selected (#1316).
    func isShowingSidebarPage(_ selection: SidebarSelection) -> Bool {
        sidebarSelection == selection
            && (currentNavigationTarget ?? navigationTargetFromCurrentState()) == .sidebar(selection)
    }

    private func navigationTargetFromCurrentState() -> BrowserNavigationTarget? {
        if let detailAlbumTarget = albumNavigationTargetFromCurrentDetail() {
            return detailAlbumTarget
        }
        if let sidebarSelection {
            if case .pinnedItem = sidebarSelection {
                return nil
            }
            return .sidebar(sidebarSelection)
        }
        if let artistID = artistIDForRefreshingDetail {
            return .artist(artistID)
        }
        return nil
    }

    private func albumNavigationTargetFromCurrentDetail() -> BrowserNavigationTarget? {
        guard let content = detailState.currentValue,
            case .playlist(let detail) = content,
            detail.playlist.isAlbumDetail
        else {
            return nil
        }
        return .album(
            id: detail.playlist.id,
            title: detail.playlist.title,
            subtitle: detail.playlist.owner,
            artworkURL: detail.playlist.artworkURL
        )
    }
}
