import AppKit
import CoreAudio
import SwiftUI

struct PlaybackControlsView: View {
    @ObservedObject var viewModel: PlaybackSessionViewModel
    /// Whether the lyrics show, as it was when the bar handed it in, and how to change it. Not a
    /// `Binding`: one built from a getter and a setter tells SwiftUI it changed every time SwiftUI
    /// looks, and on macOS 26 opening or closing the queue makes SwiftUI look at this view, so the
    /// controls redrew with each press though nothing in them changed (#751). The Lyrics buttons
    /// follow the lyrics through `lyricsPresentation`; this is what they show without it.
    private let isLyricsPresented: Bool
    /// Opens the lyrics when they're closed and closes them when they're open, read at the press.
    private let toggleLyrics: () -> Void
    let openArtist: (ArtistTapTarget) -> Void
    /// Where the Lyrics buttons read whether the lyrics are open, observed by the buttons alone:
    /// the whole bar laying itself out again on every ⌥⌘L held back the lyrics' first frame
    /// (#674). Without it (previews, tests) they read `isLyricsPresented`.
    let lyricsPresentation: LyricsPresentationState?
    /// Set while the bar shows the other service's player because that is what you hear (#396):
    /// the bar says which service plays, and its artists, which belong to the other library,
    /// aren't offered here. Its Lyrics button opens that song's lyrics (#486).
    var otherService: MusicService?
    /// The playback log, where the bar says how long a press took to show (#645).
    var trace: PlaybackTrace

    init(
        viewModel: PlaybackSessionViewModel,
        isLyricsPresented: Binding<Bool>,
        openArtist: @escaping (ArtistTapTarget) -> Void,
        lyricsPresentation: LyricsPresentationState? = nil,
        otherService: MusicService? = nil,
        trace: PlaybackTrace = .shared
    ) {
        _viewModel = ObservedObject(wrappedValue: viewModel)
        self.isLyricsPresented = isLyricsPresented.wrappedValue
        toggleLyrics = { isLyricsPresented.wrappedValue.toggle() }
        self.openArtist = openArtist
        self.lyricsPresentation = lyricsPresentation
        self.otherService = otherService
        self.trace = trace
    }
    var body: some View {
        #if DEBUG
            let _ = ViewBodyTally.record("PlaybackControlsView")
            // While a test counts renders, say what made this one run: the bar must not run for things
            // it doesn't show (#422, #674), and CI's runner has caught renders a Mac doesn't.
            let _ = ViewBodyTally.counts != nil ? Self._printChanges() : ()
        #endif
        // A piece of glass floating over the window (#976).
        WaxFloatingGlass {
            adaptiveTransportLayout
                .padding(.horizontal, SpotiglassDesign.spacingS)
                .padding(.vertical, SpotiglassDesign.spacingXS)
        }
        .padding(.horizontal, SpotiglassDesign.spacingM)
        .padding(.bottom, SpotiglassDesign.spacingM)
    }

    /// One set of views, moved by `PlaybackTransportArrangementLayout`: the
    /// summary, controls and scrubber keep their identity at every width, so a
    /// layout pass never rebuilds the scrubber (#394). They are declared in
    /// reading order, the scrubber under the controls last.
    private var adaptiveTransportLayout: some View {
        PlaybackTransportArrangementLayout(
            spacing: SpotiglassDesign.spacingM,
            rowSpacing: SpotiglassDesign.spacingXXS
        ) {
            nowPlayingSummary
                .frame(
                    minWidth: PlaybackTransportLayoutPolicy.nowPlayingArtworkSize,
                    maxWidth: .infinity,
                    alignment: .leading
                )
                .clipped()
                .layoutValue(key: PlaybackTransportArrangementLayout.PartKey.self, value: .summary)

            recoveryControl
                .animation(.smooth(duration: 0.22), value: recoveryControlKey)
                .layoutValue(key: PlaybackTransportArrangementLayout.PartKey.self, value: .recovery)

            controlsCluster
                .layoutValue(key: PlaybackTransportArrangementLayout.PartKey.self, value: .controls)
            trailingButtons
                .layoutValue(key: PlaybackTransportArrangementLayout.PartKey.self, value: .device)
            // A player without its own volume (Apple Music) follows the Mac's volume.
            if viewModel.supportsPlayerVolume {
                // Reads the volume through its own model: a new volume runs the control again,
                // not the bar (#798).
                PlaybackVolumeReader(volume: viewModel.volume) { volume in
                    PlaybackVolumeControl(
                        viewModel: viewModel,
                        volume: volume,
                        isReady: isPlaybackVolumeReady
                    )
                    .equatable()
                }
                .layoutValue(key: PlaybackTransportArrangementLayout.PartKey.self, value: .volume)
            }

            // No frame of its own: offered no width, the row reports its real
            // floor, the scrubber's and the times either side of it, which the
            // layout keeps clear of the song and the right side (#538).
            centerScrubberGroup
                .layoutValue(key: PlaybackTransportArrangementLayout.PartKey.self, value: .scrubber)
        }
    }

