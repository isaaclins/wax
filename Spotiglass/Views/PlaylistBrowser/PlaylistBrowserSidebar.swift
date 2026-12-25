import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct PlaylistBrowserSidebar: View {
    @ObservedObject var viewModel: PlaylistBrowserViewModel
    /// The selection, which the browser doesn't announce itself (#799). Not observed here: only
    /// ``SidebarSelectionList`` around the rows follows it, so a click doesn't build every row
    /// again before it shows (#675).
    let sidebar: BrowserSidebarState
    /// Not observed: the rows read their own playing state, and the scroll to the playing
    /// playlist follows ``PlaybackSessionViewModel/activePlaylistID`` alone (#422).
    let playbackViewModel: PlaybackSessionViewModel

    /// The order the Library's pins and Home were dragged into. The rows themselves are read from
    /// the pins by the Library section alone, so a pin renders that section and not the sidebar
    /// with every playlist row (#797).
    let libraryRowOrder: [String]
    /// While the Spotify sign-in is paused the account lookup can't work, and the pins come
    /// back by themselves once it does: no failure line then (#623).
    var signInPaused: Bool = false
    var retryPinnedBinding: (() -> Void)? = nil

    let likedSongsStubRow: PlaylistRowViewModel
    let playlistSummaryFromRow: (PlaylistRowViewModel) -> MusicPlaylistSummary

    let onLibraryAppear: () -> Void
    let onSidebarListSelectionChange: (SidebarSelection?, SidebarSelection?) -> Void
    /// A click on the row that is highlighted already, which the list reports as no change: it
    /// goes back to that row's own page (#1056).
    var onSidebarRowClick: (SidebarSelection?) -> Void = { _ in }
    /// Return on a row the arrow keys stopped on without opening it, a pinned song (#1389).
    var onRestingRowReturn: (SidebarSelection) -> Void = { _ in }
    /// Native `List.onMove` reorder of the Library section rows.
    let moveLibraryRows: (IndexSet, Int) -> Void
    /// Drag-to-pin: a `PinnedItemTransfer` dropped on a sidebar row pins the item (appended to
    /// the end of the pins group).
    let pinDroppedTransfers: ([PinnedItemTransfer]) -> Bool
    /// A drop in a gap of the Library section (between two rows, under the last one): pins what
    /// it carries into that slot, the Library row index the list reports (#1147).
    let pinDroppedTransfersAtLibraryRow: ([PinnedItemTransfer], Int) -> Bool
    /// Pinned above the list, under the window buttons: the service switcher (#373).
    var header: AnyView? = nil
    /// Where Search reads the shortcut it shows beside it; without one it shows none.
    var keymapStore: CommandPaletteKeymapStore? = nil
    /// A look of your own draws the selected row in its accent (#1216).
    @Environment(\.waxCustomLook) private var look
    /// Kept, not observed: the list doesn't update with it, only each row's label modifier.
    @State private var lookHighlight = SidebarLookHighlight()
    /// Not observed: read when the list picks a row.
    @Environment(\.pinnedItemsStoreReference) private var pinnedStoreReference
    @Environment(\.collectionPlaybackActions) private var playbackActions
    /// Kept, not observed: only the playlists' section shows it.
    @State private var rename = SidebarPlaylistRename()

    var body: some View {
        #if DEBUG
            let _ = ViewBodyTally.record("PlaylistBrowserSidebar")
        #endif
        ScrollViewReader { proxy in
            SidebarSelectionList(
                sidebar: sidebar, selection: listSelection, look: look, lookHighlight: lookHighlight,
                onSelectionChange: { oldValue, newValue in
                    rename.selectionChanged(to: newValue)
                    onSidebarListSelectionChange(oldValue, newValue)
                }, onRowClick: onSidebarRowClick
            ) {
                Section {
                    // First in Library, like Spotify's Search at the top of its sidebar. Pins and
                    // Home follow in the order the user dragged them into (pins above Home by
                    // default). Outside the `ForEach` (and `LibrarySidebarOrder`), so it stays on
                    // top and never joins the drag-to-reorder group.
                    SearchSidebarRow(keymapStore: keymapStore)
                        .sidebarRowLabelOnLook(tag: SidebarSelection.search)
                        .tag(SidebarSelection.search)
                        .modifier(SidebarPinDropTarget())
                    PinnedItemsReader { store in
                        libraryRows(store)
                    }
                } header: {
                    Text(SpotiglassL10n.string("browser.library"))
                        .waxFontWhenPicked(.subheadline.weight(.semibold))
                }
                Section {
                    PlaylistsSidebarSectionContent(
                        playlistState: viewModel.playlistState,
                        likedSongsStubRow: likedSongsStubRow,
                        viewModel: viewModel,
                        rename: rename,
                        playbackViewModel: playbackViewModel,
                        playlistSummaryFromRow: playlistSummaryFromRow
                    )
                } header: {
                    PlaylistsSidebarSectionHeader(playlistState: viewModel.playlistState)
                }
                // The albums in the library (#1268): an album added from its page shows here at once.
                // A pinned one shows once, as its pin, like a pinned item in Spotify's library:
                // two rows with one selection tag would both highlight.
                PinnedItemsReader { store in
                    let albums = SavedAlbumsSidebarSectionContent.unpinned(
                        viewModel.savedAlbums, isPinned: store.isPinned(id:))
                    // While the sign-in is paused the header says so, and the albums are read
                    // again by themselves once it's back.
                    let error = signInPaused ? nil : viewModel.savedAlbumsError
                    if !albums.isEmpty || error != nil {
                        Section {
                            SavedAlbumsSidebarSectionContent(albums: albums, viewModel: viewModel)
                            if let error {
                                SavedAlbumsFailureLine(
                                    error: error, isRetrying: viewModel.isRetryingSavedAlbums,
                                    retry: { viewModel.retrySavedAlbums() })
                            }
                        } header: {
                            Text(SpotiglassL10n.string("browser.albums"))
                                .waxFontWhenPicked(.subheadline.weight(.semibold))
                        }
                    }
                }
            }
            .contextMenu(forSelectionType: SidebarSelection.self) { rows in
                if let row = rows.first {
                    SidebarRowMenu(
                        row: row, viewModel: viewModel, pinnedStore: pinnedStoreReference,
                        playbackActions: playbackActions, playlistSummaryFromRow: playlistSummaryFromRow,
                        rename: rename)
                }
            }
            // Every row takes the pin drop itself: a drop on the list as a whole never reached a
            // handler, since the list's rows are what the drag lands on (#1081).
            .environment(\.sidebarPinDrop, pinDroppedTransfers)
            .environment(\.sidebarLookHighlight, lookHighlight)
            .onKeyPress(.return, phases: .down) { _ in
                // Not while a playlist is renamed in its row: Return saves the name.
                guard let row = sidebar.restingRow, !(NSApp.keyWindow?.firstResponder is NSText) else {
                    return .ignored
                }
                onRestingRowReturn(row)
                return .handled
            }
            // The first value is the playlist playing already: like `onChange`, only a new one scrolls.
            // An empty playlist renamed from its Home or Search tile edits in its row here, which
            // may be scrolled out of view (#478).
            // `initial`: a sidebar that comes back for it may be built anew with the request set.
            .onChange(of: viewModel.sidebarPlaylistNameEditRequestID, initial: true) { _, requestedID in
                guard let requestedID else { return }
                proxy.scrollTo(requestedID, anchor: .center)
            }
            .onReceive(playbackViewModel.$activePlaylistID.dropFirst()) { newActiveID in
                guard let newActiveID else { return }
                proxy.scrollTo(newActiveID, anchor: .center)
            }
            .onAppear {
                onLibraryAppear()
            }
            .overlay(alignment: .bottom) {
                if case .staleCache(_, let error) = viewModel.playlistState {
                    ErrorBanner(
                        error: error, style: .floating,
                        retry: error?.canRetry == false
                            ? nil
                            : {
                                Task { await viewModel.refreshPlaylists(trigger: .userInitiated) }
                            })
                } else if case .refreshing = viewModel.playlistState {
                    ProgressView(SpotiglassL10n.string("browser.refreshingPlaylists"))
                        .controlSize(.small)
                        .padding(.horizontal, SpotiglassDesign.spacingM)
                        .spotiglassGlassCapsule()
                        .padding(SpotiglassDesign.spacingM)
                }
            }
            .background(
                SidebarClickWatcher(
                    // Search's page puts the keyboard in its field, and a click on its row leaves it there.
                    // The list's selection: `selection` follows a moment after the click.
                    leavesKeyboard: { sidebar.listSelection == .search },
                    onRepeatClick: { onSidebarRowClick(sidebar.selection) })
            )
            .listStyle(.sidebar)
            .tint(SpotiglassTintStyle())
            // The window's glass, a touch lighter, in place of the system's sidebar material (#976).
            .scrollContentBackground(.hidden)
            .background { WaxWindowGlass(region: .sidebar).ignoresSafeArea() }
            .safeAreaInset(edge: .top, spacing: 0) {
                if let header {
                    HStack(spacing: 0) {
                        header
                        Spacer(minLength: 0)
                    }
                    // With the switcher's own inset its logo lands on the rows' artwork edge.
                    .padding(.horizontal, SpotiglassDesign.spacingXS)
                    .padding(.bottom, SpotiglassDesign.spacingXS)
                }
            }
        }
    }

    /// A key that reaches a pin without a page of its own, a song above all, only stops there, so the
    /// next press goes on and nothing plays unasked (#1389). A click plays the song.
    private var listSelection: Binding<SidebarSelection?> {
        Binding(
            get: { sidebar.listSelection },
            set: { row in
                sidebar.pick(row, rests: NSApp.currentEvent?.type == .keyDown && !opensPage(row))
            })
    }

    private func opensPage(_ row: SidebarSelection?) -> Bool {
        guard case .pinnedItem(let id) = row,
            let item = pinnedStoreReference?.items.first(where: { $0.id == id })
        else { return true }
        return PlaylistBrowserPinnedItemActivation.opensPage(
            item, isAwayFromThisMac: isAwayFromThisMac(item))
    }

    private func isAwayFromThisMac(_ item: PinnedItem) -> Bool {
        item.kind == .playlist && item.spotifyID.map(viewModel.isPlaylistAwayFromThisMac) == true
    }

    /// The pins and Home in their order, and what the Library says when the pins couldn't load.
    @ViewBuilder
    private func libraryRows(_ store: PinnedItemsStore) -> some View {
        ForEach(PlaylistBrowserLibraryActions.libraryRows(order: libraryRowOrder, pinnedItems: store.items)) { row in
            libraryRow(row)
                .sidebarRowLabelOnLook(tag: row.sidebarSelectionTag)
                .tag(row.sidebarSelectionTag)
                .modifier(SidebarPinDropTarget())
        }
        .onMove { source, destination in
            moveLibraryRows(source, destination)
        }
        // The rows' own drop only covers the row: a drop in the gap between two rows, or under
        // the last one, reached no handler and did nothing. The list hands those to the section
        // with the slot it showed, and the item is pinned there (#1147).
        .onInsert(of: [.spotiglassPinnedItem]) { index, providers in
            _ = SidebarPinDrop.take(providers, pasteboard: NSPasteboard(name: .drag)) {
                pinDroppedTransfersAtLibraryRow($0, index)
            }
        }
        // The account lookup behind the pinned list failed: the empty Library section says so
        // and offers a retry instead of looking like an account with no pins (#133).
        if store.didFailToBind && !signInPaused {
            HStack(spacing: SpotiglassDesign.spacingXS) {
                Text(SpotiglassL10n.string("browser.pinned.loadFailed"))
                    .waxFont(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button(SpotiglassL10n.string("browser.retry")) {
                    retryPinnedBinding?()
                }
                .buttonStyle(.link)
                .waxFont(.caption)
            }
        }
        // The pins file could not be fully read; this names the copy kept of it (#597), with
        // Reveal in Finder and a way to hide it, as in Settings (#619).
        if let notice = store.fileNotice {
            if let keptCopy = store.copyNamedInFileNotice {
                BannerLine(notice.message, actionsBelow: true) {
                    Button(waxTitle: SpotiglassL10n.string("settings.file.reveal")) {
                        NSWorkspace.shared.activateFileViewerSelecting([keptCopy])
                    }
                    Button(waxTitle: SpotiglassL10n.string("settings.file.dismiss")) {
                        store.dismissKeptCopyNotice()
                    }
                }
            } else {
                ErrorBanner(error: notice)
            }
        }
    }

    @ViewBuilder
    private func libraryRow(_ row: LibrarySidebarRow) -> some View {
        switch row {
        case .home:
            LibraryHomeSidebarRow()
        case .pinned(let item):
            PinnedSidebarLibraryRow(
                item: item,
                isAwayFromThisMac: isAwayFromThisMac(item)
            )
        }
    }
}

/// The sidebar's list, and all that follows its selected row. The rows come from the sidebar
/// around it, which doesn't observe the selection: a click, or a page opened from elsewhere, runs
/// this alone and finds the same rows. Built with the selection, every row ran again before the
/// click could show (#675).
private struct SidebarSelectionList<Rows: View>: View {
    @ObservedObject var sidebar: BrowserSidebarState
    let selection: Binding<SidebarSelection?>
    let look: AppLook?
    let lookHighlight: SidebarLookHighlight
    let onSelectionChange: (SidebarSelection?, SidebarSelection?) -> Void
    let onRowClick: (SidebarSelection?) -> Void
    private let rows: Rows

    init(
        sidebar: BrowserSidebarState, selection: Binding<SidebarSelection?>, look: AppLook?,
        lookHighlight: SidebarLookHighlight,
        onSelectionChange: @escaping (SidebarSelection?, SidebarSelection?) -> Void,
        onRowClick: @escaping (SidebarSelection?) -> Void,
        @ViewBuilder rows: () -> Rows
    ) {
        self.sidebar = sidebar
        self.selection = selection
        self.look = look
        self.lookHighlight = lookHighlight
        self.onSelectionChange = onSelectionChange
        self.onRowClick = onRowClick
        self.rows = rows()
    }

    var body: some View {
        #if DEBUG
            let _ = ViewBodyTally.record("SidebarSelectionList")
        #endif
        List(selection: selection) { rows }
            .onChange(of: sidebar.selection) { oldValue, newValue in
                onSelectionChange(oldValue, newValue)
            }
            .onChange(of: sidebar.returnsToPageRow) {
                // A key can have gone on to a pinned song since, which must not play then.
                if sidebar.restingRow == nil { onRowClick(sidebar.selection) }
            }
            .background(
                SidebarLookSelection(look: look, selection: sidebar.listSelection, highlight: lookHighlight)
            )
    }
}

/// Watches the sidebar list's mouse-downs, and leaves each click to the list as it is: a gesture on
/// the rows took the click away from the list, and a posted click then selected nothing.
///
/// - A click on a row gives the list the keyboard, so ↑ and ↓ go on from there. The list selects the
///   row without taking it (#1385), like the song list (``TrackListTableFocus``).
/// - A click on the row that is highlighted already is told to `onRepeatClick`. The list reports no
///   selection change for it, so a page opened from that row (an album from Home) stayed on
///   screen (#1056).
private struct SidebarClickWatcher: NSViewRepresentable {
    /// Whether the row a click has just selected leaves the keyboard where it is.
    let leavesKeyboard: () -> Bool
    let onRepeatClick: () -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.anchor = view
        context.coordinator.leavesKeyboard = leavesKeyboard
        context.coordinator.onRepeatClick = onRepeatClick
        context.coordinator.start()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.anchor = nsView
        context.coordinator.leavesKeyboard = leavesKeyboard
        context.coordinator.onRepeatClick = onRepeatClick
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor
    final class Coordinator {
        weak var anchor: NSView?
        var leavesKeyboard: () -> Bool = { false }
        var onRepeatClick: () -> Void = {}
        private weak var table: NSTableView?
        private var monitor: Any?
        /// Waits for the list to select the row just pressed.
        private var selectionWatch: NSObjectProtocol?

        func start() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) { [weak self] event in
                // A row that was dragged is never selected by its press. Whatever selects it later
                // starts with another click or key, and isn't that press.
                self?.stopWaitingForSelection()
                if event.type == .leftMouseDown { self?.handle(event) }
                return event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            stopWaitingForSelection()
        }

        private func handle(_ event: NSEvent) {
            guard let window = anchor?.window, event.window === window,
                event.modifierFlags.isDisjoint(with: [.command, .shift, .control]),
                let table = currentTable(),
                let hit = ClickedView.under(event), hit.isDescendant(of: table),
                // A click in a playlist's name field while it is renamed is not a click on the row.
                !(hit is NSText), (hit as? NSTextField)?.isEditable != true
            else { return }
            let row = table.row(at: table.convert(event.locationInWindow, from: nil))
            guard row >= 0 else { return }
            let isRepeatClick =
                table.selectedRowIndexes.contains(row)
                && !SidebarRowButtonArea.contains(
                    event.locationInWindow, in: table.rowView(atRow: row, makeIfNecessary: false))
            giveKeyboard(to: table, onceSelected: row)
            guard isRepeatClick else { return }
            let drags = NSPasteboard(name: .drag).changeCount
            // Once the list is done with the click (the default mode comes back only after its
            // mouse tracking ends): the page changes after the button is up, and a click that
            // moved the highlight is already told apart from this one.
            RunLoop.main.perform(inModes: [.default]) { [weak self, weak table] in
                MainActor.assumeIsolated {
                    guard let self, let table, table.selectedRowIndexes.contains(row),
                        // The press became a drag of the row.
                        NSPasteboard(name: .drag).changeCount == drags
                    else { return }
                    self.onRepeatClick()
                }
            }
        }

        /// Gives the list the keyboard once it has selected the pressed row: when it says so, since
        /// it selects a row that can be dragged only as the button comes up. A section's header is
        /// a row too, but none that gets selected.
        private func giveKeyboard(to table: NSTableView, onceSelected row: Int) {
            guard table.window?.firstResponder !== table else { return }
            guard !table.selectedRowIndexes.contains(row) else { return giveKeyboard(to: table) }
            selectionWatch = NotificationCenter.default.addObserver(
                // A sidebar list's table is an outline view, which posts this under a name of its own.
                forName: table is NSOutlineView
                    ? NSOutlineView.selectionDidChangeNotification : NSTableView.selectionDidChangeNotification,
                object: table, queue: nil
            ) { [weak self, weak table] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.stopWaitingForSelection()
                    if let table, table.selectedRowIndexes.contains(row) { self.giveKeyboard(to: table) }
                }
            }
        }

        /// Once the list is done with the click, as in ``handle(_:)``.
        private func giveKeyboard(to table: NSTableView) {
            RunLoop.main.perform(inModes: [.default]) { [weak self, weak table] in
                MainActor.assumeIsolated {
                    guard let self, !self.leavesKeyboard(),
                        let table, let window = table.window, window.firstResponder !== table
                    else { return }
                    window.makeFirstResponder(table)
                }
            }
        }

        private func stopWaitingForSelection() {
            if let selectionWatch { NotificationCenter.default.removeObserver(selectionWatch) }
            selectionWatch = nil
        }

        private func currentTable() -> NSTableView? {
            if let table, table.window === anchor?.window { return table }
            table = anchor.flatMap(TrackListTableFocus.table(around:))
            return table
        }
    }
}

