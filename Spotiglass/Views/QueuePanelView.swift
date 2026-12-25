import AppKit
import Combine
import SwiftUI

struct QueuePanelView: View {
    @StateObject private var queue: QueuePanelFollowing<QueueViewModel>
    @StateObject private var playback: QueuePanelFollowing<PlaybackSessionViewModel>
    private var queueViewModel: QueueViewModel { queue.model }
    let openArtist: (ArtistTapTarget) -> Void
    /// Builds the shared track-operations menu for the rows a right-click acts on: the
    /// selection when the clicked row is in it, else the clicked row. The browser owns the
    /// mutation model, while the queue keeps its row design and selection logic independent of it.
    let trackOpsMenuItems: (([QueueItem]) -> AnyView)?
    /// Looks up what the menus of the rows on screen show, such as whether a song is in Liked
    /// Songs, before a right-click opens one (#728).
    let prepareMenus: (@MainActor ([TrackRowViewModel]) -> Void)?
    @Environment(\.undoManager) private var undoManager

    /// - Parameter openFlag: Whether the panel is open, for one that stays built while closed
    ///   (#673); `nil` for a panel that is always open. The models are the ones it was first built with.
    init(
        queueViewModel: QueueViewModel,
        playbackViewModel: PlaybackSessionViewModel,
        openFlag: StoredFlag? = nil,
        openArtist: @escaping (ArtistTapTarget) -> Void,
        trackOpsMenuItems: (([QueueItem]) -> AnyView)? = nil,
        prepareMenus: (@MainActor ([TrackRowViewModel]) -> Void)? = nil
    ) {
        _queue = StateObject(wrappedValue: QueuePanelFollowing(queueViewModel, panel: openFlag))
        _playback = StateObject(wrappedValue: QueuePanelFollowing(playbackViewModel, panel: openFlag))
        self.openArtist = openArtist
        self.trackOpsMenuItems = trackOpsMenuItems
        self.prepareMenus = prepareMenus
    }

