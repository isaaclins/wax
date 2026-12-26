import AppKit
import SwiftUI

/// The playlist list saved on this Mac and how long ago it was saved.
typealias SavedPlaylistList = (playlists: [MusicPlaylistSummary], age: TimeInterval)

/// What a launch shows while Spotify's saved sign-in is being renewed: the playlists saved on this
/// Mac, in the sidebar's place, next to the progress. Without saved playlists, or in a window too
/// narrow for both columns, the progress alone.
///
/// Only a list to look at. There is no session yet, so nothing here can open, play or edit, or ask
/// Spotify's Web API for anything; ``PlaylistBrowserView`` takes over once the sign-in is back or
/// paused. The one thing it may load is a cover not saved on this Mac, from the address Spotify
/// listed it with (its image servers), without the token.
struct SavedLibraryWhileSigningInView<Progress: View>: View {
    /// Read each time the view appears and kept nowhere else, so a list deleted with its account
    /// can't come back.
    let savedPlaylists: () -> SavedPlaylistList?
    let header: AnyView
    let keymapStore: CommandPaletteKeymapStore
    @ViewBuilder let progress: Progress

    @State private var playlists: [PlaylistRowViewModel] = []
    /// The library reads a list this old again as it opens, under a "Refreshing" line. The line is
    /// here already, so the rows don't move down just as they can be clicked.
    @State private var willRefresh = false
    @State private var fitsBothColumns = true
    /// More playlists than fit, so the library's list will have a scroll bar.
    @State private var overflows = false

    var body: some View {
        Group {
            if playlists.isEmpty || !fitsBothColumns {
                progress
            } else {
                NavigationSplitView {
                    sidebar
                        .toolbar(removing: .sidebarToggle)
                        .navigationSplitViewColumnWidth(SpotiglassDesign.sidebarWidth)
                } detail: {
                    progress
                }
            }
        }
        // The width the window offers, not the split view's own, which never drops below its minimum.
        .frame(minWidth: 0, maxWidth: .infinity)
        .onGeometryChange(for: Bool.self) {
            $0.size.width >= Self.minWidth
        } action: {
            fitsBothColumns = $0
        }
        .onAppear {
            let saved = savedPlaylists()
            playlists = saved?.playlists.map { PlaylistRowViewModel($0) } ?? []
            willRefresh = (saved?.age ?? 0) >= PlaylistBrowserViewModel.playlistListAutoRefreshAge
        }
    }

    /// The width below which the browser hides its sidebar too.
    private static var minWidth: CGFloat {
        SpotiglassDesign.playlistSidebarAndDetailMinWidth(sidebarWidth: SpotiglassDesign.sidebarWidth)
    }

    /// The room the library's scroll bar takes from its rows on a Mac that always shows scroll bars.
    /// This list has no bar, and without the room its rows would get narrower as the library takes over.
    private var scrollBarRoom: CGFloat {
        guard overflows, NSScroller.preferredScrollerStyle == .legacy else { return 0 }
        return NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
    }

    /// Laid out like ``PlaylistBrowserSidebar``, so without pins the rows stay where they are when it
    /// takes over. Pins come in above the playlists once the account is known and move them down, and
    /// so does the header's line about a paused sign-in when Spotify can't be reached.
    /// The list has no selection: a click or a key picks nothing. It doesn't scroll either: the
    /// sidebar that takes over is another list and starts at the top.
    private var sidebar: some View {
        List {
            Section {
                SearchSidebarRow(keymapStore: keymapStore)
                LibraryHomeSidebarRow()
            } header: {
                Text(SpotiglassL10n.string("browser.library"))
                    .waxFontWhenPicked(.subheadline.weight(.semibold))
            }
            Section {
                PlaylistListRow(
                    playlist: PlaylistRowViewModel(likedSongsOwnerName: nil, totalTrackCount: nil, artworkURL: nil))
                ForEach(playlists) { PlaylistListRow(playlist: $0) }
            } header: {
                PlaylistsSidebarSectionHeader(playlistState: willRefresh ? .refreshing(playlists) : .loaded(playlists))
            }
        }
        .scrollDisabled(true)
        // Without this, End still scrolls it: `scrollDisabled` only stops the wheel and the trackpad.
        .onKeyPress(keys: [.home, .end, .pageUp, .pageDown, .upArrow, .downArrow, .space]) { _ in .handled }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .onScrollGeometryChange(for: Bool.self) {
            $0.contentSize.height + $0.contentInsets.top + $0.contentInsets.bottom > $0.containerSize.height
        } action: { _, new in
            overflows = new
        }
        .padding(.trailing, scrollBarRoom)
        .background { WaxWindowGlass(region: .sidebar).ignoresSafeArea() }
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 0) {
                header
                Spacer(minLength: 0)
            }
            .padding(.horizontal, SpotiglassDesign.spacingXS)
            .padding(.bottom, SpotiglassDesign.spacingXS)
        }
    }
}
