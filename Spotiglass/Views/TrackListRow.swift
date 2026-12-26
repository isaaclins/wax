import SwiftUI

/// Geometry every row that renders a track shares.
///
/// The playlist row and the queue row had drifted into two designs of the same
/// thing: 40 against 44 point artwork, one against two title lines, different
/// padding, and hover tints a hundredth of an alpha apart, which reads as a
/// rendering bug rather than a state. The playlist row is the reference,
/// because it is the one backed by a real Mac table (#140).
enum TrackRowMetrics {
    static let artworkSize: CGFloat = SpotiglassDesign.Layout.trackRowArtworkSize
    static let verticalPadding: CGFloat = SpotiglassDesign.spacingXS
    static let horizontalPadding: CGFloat = SpotiglassDesign.spacingXS
    static let titleLineLimit: Int = 1
    /// The row that is playing right now.
    static let currentTintOpacity: Double = 0.10
    /// Pointer feedback, only on surfaces that draw their own highlights.
    static let hoverTintOpacity: Double = 0.05
    /// A selected row in a stack (search results, Home), where no table paints the selection.
    static let selectedTintOpacity: Double = 0.16
    /// Accent over a selected row of a list that doesn't have the keyboard, where macOS paints the
    /// selection the same grey as the playing row (#1214).
    static let unfocusedSelectionTintOpacity: Double = 0.30
}

enum TrackRowVisualState: Equatable {
    case unselected
    case selected
    case current
    case selectedAndCurrent

    static func resolve(isSelected: Bool, isCurrent: Bool) -> Self {
        switch (isSelected, isCurrent) {
        case (true, true): .selectedAndCurrent
        case (true, false): .selected
        case (false, true): .current
        case (false, false): .unselected
        }
    }

    var showsSelectionIndicator: Bool {
        self == .selected || self == .selectedAndCurrent
    }
}

enum TrackRowPlaybackAction: Equatable {
    case play
    case pause

    var label: String {
        switch self {
        case .play:
            SpotiglassL10n.string("browser.track.play")
        case .pause:
            SpotiglassL10n.string("playback.pause")
        }
    }

    var iconSystemName: String {
        switch self {
        case .play:
            "play.fill"
        case .pause:
            "pause.fill"
        }
    }
}

enum TrackRowPlaybackInvocation: Equatable {
    case toggle(action: TrackRowPlaybackAction)
    case play(uri: String)
    case unavailable

    var isAvailable: Bool {
        self != .unavailable
    }

    var action: TrackRowPlaybackAction {
        switch self {
        case .toggle(let action):
            action
        case .play:
            .play
        case .unavailable:
            .play
        }
    }

    var label: String {
        action.label
    }

    var iconSystemName: String {
        action.iconSystemName
    }
}

extension View {
    /// `.foregroundStyle` for the text of a song row, for `.primary` and `.secondary`: the same
    /// colours, laid over the drawn letters instead of drawn with them.
    ///
    /// In a row the table draws blue those two colours change, and SwiftUI then drew every text of the
    /// row again, a large part of what ⌘A cost for the rows on screen (#1417). Here the letters stay
    /// as they are drawn and only the colour multiplied over them changes.
    ///
    /// Drawn black in light mode, then turned white for that: macOS draws dark letters a little
    /// thinner than light ones, and a row that isn't selected keeps the letters it always had.
    ///
    /// Emoji have colours of their own, which this would paint over. A text with one is drawn in its
    /// colour as before.
    func trackRowTextColor(_ color: Color, of text: String, in scheme: ColorScheme) -> some View {
        let isRecoloured = !text.mayHaveEmoji
        return foregroundStyle(!isRecoloured ? color : scheme == .dark ? .white : .black)
            // Not in dark mode: letters brighter than white would lose the grey of `.secondary`.
            .brightness(isRecoloured && scheme != .dark ? 1 : 0)
            .colorMultiply(isRecoloured ? color : .white)
    }
}