/// Marks a button inside a sidebar row, such as a pin's ✕: a press on it is no click on the row.
/// SwiftUI draws such a button without a view of its own, so the press alone doesn't tell (#1389).
struct SidebarRowButtonArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Area() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    static func contains(_ pointInWindow: NSPoint, in view: NSView?) -> Bool {
        guard let view else { return false }
        if view is Area { return view.bounds.contains(view.convert(pointInWindow, from: nil)) }
        return view.subviews.contains { contains(pointInWindow, in: $0) }
    }

    final class Area: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

extension EnvironmentValues {
    /// Pins what is dropped on a sidebar row; set by the sidebar for its rows (#1081).
    @Entry var sidebarPinDrop: (([PinnedItemTransfer]) -> Bool)? = nil
}

/// Drag-to-pin on one sidebar row: an album, artist, playlist or song dropped there is
/// pinned to the Library (#1081). It sits on each row, not on the list: the list's rows are what a
/// drag lands on, and a drop on the list as a whole never reached its handler.
struct SidebarPinDropTarget: ViewModifier {
    @Environment(\.sidebarPinDrop) private var pin

    func body(content: Content) -> some View {
        if let pin {
            content
                .onDrop(of: [.spotiglassPinnedItem], isTargeted: nil) { providers in
                    SidebarPinDrop.take(providers, pasteboard: NSPasteboard(name: .drag), pin: pin)
                }
        } else {
            content
        }
    }
}

