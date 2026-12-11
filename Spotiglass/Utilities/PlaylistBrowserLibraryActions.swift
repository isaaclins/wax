import Foundation

/// Pure library-sidebar helpers extracted from ``PlaylistBrowserView`` for unit testing.
enum PlaylistBrowserLibraryActions {
    static func visiblePinnedLibraryItems(from items: [PinnedItem]) -> [PinnedItem] {
        items.filter { $0.id != PinnedItem.likedSongsID }
    }

    /// The Library rows in `order`. A pin the order doesn't know yet is shown where storing the
    /// order puts it, so a new pin shows in the frame it was made in and the order can be stored
    /// after that frame (#797).
    static func libraryRows(
        order: [String],
        pinnedItems: [PinnedItem]
    ) -> [LibrarySidebarRow] {
        let visible = visiblePinnedLibraryItems(from: pinnedItems)
        let pinnedByToken = Dictionary(
            uniqueKeysWithValues: visible.map {
                (LibrarySidebarOrder.pinnedToken(for: $0.id), $0)
            })
        let order = libraryRowOrderAfterSync(existing: order, visiblePinnedItemIDs: visible.map(\.id))
        return order.compactMap { token in
            switch token {
            case LibrarySidebarOrder.homeToken:
                return .home
            default:
                guard let item = pinnedByToken[token] else { return nil }
                return .pinned(item)
            }
        }
    }

    static func normalizedLibraryRowOrder(
        existing: [String],
        pinnedItemIDs: [String]
    ) -> [String] {
        LibrarySidebarOrder.normalizedOrder(existing: existing, pinnedItemIDs: pinnedItemIDs)
    }

    static func libraryRowOrderAfterSync(
        existing: [String],
        visiblePinnedItemIDs: [String]
    ) -> [String] {
        normalizedLibraryRowOrder(existing: existing, pinnedItemIDs: visiblePinnedItemIDs)
    }

    /// Applies a `List.onMove` reorder to the visible Library rows and returns
    /// the resulting row-order tokens. Built from the rendered rows (not raw
    /// order indices) so stale tokens in a persisted order can never shift the
    /// move target.
    static func movedLibraryRowOrder(
        rows: [LibrarySidebarRow],
        fromOffsets source: IndexSet,
        toOffset destination: Int
    ) -> [String] {
        var moved = rows
        moved.move(fromOffsets: source, toOffset: destination)
        return moved.map(\.id)
    }

    /// The Library row order with the pins `itemIDs` put in at `index` of `rows`, the slot a drop
    /// in a gap of the section showed (#1147). Built from the rendered rows, like a move, so stale
    /// tokens in a stored order can't shift the slot.
    static func libraryRowOrder(
        inserting itemIDs: [String],
        at index: Int,
        into rows: [LibrarySidebarRow]
    ) -> [String] {
        var order = rows.map(\.id)
        let tokens = itemIDs.map(LibrarySidebarOrder.pinnedToken(for:)).filter { !order.contains($0) }
        order.insert(contentsOf: tokens, at: max(0, min(index, order.count)))
        return order
    }

    /// Pins `items` into Library slot `index` of `rows`, a drop in a gap of the section (#1147),
    /// and returns the new Library row order; `nil` when everything was pinned already. The pins
    /// go straight into their place in `store`, so the store's order already matches the rows:
    /// applying it changes nothing and the pins file isn't written a second time inside the drop.
    @MainActor
    static func pin(
        _ items: [PinnedItem],
        atLibraryRow index: Int,
        of rows: [LibrarySidebarRow],
        in store: PinnedItemsStore
    ) -> [String]? {
        let pinnedBefore = Set(store.items.map(\.id))
        var storeIndex = pinnedStoreIndex(forLibraryRow: index, in: rows, pinnedIDs: store.items.map(\.id))
        var pinnedAny = false
        for item in items where store.pin(item, at: storeIndex) {
            pinnedAny = true
            storeIndex += 1
        }
        guard pinnedAny else { return nil }
        let newIDs = visiblePinnedLibraryItems(from: store.items).map(\.id).filter { !pinnedBefore.contains($0) }
        let order = libraryRowOrder(inserting: newIDs, at: index, into: rows)
        store.applyOrder(order.compactMap(LibrarySidebarOrder.pinnedItemID(from:)))
        return order
    }

    /// Where in the pins store (`pinnedIDs`, in order) a pin dropped at Library row `index` of
    /// `rows` goes: before the first pin at or under that slot, or after every pin when none is.
    static func pinnedStoreIndex(
        forLibraryRow index: Int,
        in rows: [LibrarySidebarRow],
        pinnedIDs: [String]
    ) -> Int {
        let slot = max(0, min(index, rows.count))
        for case .pinned(let item) in rows[slot...] {
            if let storeIndex = pinnedIDs.firstIndex(of: item.id) { return storeIndex }
        }
        return pinnedIDs.count
    }

    static func playlistSummaryFromRow(_ row: PlaylistRowViewModel) -> MusicPlaylistSummary {
        MusicPlaylistSummary(
            id: row.id,
            name: row.playlistName,
            ownerID: row.ownerID,
            ownerName: row.owner,
            imageURL: row.artworkURL,
            trackCount: row.trackCount,
            snapshotID: row.snapshotID
        )
    }
}