extension String {
    /// Whether a character of this may be drawn as a colour picture. Also true for the few signs that
    /// can be either, like ™.
    fileprivate var mayHaveEmoji: Bool {
        // Digits, # and * are emoji only with a character after them that isn't ASCII.
        unicodeScalars.contains { !$0.isASCII && ($0.properties.isEmoji || $0 == "\u{FE0F}" || $0 == "\u{20E3}") }
    }
}

struct TrackListRow: View {
    /// Width for `m:ss` / `mm:ss` monospaced durations so resize does not reflow every row’s trailing edge.
    private static let durationColumnWidth: CGFloat = SpotiglassDesign.Layout.durationColumnWidth
    /// Source-of-truth row height for the virtualized playlist track list:
    /// 40 pt artwork + 2 * spacingXS (8 pt) padding, so the artwork sits on the
    /// row's centre line with no slack left over.
    static let listRowHeight: CGFloat = SpotiglassDesign.Layout.trackRowHeight

    let trackNumber: Int
    let track: TrackRowViewModel
    let playURI: (String) -> Void
    let togglePlayPause: () -> Void
    let isCurrent: Bool
    let isPlaying: Bool
    /// The artist that was clicked, with the name this row shows for it.
    let openArtist: (MusicArtistRef) -> Void
    /// Selection is normally painted by the enclosing native `List`. The value
    /// is also used for a small accent rail so selection cannot be mistaken for
    /// the current-track waveform. A row of a ``TrackListView`` reads it from the list instead
    /// (``TrackListRowSelection``), so a selection change doesn't build it again (#837).
    var isSelected: Bool = false
    /// Whether the row paints its own selection, now-playing and hover tint, for rows in a plain
    /// stack. A row of a ``TrackListView`` ignores it: the table paints the selection, and the row
    /// paints the playing and hover tint over the same frame (#1204), never over a selected row,
    /// which the waveform and the selection rail mark as playing. Tables pass `false`.
    var drawsRowHighlights: Bool = true
    /// Whether the row handles its own double-click and right-click menu. A ``TrackListView``
    /// handles both for all of its rows (``TrackListRowActions``), so its rows pass `false`: a
    /// row's own menu was built on each mouse-down, and its double-click gesture took the click
    /// from the table (#689). Rows in a plain stack (search results) keep both.
    var handlesClicks: Bool = true
    /// Spotify-side track-ops menu items appended after the existing menu.
    /// Built lazily so closures don't fire until the menu opens.
    var trackOpsMenuItems: (() -> AnyView)? = nil
    /// Shows the play button and the artists' links as when the pointer is on the row. Hover
    /// follows the real pointer, which a test can't move, so a test that clicks them sets this
    /// (#719, #910).
    var showsHoverControls: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    /// The table that opens this row's menu, for a row that has none of its own (#729).
    @Environment(\.trackListTableMenus) private var tableMenus
    /// Whether this list shows each song's album in a column of its own (#1065).
    @Environment(\.trackRowShowsAlbum) private var showsAlbumColumn
    /// Where the album column's link leads: the same place as Go to Album (#1049, #1065).
    @Environment(\.songNavigation) private var songNavigation
    @State private var isHovering: Bool = false

    static func playbackAction(isCurrent: Bool, isPlaying: Bool) -> TrackRowPlaybackAction {
        isCurrent && isPlaying ? .pause : .play
    }

    static func playbackInvocation(
        isCurrent: Bool,
        isPlaying: Bool,
        playableURI: String?
    ) -> TrackRowPlaybackInvocation {
        switch Self.playbackAction(isCurrent: isCurrent, isPlaying: isPlaying) {
        case .pause:
            return .toggle(action: .pause)
        case .play:
            if isCurrent {
                return .toggle(action: .play)
            }
            guard let playableURI = MusicPlayableURI.canonical(playableURI) else {
                return .unavailable
            }
            return .play(uri: playableURI)
        }
    }

