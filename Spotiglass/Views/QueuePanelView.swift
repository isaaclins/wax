import AppKit
import SwiftUI

struct QueuePanelView: View {
    @ObservedObject var queueViewModel: QueueViewModel
    @ObservedObject var playbackViewModel: PlaybackSessionViewModel
    let openArtist: (ArtistTapTarget) -> Void
    /// Builds the shared track-operations menu for the rows a right-click acts on: the
    /// selection when the clicked row is in it, else the clicked row. The browser owns the
    /// mutation model, while the queue keeps its row design and selection logic independent of it.
    let trackOpsMenuItems: (([QueueItem]) -> AnyView)?
    /// Looks up what the menus of the rows on screen show, such as whether a song is in Liked
    /// Songs, before a right-click opens one (#728).
    let prepareMenus: (@MainActor ([TrackRowViewModel]) -> Void)?
    @State private var rowsOnScreen = TrackListRealizedRows()

    /// Drives the list's own selection, which is what makes the rows reachable
    /// with the arrow keys and gives them a de-emphasized highlight when the
    /// panel is not focused. Return plays the first selected row (#123); several rows can be
    /// selected like in every other track list (click, shift-click, command-click, command-A),
    /// and Delete takes them out of the queue (#628).
    @State private var selectedItemIDs: Set<QueueItem.ID> = []
    /// A click on a row could select it without focusing the list (a row's double-click gesture
    /// took the mouse-down then), which left the selection grey and the keys unheard (#628).
    @FocusState private var isListFocused: Bool
    /// Watches the list's mouse-downs for a double-click on a selected row, as the playlist's list
    /// does. A double-click gesture on each row held every single click back until macOS knew it
    /// wasn't the first of two, so a click took about 380 ms to show its selection (#1215).
    @State private var tableFocus = TrackListTableFocus()
    @Environment(\.undoManager) private var undoManager

    init(
        queueViewModel: QueueViewModel,
        playbackViewModel: PlaybackSessionViewModel,
        openArtist: @escaping (ArtistTapTarget) -> Void,
        trackOpsMenuItems: (([QueueItem]) -> AnyView)? = nil,
        prepareMenus: (@MainActor ([TrackRowViewModel]) -> Void)? = nil
    ) {
        _queueViewModel = ObservedObject(wrappedValue: queueViewModel)
        _playbackViewModel = ObservedObject(wrappedValue: playbackViewModel)
        self.openArtist = openArtist
        self.trackOpsMenuItems = trackOpsMenuItems
        self.prepareMenus = prepareMenus
    }

    /// Looks the row's song up for its menu once the row is on screen (#728).
    private func preparesMenu(of item: QueueItem) -> PreparesTrackMenu {
        PreparesTrackMenu(
            uri: item.uri, track: { TrackRowViewModel(queueItem: item) }, rowsOnScreen: rowsOnScreen,
            prepareMenus: prepareMenus)
    }