    private var pausedBadge: some View {
        Text(SpotiglassL10n.string("playback.paused.label"))
            .waxFont(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
    }

    private var titleText: some View {
        Text(title)
            .waxFont(.headline)
            .lineLimit(1)
            .contentTransition(.opacity)
            .animation(PlaybackTransportLayoutPolicy.songChangeAnimation(duration: 0.28), value: title)
            // A narrow bar truncates the title; hovering shows it whole.
            .help(title)
    }

    private var nowPlayingSummary: some View {
        HStack(spacing: SpotiglassDesign.spacingS) {
            leadingNowPlayingVisual

            VStack(alignment: .leading, spacing: SpotiglassDesign.spacingXXS) {
                // The title takes the room its text needs and Paused follows it,
                // whole; the free room goes after both, so the badge never drifts
                // towards the play controls. Paused shows once the title fits whole
                // beside it, or a long title keeps its floor (the play button shows
                // the state either way), so a narrow bar never trades the song's
                // name for the badge (#496). Both are there playing or paused and
                // the layout only places them: swapping the row for another one on
                // every press built the title three times over and measured it
                // again, about a third of the time play/pause took to show (#678).
                PlaybackTitleRowLayout(
                    showsBadge: shouldShowPausedIndicator,
                    spacing: SpotiglassDesign.spacingXS,
                    titleMinimumBesideBadge: PlaybackTransportLayoutPolicy.titleBesidePausedMinimumWidth
                ) {
                    titleText
                        #if DEBUG
                            .onAppear { ViewBodyTally.record("PlaybackControlsView.title.appeared") }
                        #endif
                    // Offered no room (playing, or a bar too narrow for it), it
                    // shows nothing and VoiceOver doesn't read it.
                    ViewThatFits(in: .horizontal) {
                        pausedBadge
                        Color.clear.frame(width: 0, height: 0)
                    }
                }

                if artistTapTargets.isEmpty {
                    Text(summarySubtitle)
                        .waxFont(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .contentTransition(.opacity)
                        .animation(
                            PlaybackTransportLayoutPolicy.songChangeAnimation(duration: 0.28), value: summarySubtitle
                        )
                        .help(viewModel.refusedPlayPause?.message ?? summarySubtitle)
                } else {
                    artistLine
                }
            }
        }
        // Keep the summary as an accessibility container, not a replacement
        // element. The artwork's Lyrics control and each artist are
        // real Buttons and must remain separate VoiceOver actions (#267).
        .accessibilityElement(children: .contain)
    }

    static func lyricsButtonTooltip(presented: Bool) -> String {
        presented
            ? SpotiglassL10n.string("browser.closeLyrics")
            : SpotiglassL10n.string("tooltip.playback.lyrics")
    }

    private static func lyricsButtonHint(presented: Bool) -> String {
        presented
            ? SpotiglassL10n.string("browser.closeLyrics.hint")
            : SpotiglassL10n.string("playback.controls.lyrics.hint")
    }

    /// `content` with whether the lyrics are open, re-run on its own when they open or close.
    @ViewBuilder
    private func withLyricsPresented(@ViewBuilder _ content: @escaping (Bool) -> some View) -> some View {
        if let lyricsPresentation {
            LyricsPresentationReader(presentation: lyricsPresentation, content: content)
        } else {
            content(isLyricsPresented)
        }
    }

    @ViewBuilder
    private var leadingNowPlayingVisual: some View {
        ZStack {
            if let item = nowPlaying {
                if showsLyricsButton {
                    // Only the artwork takes the song's identity. The lyrics button over it stays
                    // the same view from song to song: rebuilding it (its tooltip, shortcut and
                    // hit area) on every skip held the frame that names the new song back (#704).
                    ZStack {
                        ArtworkView(
                            url: item.albumArtURL,
                            size: PlaybackTransportLayoutPolicy.nowPlayingArtworkSize
                        )
                        .id("artwork:\(item.uri ?? item.name)")
                        .transition(.opacity.combined(with: .scale(scale: 0.94)))
                        withLyricsPresented { presented in
                            PlaybackTransportButton(
                                accessibilityLabel: presented
                                    ? SpotiglassL10n.string("browser.closeLyrics")
                                    : SpotiglassL10n.string("playback.controls.openLyrics"),
                                accessibilityHint: Self.lyricsButtonHint(presented: presented),
                                tooltip: Self.lyricsButtonTooltip(presented: presented),
                                size: CGSize(
                                    width: PlaybackTransportLayoutPolicy.nowPlayingArtworkSize,
                                    height: PlaybackTransportLayoutPolicy.nowPlayingArtworkSize
                                ),
                                action: toggleLyrics
                            ) {
                                EmptyView()
                            }
                        }
                    }
                    .frame(
                        width: PlaybackTransportLayoutPolicy.nowPlayingArtworkSize,
                        height: PlaybackTransportLayoutPolicy.nowPlayingArtworkSize
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                } else {
                    ArtworkView(
                        url: item.albumArtURL,
                        size: PlaybackTransportLayoutPolicy.nowPlayingArtworkSize
                    )
                    .id("artwork:\(item.uri ?? item.name)")
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                    .accessibilityHidden(true)
                }
            } else {
                Image(systemName: stateIcon)
                    .font(.title3)
                    .foregroundStyle(stateIconStyle)
                    .frame(width: SpotiglassDesign.Layout.iconButtonSize)
                    .id("state-icon:\(stateIcon)")
                    .transition(.opacity)
                    .accessibilityHidden(true)
            }
        }
        .animation(
            PlaybackTransportLayoutPolicy.songChangeAnimation(duration: 0.32),
            value: nowPlaying?.uri ?? "no-uri:\(stateIcon)"
        )
    }

    private var artistLine: some View {
        PlaybackArtistLine(
            targets: artistTapTargets,
            resetID: artistLineResetID,
            openArtist: openArtist
        )
        .contentTransition(.opacity)
        .animation(PlaybackTransportLayoutPolicy.songChangeAnimation(duration: 0.28), value: subtitle)
    }

    private var centerScrubberGroup: some View {
        // Only the scrubber follows each new position; the rest of the bar re-renders when the
        // track or the play state changes (#409).
        PlaybackProgressReader(progress: viewModel.progress) { [viewModel] anchor in
            PlaybackProgressScrubberGroup(
                progressAnchor: anchor,
                durationMilliseconds: nowPlaying?.durationMilliseconds ?? 0,
                isEnabled: nowPlaying != nil,
                onSeek: { milliseconds in
                    Task { await viewModel.seek(to: milliseconds) }
                }
            )
        }
    }

    /// The bar stays under the open lyrics (#438), so the button toggles them and
    /// shows when they are open, like Repeat shows its state.
    private var lyricsButton: some View {
        withLyricsPresented { presented in
            PlaybackTransportButton(
                accessibilityLabel: SpotiglassL10n.string("playback.controls.lyrics"),
                accessibilityHint: Self.lyricsButtonHint(presented: presented),
                tooltip: Self.lyricsButtonTooltip(presented: presented),
                size: SpotiglassDesign.Layout.iconButtonFrame,
                action: toggleLyrics
            ) {
                Image(systemName: "music.note.list")
                    .foregroundStyle(
                        presented
                            ? AnyShapeStyle(SpotiglassAccentStyle())
                            : AnyShapeStyle(.secondary)
                    )
            }
            .frame(width: SpotiglassDesign.Layout.iconButtonSize, height: SpotiglassDesign.Layout.iconButtonSize)
            .accessibilityAddTraits(presented ? .isSelected : [])
        }
    }

    /// Lyrics and the device menu, at the bar's right end ahead of the volume (#976).
    private var trailingButtons: some View {
        HStack(spacing: SpotiglassDesign.spacingXS) {
            // The slot keeps its room while no song has lyrics to show, so nothing moves.
            ZStack {
                if showsLyricsButton {
                    lyricsButton
                }
            }
            .frame(width: SpotiglassDesign.Layout.iconButtonSize, height: SpotiglassDesign.Layout.iconButtonSize)
            connectDeviceMenuGroup
        }
    }

    /// The Apple Music wording for text whose Spotify version names Spotify's player.
    static func serviceString(
        _ spotifyKey: String,
        appleMusic appleMusicKey: String,
        service: MusicService = MusicServiceSelection.current
    ) -> String {
        SpotiglassL10n.string(service == .appleMusic ? appleMusicKey : spotifyKey)
    }

    var title: String {
        if let status = Self.statusLines(
            for: viewModel.connectionState, playerPushesState: viewModel.playerPushesState, service: shownService)
        {
            return status.title
        }
        return viewModel.connectionState.currentTrack?.name ?? ""
    }

    /// The bar's two lines while no song is there to name them: connecting, nothing loaded, an
    /// error. `nil` while a song plays or is paused. The pop-out lyrics window shows the same (#439).
    static func statusLines(
        for state: PlaybackConnectionState,
        playerPushesState: Bool,
        service: MusicService
    ) -> (title: String, subtitle: String)? {
        switch state {
        case .playing, .paused(.some):
            nil
        case .paused(.none):
            (
                SpotiglassL10n.string("playback.controls.state.paused.title"),
                SpotiglassL10n.string("playback.controls.state.paused.subtitle")
            )
        case .disconnected:
            (
                SpotiglassL10n.string("playback.controls.state.disconnected.title"),
                serviceString(
                    "playback.controls.state.disconnected.subtitle",
                    appleMusic: "playback.controls.state.disconnected.subtitle.appleMusic", service: service)
            )
        case .connecting:
            (
                serviceString(
                    "playback.controls.state.connecting.title",
                    appleMusic: "playback.controls.state.connecting.title.appleMusic", service: service),
                serviceString(
                    "playback.controls.state.connecting.subtitle",
                    appleMusic: "playback.controls.state.connecting.subtitle.appleMusic", service: service)
            )
        case .ready:
            (
                SpotiglassL10n.string("playback.controls.state.ready.title"),
                // MusicKit's player has nothing to resume, so its Play is off until a track is chosen (#396).
                playerPushesState
                    ? SpotiglassL10n.string("playback.controls.state.ready.subtitle")
                    : SpotiglassL10n.string("playback.controls.state.ready.subtitle.appleMusic")
            )
        case .transferring:
            (
                SpotiglassL10n.string("playback.controls.state.transferring.title"),
                SpotiglassL10n.string("playback.controls.state.transferring.subtitle")
            )
        case .unavailable(let message):
            (SpotiglassL10n.string("playback.controls.state.unavailable.title"), message.string)
        case .error(let error):
            (error.title, error.message)
        }
    }

    private var shouldShowPausedIndicator: Bool {
        if case .paused(let item) = viewModel.connectionState {
            return item != nil
        }
        return false
    }

    /// The lyrics follow the song the bar shows, whichever service plays it (#486).
    private var showsLyricsButton: Bool {
        viewModel.currentLyricTrack != nil
    }

    /// The service whose player the bar shows.
    var shownService: MusicService {
        otherService ?? MusicServiceSelection.current
    }

    /// The line under the title. With the other service's player in the bar it
    /// starts with that service ("In Apple Music · M83"): at the start of its own
    /// line it shows at every width and takes no room from the title (#396, #496).
    private var summarySubtitle: String {
        guard let otherService else { return subtitle }
        let service = SpotiglassL10n.format("playback.controls.otherService.label", otherService.displayName)
        return subtitle.isEmpty ? service : "\(service) · \(subtitle)"
    }

    private var subtitle: String {
        // A refused play / pause went back to the state before it; the line says so, and why
        // on hover (#437).
        if let refused = viewModel.refusedPlayPause {
            return refused.title
        }
        if let status = Self.statusLines(
            for: viewModel.connectionState, playerPushesState: viewModel.playerPushesState, service: shownService)
        {
            return status.subtitle
        }
        return viewModel.connectionState.currentTrack?.artistText ?? ""
    }

    private var artistTapTargets: [ArtistTapTarget] {
        guard otherService == nil, viewModel.refusedPlayPause == nil, let nowPlaying else { return [] }
        return nowPlaying.artistTapTargets
    }

    /// Position must restart at the leading edge for every track, even when
    /// the next track has the same artist credits. URI-less items still get a
    /// stable identity from the visible track and artist content.
    private var artistLineResetID: String {
        guard let nowPlaying else { return title }
        return [
            nowPlaying.uri ?? "",
            nowPlaying.name,
            nowPlaying.albumID ?? nowPlaying.albumName ?? nowPlaying.albumArtURL?.absoluteString ?? "",
            String(nowPlaying.durationMilliseconds),
            artistTapTargets.map(\.stableID).joined(separator: "|"),
        ].joined(separator: "\u{1F}")
    }

    var playPauseIcon: String {
        switch viewModel.connectionState {
        case .playing:
            "pause.fill"
        default:
            "play.fill"
        }
    }

    /// What Play/Pause shows: the spinner of a song starting (#679), else its icon.
    var playPauseShown: String {
        viewModel.isStartingPlay ? "starting" : playPauseIcon
    }

    var playPauseAccessibilityLabel: String {
        if viewModel.isStartingPlay {
            return SpotiglassL10n.string("playback.controls.starting")
        }
        return switch viewModel.connectionState {
        case .playing:
            SpotiglassL10n.string("playback.pause")
        default:
            SpotiglassL10n.string("playback.play")
        }
    }

    /// String key that changes whenever the recovery (leading) control should
    /// switch between Reconnect / Retry / progress / hidden. Drives a smooth
    /// crossfade rather than a hard cut when the playback state transitions.
    private var recoveryControlKey: String {
        switch viewModel.connectionState {
        case .disconnected: viewModel.canReconnectPlayer ? "disconnected" : "transport"
        case .unavailable: viewModel.canReconnectPlayer ? "unavailable" : "transport"
        case .connecting: "connecting"
        case .error(let error):
            switch error.action {
            case .reconnect: "error.reconnect"
            case .retryTransfer, .retry: "error.retry"
            case .reauthenticate: "error.reauthenticate"
            case .none: "error.passive"
            }
        case .ready, .transferring, .playing, .paused: "transport"
        }
    }

    private var isPlaybackVolumeReady: Bool {
        PlaybackSessionViewModel.isPlaybackVolumeReady(
            connectionState: viewModel.connectionState,
            deviceID: viewModel.deviceID,
            activePlaybackDeviceID: viewModel.activePlaybackDeviceID
        )
    }

    var hasReadyDevice: Bool {
        viewModel.connectionState.hasReadyDevice
    }

    var canSkip: Bool {
        viewModel.connectionState.hasTrackToSkipFrom
    }

    private var stateIcon: String {
        Self.stateIcon(for: viewModel.connectionState)
    }

    /// The playing and ready states are an accent, so they grey out with the window.
    private var stateIconStyle: AnyShapeStyle {
        if Self.stateIconIsWarning(for: viewModel.connectionState) { return AnyShapeStyle(.orange) }
        switch viewModel.connectionState {
        case .playing, .ready:
            return AnyShapeStyle(SpotiglassAccentStyle())
        default:
            return AnyShapeStyle(.secondary)
        }
    }

    static func stateIcon(for state: PlaybackConnectionState) -> String {
        switch state {
        case .disconnected:
            "speaker.slash"
        case .connecting, .transferring:
            "arrow.triangle.2.circlepath"
        case .ready:
            "speaker.wave.2"
        case .playing:
            "play.circle.fill"
        case .paused:
            "pause.circle"
        case .unavailable:
            "exclamationmark.circle"
        // A paused sign-in is a wait that ends by itself: the clock of the sidebar's line (#623).
        case .error(let error) where error.isWaiting:
            "clock"
        case .error:
            "exclamationmark.triangle"
        }
    }

    /// Error and unavailable stay orange: that is a status, not an emphasis, and a warning
    /// that only reads while the window is frontmost is a warning you can miss. A wait that
    /// starts again by itself isn't a warning (#623).
    static func stateIconIsWarning(for state: PlaybackConnectionState) -> Bool {
        switch state {
        case .error(let error): !error.isWaiting
        case .unavailable: true
        default: false
        }
    }

    var nowPlaying: PlaybackNowPlaying? {
        switch viewModel.connectionState {
        case .playing(let item):
            item
        case .paused(let item):
            item
        default:
            nil
        }
    }
}

/// Hands `content` whether the lyrics are open and runs it again when that changes, so only the
/// bar's Lyrics buttons follow the lyrics, not the whole bar (#674).
private struct LyricsPresentationReader<Content: View>: View {
    @ObservedObject var presentation: LyricsPresentationState
    let content: (Bool) -> Content

    var body: some View {
        content(presentation.isPresented)
    }
}
