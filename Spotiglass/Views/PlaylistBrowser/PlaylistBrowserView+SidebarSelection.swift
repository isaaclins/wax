import SwiftUI

extension PlaylistBrowserView {
    /// A cold launch can race the network, so the account lookup gets a few
    /// tries before the sidebar admits defeat.
    static let pinnedBindingAttempts = 3
    static let pinnedBindingRetryDelaySeconds: Double = 2

    func handleSidebarSelectionChange(oldValue: SidebarSelection?, newValue: SidebarSelection?) {
        Task { @MainActor in
            switch PlaylistBrowserSidebarSelectionHandling.selectionChangeAction(
                oldValue: oldValue,
                newValue: newValue,
                pinnedItems: pinnedStore.items + SavedAlbumsSidebarSectionContent.pins(viewModel.savedAlbums),
                sidebar: viewModel.navigation.sidebar
            ) {
            case .none:
                break
            case .activatePinned(let item):
                await activatePinnedItem(item)
            case .selectSidebar(let selection):
                lastNonPinnedSelection = PlaylistBrowserSidebarSelectionHandling.lastNonPinnedSelection(
                    afterSelecting: selection
                )
                await viewModel.selectSidebar(selection)
            }
        }
    }

    /// A click on the sidebar row that is highlighted already (#1056).
    func handleSidebarRowClick(_ clicked: SidebarSelection?) {
        // A pinned song the arrow keys stopped on hasn't played yet: selecting it plays it (#1389).
        if viewModel.navigation.sidebar.selectRestingRow() { return }
        guard let clicked else { return }
        Task { @MainActor in
            switch PlaylistBrowserSidebarSelectionHandling.clickAction(
                clicked: clicked,
                currentSelection: viewModel.navigation.sidebar.selection,
                currentTarget: viewModel.currentNavigationTarget,
                pinnedItems: pinnedStore.items + SavedAlbumsSidebarSectionContent.pins(viewModel.savedAlbums)
            ) {
            case .none:
                break
            case .activatePinned(let item):
                await activatePinnedItem(item)
            case .selectSidebar(let selection):
                await viewModel.selectSidebar(selection)
            }
        }
    }

    /// Return on a pin the arrow keys stopped on (#1389). The list stays on its row.
    func handleRestingRowReturn(_ row: SidebarSelection) {
        guard case .pinnedItem(let id) = row, let item = pinnedStore.items.first(where: { $0.id == id })
        else { return }
        Task { @MainActor in await activatePinnedItem(item) }
    }

    /// The song the arrow keys stopped on was unpinned: its row is gone, and the list goes back to
    /// the page's own.
    func leaveRestingRowIfUnpinned() {
        let sidebar = viewModel.navigation.sidebar
        guard case .pinnedItem(let id) = sidebar.restingRow, !pinnedStore.isPinned(id: id) else { return }
        sidebar.leaveRestingRow()
    }

    @MainActor
    func activatePinnedItem(_ item: PinnedItem) async {
        let browserVM = viewModel
        let playbackVM = playbackViewModel
        let store = pinnedStore
        // Where a pin found gone goes back to: the row of the page on screen. The row selected before
        // can be a pinned song's, and going back to that plays it again (#1371). Clicked on its own
        // page, or on one whose item is gone too (#1373), the pin falls back to the last regular row
        // instead.
        let pageRow = browserVM.navigation.sidebar.pageRow
        let pageIsGone = PlaylistBrowserSidebarSelectionHandling.pageIsGone(
            of: pageRow, in: browserVM,
            pinnedItems: store.items + SavedAlbumsSidebarSectionContent.pins(browserVM.savedAlbums))
        // A gone playlist's row is a regular one.
        if pageIsGone, lastNonPinnedSelection == pageRow { lastNonPinnedSelection = nil }
        await PlaylistBrowserSidebarSelectionHandling.activatePinnedItem(
            item,
            previousSelection: pageIsGone || pageRow == .pinnedItem(item.id) ? nil : pageRow,
            lastNonPinnedSelection: lastNonPinnedSelection,
            callbacks: .init(
                setSidebarSelection: { row in
                    guard browserVM.isInSidebar(row, isPinned: store.isPinned(id:)) else { return }
                    browserVM.sidebarSelection = row
                    // The pin's own page is open; any other row still has to open its page.
                    if row == .pinnedItem(item.id) { browserVM.currentPageRow = row }
                },
                goBackToPageRow: { browserVM.navigation.sidebar.goBackToPageRow() },
                selectSidebarPlaylist: { summary in
                    await browserVM.selectPlaylist(summary: summary, openedFrom: .pinnedItem(item.id))
                },
                selectArtist: { id, origin, name in
                    await browserVM.selectArtist(id: id, origin: origin, displayName: name)
                },
                selectAlbum: { id, title, subtitle, artwork, origin in
                    // Already selected; from here on the page on screen is this row's.
                    browserVM.sidebarSelection = .pinnedItem(item.id)
                    await browserVM.selectAlbum(
                        id: id,
                        displayTitle: title,
                        displaySubtitle: subtitle,
                        artworkURL: artwork,
                        origin: origin
                    )
                },
                playURI: { uri in await playbackVM.play(uri: uri) },
                markStale: { id, stale in store.markStale(id: id, stale) },
                detailState: { browserVM.detailState },
                playlistIsAwayFromThisMac: { browserVM.isPlaylistAwayFromThisMac($0) },
                hasMovedOn: { PlaylistBrowserSidebarSelectionHandling.hasMovedOn(from: item, in: browserVM) }
            )
        )
    }

    /// Binds the pinned store to the signed-in account, retrying a failed
    /// profile lookup.
    ///
    /// This used to be a single `try?` in a `.task` that never re-ran, so one
    /// failed profile call at launch left the pinned sidebar empty for the whole
    /// session, with no error and no way back short of relaunching (#133).
    func bindPinnedStoreToCurrentUser() async {
        let bindingGeneration = pinnedStore.bindingGeneration
        for attempt in 0..<Self.pinnedBindingAttempts {
            guard !Task.isCancelled else { return }
            do {
                let profile = try await catalogProvider.currentUserProfile()
                guard !Task.isCancelled else { return }
                guard let userID = profile.id as String? else { return }
                if pinnedStore.boundUserID == userID { return }
                pinnedStore.bind(userID: userID, bindingGeneration: bindingGeneration)
                return
            } catch is CancellationError {
                return
            } catch {
                SpotiglassLog.error(
                    SpotiglassLog.pinning,
                    "Current-user lookup failed (attempt \(attempt + 1)): \(SpotiglassLog.describe(error))"
                )
                guard attempt + 1 < Self.pinnedBindingAttempts else { break }
                try? await Task.sleep(for: .seconds(Self.pinnedBindingRetryDelaySeconds))
            }
        }
        guard !Task.isCancelled else { return }
        pinnedStore.reportBindingFailure()
    }
}