    var body: some View {
        #if DEBUG
            let _ = ViewBodyTally.record("QueuePanelView")
        #endif
        VStack(alignment: .leading, spacing: 0) {
            // Its own view: it doesn't run again when the selection changes (#1261).
            QueuePanelHeader(queue: queue, playback: playback) {
                remove { await queueViewModel.clearUpcoming() }
            }
            .equatable()

            if let error = queueViewModel.lastError {
                errorBanner(error)
                    .transition(
                        .move(edge: .top).combined(with: .opacity)
                    )
            }

            // Its own view: a selection change runs neither this panel nor the list's rows again (#1328).
            QueueList(
                queue: queue, playback: playback, openArtist: openArtist,
                trackOpsMenuItems: trackOpsMenuItems, prepareMenus: prepareMenus,
                remove: { ids in remove { await queueViewModel.removeItems(withIDs: ids) } }, moveRows: moveRows
            )
            // Floats over the top of the list, right under Clear: at the panel's bottom the
            // player bar floating over that edge covered it. Over the list, so nothing
            // moves when it comes and goes.
            .overlay(alignment: .top) {
                if let removal = queueViewModel.lastRemoval {
                    QueueRemovalNotice(removal: removal) {
                        undo(removal)
                    } dismiss: {
                        queueViewModel.dismissRemovalNotice()
                    }
                    .padding(.horizontal, SpotiglassDesign.Layout.panelMargin)
                    .padding(.top, SpotiglassDesign.spacingXS)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(.spring(response: 0.34, dampingFraction: 0.86), value: queueViewModel.lastError?.id)
        .animation(.spring(response: 0.34, dampingFraction: 0.86), value: queueViewModel.lastRemoval?.id)
    }

    /// The panel shows at most `limit` upcoming tracks, and neither service reports how many
    /// are queued past that, so a full list says "Next 20 tracks" rather than claiming only
    /// 20 are queued (#400).
    static func upcomingCountLine(count: Int, limit: Int) -> String {
        if count >= limit {
            return SpotiglassL10n.format("queue.subtitle.upNextCapped", Int64(limit))
        }
        // The catalog owns the plural rule now, so this passes the count and
        // stops encoding a two-form model in Swift control flow (#156).
        return SpotiglassL10n.format("queue.subtitle.upNext", Int64(count))
    }

    private func errorBanner(_ error: DisplayError) -> some View {
        // The panel has no heading for it, so the title leads the line.
        ErrorBanner(
            error: error,
            showsTitle: true,
            // Retry reads the queue again, so it is offered only when reading it failed.
            retry: error.canRetry && queueViewModel.lastErrorCameFromRefresh
                ? { Task { await queueViewModel.refreshQueue() } }
                : nil,
            dismiss: { queueViewModel.clearError() }
        )
        .padding(.horizontal, SpotiglassDesign.Layout.panelMargin)
    }

    /// Runs a removal and offers its Undo in the Edit menu (⌘Z) too.
    private func remove(_ removal: @escaping () async -> QueueRemovalReceipt?) {
        QueueRemovalUndo.run(on: windowUndoManager, queue: queueViewModel, removal)
    }

    private var windowUndoManager: UndoManager? {
        NSApp.keyWindow?.firstResponder?.undoManager ?? NSApp.keyWindow?.undoManager ?? undoManager
    }

    private func undo(_ receipt: QueueRemovalReceipt) {
        // The button and ⌘Z undo the same removal; whichever comes first, the other has nothing left.
        QueueRemovalUndo.withdraw(receipt)
        Task { await queueViewModel.undoRemoval(receipt) }
    }

    /// The rows a drag moved: the list hands over the dragged row, or the selection it is part of.
    private func moveRows(from offsets: IndexSet, to destination: Int) {
        guard let move = queueViewModel.startMove(fromOffsets: offsets, toOffset: destination) else { return }
        QueueMoveUndo.run(on: windowUndoManager, queue: queueViewModel, move)
    }
}

/// The queue's list. One list owns the whole queue, so it also owns the scrolling. The panel used to
/// be a `ScrollView` wrapping plain stacks, which meant the rows had no selection, no keyboard
/// traversal and no row semantics for VoiceOver (#112, #123).
///
/// A click or an arrow key runs neither this view nor its rows: only the backgrounds of the rows it
/// moves between follow it, through ``selectionFeed``. The menu is the list's, not each row's, as in
/// ``TrackListView`` (#1328).
private struct QueueList: View {
    @ObservedObject var queue: QueuePanelFollowing<QueueViewModel>
    /// Handed to the rows, not observed here.
    let playback: QueuePanelFollowing<PlaybackSessionViewModel>
    private var queueViewModel: QueueViewModel { queue.model }
    let openArtist: (ArtistTapTarget) -> Void
    let trackOpsMenuItems: (([QueueItem]) -> AnyView)?
    let prepareMenus: (@MainActor ([TrackRowViewModel]) -> Void)?
    /// Takes the songs with these ids out of the queue, with its ⌘Z.
    let remove: (Set<QueueItem.ID>) -> Void
    /// The rows a drag moved: the list hands over the dragged row, or the selection it is part of.
    let moveRows: (IndexSet, Int) -> Void

    /// Drives the list's own selection, which is what makes the rows reachable
    /// with the arrow keys and gives them a de-emphasized highlight when the
    /// panel is not focused. Return plays the first selected row (#123); several rows can be
    /// selected like in every other track list (click, shift-click, command-click, command-A),
    /// and Delete takes them out of the queue (#628).
    ///
    /// Kept in the feed the rows' backgrounds follow and not in view state: with state, every click
    /// or arrow key ran this view, and the list then set up each row on screen again (#1328).
    @State private var selectionFeed = TrackListSelectionFeed()
    /// Bumped when the selection changes from here and not from the list, so the list takes it over.
    @State private var selectionRevision = 0
    /// Gives the list the keyboard once a click selected a row (#628), and watches its mouse-downs
    /// for a double-click on a selected row, as the playlist's list does. A double-click gesture on
    /// each row held every single click back until macOS knew it wasn't the first of two, so a click
    /// took about 380 ms to show its selection (#1215).
    @State private var tableFocus = TrackListTableFocus()
    @State private var rowsOnScreen = TrackListRealizedRows()
    /// Off once a closed panel has slid out, on right after the frame that opens it
    /// (``PlaylistBrowserDetailWithQueueSplit``).
    @Environment(\.isEnabled) private var isReachable

    var body: some View {
        #if DEBUG
            let _ = ViewBodyTally.record("QueueList")
        #endif
        let _ = selectionRevision
        let _ = tableFocus.setDoubleClick { playFirstSelected() }
        let _ = tableFocus.setRowOfTrack(rowOfItem)
        List(selection: listSelection) {
            // Without `.equatable()`, which made the list take both sections for one row; SwiftUI
            // compares an Equatable view by itself.
            QueueListRows(
                queue: queue, playback: playback, selectionFeed: selectionFeed,
                rowsOnScreen: rowsOnScreen, openArtist: openArtist, prepareMenus: prepareMenusWhileOpen,
                moveRows: moveRows
            )
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .background(QueueListTable(queue: queue, isReachable: isReachable))
        .background(TrackListTableFocus.Probe(focus: tableFocus))
        .environment(\.trackListTableMenus, tableFocus)
        // The list's own menu: a row's was built on every mouse-down to find out whether the row
        // wanted the click (#689).
        .contextMenu(forSelectionType: QueueItem.ID.self) { ids in
            menu(for: menuTargets(handed: ids))
        }
        .onKeyPress(.return) {
            playFirstSelected() ? .handled : .ignored
        }
        .onDeleteCommand {
            removeRows(selectedItemsInOrder)
        }
        // Rows are known by their place in the queue, so once the queue changed (a song ended,
        // a removal) a kept selection would point at other songs. Polls that find the same
        // queue keep it.
        .onChange(of: queueViewModel.upcomingItems.map(\.uri)) {
            select([])
        }
        // Closed, the list stays built (#673): a key pressed now is not for a queue nobody sees. After
        // the closing frame, which giving the keyboard up would hold back.
        .onReceive(queue.openChanges) { open in
            if !open { MainRunLoop.afterThisFrame { if !queue.isOpen { tableFocus.leaveTable() } } }
        }
        // Opened again, it starts as a fresh panel would: from its top, with nothing selected and
        // its rows' songs looked up for their menus.
        .onChange(of: isReachable) { _, reachable in
            if reachable {
                prepareMenusWhileOpen?(Array(rowsOnScreen.rowsOnScreen.values))
            } else {
                select([])
                tableFocus.scrollToTop()
            }
        }
    }

    /// The lookup of what the rows' menus show, which asks the service, so not for a closed panel.
    private var prepareMenusWhileOpen: (@MainActor ([TrackRowViewModel]) -> Void)? {
        prepareMenus.map { prepare in { [queue] rows in if queue.isOpen { prepare(rows) } } }
    }

    private var selectedItemIDs: Set<QueueItem.ID> { selectionFeed.ids }

    /// The selection as the list reads it and sets it for a click or an arrow key. The list shows
    /// those by itself; the rows' backgrounds follow through the feed.
    private var listSelection: Binding<Set<QueueItem.ID>> {
        Binding {
            selectionFeed.ids
        } set: { ids in
            guard ids != selectionFeed.ids else { return }
            selectionFeed.store(ids)
            selectionFeed.announce()
            if !ids.isEmpty { tableFocus.focusTable() }
        }
    }

    /// Changes the selection from here: the list doesn't know until this view runs again.
    private func select(_ ids: Set<QueueItem.ID>) {
        guard ids != selectionFeed.ids else { return }
        selectionFeed.store(ids)
        selectionFeed.announce()
        selectionRevision &+= 1
    }

    /// The table's row of the song with an id: "Now playing", the playing song (or the line saying
    /// nothing plays), "Up next", then its songs.
    private func rowOfItem(_ id: QueueItem.ID) -> Int? {
        if queueViewModel.nowPlayingItem?.id == id { return 1 }
        return queueViewModel.upcomingItems.firstIndex { $0.id == id }.map { $0 + 3 }
    }

    /// Plays the first selected row: Return, and a double-click (whose first click selected the
    /// row alone). `false` when there is nothing to play.
    @discardableResult
    private func playFirstSelected() -> Bool {
        guard let item = selectedItemsInOrder.first, item.playableURI != nil else { return false }
        Task { await queueViewModel.playItem(item) }
        return true
    }

    /// The selected rows in list order, the playing row first.
    private var selectedItemsInOrder: [QueueItem] {
        items(withIDs: selectedItemIDs)
    }

    private func items(withIDs ids: Set<QueueItem.ID>) -> [QueueItem] {
        ([queueViewModel.nowPlayingItem].compactMap { $0 } + queueViewModel.upcomingItems)
            .filter { ids.contains($0.id) }
    }

    /// The rows a right-click acts on: the whole selection when the clicked row is part of it, else
    /// that row alone, like a Finder or Music list. The list hands over only the selected rows it
    /// has on screen (#902).
    private func menuTargets(handed ids: Set<QueueItem.ID>) -> [QueueItem] {
        items(withIDs: !ids.isEmpty && ids.isSubset(of: selectedItemIDs) ? selectedItemIDs : ids)
    }

    /// Play Now, Remove and the shared track actions for the rows a right-click acts on.
    @ViewBuilder
    private func menu(for targets: [QueueItem]) -> some View {
        if let first = targets.first {
            if first.playableURI != nil {
                Button(SpotiglassL10n.string("queue.playNow")) {
                    Task { await queueViewModel.playItem(first) }
                }
            }
            if !upcomingIDs(of: targets).isEmpty {
                Divider()
                removeMenuItem(for: targets)
            }
            if let trackOpsMenuItems {
                Divider()
                trackOpsMenuItems(targets)
            }
        }
    }

    /// Remove for the queue's own rows: the item when the service can, else a line saying it
    /// can't, so there's no Remove that does nothing (Spotify, #628).
    @ViewBuilder
    private func removeMenuItem(for targets: [QueueItem]) -> some View {
        if queueViewModel.canEditQueue {
            Button(SpotiglassL10n.format("queue.remove.selection", Int64(upcomingIDs(of: targets).count))) {
                removeRows(targets)
            }
            .keyboardShortcut(.delete, modifiers: [])
        } else {
            Text(SpotiglassL10n.format("queue.remove.unavailable", queueViewModel.provider.service.displayName))
        }
    }

    /// The rows Remove takes out: the upcoming ones, never the playing one.
    private func upcomingIDs(of items: [QueueItem]) -> Set<QueueItem.ID> {
        Set(items.map(\.id)).intersection(queueViewModel.upcomingItems.map(\.id))
    }

    private func removeRows(_ items: [QueueItem]) {
        let ids = upcomingIDs(of: items)
        guard queueViewModel.canEditQueue, !ids.isEmpty else { return }
        select(selectedItemIDs.subtracting(ids))
        remove(ids)
    }
}

/// The two sections of ``QueueList``. Equal while it shows the same models, so a selection change
/// doesn't run it again; the models it observes still do (#1328).
private struct QueueListRows: View, Equatable {
    @ObservedObject var queue: QueuePanelFollowing<QueueViewModel>
    @ObservedObject var playback: QueuePanelFollowing<PlaybackSessionViewModel>
    private var queueViewModel: QueueViewModel { queue.model }
    private var playbackViewModel: PlaybackSessionViewModel { playback.model }
    let selectionFeed: TrackListSelectionFeed
    let rowsOnScreen: TrackListRealizedRows
    let openArtist: (ArtistTapTarget) -> Void
    let prepareMenus: (@MainActor ([TrackRowViewModel]) -> Void)?
    let moveRows: (IndexSet, Int) -> Void
    /// The app's language: a switch runs it again, so its titles follow it (#548).
    @Environment(\.spotiglassLocale) private var locale

    var body: some View {
        #if DEBUG
            let _ = ViewBodyTally.record("QueueListRows")
        #endif
        let _ = locale
        nowPlayingSection
        upNextSection
    }

    /// Looks the row's song up for its menu once the row is on screen (#728).
    private func preparesMenu(of item: QueueItem) -> PreparesTrackMenu {
        PreparesTrackMenu(
            uri: item.uri, track: { TrackRowViewModel(queueItem: item) }, rowsOnScreen: rowsOnScreen,
            prepareMenus: prepareMenus)
    }

    private func row(_ item: QueueItem, isCurrent: Bool) -> some View {
        QueueRowView(
            item: item,
            isCurrent: isCurrent,
            isPlaying: isCurrent && queueViewModel.isPlaybackPlaying,
            listSelection: TrackListRowSelection(feed: selectionFeed, trackID: item.id),
            onSelect: {
                Task { await queueViewModel.playItem(item) }
            },
            openArtist: openArtist
        )
        .modifier(preparesMenu(of: item))
    }

    /// The playing row sits right in the section, tagged as the list's row itself: tagged inside
    /// a stack that switched between it and "Nothing playing", the list refused to select it, so
    /// a click left the selection where it was and ↑ stopped at Up next (#1215).
    @ViewBuilder
    private var nowPlayingSection: some View {
        Section {
            if let item = queueViewModel.nowPlayingItem {
                row(item, isCurrent: true)
                    .id("now-playing-row:\(item.id)")
                    .tag(item.id)
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            } else {
                emptyLine(SpotiglassL10n.string("queue.nothingPlaying"))
            }
        } header: {
            Text(SpotiglassL10n.string("queue.nowPlaying"))
                .waxFontWhenPicked(.subheadline.weight(.semibold))
        }
        .animation(.smooth(duration: 0.3), value: queueViewModel.nowPlayingItem?.id)
    }

    @ViewBuilder
    private var upNextSection: some View {
        Section {
            if queueViewModel.upcomingItems.isEmpty {
                emptyLine(upNextEmptyMessage)
            } else {
                ForEach(queueViewModel.upcomingItems) { item in
                    row(item, isCurrent: false)
                        .tag(item.id)
                        // Called when a drag picks the row up: the drop finds the grabbed songs again
                        // even when one ends meanwhile (#1104).
                        .itemProvider(
                            queueViewModel.canEditQueue
                                ? {
                                    queueViewModel.noteDragStarted()
                                    return NSItemProvider()
                                } : nil
                        )
                        .transition(
                            .asymmetric(
                                insertion: .opacity.combined(with: .move(edge: .top)),
                                removal: .opacity.combined(with: .scale(scale: 0.96))
                            )
                        )
                }
                // Drag one row, or the selection, to another place, with the list's insertion
                // line (#1059). Spotify's Web API can't reorder its queue: no drag there.
                .onMove(perform: queueViewModel.canEditQueue ? moveRows : nil)
            }
        } header: {
            Text(SpotiglassL10n.string("queue.upNext"))
                .waxFontWhenPicked(.subheadline.weight(.semibold))
        }
        .animation(.spring(response: 0.36, dampingFraction: 0.86), value: queueViewModel.upcomingItems.map(\.id))
    }

    private func emptyLine(_ text: String) -> some View {
        Text(text)
            .waxFont(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(SpotiglassDesign.spacingM)
            .background(
                .secondary.opacity(0.08),
                in: RoundedRectangle(cornerRadius: SpotiglassDesign.cornerS, style: .continuous)
            )
            .transition(.opacity)
    }

    private var upNextEmptyMessage: String {
        if playbackViewModel.repeatMode == .track {
            return SpotiglassL10n.string("queue.upNext.empty.repeat")
        }
        return SpotiglassL10n.string("queue.upNext.empty.default")
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.queue === rhs.queue && lhs.playback === rhs.playback
            && lhs.selectionFeed === rhs.selectionFeed && lhs.rowsOnScreen === rhs.rowsOnScreen
    }
}

/// The queue's title, its count line and its buttons. Equal while it shows the same models, so
/// a selection change in the list below doesn't run it again; the models it observes still do (#1261).
private struct QueuePanelHeader: View, Equatable {
    @ObservedObject var queue: QueuePanelFollowing<QueueViewModel>
    @ObservedObject var playback: QueuePanelFollowing<PlaybackSessionViewModel>
    private var queueViewModel: QueueViewModel { queue.model }
    private var playbackViewModel: PlaybackSessionViewModel { playback.model }
    /// Clear: takes the upcoming songs out, with its ⌘Z.
    let clear: () -> Void
    /// The app's language: a switch runs it again, so its title and count follow it (#548).
    @Environment(\.spotiglassLocale) private var locale

    var body: some View {
        #if DEBUG
            let _ = ViewBodyTally.record("QueuePanelHeader")
        #endif
        let _ = locale
        VStack(alignment: .leading, spacing: SpotiglassDesign.spacingXS) {
            headerRow
            // The panel's whole width, on one line, so its height stays the same while the
            // status changes on every new song.
            QueueAutoplayStatusLine(autoplay: queueViewModel.autoplay)
        }
        .padding(SpotiglassDesign.Layout.panelMargin)
    }

    private var headerRow: some View {
        HStack {
            VStack(alignment: .leading, spacing: SpotiglassDesign.spacingXS) {
                Text(SpotiglassL10n.string("queue.title"))
                    .waxFont(.title2.weight(.semibold))
                Text(subtitleText)
                    .waxFont(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if queueViewModel.canEditQueue {
                Button(waxTitle: SpotiglassL10n.string("queue.clear"), action: clear)
                    .disabled(queueViewModel.upcomingItems.isEmpty)
                    .help(SpotiglassL10n.string("queue.clear.help"))
            }
            QueueAutoplayButton(autoplay: queueViewModel.autoplay)
            Button {
                Task { await queueViewModel.toggleShuffle() }
            } label: {
                Image(systemName: "shuffle")
                    .foregroundStyle(
                        playbackViewModel.shuffleEnabled
                            ? AnyShapeStyle(SpotiglassAccentStyle())
                            : AnyShapeStyle(.primary)
                    )
            }
            .buttonStyle(.spotiglassGlassIcon)
            .disabled(!playbackViewModel.isTransportMutationReady)
            .accessibilityLabel(
                playbackViewModel.shuffleEnabled
                    ? SpotiglassL10n.string("queue.shuffle.on")
                    : SpotiglassL10n.string("queue.shuffle.off")
            )
            .accessibilityHint(
                PlaybackControlsView.serviceString("queue.shuffle.hint", appleMusic: "queue.shuffle.appleMusic.hint")
            )
            .help(PlaybackTransportTooltips.shuffleTooltip(isEnabled: playbackViewModel.shuffleEnabled))
        }
        .buttonStyle(.spotiglassGlass)
    }

    private var subtitleText: String {
        switch playbackViewModel.repeatMode {
        case .track:
            return SpotiglassL10n.string("queue.subtitle.repeatOne")
        case .off:
            return upcomingCountLine
        case .context:
            return String(format: SpotiglassL10n.string("queue.subtitle.repeatPlaylist"), upcomingCountLine)
        }
    }

    private var upcomingCountLine: String {
        QueuePanelView.upcomingCountLine(
            count: queueViewModel.upcomingItems.count, limit: queueViewModel.maxUpcomingItems)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.queue === rhs.queue && lhs.playback === rhs.playback
    }
}

/// The ∞ button beside Shuffle, like Autoplay at the top of the Music app's Playing Next
/// (#613): accent coloured while on. Hidden where the service offers no suggestions.
struct QueueAutoplayButton: View {
    @ObservedObject var autoplay: QueueAutoplay
    /// The app's language: a switch runs it again, so its help and label follow it (#548).
    @Environment(\.spotiglassLocale) private var locale

    var body: some View {
        #if DEBUG
            let _ = ViewBodyTally.record("QueueAutoplayButton")
        #endif
        let _ = locale
        if autoplay.isAvailable {
            Button {
                autoplay.setEnabled(!autoplay.isEnabled)
            } label: {
                Image(systemName: "infinity")
                    .foregroundStyle(
                        autoplay.isEnabled
                            ? AnyShapeStyle(SpotiglassAccentStyle())
                            : AnyShapeStyle(.primary)
                    )
            }
            .buttonStyle(.spotiglassGlassIcon)
            .accessibilityLabel(SpotiglassL10n.string("queue.autoplay.label"))
            .accessibilityValue(SpotiglassL10n.string(autoplay.isEnabled ? "queue.autoplay.on" : "queue.autoplay.off"))
            .help(SpotiglassL10n.string(Self.helpKey(isEnabled: autoplay.isEnabled, service: autoplay.service)))
        }
    }
}

extension QueueAutoplayButton {
    /// Spotify's Autoplay says what it is built from, since it can't use Spotify's own
    /// suggestions, and where its songs go (#617).
    static func helpKey(isEnabled: Bool, service: MusicService?) -> String {
        switch (service == .spotify, isEnabled) {
        case (true, true): "queue.autoplay.help.on.spotify"
        case (true, false): "queue.autoplay.help.off.spotify"
        case (false, true): "queue.autoplay.help.on"
        case (false, false): "queue.autoplay.help.off"
        }
    }
}

/// One line under the queue's header while Autoplay is on, saying what it does right now.
/// Always one line: the status changes on every new song, and the list below mustn't move.
struct QueueAutoplayStatusLine: View {
    @ObservedObject var autoplay: QueueAutoplay
    /// The app's language: a switch runs it again, so its line follows it (#548).
    @Environment(\.spotiglassLocale) private var locale

    var body: some View {
        #if DEBUG
            let _ = ViewBodyTally.record("QueueAutoplayStatusLine")
        #endif
        let _ = locale
        if let key = Self.key(for: autoplay.status, service: autoplay.service), autoplay.isEnabled {
            let text = SpotiglassL10n.string(key)
            Text(text)
                .waxFont(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(text)
        }
    }

    static func key(for status: QueueAutoplay.Status, service: MusicService? = nil) -> String? {
        switch status {
        case .off: nil
        case .on: service == .spotify ? "queue.autoplay.status.on.spotify" : "queue.autoplay.status.on"
        case .finding: "queue.autoplay.status.finding"
        case .noMatches: "queue.autoplay.status.noMatches"
        case .failed: "queue.autoplay.status.failed"
        case .heldAfterJumps: "queue.autoplay.status.heldAfterJumps"
        }
    }
}

/// One row of the queue panel. Internal so tests can render it on its own.
struct QueueRowView: View {
    let item: QueueItem
    let isCurrent: Bool
    let isPlaying: Bool
    /// Where the row reads whether the list has it selected, which only its background shows: the list
    /// paints the selection, and the row adds a tint only once the list paints it grey (#1214). A click
    /// or an arrow key runs only the backgrounds of the rows it moves between (#1328). `nil` for a row
    /// outside a list, which is never selected.
    var listSelection: TrackListRowSelection? = nil
    let onSelect: () -> Void
    let openArtist: (ArtistTapTarget) -> Void

    @State private var isHovering = false
    @Environment(\.spotiglassLocale) private var locale

    var body: some View {
        // Everything but the background, apart: the pointer coming onto the row changes only its
        // background. The background stays out here: set inside a view compared on its own, the
        // list never saw it change (#1261).
        QueueRowContent(
            item: item, isCurrent: isCurrent, isPlaying: isPlaying, onSelect: onSelect, openArtist: openArtist,
            locale: locale
        )
        .equatable()
        .listRowBackground(
            QueueRowBackground(
                listSelection: listSelection, isCurrent: isCurrent, isHovering: isHovering)
        )
        .onHover { isHovering = $0 }
    }

    /// The row's background in the list (``TableRowHighlight``). The playing row and the row under the
    /// pointer get theirs as the row's own background, which covers the whole row as the selection
    /// does: drawn out from the row's content instead, the list clipped its corners square (#1204).
    /// Set by the view that is the list's row.
    static func highlight(isSelected: Bool, isCurrent: Bool, isHovering: Bool) -> TableRowHighlight {
        TableRowHighlight(isSelected: isSelected, isCurrent: isCurrent, isHovering: isHovering, contentInset: 0)
    }
}

/// A queue row's background, following the list's selection by itself: a selection change runs this
/// for the rows it selects or leaves and nothing else of the queue (#1328).
private struct QueueRowBackground: View {
    let listSelection: TrackListRowSelection?
    let isCurrent: Bool
    let isHovering: Bool

    var body: some View {
        if let listSelection {
            PlaybackValueReader(
                value: { listSelection.isSelected }, changes: listSelection.changes,
                content: { highlight(isSelected: $0, rowID: listSelection.trackID) })
        } else {
            QueueRowView.highlight(isSelected: false, isCurrent: isCurrent, isHovering: isHovering)
        }
    }

    private func highlight(isSelected: Bool, rowID: String) -> TableRowHighlight {
        #if DEBUG
            ViewBodyTally.record("QueueRowBackground:\(rowID):\(isSelected ? "selected" : "not selected")")
        #endif
        return QueueRowView.highlight(isSelected: isSelected, isCurrent: isCurrent, isHovering: isHovering)
    }
}

/// A queue row apart from its background: its song (artwork marked while it plays, title, artists,
/// length) and what VoiceOver reads. Equal while those stay the same: its closures are new each time
/// the list's rows run, and they read the queue as they run (#1261). Its menu is the list's.
struct QueueRowContent: View, Equatable {
    let item: QueueItem
    let isCurrent: Bool
    let isPlaying: Bool
    let onSelect: () -> Void
    let openArtist: (ArtistTapTarget) -> Void
    /// The list that opens the row's menu for VoiceOver's show-menu (#729).
    @Environment(\.trackListTableMenus) private var tableMenus
    /// The app's language: a switch runs it again, so a nameless artist follows it (#548).
    let locale: Locale

    var body: some View {
        #if DEBUG
            let _ = ViewBodyTally.record("QueueRowContent:\(item.id)")
        #endif
        HStack(spacing: SpotiglassDesign.spacingS) {
            // Shared with the playlist row so the two cannot drift apart again (#140).
            // The playing row marks its cover instead of adding a column, so every
            // cover in the panel starts on the same edge (#428).
            ArtworkView(url: item.albumArtURL, size: TrackRowMetrics.artworkSize)
                .overlay(alignment: .bottomTrailing) {
                    if isCurrent {
                        PlayingArtworkBadge(isPlaying: isPlaying)
                    }
                }

            VStack(alignment: .leading, spacing: SpotiglassDesign.spacingXXS) {
                Text(item.name)
                    .waxFont(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(TrackRowMetrics.titleLineLimit)
                subtitleLine
            }

            Spacer(minLength: SpotiglassDesign.spacingXS)

            Text(item.durationLabel)
                .waxFont(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, TrackRowMetrics.verticalPadding)
        .padding(.horizontal, TrackRowMetrics.horizontalPadding)
        .contentShape(Rectangle())
        // Single click selects, the way a Mac list row does; playing is the
        // double click (the list watches for it), Return on the selection, or the VoiceOver action below.
        .modifier(
            QueueRowPlayInteractionModifier(
                isPlayable: item.playableURI != nil,
                action: onSelect,
                accessibilityLabel: SpotiglassL10n.string("queue.playNow")
            )
        )
        .accessibilityElement(children: .combine)
        // VoiceOver's show-menu on a row whose menu is the list's.
        .modifier(TrackListRowShowMenuAccessibility(tableMenus: tableMenus, trackID: item.id))
        .accessibilityLabel(
            String(format: SpotiglassL10n.string("queue.item.accessibility"), item.name, item.subtitleInAppLanguage)
        )
        .accessibilityValue(item.durationLabel)
    }

    @ViewBuilder
    private var subtitleLine: some View {
        if item.artistTapTargets.isEmpty {
            Text(item.subtitleInAppLanguage)
                .waxFont(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else {
            HStack(spacing: 0) {
                ForEach(Array(item.artistTapTargets.enumerated()), id: \.element.stableID) { index, target in
                    if index > 0 {
                        Text(SpotiglassL10n.string("common.comma"))
                            .waxFont(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        openArtist(target)
                    } label: {
                        Text(target.nameInAppLanguage)
                            .waxFont(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .buttonStyle(.spotiglassTextLink)
                    .accessibilityLabel(
                        String(format: SpotiglassL10n.string("queue.openArtist"), target.nameInAppLanguage)
                    )
                }
                Spacer(minLength: 0)
            }
            .lineLimit(1)
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item && lhs.isCurrent == rhs.isCurrent && lhs.isPlaying == rhs.isPlaying
            && lhs.locale == rhs.locale
    }
}

private struct QueueRowPlayInteractionModifier: ViewModifier {
    let isPlayable: Bool
    let action: () -> Void
    let accessibilityLabel: String

    @ViewBuilder
    func body(content: Content) -> some View {
        if isPlayable {
            content
                .accessibilityAddTraits(.isButton)
                .accessibilityAction(named: Text(accessibilityLabel), action)
        } else {
            content
        }
    }
}

/// A removal's ⌘Z (#628). The undo is registered right away, inside the click or key press, on
/// the undo manager of the window the Edit menu asks: registered after the player answered, it
/// missed that event and ⌘Z found nothing to undo. Each removal is its own undo target, so
/// taking one back (its Undo button, or a removal that failed) leaves the ⌘Z of the removals
/// before it in place.
@MainActor
final class QueueRemovalUndo {
    /// Set once the player answered; until then ⌘Z has nothing to put back.
    private(set) var receipt: QueueRemovalReceipt?
    /// The removal itself, so a ⌘Z pressed before the player answered can wait for it.
    private var result: Task<QueueRemovalReceipt?, Never>?
    private weak var manager: UndoManager?

    /// Removals whose ⌘Z is still registered, so the Undo button (in any window) can take back
    /// exactly its own. As many as the player keeps for Undo.
    private static var registered: [QueueRemovalUndo] = []
    private static let limit = 10

    private init(manager: UndoManager?) {
        self.manager = manager
    }

    @discardableResult
    static func run(
        on manager: UndoManager?,
        queue: QueueViewModel,
        _ removal: @escaping () async -> QueueRemovalReceipt?
    ) -> Task<Void, Never> {
        let undo = QueueRemovalUndo(manager: manager)
        registered.append(undo)
        // The player keeps as many removals for Undo: an older ⌘Z could only fail, so it goes.
        while registered.count > limit { registered.first?.withdraw() }
        // The handler holds the target itself: the undo manager doesn't keep it alive.
        manager?.registerUndo(withTarget: undo) { [queue, undo] _ in
            QueueRemovalUndo.forget(undo)
            // ⌘Z right after the removal waits for the player's answer instead of doing nothing.
            Task { @MainActor in
                guard let receipt = await undo.result?.value else { return }
                await queue.undoRemoval(receipt)
            }
        }
        manager?.setActionName(SpotiglassL10n.string("queue.remove.undoName"))
        let result = Task { await removal() }
        undo.result = result
        return Task {
            undo.receipt = await result.value
            if undo.receipt == nil { undo.withdraw() }
        }
    }

    /// Takes the ⌘Z of this removal off the Edit menu: its Undo button was used.
    static func withdraw(_ receipt: QueueRemovalReceipt) {
        registered.first { $0.receipt?.id == receipt.id }?.withdraw()
    }

    private func withdraw() {
        Self.forget(self)
        manager?.removeAllActions(withTarget: self)
    }

    private static func forget(_ undo: QueueRemovalUndo) {
        registered.removeAll { $0 === undo }
    }
}

/// A move's ⌘Z (#1059), registered inside the drop like a removal's, so the Edit menu has it
/// at once; pressed before the player answered, it waits for the move. A move that moved
/// nothing takes its ⌘Z off again.
@MainActor
final class QueueMoveUndo {
    private weak var manager: UndoManager?

    private init(manager: UndoManager?) {
        self.manager = manager
    }

    @discardableResult
    static func run(
        on manager: UndoManager?,
        queue: QueueViewModel,
        _ move: @escaping () async -> QueueMoveReceipt?
    ) -> Task<Void, Never> {
        let undo = QueueMoveUndo(manager: manager)
        let result = Task { await move() }
        // The handler holds the target itself: the undo manager doesn't keep it alive.
        manager?.registerUndo(withTarget: undo) { [queue, undo] _ in
            _ = undo
            Task { @MainActor in
                guard let receipt = await result.value else { return }
                await queue.undoMove(receipt)
            }
        }
        manager?.setActionName(SpotiglassL10n.string("queue.move.undoName"))
        return Task {
            if await result.value == nil { undo.manager?.removeAllActions(withTarget: undo) }
        }
    }
}

/// The bar that says what a removal took out of the queue, with its Undo (#628). It goes by
/// itself after a while; ⌘Z still undoes it then.
struct QueueRemovalNotice: View {
    let removal: QueueRemovalReceipt
    let undo: () -> Void
    let dismiss: () -> Void

    static let visibleDuration: Duration = .seconds(6)

    var body: some View {
        HStack(spacing: SpotiglassDesign.spacingS) {
            Text(SpotiglassL10n.format("queue.removed.count", Int64(removal.count)))
                .waxFont(.callout.weight(.medium))
                .lineLimit(1)
            Spacer(minLength: SpotiglassDesign.spacingS)
            Button(SpotiglassL10n.string("queue.undo"), action: undo)
                .buttonStyle(.spotiglassTextLink)
                .waxFont(.callout.weight(.semibold))
                .foregroundStyle(.spotiglassAccent)
                .help(SpotiglassL10n.string("queue.undo.help"))
        }
        .padding(.horizontal, SpotiglassDesign.spacingM)
        .padding(.vertical, SpotiglassDesign.spacingXS)
        .spotiglassGlassCapsule()
        .accessibilityElement(children: .contain)
        .task(id: removal.id) {
            try? await Task.sleep(for: Self.visibleDuration)
            guard !Task.isCancelled else { return }
            dismiss()
        }
    }
}

/// Sets up the queue's table, which SwiftUI has no way to: its section titles stay in place, and a
/// closed queue, which stays built, is hidden once it has slid out.
///
/// A title floating at the top of the list (#976) draws a band of the table's own background, which
/// showed as a light strip across the window's glass behind "Now playing". SwiftUI's `disabled`
/// alone left Tab stopping at the table, and its rows in every pass AppKit makes over the window's
/// views (#673).
private struct QueueListTable: NSViewRepresentable {
    let queue: QueuePanelFollowing<QueueViewModel>
    let isReachable: Bool

    func makeNSView(context: Context) -> Probe { Probe(queue: queue, isReachable: isReachable) }

    func updateNSView(_ nsView: Probe, context: Context) {
        if nsView.isReachable != isReachable { nsView.isReachable = isReachable }
    }

    final class Probe: NSView {
        private let queue: QueuePanelFollowing<QueueViewModel>
        private weak var table: NSTableView?
        private var opening: AnyCancellable?
        var isReachable: Bool {
            didSet { showOrHide() }
        }

        init(queue: QueuePanelFollowing<QueueViewModel>, isReachable: Bool) {
            self.queue = queue
            self.isReachable = isReachable
            super.init(frame: .zero)
            opening = queue.openChanges.sink { [weak self] open in
                if open { self?.showOrHide() }
            }
        }

        /// It shows from the frame that opens it, which `isReachable` only follows, until it has slid out.
        /// The table and not its scroll view, which flashes its scroll bar when it comes back.
        private func showOrHide() {
            table?.isHidden = !queue.isOpen && !isReachable
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            // The table joins the window in the same pass; it is there once that pass is done.
            DispatchQueue.main.async { [weak self] in
                guard let self, let table = TrackListTableFocus.table(around: self) else { return }
                self.table = table
                table.floatsGroupRows = false
                showOrHide()
            }
        }
    }
}
