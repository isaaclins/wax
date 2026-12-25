import AppKit
import SwiftUI

/// The right-click menu of a sidebar row. The list has one for all its rows and builds it when it
/// opens: with a menu on each row, macOS built the whole menu of a row on every plain click too,
/// about 4 ms before the click could show (#675).
struct SidebarRowMenu: View {
    let row: SidebarSelection
    let viewModel: PlaylistBrowserViewModel
    let pinnedStore: PinnedItemsStore?
    let playbackActions: CollectionPlaybackActions?
    let playlistSummaryFromRow: (PlaylistRowViewModel) -> MusicPlaylistSummary
    let rename: SidebarPlaylistRename

    var body: some View {
        if let target {
            let menu = menu(for: target)
            CollectionMenuItems(menu: menu, placement: placement(of: target)) { perform($0, on: target, menu: menu) }
        }
    }

    /// What the row shows, or nil for one without a menu: Search, Home and Liked Songs.
    var target: CollectionMenuTarget? {
        switch row {
        case .home, .search, .likedSongs:
            return nil
        case .playlist(let id):
            return viewModel.playlistState.currentValue?.first { $0.id == id }
                .map { .playlist(playlistSummaryFromRow($0)) }
        case .pinnedItem(let id):
            if let pin = pinnedStore?.items.first(where: { $0.id == id }) { return .pinnable(pin) }
            return viewModel.savedAlbums.first { PinnedItem.album($0).id == id }
                .map { .album(PinnedItem.album($0), artists: $0.artistRefs) }
        }
    }

    /// An album of the Albums section has an album card's menu.
    private func placement(of target: CollectionMenuTarget) -> CollectionMenu.Placement {
        if case .album = target { return .content }
        return .sidebar
    }

    func menu(for target: CollectionMenuTarget) -> CollectionMenu {
        var isPinned = false
        var canRename = false
        var canDelete = false
        switch target {
        case .playlist(let summary):
            isPinned = pinnedStore?.isPinned(spotifyID: summary.id, kind: .playlist) ?? false
            canRename = viewModel.canRenamePlaylist(summary)
            canDelete = viewModel.canDeletePlaylist(summary)
        case .pinnable:
            isPinned = true
        case .album(let item, _):
            isPinned = pinnedStore?.isPinned(id: item.id) ?? false
        }
        return CollectionMenu.menu(
            for: target, isPinned: isPinned, canRename: canRename, canDelete: canDelete,
            canPlay: playbackActions != nil, link: MusicShareLink.forPin(target.pinnedItem))
    }

    func perform(_ entry: CollectionMenuEntry, on target: CollectionMenuTarget, menu: CollectionMenu) {
        if let collection = target.playableCollection, playbackActions?.perform(entry, on: collection) == true {
            return
        }
        switch entry {
        case .play, .shuffle, .addToQueue, .goToArtist:
            return
        case .copyLink:
            menu.copyLink()
        case .editPlaylistName:
            guard case .playlist(let summary) = target else { return }
            rename.begin(playlistID: summary.id, name: summary.name)
        case .deletePlaylist:
            guard case .playlist(let summary) = target else { return }
            viewModel.requestPlaylistDeletion(summary)
        case .pin:
            pinnedStore?.pin(target.pinnedItem)
        case .unpin:
            pinnedStore?.unpin(id: target.pinnedItem.id)
        }
    }
}

/// VoiceOver's Show Menu on a sidebar row: opens the list's menu for that row, which a menu of its
/// own answered before (#675).
struct SidebarRowShowMenu: ViewModifier {
    @State private var place = Place()

    func body(content: Content) -> some View {
        content
            .background(PlaceView(place: place))
            .accessibilityAction(.showMenu) { place.showMenu() }
    }

    /// Where the row is, so its list can be asked for the row's menu.
    @MainActor
    private final class Place {
        weak var view: NSView?

        func showMenu() {
            guard let view,
                let table = sequence(first: view, next: { $0.superview }).lazy.compactMap({ $0 as? NSTableView }).first
            else { return }
            TrackListTableFocus.showMenu(ofRow: table.row(for: view), in: table)
        }
    }

    private struct PlaceView: NSViewRepresentable {
        let place: Place

        func makeNSView(context: Context) -> NSView {
            let view = PassiveView()
            place.view = view
            return view
        }

        func updateNSView(_ nsView: NSView, context: Context) {
            place.view = nsView
        }
    }

    private final class PassiveView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