    /// What double-clicking `track` with `mark` does, and the first item of its menu.
    static func playbackInvocation(of track: TrackRowViewModel, mark: TrackRowPlaybackMark)
        -> TrackRowPlaybackInvocation
    {
        playbackInvocation(isCurrent: mark.isCurrent, isPlaying: mark.isPlaying, playableURI: track.playableURI)
    }

    static func perform(
        _ invocation: TrackRowPlaybackInvocation,
        playURI: (String) -> Void,
        togglePlayPause: () -> Void
    ) {
        switch invocation {
        case .toggle:
            togglePlayPause()
        case .play(let uri):
            playURI(uri)
        case .unavailable:
            break
        }
    }

    private var rowPlaybackInvocation: TrackRowPlaybackInvocation {
        Self.playbackInvocation(
            isCurrent: isCurrent,
            isPlaying: isPlaying,
            playableURI: track.playableURI
        )
    }

    private static func isPinned(_ track: TrackRowViewModel, in store: PinnedItemsStore) -> Bool {
        guard let spotifyTrackID = track.spotifyTrackID else { return false }
        return store.isPinned(spotifyID: spotifyTrackID, kind: .track)
    }

    private func accessibilityStatusSuffix(isPinned: Bool) -> String {
        var suffix = isCurrent ? SpotiglassL10n.string("browser.trackRow.nowPlaying") : ""
        if isPinned {
            suffix += ", \(SpotiglassL10n.string("browser.pinned"))"
        }
        // The badge ("Explicit", "Unavailable", "Episode", "Local") was drawn as
        // a capsule and the unplayable state was carried by dimmed text alone,
        // and the explicit row label replaced the combined children, so both
        // were lost to VoiceOver: colour was the only carrier of "you cannot
        // play this" (#114).
        if let badge = track.badgeText, !badge.isEmpty {
            suffix += ", \(badge)"
        }
        if track.isInLibrary {
            suffix += ", \(SpotiglassL10n.string("browser.inYourLibrary"))"
        }
        return suffix
    }

    var body: some View {
        // Whether this song is pinned, read on its own: a pin of anything else leaves the row
        // alone, where observing the pins rendered every visible row on each one (#797).
        PinnedValueReader(
            fallback: false,
            value: { [track] store in Self.isPinned(track, in: store) },
            content: { isPinned in rowContent(isPinned: isPinned) }
        )
    }