/// What a drop on the sidebar pins (#1081).
enum SidebarPinDrop {
    /// Pins what the drag carries on `pasteboard`; when the drag left nothing there, what the
    /// drop's `providers` hold, once they load. False when the drop holds nothing to pin.
    @MainActor
    static func take(
        _ providers: [NSItemProvider], pasteboard: NSPasteboard, pin: @escaping ([PinnedItemTransfer]) -> Bool
    ) -> Bool {
        let dropped = PinnedItemTransfer.items(on: pasteboard)
        if !dropped.isEmpty { return pin(dropped) }
        let pinProviders = providers.filter {
            $0.hasItemConformingToTypeIdentifier(UTType.spotiglassPinnedItem.identifier)
        }
        guard !pinProviders.isEmpty else { return false }
        Task { @MainActor in
            var transfers: [PinnedItemTransfer] = []
            for provider in pinProviders {
                if let transfer = await provider.loadPinnedItemTransfer() { transfers.append(transfer) }
            }
            _ = pin(transfers)
        }
        return true
    }
}

extension SidebarPinDrop {
    /// A drop on a playlist row that takes songs: the songs go in (#1058), and so do the songs of
    /// a dropped album (#1136); anything else is pinned with `pin`, as on every sidebar row.
    @MainActor
    static func takeOnPlaylist(
        _ providers: [NSItemProvider], pasteboard: NSPasteboard,
        addSongs: ([SongDragTransfer]) -> Void,
        addAlbums: @escaping ([PinnedItem]) -> Void,
        pin: (([PinnedItemTransfer]) -> Bool)?
    ) -> Bool {
        let songs = SongDragTransfer.songs(on: pasteboard)
        if !songs.isEmpty {
            addSongs(songs)
            return true
        }
        return take(providers, pasteboard: pasteboard) { dropped in
            let albums = dropped.map(\.item).filter { $0.kind == .album }
            guard albums.isEmpty else {
                addAlbums(albums)
                return true
            }
            return pin?(dropped) ?? false
        }
    }
}

extension NSItemProvider {
    /// The pin this provider holds; nil when it holds none or it can't be read.
    fileprivate func loadPinnedItemTransfer() async -> PinnedItemTransfer? {
        await withCheckedContinuation { continuation in
            // try?: a provider whose pin can't be read just has nothing to pin.
            _ = loadTransferable(type: PinnedItemTransfer.self) { continuation.resume(returning: try? $0.get()) }
        }
    }
}