    var body: some View {
        #if DEBUG
            let _ = ViewBodyTally.record("QueuePanelView")
        #endif
        VStack(alignment: .leading, spacing: 0) {
            // Its own view: it doesn't run again when the selection changes (#1261).
            QueuePanelHeader(queueViewModel: queueViewModel, playbackViewModel: playbackViewModel) {
                remove { await queueViewModel.clearUpcoming() }
            }
            .equatable()

            if let error = queueViewModel.lastError {
                errorBanner(error)
                    .transition(
                        .move(edge: .top).combined(with: .opacity)
                    )
            }

            queueList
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
        .tallyWhileOnScreen("QueuePanelView")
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

    /// One list owns the whole queue, so it also owns the scrolling. The panel
    /// used to be a `ScrollView` wrapping plain stacks, which meant the rows had
    /// no selection, no keyboard traversal and no row semantics for VoiceOver
    /// (#112, #123).
    @ViewBuilder
    private var queueList: some View {
        let _ = tableFocus.setDoubleClick { playFirstSelected() }
        List(selection: $selectedItemIDs) {
            nowPlayingSection
            upNextSection
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .background(QueueListHeaders())
        .background(TrackListTableFocus.Probe(focus: tableFocus))
        .focused($isListFocused)
        .onChange(of: selectedItemIDs) {
            if !selectedItemIDs.isEmpty { isListFocused = true }
        }
        .onKeyPress(.return) {
            playFirstSelected() ? .handled : .ignored
        }
        .onDeleteCommand {
            removeSelection(including: nil)
        }
        // Rows are known by their place in the queue, so once the queue changed (a song ended,
        // a removal) a kept selection would point at other songs. Polls that find the same
        // queue keep it.
        .onChange(of: queueViewModel.upcomingItems.map(\.uri)) {
            selectedItemIDs = []
        }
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
        ([queueViewModel.nowPlayingItem].compactMap { $0 } + queueViewModel.upcomingItems)
            .filter { selectedItemIDs.contains($0.id) }
    }

    /// The rows a right-click on `item` acts on: the whole selection when the row is part of
    /// it, else the row alone, like a Finder or Music list.
    private func menuTargets(for item: QueueItem) -> [QueueItem] {
        selectedItemIDs.contains(item.id) && selectedItemIDs.count > 1 ? selectedItemsInOrder : [item]
    }

    /// The upcoming rows Remove takes out for a right-click on `item` (or the selection for
    /// the Delete key, `item` nil).
    private func removalIDs(for item: QueueItem?) -> Set<QueueItem.ID> {
        let targets = item.map(menuTargets(for:)) ?? selectedItemsInOrder
        let upcoming = Set(queueViewModel.upcomingItems.map(\.id))
        return Set(targets.map(\.id)).intersection(upcoming)
    }

    private func removeSelection(including item: QueueItem?) {
        let ids = removalIDs(for: item)
        guard queueViewModel.canEditQueue, !ids.isEmpty else { return }
        selectedItemIDs.subtract(ids)
        remove { await queueViewModel.removeItems(withIDs: ids) }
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

    /// Remove for the queue's own rows: the item when the service can, else a line saying it
    /// can't, so there's no Remove that does nothing (Spotify, #628).
    @ViewBuilder
    private func removeMenuItem(for item: QueueItem) -> some View {
        if queueViewModel.canEditQueue {
            let count = removalIDs(for: item).count
            Button(SpotiglassL10n.format("queue.remove.selection", Int64(count))) {
                removeSelection(including: item)
            }
            .keyboardShortcut(.delete, modifiers: [])
        } else {
            Text(SpotiglassL10n.format("queue.remove.unavailable", queueViewModel.provider.service.displayName))
        }
    }

    /// The playing row sits right in the section, tagged as the list's row itself: tagged inside
    /// a stack that switched between it and "Nothing playing", the list refused to select it, so
    /// a click left the selection where it was and ↑ stopped at Up next (#1215).
    @ViewBuilder
    private var nowPlayingSection: some View {
        Section {
            if let item = queueViewModel.nowPlayingItem {
                QueueRowView(
                    item: item,
                    isCurrent: true,
                    isPlaying: queueViewModel.isPlaybackPlaying,
                    isSelected: selectedItemIDs.contains(item.id),
                    onSelect: {
                        Task { await queueViewModel.playItem(item) }
                    },
                    openArtist: openArtist,
                    trackOpsMenuItems: trackOpsMenuItems.map { builder in
                        { builder(menuTargets(for: item)) }
                    },
                    menuTargetIDs: menuTargets(for: item).map(\.id),
                    canEditQueue: queueViewModel.canEditQueue
                )
                .modifier(preparesMenu(of: item))
                .id("now-playing-row:\(item.id)")
                .tag(item.id)
                .transition(.opacity.combined(with: .scale(scale: 0.98)))
            } else {
                Text(SpotiglassL10n.string("queue.nothingPlaying"))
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
                Text(upNextEmptyMessage)
                    .waxFont(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(SpotiglassDesign.spacingM)
                    .background(
                        .secondary.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: SpotiglassDesign.cornerS, style: .continuous)
                    )
                    .transition(.opacity)
            } else {
                ForEach(queueViewModel.upcomingItems) { item in
                    QueueRowView(
                        item: item,
                        isCurrent: false,
                        isPlaying: false,
                        isSelected: selectedItemIDs.contains(item.id),
                        onSelect: {
                            Task { await queueViewModel.playItem(item) }
                        },
                        openArtist: openArtist,
                        removeMenuItem: { AnyView(removeMenuItem(for: item)) },
                        trackOpsMenuItems: trackOpsMenuItems.map { builder in
                            { builder(menuTargets(for: item)) }
                        },
                        menuTargetIDs: menuTargets(for: item).map(\.id),
                        canEditQueue: queueViewModel.canEditQueue
                    )
                    .modifier(preparesMenu(of: item))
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

    private var upNextEmptyMessage: String {
        if playbackViewModel.repeatMode == .track {
            return SpotiglassL10n.string("queue.upNext.empty.repeat")
        }
        return SpotiglassL10n.string("queue.upNext.empty.default")
    }
}

/// The queue's title, its count line and its buttons. Equal while it shows the same models, so
/// a selection change in the list below doesn't run it again; the models it observes still do (#1261).
private struct QueuePanelHeader: View, Equatable {
    @ObservedObject var queueViewModel: QueueViewModel
    @ObservedObject var playbackViewModel: PlaybackSessionViewModel
    /// Clear: takes the upcoming songs out, with its ⌘Z.
    let clear: () -> Void

    var body: some View {
        #if DEBUG
            let _ = ViewBodyTally.record("QueuePanelHeader")
        #endif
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
        lhs.queueViewModel === rhs.queueViewModel && lhs.playbackViewModel === rhs.playbackViewModel
    }
}

/// The ∞ button beside Shuffle, like Autoplay at the top of the Music app's Playing Next
/// (#613): accent coloured while on. Hidden where the service offers no suggestions.
struct QueueAutoplayButton: View {
    @ObservedObject var autoplay: QueueAutoplay

    var body: some View {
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

    var body: some View {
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
    /// Whether the list has the row selected: the list paints that, and the row adds a tint only once
    /// the list paints it grey (#1214).
    var isSelected = false
    let onSelect: () -> Void
    let openArtist: (ArtistTapTarget) -> Void
    /// Remove from Queue for an upcoming row; `nil` for the playing one.
    var removeMenuItem: (() -> AnyView)? = nil
    let trackOpsMenuItems: (() -> AnyView)?
    /// The songs its menu acts on (the selection when the row is part of it) and whether Remove
    /// can take them out: what the menu shows besides the row's own song (#1261).
    var menuTargetIDs: [QueueItem.ID] = []
    var canEditQueue = false

    @State private var isHovering = false
    @Environment(\.spotiglassLocale) private var locale

    var body: some View {
        // Everything but the background, apart: a click or an arrow key in the list changes only
        // the background of the rows it moves between, and no row builds its song and menu again
        // for it (#1261). The background stays out here: set inside a view compared on its own,
        // the list never saw it.
        QueueRowContent(
            item: item, isCurrent: isCurrent, isPlaying: isPlaying, onSelect: onSelect, openArtist: openArtist,
            removeMenuItem: removeMenuItem, trackOpsMenuItems: trackOpsMenuItems, menuTargetIDs: menuTargetIDs,
            canEditQueue: canEditQueue, locale: locale
        )
        .equatable()
        .listRowBackground(Self.highlight(isSelected: isSelected, isCurrent: isCurrent, isHovering: isHovering))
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

/// A queue row apart from its background: its song (artwork marked while it plays, title, artists,
/// length), its menu and what VoiceOver reads. Equal while those stay the same. Every queue row ran
/// all of this again for each click or arrow key in the list, because its closures are new each
/// time the list runs: selecting the playing song took over 50 ms (#1261). The closures read the
/// queue and the selection as they run, so a kept row still acts on the queue of the moment; what
/// its menu lists is in ``menuTargetIDs``, which is compared.
struct QueueRowContent: View, Equatable {
    let item: QueueItem
    let isCurrent: Bool
    let isPlaying: Bool
    let onSelect: () -> Void
    let openArtist: (ArtistTapTarget) -> Void
    let removeMenuItem: (() -> AnyView)?
    let trackOpsMenuItems: (() -> AnyView)?
    let menuTargetIDs: [QueueItem.ID]
    let canEditQueue: Bool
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
        .contextMenu {
            if item.playableURI != nil {
                Button(SpotiglassL10n.string("queue.playNow"), action: onSelect)
            }
            if let removeMenuItem {
                Divider()
                removeMenuItem()
            }
            if let trackOpsMenuItems {
                Divider()
                trackOpsMenuItems()
            }
        }
        .accessibilityElement(children: .combine)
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
            && lhs.menuTargetIDs == rhs.menuTargetIDs && lhs.canEditQueue == rhs.canEditQueue
            && (lhs.removeMenuItem == nil) == (rhs.removeMenuItem == nil)
            && (lhs.trackOpsMenuItems == nil) == (rhs.trackOpsMenuItems == nil) && lhs.locale == rhs.locale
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

/// Keeps the queue's section titles in place instead of floating at the top of the list (#976):
/// a floating title draws a band of the table's own background, which showed as a light strip
/// across the window's glass behind "Now playing".
private struct QueueListHeaders: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }

    func updateNSView(_ nsView: Probe, context: Context) {}

    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            // The table joins the window in the same pass; it is there once that pass is done.
            DispatchQueue.main.async { [weak self] in
                guard let self, let table = TrackListTableFocus.table(around: self) else { return }
                table.floatsGroupRows = false
            }
        }
    }
}