    @ViewBuilder
    private func rowContent(isPinned: Bool) -> some View {
        #if DEBUG
            let _ = ViewBodyTally.record("TrackListRow:\(track.id)")
            // What the row shows of the player, so a test can tell a row came in with the current state.
            let _ = ViewBodyTally.record(
                "TrackListRowMark:\(track.id):\(isPlaying ? "playing" : isCurrent ? "paused" : "none")")
        #endif
        HStack(spacing: SpotiglassDesign.spacingS) {
            leadingColumn
                .frame(width: SpotiglassDesign.Layout.trackNumberColumnWidth, alignment: .trailing)

            ArtworkView(url: track.artworkURL, size: TrackRowMetrics.artworkSize)
                .overlay(alignment: .topTrailing) {
                    if isPinned {
                        PinnedBadge(scale: .compact)
                            .accessibilityElement()
                    }
                }

            TrackRowColumnsLayout(showsAlbum: albumColumn != nil) {
                titleAndArtists
                if let albumColumn {
                    TrackAlbumLink(
                        album: albumColumn, isLink: isHovering || showsHoverControls,
                        open: { songNavigation?.openAlbum(albumColumn, track) })
                }
            }

            Text(track.durationText)
                .waxFont(.caption.monospacedDigit())
                .trackRowTextColor(.secondary, of: track.durationText, in: colorScheme)
                .frame(width: Self.durationColumnWidth, alignment: .trailing)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.vertical, TrackRowMetrics.verticalPadding)
        .padding(.horizontal, TrackRowMetrics.horizontalPadding)
        .background(alignment: .leading) { selectionLook }
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
        }
        .modifier(
            TrackListRowClickHandling(
                isOn: handlesClicks,
                invocation: rowPlaybackInvocation,
                activate: activate,
                menuItems: trackOpsMenuItems
            )
        )
        .accessibilityElement(children: .combine)
        // VoiceOver's show-menu (VO-Shift-M) on a row of a track table, whose menu is the table's.
        .modifier(TrackListRowShowMenuAccessibility(tableMenus: handlesClicks ? nil : tableMenus, trackID: track.id))
        // The only activation used to be a raw double-tap gesture, which SwiftUI
        // never surfaces to assistive technology, and the play button existed
        // only while the pointer hovered. So VoiceOver could read a track but
        // never start one (#109).
        .modifier(
            TrackListRowActivationAccessibilityModifier(
                invocation: rowPlaybackInvocation,
                action: activate
            )
        )
        .accessibilityLabel(
            String(
                format: SpotiglassL10n.string("browser.trackRow.accessibility"),
                "\(trackNumber)",
                track.title,
                // The album too in a list that shows albums (#1065), so VoiceOver hears what Go to
                // Album opens; also when a narrow window has made room by hiding the column.
                albumColumn.map { "\(track.subtitle), \($0.name)" } ?? track.subtitle,
                track.durationText,
                accessibilityStatusSuffix(isPinned: isPinned)
            )
        )
    }

    /// The song's title, its marks and its artists.
    private var titleAndArtists: some View {
        VStack(alignment: .leading, spacing: SpotiglassDesign.spacingXXS) {
            HStack {
                Text(track.title)
                    .waxFont(.headline)
                    .trackRowTextColor(track.isUnavailable ? .secondary : .primary, of: track.title, in: colorScheme)
                    .lineLimit(TrackRowMetrics.titleLineLimit)

                if let badgeText = track.badgeText {
                    Text(badgeText)
                        .waxFont(.caption2.weight(.medium))
                        .padding(SpotiglassDesign.Layout.badgeInsets)
                        .background(.secondary.opacity(0.15), in: Capsule())
                }

                if track.isInLibrary {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.spotiglassAccent)
                        .help(SpotiglassL10n.string("browser.inYourLibrary"))
                        .accessibilityHidden(true)
                }
            }

            artistSubtitle
        }
    }

    /// The album the row shows in its own column (#1065): only where the list asks for it (not on
    /// the album's own page), for a song on a named album, and when the browser can open albums.
    private var albumColumn: AlbumTapTarget? {
        guard showsAlbumColumn, songNavigation != nil, let album = track.album, !album.name.isEmpty else {
            return nil
        }
        return album
    }

    @ViewBuilder
    private var artistSubtitle: some View {
        if track.artistRefs.isEmpty {
            SongCreditLinks(track: track, areLinks: isHovering || showsHoverControls)
        } else {
            TrackArtistLinks(refs: track.artistRefs, areLinks: isHovering || showsHoverControls, openArtist: openArtist)
        }
    }

    /// Routes the same named action used by the context menu and hover control.
    private func activate() {
        Self.perform(rowPlaybackInvocation, playURI: playURI, togglePlayPause: togglePlayPause)
    }

    @ViewBuilder
    private var leadingColumn: some View {
        if isHovering || showsHoverControls, rowPlaybackInvocation.isAvailable {
            // A real button, so a single click still activates even though the
            // row itself now hands single clicks to the list for selection.
            Button(action: activate) {
                Image(systemName: rowPlaybackInvocation.iconSystemName)
                    .foregroundStyle(.spotiglassAccent)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(rowPlaybackInvocation.label)
            .accessibilityLabel(rowPlaybackInvocation.label)
            .trackRowButtonArea()
        } else if isCurrent {
            PlayingWaveformIcon(isPlaying: isPlaying)
                .frame(maxWidth: .infinity, alignment: .center)
        } else {
            // Verbatim: a string literal would make the number a key to look up in the app's
            // language, and macOS reads that language's whole strings file again for each
            // lookup. Every row a selection change touched paid for it, over a millisecond
            // each (#837).
            Text(verbatim: String(trackNumber))
                .waxFont(.callout.monospacedDigit())
                .trackRowTextColor(.secondary, of: String(trackNumber), in: colorScheme)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private var selectionLook: TrackRowSelectionLook {
        TrackRowSelectionLook(
            trackID: track.id, isSelected: isSelected, isCurrent: isCurrent, isHovering: isHovering,
            drawsRowHighlights: drawsRowHighlights)
    }
}

/// A song row's artists, each name a link while the pointer is on the row (#910). Two or three
/// link buttons a row, each with its own hover and pointer, were most of what a song row cost to
/// build: about 5 of the 38 ms an artist page with its saved songs on screen took to open. A name
/// can only be clicked with the pointer on its row, so until then the row shows the same text, and
/// VoiceOver opens the artist from the name either way.
struct TrackArtistLinks: View {
    let refs: [MusicArtistRef]
    /// Whether the names are link buttons: the pointer is on the row.
    let areLinks: Bool
    let openArtist: (MusicArtistRef) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(refs.enumerated()), id: \.element.id) { index, ref in
                if index > 0 {
                    Text(SpotiglassL10n.string("common.comma"))
                        .waxFont(.caption)
                        .trackRowTextColor(.secondary, of: SpotiglassL10n.string("common.comma"), in: colorScheme)
                }
                link(ref)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private func link(_ ref: MusicArtistRef) -> some View {
        let name = Text(ref.name)
            .waxFont(.caption)
            .trackRowTextColor(.secondary, of: ref.name, in: colorScheme)
        if areLinks {
            Button {
                openArtist(ref)
            } label: {
                name
            }
            .buttonStyle(.spotiglassTextLink)
            .trackRowButtonArea()
        } else {
            name
                .accessibilityAddTraits(.isButton)
                .accessibilityAction(.default) { openArtist(ref) }
        }
    }
}

/// The artists of a song listed with only its credit text (an Apple Music saved song, a catalog
/// song from search or Home), each a link while the pointer is on the row, as with
/// ``TrackArtistLinks`` (#1060). The artists the list already read for its menus show at once;
/// once the pointer rests on the row, the song's own artists are read and each one's artist page
/// is looked up: a name with no page, or a song whose artists can't be read, stays plain text.
struct SongCreditLinks: View {
    let track: TrackRowViewModel
    /// Whether the names are link buttons: the pointer is on the row.
    let areLinks: Bool

    /// How long the pointer stays on a row before its artists are read: a row it only crosses
    /// (scrolling with the pointer on the list, passing over it) looks nothing up.
    var restBeforeReading: @Sendable () async -> Void = {
        // try?: a cancelled wait is the pointer leaving; the read checks for it after.
        try? await Task.sleep(for: .milliseconds(150))
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.songNavigation) private var songNavigation
    @State private var artists: [SongCreditArtist]?
    @State private var reading: Task<Void, Never>?

    var body: some View {
        #if DEBUG
            let _ = ViewBodyTally.record("SongCreditLinks:\(track.id)")
        #endif
        content
            .onChange(of: areLinks, initial: true) { _, areLinks in
                reading?.cancel()
                reading = nil
                if areLinks { readArtists() }
            }
            .onDisappear { reading?.cancel() }
    }

    @ViewBuilder
    private var content: some View {
        if let artists, artists.contains(where: \.isLinked), let songNavigation {
            let segments = PlaylistBrowserTapTargetNavigation.creditSegments(
                track.subtitle, artists: artists, separator: SpotiglassL10n.string("common.comma"))
            HStack(spacing: 0) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                    piece(segment, navigation: songNavigation)
                        .lineLimit(1)
                }
            }
        } else {
            Text(track.subtitle)
                .waxFont(.caption)
                .trackRowTextColor(.secondary, of: track.subtitle, in: colorScheme)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private func piece(
        _ segment: PlaylistBrowserTapTargetNavigation.CreditSegment, navigation: SongNavigation
    ) -> some View {
        let text = Text(segment.text)
            .waxFont(.caption)
            .trackRowTextColor(.secondary, of: segment.text, in: colorScheme)
        if let artist = segment.artist {
            if areLinks {
                Button {
                    navigation.openArtist(artist, track)
                } label: {
                    text
                }
                .buttonStyle(.spotiglassTextLink)
                .trackRowButtonArea()
            } else {
                text
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction(.default) { navigation.openArtist(artist, track) }
            }
        } else {
            text
        }
    }

    /// The song's artists as far as they are known now, then read with their artist pages once
    /// the pointer has rested on the row. Read on every visit: what was read is remembered, so
    /// that costs nothing, and a read or lookup that failed (offline) is tried again.
    private func readArtists() {
        guard let songNavigation else { return }
        if artists == nil { artists = songNavigation.knownCreditArtists(track) }
        reading = Task {
            await restBeforeReading()
            guard !Task.isCancelled else { return }
            artists = await songNavigation.readCreditArtists(track)
        }
    }
}

extension EnvironmentValues {
    /// Whether the song rows below show each song's album in a column of their own (#1065): set by
    /// Liked Songs, playlists, search and artist pages, not by an album's own page.
    @Entry var trackRowShowsAlbum: Bool = false
}

/// A song row's title and artists, and its album in a column of its own (#1065).
///
/// The album column takes a share of the row's width, so it stands at the same place in every row
/// of a list, and it goes away as a whole when the window gets narrow, before the title column is
/// cut short. The layout decides from the width the row is given, which is the same for every
/// row, so all rows show or hide it together, in the same frame, without measuring the list first.
struct TrackRowColumnsLayout: Layout {
    /// Whether the second subview is an album column.
    let showsAlbum: Bool

    /// The album column's share of the room after the fixed columns, and its bounds.
    static let albumShare: CGFloat = 0.4
    static let albumWidthRange: ClosedRange<CGFloat> = 120...320
    /// The room the title and artists keep before the album column gives way.
    static let titleMinimumWidth: CGFloat = 220
    static let spacing: CGFloat = SpotiglassDesign.spacingM

    /// The album column's width in a row region `width` wide, or `nil` when it doesn't fit.
    static func albumWidth(in width: CGFloat) -> CGFloat? {
        let album = min(max(width * albumShare, albumWidthRange.lowerBound), albumWidthRange.upperBound)
        return width - album - spacing >= titleMinimumWidth ? album : nil
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let title = subviews.first else { return .zero }
        let titleSize = title.sizeThatFits(proposal)
        // Flexible like the spacer that used to follow the title: the row's whole middle.
        return CGSize(width: proposal.width ?? titleSize.width, height: titleSize.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let title = subviews.first else { return }
        let albumWidth = showsAlbum && subviews.count > 1 ? Self.albumWidth(in: bounds.width) : nil
        let titleWidth = albumWidth.map { bounds.width - $0 - Self.spacing } ?? bounds.width
        title.place(
            at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
            proposal: ProposedViewSize(width: titleWidth, height: bounds.height))
        guard subviews.count > 1 else { return }
        // Too narrow: the column is given no room, and it clips itself to nothing.
        subviews[1].place(
            at: CGPoint(x: bounds.maxX - (albumWidth ?? 0), y: bounds.midY), anchor: .leading,
            proposal: ProposedViewSize(width: albumWidth ?? 0, height: bounds.height))
    }
}

/// A song row's album name: a link to the album while the pointer is on the row, like the
/// artists' names (#910), and the same place Go to Album leads (#1065).
struct TrackAlbumLink: View {
    let album: AlbumTapTarget
    /// Whether the name is a link button: the pointer is on the row.
    let isLink: Bool
    let open: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if isLink {
                Button(action: open) { name }
                    .buttonStyle(.spotiglassTextLink)
                    .help(SpotiglassL10n.string("browser.track.goToAlbum"))
                    .trackRowButtonArea()
            } else {
                name
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction(named: Text(SpotiglassL10n.string("browser.track.goToAlbum")), open)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
    }

    private var name: some View {
        Text(album.name)
            .waxFont(.subheadline)
            .trackRowTextColor(.secondary, of: album.name, in: colorScheme)
            .lineLimit(1)
    }
}

/// What of a ``TrackListRow`` shows whether it is selected: its tint and the accent rail at its edge,
/// both behind the row's content, whose padding leaves the rail's place free. Its own view, so in a
/// ``TrackListView`` a selection change runs only this for the rows it selects or leaves, not their
/// whole bodies (#837). One view for both: with one each, ⌘A ran two for every row on screen (#1417).
struct TrackRowSelectionLook: View {
    let trackID: String
    /// Whether the row is selected, for a row outside a ``TrackListView``.
    let isSelected: Bool
    let isCurrent: Bool
    let isHovering: Bool
    let drawsRowHighlights: Bool

    @Environment(\.trackListRowSelection) private var listSelection
    /// `.increased` in a row the table draws blue. The table sets that itself, so a row of a
    /// ``TrackListView`` looks selected with it, before the list's feed says so (#1417).
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        if let listSelection {
            PlaybackValueReader(
                value: { listSelection.isSelected }, changes: listSelection.changes,
                content: { look(isSelected: $0 || prominence == .increased) })
        } else {
            look(isSelected: isSelected)
        }
    }

    @ViewBuilder
    private func look(isSelected: Bool) -> some View {
        #if DEBUG
            let _ = ViewBodyTally.record("TrackRowSelectionLook:\(trackID):\(isSelected ? "selected" : "not selected")")
        #endif
        let visualState = TrackRowVisualState.resolve(isSelected: isSelected, isCurrent: isCurrent)
        ZStack(alignment: .leading) {
            highlight(isSelected: isSelected, visualState: visualState)
            // Always there and only shown when selected, so ⌘A doesn't put a new view into every row
            // on screen (#1417).
            Capsule(style: .continuous)
                .fill(.spotiglassAccent)
                .frame(width: SpotiglassDesign.trackSelectionIndicatorWidth)
                .padding(.vertical, TrackRowMetrics.verticalPadding)
                .opacity(visualState.showsSelectionIndicator ? 1 : 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func highlight(isSelected: Bool, visualState: TrackRowVisualState) -> some View {
        if listSelection != nil {
            // A row of a song table: the table paints the selection, and the playing row and
            // the row under the pointer get their tint over the frame it selects, so the three
            // are one shape (#211, #1204).
            TableRowHighlight(
                isSelected: isSelected, isCurrent: isCurrent, isHovering: isHovering,
                contentInset: SpotiglassDesign.Layout.contentMargin)
        } else if drawsRowHighlights || visualState == .current {
            ZStack {
                if isCurrent {
                    RoundedRectangle(cornerRadius: SpotiglassDesign.cornerS, style: .continuous)
                        .fill(Color.primary.opacity(TrackRowMetrics.currentTintOpacity))
                }
                if drawsRowHighlights, isHovering {
                    RoundedRectangle(cornerRadius: SpotiglassDesign.cornerS, style: .continuous)
                        .fill(Color.primary.opacity(TrackRowMetrics.hoverTintOpacity))
                }
                // Stacked rows have no table to paint their selection (#628).
                if drawsRowHighlights, isSelected {
                    RoundedRectangle(cornerRadius: SpotiglassDesign.cornerS, style: .continuous)
                        .fill(.spotiglassAccent.opacity(TrackRowMetrics.selectedTintOpacity))
                }
            }
        }
    }
}

/// What Wax draws behind a row of an `.inset` `List`, over the frame macOS draws a selected row in:
/// in from the list's edges by ``SpotiglassDesign/Layout/insetListSelectionMargin``, the row's whole
/// height, the selection's corners. Before, each drew its own: the selection was 14 pt wider on each
/// side than the playing row in a song list, and 8 pt taller in the queue (#1204).
///
/// - The playing row gets a neutral tint, the row under the pointer a fainter one.
/// - A selected row is the list's: blue while the list has the keyboard, nothing added. Once the
///   list loses it, macOS paints the selection grey, the same grey as the playing row's tint and,
///   since #1204, the same shape, so the two looked alike. A selected row then gets a tint of the
///   accent over the list's grey, which keeps it blue-ish next to the grey playing row (#1214).
struct TableRowHighlight: View {
    let isSelected: Bool
    let isCurrent: Bool
    let isHovering: Bool
    /// How far the view this is drawn behind starts from the list's edge: 0 for a row's background.
    let contentInset: CGFloat

    /// `.increased` inside a selected row the list draws blue (it has the keyboard, in the key
    /// window); `.standard` once it draws the selection grey.
    @Environment(\.backgroundProminence) private var prominence

    /// The fill for a row in these states, `nil` for none.
    static func fill(
        isSelected: Bool, isCurrent: Bool, isHovering: Bool, prominence: BackgroundProminence
    ) -> Color? {
        if isSelected {
            // The real accent, not `.spotiglassAccent`: that one turns grey with its window, and grey
            // is what this tells apart from (#1214).
            return prominence == .increased
                ? nil : Color.accentColor.opacity(TrackRowMetrics.unfocusedSelectionTintOpacity)
        }
        if isCurrent { return Color.primary.opacity(TrackRowMetrics.currentTintOpacity) }
        if isHovering { return Color.primary.opacity(TrackRowMetrics.hoverTintOpacity) }
        return nil
    }

    var body: some View {
        if let fill = Self.fill(
            isSelected: isSelected, isCurrent: isCurrent, isHovering: isHovering, prominence: prominence)
        {
            RoundedRectangle(cornerRadius: SpotiglassDesign.cornerS, style: .continuous)
                .fill(fill)
                .padding(.horizontal, SpotiglassDesign.Layout.insetListSelectionMargin - contentInset)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private struct TrackListRowActivationAccessibilityModifier: ViewModifier {
    let invocation: TrackRowPlaybackInvocation
    let action: () -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if invocation.isAvailable {
            content
                .accessibilityAddTraits(.isButton)
                .accessibilityAction(named: Text(invocation.label), action)
        } else {
            content
        }
    }
}

/// The double-click and right-click menu of a row that handles its own clicks
/// (``TrackListRow/handlesClicks``).
private struct TrackListRowClickHandling: ViewModifier {
    let isOn: Bool
    let invocation: TrackRowPlaybackInvocation
    let activate: () -> Void
    let menuItems: (() -> AnyView)?

    func body(content: Content) -> some View {
        if isOn {
            content
                // Double-click activates, which is what a Mac table does: a single
                // click belongs to the enclosing view so it can select. Attached
                // simultaneously so the tap recognizer cannot swallow that click.
                .simultaneousGesture(
                    TapGesture(count: 2).onEnded {
                        guard invocation.isAvailable else { return }
                        activate()
                    }
                )
                .contextMenu {
                    TrackRowMenuContent(invocation: invocation, activate: activate) {
                        if let menuItems { menuItems() }
                    }
                }
        } else {
            content
        }
    }
}

/// A song's right-click menu: play or pause first, then the rest.
struct TrackRowMenuContent<Items: View>: View {
    let invocation: TrackRowPlaybackInvocation
    let activate: () -> Void
    @ViewBuilder let items: () -> Items

    var body: some View {
        if invocation.isAvailable {
            Button(invocation.label, action: activate)
            Divider()
        }
        items()
    }
}

/// VoiceOver's show-menu on a row of a ``TrackListView`` or of the queue (#1328): the row has no
/// menu of its own, so the table opens its menu for the row (#729). A row with its own menu has the
/// action already.
struct TrackListRowShowMenuAccessibility: ViewModifier {
    let tableMenus: TrackListTableFocus?
    let trackID: String

    func body(content: Content) -> some View {
        if let tableMenus {
            content.accessibilityAction(.showMenu) { tableMenus.showMenu(forTrackID: trackID) }
        } else {
            content
        }
    }
}
