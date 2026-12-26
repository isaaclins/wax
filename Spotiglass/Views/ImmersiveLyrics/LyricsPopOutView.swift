import Combine
import SwiftUI

/// The lyric position for "now", shared by the lyrics view and the pop-out: it follows the
/// player's progress while music plays and holds still while paused. Only this content re-renders
/// on a new position (#409), and only when the next line starts (``changesMs``): running it for every
/// refresh of the display kept a part of a CPU core busy for as long as the lyrics were open.
struct LyricsPositionReader<Content: View>: View {
    @ObservedObject var playbackViewModel: PlaybackSessionViewModel
    /// The song whose lyric timing shift (#640) the position follows.
    let songID: String?
    var timingStore: LyricsTimingStore = .shared
    /// The moments of the song, before its timing shift, at which the content looks different
    /// (``FetchedLyrics/lineChangesMs(trackDurationMs:)``).
    let changesMs: [Int]
    @ViewBuilder let content: (_ positionMs: Int) -> Content
    /// The label of a timing hold follows the music, so the content does too while one lasts (#640).
    @Environment(\.lyricsTimingHold) private var timingHold
    /// Closed lyrics stay built (#674) but stop following the song.
    @Environment(\.lyricsAreShowing) private var isShowing
    /// Nor do they follow it while they fade (``LyricsCatchingUp/holdsPosition``).
    @Environment(\.lyricsCatchingUp) private var catchingUp
    /// Counts the saved timing changing while the lyrics show. Only this view follows the store,
    /// not the window around it: letting go of a hold rebuilt the whole pop-out, its header and
    /// controls too, and the main window's closed lyrics with it (#867). Closed lyrics read the
    /// timing again when they open.
    @State private var timingRevision = 0

    private var offsetMs: Int {
        _ = timingRevision
        return timingStore.offsetMs(for: songID)
    }

    var body: some View {
        #if DEBUG
            let _ = ViewBodyTally.record("LyricsPositionReader:\(songID ?? "-")")
        #endif
        positionTimeline
            .onReceive(timingStore.objectWillChange) { _ in
                if isShowing { timingRevision &+= 1 }
            }
    }

    private var positionTimeline: some View {
        // Read here, in this view's own update, so a new timing updates it.
        let offsetMs = offsetMs
        let follows = isShowing && catchingUp?.holdsPosition != true
        let isHeld = timingHold?.session != nil
        return PlaybackProgressReader(progress: playbackViewModel.progress) { anchor in
            let advancing = anchor?.isAdvancing == true
            // One timeline, paused while the song is or the lyrics are closed or fade, rather than a
            // timeline only while the song plays: switching between the two built everything
            // under it again, every line of the lyrics, on each play and pause, and the closed
            // lyrics in the main window too (#674).
            TimelineView(
                LyricsLineSchedule(
                    anchor: advancing && follows ? anchor : nil, changesMs: changesMs, offsetMs: offsetMs,
                    isHeld: isHeld)
            ) { context in
                let positionMs =
                    if let anchor, advancing {
                        // Drawn again for something else between two lines, the position is the one
                        // of now, not of the line before.
                        anchor.interpolatedPositionMs(at: follows ? max(context.date, Date()) : context.date)
                    } else {
                        Self.staticPositionMs(anchor: anchor, connectionState: playbackViewModel.connectionState)
                    }
                content(LrcLineParser.effectivePositionMs(positionMs: positionMs, offsetMs: offsetMs))
            }
        }
    }

    /// Frozen position when paused or between anchors.
    static func staticPositionMs(
        anchor: PlaybackProgressAnchor?,
        connectionState: PlaybackConnectionState
    ) -> Int {
        if let anchor {
            return anchor.positionMilliseconds
        }
        switch connectionState {
        case .playing(let nowPlaying):
            return nowPlaying.positionMilliseconds
        case .paused(let nowPlaying):
            return nowPlaying?.positionMilliseconds ?? 0
        case .disconnected, .connecting, .ready, .transferring, .unavailable, .error:
            return 0
        }
    }
}

/// The moments the lyrics have to be drawn again: when it is made, then each time another line
/// starts, or several times a second while the lyrics are held. Without an anchor the song stands
/// still and nothing follows.
struct LyricsLineSchedule: TimelineSchedule {
    /// How often a held line's label counts on. It shows tenths of a second.
    static let holdInterval: TimeInterval = 1.0 / 30

    let anchor: PlaybackProgressAnchor?
    let changesMs: [Int]
    let offsetMs: Int
    let isHeld: Bool

    func entries(from startDate: Date, mode: Mode) -> AnySequence<Date> {
        guard let anchor else { return AnySequence([startDate]) }
        if isHeld {
            return AnySequence(sequence(first: startDate) { $0.addingTimeInterval(Self.holdInterval) })
        }
        let changes = changesMs.lazy.compactMap { lineDate(ofChangeAtMs: $0, anchor: anchor) }
        // SwiftUI never draws a schedule's last date, which would leave out the song's last line. This
        // one never comes.
        return AnySequence([startDate] + changes.filter { $0 > startDate } + [.distantFuture])
    }

    /// When the song gets to the lyrics' `changeMs`; `nil` when it ends before.
    private func lineDate(ofChangeAtMs changeMs: Int, anchor: PlaybackProgressAnchor) -> Date? {
        let songMs = changeMs - offsetMs
        guard songMs <= anchor.durationMilliseconds else { return nil }
        // A millisecond later: the position leaves out fractions, so on the dot it can still be the
        // line before.
        let waitMs = songMs - anchor.positionMilliseconds + 1
        return anchor.anchorDate.addingTimeInterval(TimeInterval(waitMs) / 1_000)
    }
}

/// Where the playing song is right now.
@MainActor
enum LyricsPlaybackPosition {
    /// The song's position, without any lyric timing shift.
    static func rawMs(playbackViewModel: PlaybackSessionViewModel, now: Date = Date()) -> Int {
        let anchor = playbackViewModel.progress.anchor
        if let anchor, anchor.isAdvancing {
            return anchor.interpolatedPositionMs(at: now)
        }
        return LyricsPositionReader<EmptyView>.staticPositionMs(
            anchor: anchor,
            connectionState: playbackViewModel.connectionState
        )
    }
}

/// Content of the pop-out lyrics window (#439). It shows whatever the app is playing: the music
/// you hear, from the service on screen or the other one, through the same app-scoped players the
/// main window's player bar uses, so it never starts or owns a player of its own.
struct LyricsPopOutRoot: View {
    let playbackHosts: SpotiglassPlaybackHosts
    @ObservedObject var serviceStore: MusicServiceStore
    /// Space, Next and Previous as bound in Settings › Keyboard.
    let keymapStore: CommandPaletteKeymapStore
    /// Where the window's lyrics come from: LRCLIB through the app-wide cache, or a stand-in in tests.
    var makeLyricsModel: @MainActor () -> ImmersiveLyricsViewModel = { ImmersiveLyricsViewModel() }
    /// Counts Apple Music's player coming into being, so the window looks again once a main
    /// window has made it.
    @State private var appleMusicCreations = 0

    var body: some View {
        let _ = appleMusicCreations
        Group {
            if let service = serviceStore.active, let onScreenPlayer = player(for: service) {
                LyricsPopOutPlayerResolver(
                    onScreenPlayer: onScreenPlayer,
                    keymapStore: keymapStore,
                    makeLyricsModel: makeLyricsModel
                )
            } else {
                LyricsPopOutView(player: nil, keymapStore: keymapStore, makeLyricsModel: makeLyricsModel)
            }
        }
        // If every main window is closed, the Spotify player's page moves in here instead of
        // being torn down, so the music keeps playing. With a main window open this stays empty.
        .background {
            SpotiglassPlaybackHostView(host: playbackHosts.spotify)
                .frame(width: 1, height: 1)
                .opacity(0.01)
                .accessibilityHidden(true)
        }
        .onReceive(playbackHosts.appleMusicCreated) { appleMusicCreations += 1 }
    }

    private func player(for service: MusicService) -> PlaybackSessionViewModel? {
        switch service {
        case .spotify: playbackHosts.spotify.playbackViewModel
        // Only a player a main window made: this window never creates (or connects) one, so with
        // none made yet there is nothing to follow.
        case .appleMusic: playbackHosts.appleMusicIfCreated?.playbackViewModel
        }
    }
}

/// Follows the music you hear (``PlaybackSessionViewModel/audiblePlayer``): the on-screen player,
/// or the other service's while that one plays and this one doesn't (#396).
private struct LyricsPopOutPlayerResolver: View {
    @ObservedObject var onScreenPlayer: PlaybackSessionViewModel
    let keymapStore: CommandPaletteKeymapStore
    let makeLyricsModel: @MainActor () -> ImmersiveLyricsViewModel

    var body: some View {
        let player = onScreenPlayer.audiblePlayer
        LyricsPopOutView(player: player, keymapStore: keymapStore, makeLyricsModel: makeLyricsModel)
            .id(ObjectIdentifier(player))
    }
}

struct LyricsPopOutView: View {
    let player: PlaybackSessionViewModel?
    let keymapStore: CommandPaletteKeymapStore
    var makeLyricsModel: @MainActor () -> ImmersiveLyricsViewModel = { ImmersiveLyricsViewModel() }
    /// Carries the scroll keys from the window's key monitor to the lyrics list (#1370).
    @State private var keyboardFocus = LyricsKeyboardFocusProbe()

    var body: some View {
        if let player {
            // Built again only for another player (#1289): this view runs on every change of the
            // player above it, and the pop-out under it follows the player's parts it shows itself.
            LyricsPopOutPlayerView(playbackViewModel: player, lyricsModel: makeLyricsModel())
                .equatable()
                .environment(\.lyricsKeyboardFocus, keyboardFocus)
                .background {
                    LyricsPopOutKeyMonitor(
                        keymapStore: keymapStore, player: player, scrollKeys: keyboardFocus.scrollKeys
                    )
                    .frame(width: 0, height: 0)
                }
        } else {
            LyricsPopOutChrome(track: nil) {
                LyricsPopOutEmptyState()
            }
        }
    }
}

private struct LyricsPopOutPlayerView: View, Equatable {
    /// Not observed (#1289): a play or pause, a new volume or any other change of the player ran
    /// this whole window again, the glass, header, lyrics and controls, 20-30 ms of work on a busy
    /// Mac, where only Play/Pause's icon and the waveform look different. The window follows
    /// ``LyricsPopOutShell`` instead, and the controls and lyrics follow the player themselves.
    let playbackViewModel: PlaybackSessionViewModel
    /// Its own phase, but the fetched lyrics are shared: the lyrics cache and in-flight requests
    /// are app-wide, so the main lyrics view and this window never fetch the same song twice.
    @StateObject private var lyricsModel: ImmersiveLyricsViewModel
    @EnvironmentObject private var settingsStore: SpotiglassSettingsStore
    /// Each song's own lyric timing, fixed by holding the lyrics (#640). Not observed here: only
    /// the lyrics' ``LyricsPositionReader`` follows it, so saving a timing leaves the rest of the
    /// window alone (#867).
    private let timingStore = LyricsTimingStore.shared
    /// Counts the window closing. It keeps its views for the next time, and the lyrics list kept a
    /// key's glide with them: opened again it was left where that key had put it, and the next key
    /// waited behind the old glide, 100 ms and more, or jumped (#1409). So each opening gets a new list,
    /// built when the window closes (#1418).
    @State private var closings = 0
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        playbackViewModel: PlaybackSessionViewModel, lyricsModel: @autoclosure @escaping () -> ImmersiveLyricsViewModel
    ) {
        self.playbackViewModel = playbackViewModel
        // Made once for the life of this view, like any `@StateObject`.
        _lyricsModel = StateObject(wrappedValue: lyricsModel())
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.playbackViewModel === rhs.playbackViewModel
    }

    var body: some View {
        PlaybackValueReader(
            value: { [playbackViewModel] in LyricsPopOutShell(playbackViewModel) },
            changes: LyricsPopOutShell.changes(of: playbackViewModel),
            content: window
        )
    }

    private func window(_ shell: LyricsPopOutShell) -> some View {
        let content = shell.content
        // What plays, shown in the header whether or not it has lyrics.
        let track = content.track
        // What plays when it can have lyrics: a song, not a podcast episode or a local file.
        let lyricTrack: PlaybackNowPlaying? = if case .lyrics(let track) = content { track } else { nil }
        return LyricsPopOutChrome(
            track: track,
            service: playbackViewModel.service,
            status: content.status,
            notice: shell.notice,
            player: playbackViewModel
        ) {
            switch content {
            case .nothingPlaying:
                LyricsPopOutEmptyState()
            case .status(_, _, let invitesPlay):
                // The header says what's going on, as the player bar does; the hint to play
                // something only fits when nothing is loaded.
                if invitesPlay {
                    LyricsPopOutEmptyState()
                }
            case .noLyrics:
                LyricsPopOutEmptyState(message: SpotiglassL10n.string("lyrics.error.noLyrics"))
            case .lyrics:
                fullLyrics(lyricTrack: lyricTrack)
            }
        } stripLine: {
            if let track {
                LyricsPositionReader(
                    playbackViewModel: playbackViewModel,
                    songID: lyricTrack?.uri,
                    timingStore: timingStore,
                    changesMs: lyricsModel.lyrics?.lineChangesMs(trackDurationMs: track.durationMilliseconds) ?? []
                ) { positionMs in
                    LyricsPopOutStripLine(
                        // Without lyrics there's no line to show, whatever the last song left.
                        phase: lyricTrack == nil ? .idle : lyricsModel.phase,
                        track: track,
                        notice: shell.notice,
                        positionMs: positionMs
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // The same hold as the full window (#643): the strip shows the held line in place
                // of the one being sung, and moves one line per `holdLinePitch` of drag.
                .lyricsTimingHold(
                    playbackViewModel: playbackViewModel,
                    songID: lyricTrack?.uri,
                    lyrics: lyricsModel.lyrics,
                    textSize: settingsStore.settings.appearance.lyricsTextMetrics,
                    linePitch: LyricsPopOutStripLine.holdLinePitch,
                    store: timingStore
                )
            }
        }
        .modifier(
            LyricsPopOutLoading(songID: lyricTrack?.uri) {
                guard let lyricTrack else {
                    // No song to show lyrics for (an episode, a local file, nothing playing): the song
                    // that failed offline no longer waits for the connection, or it would load in the
                    // background each time its wait ends (#724).
                    lyricsModel.stopWaitingForConnection()
                    return
                }
                await lyricsModel.load(track: lyricTrack)
            } closed: {
                // The same, as the main window's lyrics do when they close.
                lyricsModel.stopWaitingForConnection()
                closings += 1
            })
    }

    private func fullLyrics(lyricTrack: PlaybackNowPlaying?) -> some View {
        GeometryReader { geo in
            LyricsPositionReader(
                playbackViewModel: playbackViewModel,
                songID: lyricTrack?.uri,
                timingStore: timingStore,
                changesMs: lyricsModel.lyrics?.lineChangesMs(trackDurationMs: lyricTrack?.durationMilliseconds) ?? []
            ) { positionMs in
                ImmersiveLyricsLyricsPhaseColumn(
                    lyricsModel: lyricsModel,
                    currentTrack: lyricTrack,
                    positionMs: positionMs,
                    reduceMotion: reduceMotion,
                    usesLyricsScrollEdgeFade: !reduceTransparency && !reduceMotion,
                    lyricsTextSize: settingsStore.settings.appearance.lyricsTextMetrics,
                    maxHeight: geo.size.height,
                    onSeek: { ms in
                        let target = LrcLineParser.songPositionMs(
                            lyricsPositionMs: ms,
                            offsetMs: timingStore.offsetMs(for: lyricTrack?.uri)
                        )
                        Task { await playbackViewModel.seek(to: target) }
                    }
                )
            }
        }
        .id(closings)
        // The lyrics scroll draws past its frame (for the active line's glow); in this small
        // window that put scrolled-away lines under the title row. Sideways the timing hold's
        // box around a line may reach past it (#640).
        .clipShape(HorizontalOverhangClip(overhang: LyricsTimingHighlight.boxOverhang))
        // Right-click and hold anywhere on the lyrics to fix the song's timing (#640).
        .lyricsTimingHold(
            playbackViewModel: playbackViewModel,
            songID: lyricTrack?.uri,
            lyrics: lyricsModel.lyrics,
            textSize: settingsStore.settings.appearance.lyricsTextMetrics,
            store: timingStore
        )
    }
}

/// Loads the song's lyrics while the window is open: when it opens and for each new song. Apart from the
/// window's view, which doesn't run again when it opens.
private struct LyricsPopOutLoading: ViewModifier {
    let songID: String?
    let load: () async -> Void
    let closed: () -> Void
    @ObservedObject private var opening = LyricsPopOutOpening.shared

    /// What to load for: the song, "" for no song, `nil` while the window is closed.
    private var wanted: String? { opening.isOpen ? songID ?? "" : nil }

    func body(content: Content) -> some View {
        content
            .task(id: wanted) {
                guard wanted != nil else { return }
                await load()
            }
            .onChange(of: opening.isOpen) { _, isOpen in
                if !isOpen { closed() }
            }
            .onDisappear(perform: closed)
    }
}

/// Tells the views in it whether they show: not while the window is closed (#1418), nor in the part the
/// chosen size hides. Only the views that ask run again when it opens.
private struct LyricsPopOutShowing: ViewModifier {
    private let atThisSize: Bool
    @ObservedObject private var opening = LyricsPopOutOpening.shared

    init(atThisSize: Bool = true) {
        self.atThisSize = atThisSize
    }

    func body(content: Content) -> some View {
        content.environment(\.lyricsAreShowing, atThisSize && opening.isOpen)
    }
}

/// The glass, header, controls and menu, shared by every state of the window (#977). Its size is
/// the one you picked: slim (one row), medium (adds the progress bar and every control) or with
/// the lyrics between the two. The heart ends the controls (#982); Keep on Top is in the menu.
private struct LyricsPopOutChrome<Body: View, StripLine: View>: View {
    let track: PlaybackNowPlaying?
    /// Whose song plays, for the heart.
    let service: MusicService?
    /// The player bar's two lines while no song is there to name them (connecting, an error).
    let status: (title: String, subtitle: String)?
    /// A refused play / pause (#437): its title replaces the artist line for a moment, as on the
    /// player bar, with the reason on hover.
    let notice: DisplayError?
    let player: PlaybackSessionViewModel?
    /// What shows under the header with the lyrics size: the lyrics, or why there are none.
    let content: () -> Body
    /// The slim size's text: the line being sung, or the title.
    let stripLine: () -> StripLine

    init(
        track: PlaybackNowPlaying?,
        service: MusicService?,
        status: (title: String, subtitle: String)?,
        notice: DisplayError?,
        player: PlaybackSessionViewModel?,
        @ViewBuilder content: @escaping () -> Body,
        @ViewBuilder stripLine: @escaping () -> StripLine
    ) {
        self.track = track
        self.service = service
        self.status = status
        self.notice = notice
        self.player = player
        self.content = content
        self.stripLine = stripLine
    }

    /// Not `@AppStorage`, which re-ran this view on every write to the defaults, a resize of any
    /// window included (#473).
    @ObservedObject private var pin = StoredFlag.lyricsPopOutPinned
    @ObservedObject private var sizes = LyricsPopOutSizeStore.shared
    private var isPinned: Bool {
        get { pin.isOn }
        nonmutating set { pin.isOn = newValue }
    }
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The system's (or the app's chosen) appearance: light is clear glass, dark is tinted glass.
    /// The content itself is always light on the glass.
    @Environment(\.colorScheme) private var colorScheme

    private var size: LyricsPopOutSize { sizes.size }

    var body: some View {
        #if DEBUG
            let _ = ViewBodyTally.record("LyricsPopOutChrome:\(track?.uri ?? "-")")
        #endif
        let size = size
        let glassHeight = size.glassSize.height
        // Every part stays built at every size and only fades: a size change then builds nothing,
        // so the glass starts to move in the next frame. The hidden lyrics stand still meanwhile.
        let showsContent = size == .lyrics || (size == .medium && player == nil)
        let showsControls = size != .slim
        ZStack(alignment: .top) {
            VStack(alignment: .leading, spacing: SpotiglassDesign.spacingS) {
                header(size: size)
                    .modifier(LyricsPopOutShowing())
                // Laid out once at its full height; while the glass grows or shrinks only the part
                // above the controls shows, so the lyrics never run under them.
                content()
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .frame(height: Self.lyricsHeight, alignment: .top)
                    .clipShape(HorizontalOverhangClip(overhang: LyricsTimingHighlight.boxOverhang))
                    // Only the part above the controls shows, as a mask whose outline moves: a clip
                    // or a mask that changes size changes the visible part of the lyrics' scroll
                    // view, an AppKit view, which then resized and laid itself out every frame (#993).
                    .mask {
                        LyricsPopOutTopPart(
                            height: glassHeight - SpotiglassDesign.Layout.lyricsPopOutHeaderHeight
                                - (player != nil ? SpotiglassDesign.Layout.lyricsPopOutControlsHeight : 0),
                            overhang: LyricsTimingHighlight.boxOverhang
                        )
                    }
                    .opacity(showsContent ? 1 : 0)
                    .allowsHitTesting(showsContent)
                    .accessibilityHidden(!showsContent)
                    .modifier(LyricsPopOutShowing(atThisSize: showsContent))
            }
            .padding(.top, size == .slim ? Self.slimInset : Self.inset)
            .padding(.horizontal, Self.inset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            if let player {
                LyricsPopOutControlsSection(playbackViewModel: player, heart: heart)
                    .disabled(!showsControls)
                    // The controls ride and fade as a whole (#993): what is in them doesn't animate
                    // with the size, and grouped they fade as one picture. Faded one by one, the
                    // times beside the progress bar were drawn again on every frame.
                    .transaction(value: size) { $0.animation = nil }
                    .compositingGroup()
                    // SwiftUI places each control by itself, without the animation taken out above:
                    // they jumped to their new place at once. As a group they ride the edge.
                    .geometryGroup()
                    .padding(.horizontal, Self.inset)
                    .padding(.bottom, Self.inset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    // Riding the glass's bottom edge.
                    .offset(y: glassHeight - Self.fullHeight)
                    .opacity(showsControls ? 1 : 0)
                    .allowsHitTesting(showsControls)
                    .accessibilityHidden(!showsControls)
            }
        }
        // Laid out once at the biggest size (#993): while the glass grows or shrinks, only its
        // outline, the lyrics' clip, the controls' offset and the tint move, which lays nothing
        // out again. Animating the frame's height laid the whole pop-out out every frame, 8-17 ms
        // of the 16.7 a frame has. The header and the lyrics keep their place at the top and the
        // controls ride the bottom edge.
        // As wide as you drag it (#1131): the lyrics wrap to that width. The window keeps its
        // width, room for the widest glass, so a new width resizes no window.
        .frame(width: sizes.width, height: Self.fullHeight, alignment: .top)
        .background(alignment: .top) {
            LyricsPopOutGlass(isDark: colorScheme == .dark, reduceTransparency: reduceTransparency, height: glassHeight)
        }
        // The glass's outline cuts everything and its rim lies on top, both drawn once and
        // stretched to the glass's height (#993). As shapes, each was drawn into an AppKit view the
        // size of the glass, resized every frame, and AppKit then worked out again which parts of
        // the window move it.
        .mask(alignment: .top) { LyricsPopOutGlassImage(.outline).frame(height: glassHeight) }
        // Dragging the glass anywhere but on a control or the lyrics moves the window. AppKit's own
        // dragging only works on the hidden title bar's strip, which now lies over the clear room
        // above the glass (#993).
        .gesture(LyricsPopOutWindow.drag)
        .allowsWindowActivationEvents(true)
        .overlay(alignment: .top) {
            LyricsPopOutGlassImage(.rim)
                .frame(height: glassHeight)
                .opacity(colorScheme == .dark ? 0.14 : 0.32)
        }
        // Light text on the glass in light and dark mode alike, so the controls render for a dark
        // background.
        .environment(\.colorScheme, .dark)
        // Under the glass, the window draws none (#993). It changes size with the glass.
        .background(alignment: .top) { LyricsPopOutGlassImage(.shadow).frame(height: glassHeight) }
        .animation(reduceMotion ? nil : LyricsPopOutSize.resizeAnimation, value: size)
        // The glass hangs from the top of the window, which has room for the biggest glass and its
        // shadow at every size: below a smaller glass that room is clear.
        .padding(
            EdgeInsets(
                top: LyricsPopOutWindow.shadowRoom.top,
                leading: LyricsPopOutWindow.shadowRoom.left,
                bottom: 0,
                trailing: LyricsPopOutWindow.shadowRoom.right
            )
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Right-click anywhere but on the lyrics, whose right-click holds their timing (#640).
        .contextMenu { menu }
        .accessibilityActions {
            ForEach(LyricsPopOutSize.allCases, id: \.self) { option in
                Button(SpotiglassL10n.string(option.titleKey)) { sizes.size = option }
            }
        }
        .ignoresSafeArea()
        // No minimum height of its own: SwiftUI adds the hidden title bar's height to whatever the
        // content asks for, which kept the slim glass 22 pt too tall. The sizes set the frame.
        .frame(minWidth: LyricsPopOutWindow.roomSize.width, minHeight: 0, maxHeight: .infinity)
        // The glass's edges and corners resize it (#1131). Over everything, taking only the edges.
        // Over the whole window, the hidden title bar's strip included, as the glass is laid out.
        .overlay { LyricsPopOutResizeHandles().ignoresSafeArea() }
        .background {
            LyricsPopOutWindowConfigurator(
                isPinned: isPinned,
                size: size,
                onSwipe: { grow in sizes.size = sizes.size.stepped(grow: grow) }
            )
            .frame(width: 0, height: 0)
        }
    }

    static var inset: CGFloat { SpotiglassDesign.spacingM }
    /// The biggest glass, the height everything is laid out in.
    static var fullHeight: CGFloat { LyricsPopOutSize.lyrics.glassSize.height }
    /// The slim size's row sits in the middle of its height.
    static var slimInset: CGFloat {
        (LyricsPopOutSize.slim.glassSize.height - SpotiglassDesign.Layout.lyricsPopOutSlimArtworkSize) / 2
    }
    /// The lyrics' room between the header and the controls.
    static var lyricsHeight: CGFloat {
        LyricsPopOutSize.lyrics.glassSize.height
            - SpotiglassDesign.Layout.lyricsPopOutHeaderHeight
            - SpotiglassDesign.Layout.lyricsPopOutControlsHeight
    }

    private func header(size: LyricsPopOutSize) -> some View {
        HStack(spacing: SpotiglassDesign.spacingS) {
            ArtworkView(
                url: track?.albumArtURL,
                size: size == .slim
                    ? SpotiglassDesign.Layout.lyricsPopOutSlimArtworkSize
                    : SpotiglassDesign.Layout.lyricsPopOutArtworkSize
            )
            .accessibilityHidden(true)

            Group {
                if size == .slim, track != nil {
                    stripLine()
                } else {
                    LyricsPopOutTitleBlock(
                        title: track?.name ?? status?.title ?? SpotiglassL10n.string("lyrics.popOut.nothingPlaying"),
                        subtitle: notice?.title ?? track?.artistText ?? status?.subtitle,
                        isHeader: true
                    )
                    .help(notice?.message ?? "")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if size == .slim {
                if let player {
                    LyricsPopOutSlimControls(playbackViewModel: player)
                }
                heart
            } else if let player {
                LyricsPopOutPlayingGlyph(playbackViewModel: player)
            }
        }
    }

    /// Likes the playing song (#982), at the end of the slim row and of the row of controls.
    @ViewBuilder
    private var heart: some View {
        if let service {
            NowPlayingLikeButton(service: service, playing: track, placement: .artwork)
        }
    }

    @ViewBuilder
    private var menu: some View {
        Picker(SpotiglassL10n.string("lyrics.popOut.size"), selection: $sizes.size) {
            ForEach(LyricsPopOutSize.allCases, id: \.self) { option in
                Text(SpotiglassL10n.string(option.titleKey)).tag(option)
            }
        }
        .pickerStyle(.inline)
        Divider()
        Toggle(SpotiglassL10n.string("lyrics.popOut.pin"), isOn: $pin.isOn)
        Button(SpotiglassL10n.string("lyrics.popOut.close")) {
            LyricsPopOutWindow.close()
        }
    }
}

extension LyricsPopOutChrome where StripLine == EmptyView {
    init(
        track: PlaybackNowPlaying?,
        @ViewBuilder content: @escaping () -> Body
    ) {
        self.init(
            track: track, service: nil, status: nil, notice: nil, player: nil, content: content,
            stripLine: { EmptyView() })
    }
}

/// The pop-out's glass: clear in light mode, tinted and darkest at the top in dark mode. With
/// Reduce Transparency it is solid.
struct LyricsPopOutGlass: View {
    let isDark: Bool
    let reduceTransparency: Bool
    /// The glass's height: the tint spans it. The blur stays at the biggest size, so a resize
    /// never resizes the blur's view (#993); the glass's outline cuts it.
    let height: CGFloat

    /// A look of your own (#1205) tints the glass with its colors at the dark shade, so the light
    /// text on it stays readable. The tint's own opacity is the look's transparency, as on the
    /// main window: solid at 0 %, the desktop glowing through toward full glass.
    @Environment(\.waxCustomLook) private var look
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        glass
            .overlay(alignment: .top) {
                if let look {
                    ZStack {
                        LookPaint.windowTint(
                            look, dark: true, increasedContrast: contrast == .increased,
                            reduceTransparency: reduceTransparency
                        )
                        LookGrainLayer(amount: look.grain)
                    }
                    .frame(height: LyricsPopOutSize.lyrics.glassSize.height)
                    .scaleEffect(x: 1, y: height / LyricsPopOutSize.lyrics.glassSize.height, anchor: .top)
                    .allowsHitTesting(false)
                }
            }
    }

    @ViewBuilder
    private var glass: some View {
        if reduceTransparency {
            LinearGradient(
                colors: [Color(white: 0.10), Color(white: 0.18)],
                startPoint: .top,
                endPoint: .bottom
            )
            .scaleEffect(x: 1, y: height / LyricsPopOutSize.lyrics.glassSize.height, anchor: .top)
        } else {
            ZStack(alignment: .top) {
                LyricsPopOutBlur()
                    // Clear glass lets most of the desktop through; tinted glass frosts it fully.
                    .opacity(isDark ? 1 : 0.55)
                LinearGradient(
                    colors: isDark
                        ? [.black.opacity(0.62), .black.opacity(0.34)]
                        : [.black.opacity(0.16), .black.opacity(0.26)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                // Squeezed as drawn rather than laid out at each height, which sent the whole
                // gradient to the screen again every frame.
                .scaleEffect(x: 1, y: height / LyricsPopOutSize.lyrics.glassSize.height, anchor: .top)
            }
        }
    }
}

/// The glass's outline, rim and shadow (#993): each drawn once into a bitmap and stretched to the
/// glass's height, so a resize draws nothing and resizes no view. The shadow lies outside the glass
/// (the window draws none of its own), around it in the window's clear room.
private struct LyricsPopOutGlassImage: View {
    enum Part {
        /// The glass's shape, filled: what shows of everything on it.
        case outline
        /// A hairline just inside its edge.
        case rim
        /// Its shadow, around it and clear inside.
        case shadow
    }

    let part: Part

    init(_ part: Part) {
        self.part = part
    }

    var body: some View {
        if let image = Self.images[part] ?? nil {
            let room = part == .shadow ? Self.room : NSEdgeInsets()
            Image(decorative: image, scale: Self.scale)
                // Stretched between its corners to the glass's height and width alike.
                .resizable(
                    capInsets: EdgeInsets(
                        top: room.top + Self.radius,
                        leading: room.left + Self.radius,
                        bottom: room.bottom + Self.radius,
                        trailing: room.right + Self.radius
                    ),
                    resizingMode: .stretch
                )
                .padding(EdgeInsets(top: -room.top, leading: -room.left, bottom: -room.bottom, trailing: -room.right))
                // Used as a mask, the outline is also where the glass takes clicks.
                .allowsHitTesting(part == .outline)
                .accessibilityHidden(true)
        }
    }

    private static let room = LyricsPopOutWindow.shadowRoom
    private static let radius = SpotiglassDesign.Layout.lyricsPopOutCornerRadius
    /// Sharp on a Retina screen, the pop-out's usual home.
    private static let scale: CGFloat = 2

    private static let images: [Part: CGImage?] = [
        .outline: draw(room: NSEdgeInsets()) { context, glass, _ in
            context.addPath(glass)
            context.setFillColor(gray: 1, alpha: 1)
            context.fillPath()
        },
        .rim: draw(room: NSEdgeInsets()) { context, _, bounds in
            // A line just inside the edge, as a border drawn on the glass.
            let rim = SpotiglassDesign.Layout.lyricsPopOutRimWidth
            context.addPath(
                RoundedRectangle(cornerRadius: radius - rim / 2, style: .continuous)
                    .path(in: bounds.insetBy(dx: rim / 2, dy: rim / 2)).cgPath)
            context.setStrokeColor(gray: 1, alpha: 1)
            context.setLineWidth(rim)
            context.strokePath()
        },
        .shadow: draw(room: room) { context, glass, _ in
            // As macOS draws one under a floating window: a soft one that falls below, a close
            // one, and a dark hairline at the edge. Shadow offsets and blur are in pixels, y up,
            // whatever the drawing's transform.
            for (offset, blur, alpha) in [(CGFloat(12), CGFloat(34), 0.5), (1, 4, 0.3), (0, 0.8, 0.45)] {
                context.saveGState()
                context.setShadow(
                    offset: CGSize(width: 0, height: -offset * scale),
                    blur: blur * scale,
                    color: CGColor(gray: 0, alpha: alpha)
                )
                context.addPath(glass)
                context.setFillColor(gray: 0, alpha: 1)
                context.fillPath()
                context.restoreGState()
            }
            // The glass itself shows the desktop through: no shadow under it.
            context.setBlendMode(.clear)
            context.addPath(glass)
            context.fillPath()
        },
    ]

    /// The glass at its smallest stretchable height (its corners and a strip between them) with
    /// `room` around it, top down in points, as `drawing` draws it given the glass's outline and
    /// bounds.
    private static func draw(room: NSEdgeInsets, _ drawing: (CGContext, CGPath, CGRect) -> Void) -> CGImage? {
        let stretch = SpotiglassDesign.gridUnit
        let glass = CGSize(width: LyricsPopOutSize.width, height: radius * 2 + stretch)
        let size = CGSize(width: glass.width + room.left + room.right, height: glass.height + room.top + room.bottom)
        guard
            let context = CGContext(
                data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.translateBy(x: 0, y: size.height * scale)
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: room.left, y: room.top)
        let bounds = CGRect(origin: .zero, size: glass)
        drawing(context, RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: bounds).cgPath, bounds)
        return context.makeImage()
    }
}

/// The desktop behind the window, blurred.
private struct LyricsPopOutBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.material = .hudWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// The waveform in the corner of the bigger sizes: it moves while music plays.
private struct LyricsPopOutPlayingGlyph: View {
    @ObservedObject var playbackViewModel: PlaybackSessionViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.lyricsAreShowing) private var isShowing

    private var isPlaying: Bool {
        if case .playing = playbackViewModel.connectionState { return true }
        return false
    }

    var body: some View {
        LyricsPopOutWaveform(isMoving: isPlaying && isShowing && !reduceMotion)
            // In the corner, level with the title rather than the middle of the cover.
            .frame(
                width: SpotiglassDesign.Layout.iconButtonSize,
                height: SpotiglassDesign.Layout.lyricsPopOutArtworkSize,
                alignment: .topTrailing
            )
            .accessibilityHidden(true)
    }
}

/// Previous, Play/Pause and Next, enabled by the same rules as the player bar's.
@MainActor
private struct LyricsPopOutTransportRules {
    let playbackViewModel: PlaybackSessionViewModel

    func canRun(_ commandID: String) -> Bool {
        LyricsPopOutTransport.canRun(commandID, on: playbackViewModel)
    }

    func run(_ commandID: String) {
        LyricsPopOutTransport.run(commandID, on: playbackViewModel)
    }

    /// What Play/Pause was pressed to while the player hasn't heard of it yet (#1289).
    var pressedToPlay: Bool?

    var isPlaying: Bool {
        if let pressedToPlay { return pressedToPlay }
        if case .playing = playbackViewModel.connectionState { return true }
        return false
    }

    var playPauseLabel: String {
        isPlaying ? SpotiglassL10n.string("playback.pause") : SpotiglassL10n.string("playback.play")
    }

    var service: MusicService { playbackViewModel.service }

    /// `run` replaces what a press does, for Play/Pause, which turns before the player does.
    func button(_ commandID: String, font: Font, run: (() -> Void)? = nil) -> some View {
        let label: String
        let hint: String
        let icon: String
        let help: String
        switch commandID {
        case CommandPaletteCommandID.previousTrack:
            label = SpotiglassL10n.string("playback.controls.previous")
            hint = PlaybackControlsView.serviceString(
                "playback.controls.previous.hint", appleMusic: "playback.controls.previous.appleMusic.hint",
                service: service)
            icon = "backward.fill"
            help = SpotiglassL10n.string("tooltip.playback.previous")
        case CommandPaletteCommandID.nextTrack:
            label = SpotiglassL10n.string("playback.controls.next")
            hint = PlaybackControlsView.serviceString(
                "playback.controls.next.hint", appleMusic: "playback.controls.next.appleMusic.hint", service: service)
            icon = "forward.fill"
            help = SpotiglassL10n.string("tooltip.playback.next")
        default:
            label = playPauseLabel
            hint = PlaybackControlsView.serviceString(
                "playback.controls.playPause.hint", appleMusic: "playback.controls.playPause.appleMusic.hint",
                service: service)
            icon = isPlaying ? "pause.fill" : "play.fill"
            help = playPauseLabel
        }
        let enabled = canRun(commandID)
        return PlaybackTransportButton(
            accessibilityLabel: label,
            accessibilityHint: hint,
            tooltip: help,
            isEnabled: enabled,
            action: run ?? { self.run(commandID) },
            content: {
                Image(systemName: icon)
                    .font(font)
                    .contentTransition(.symbolEffect(.replace))
                    .opacity(enabled ? 1 : 0.45)
            }
        )
    }
}

/// The pop-out's Play/Pause. The click's own frame turns only this button; the player hears of it
/// right after that frame, a few ms later. It told the player first, and then the main window's
/// player bar, song rows and lyrics were all drawn in the frame that turned the button, 20-25 ms of
/// work for the other window (#1289).
struct LyricsPopOutPlayPauseButton: View {
    @ObservedObject var playbackViewModel: PlaybackSessionViewModel
    let font: Font

    /// Set from the click until the player has it.
    @State private var pressedToPlay: Bool?
    @State private var press = PendingPress()

    @MainActor
    private final class PendingPress {
        var send: (() -> Void)?

        func sendNow() {
            let send = send
            self.send = nil
            send?()
        }
    }

    var body: some View {
        #if DEBUG
            let _ = ViewBodyTally.record("LyricsPopOutPlayPauseButton")
        #endif
        LyricsPopOutTransportRules(playbackViewModel: playbackViewModel, pressedToPlay: pressedToPlay)
            .button(CommandPaletteCommandID.togglePlayback, font: font, run: toggle)
    }

    private func toggle() {
        // A second click before the first one's frame: that one goes out first, in its order.
        press.sendNow()
        let rules = LyricsPopOutTransportRules(playbackViewModel: playbackViewModel)
        // With no song to play or pause the press shows nothing, so nothing turns ahead of it.
        guard rules.canRun(CommandPaletteCommandID.togglePlayback),
            playbackViewModel.connectionState.currentTrack != nil
        else {
            rules.run(CommandPaletteCommandID.togglePlayback)
            return
        }
        pressedToPlay = !rules.isPlaying
        press.send = {
            rules.run(CommandPaletteCommandID.togglePlayback)
            pressedToPlay = nil
        }
        MainRunLoop.afterThisFrame { [press] in press.sendNow() }
    }
}

/// The slim size's Play/Pause and Next.
private struct LyricsPopOutSlimControls: View {
    @ObservedObject var playbackViewModel: PlaybackSessionViewModel

    var body: some View {
        let rules = LyricsPopOutTransportRules(playbackViewModel: playbackViewModel)
        HStack(spacing: SpotiglassDesign.spacingHalf) {
            LyricsPopOutPlayPauseButton(playbackViewModel: playbackViewModel, font: .title3)
            rules.button(CommandPaletteCommandID.nextTrack, font: .title3)
        }
        .foregroundStyle(.white)
    }
}

/// The bigger sizes' progress bar over Repeat, Previous, Play/Pause, Next and the heart.
private struct LyricsPopOutControlsSection<Heart: View>: View {
    @ObservedObject var playbackViewModel: PlaybackSessionViewModel
    let heart: Heart

    private var track: PlaybackNowPlaying? { playbackViewModel.connectionState.currentTrack }

    var body: some View {
        let rules = LyricsPopOutTransportRules(playbackViewModel: playbackViewModel)
        VStack(spacing: SpotiglassDesign.spacingXS) {
            // Only the bar follows each new position (#409).
            PlaybackProgressReader(progress: playbackViewModel.progress) { [playbackViewModel] anchor in
                PlaybackProgressScrubberGroup(
                    progressAnchor: anchor,
                    durationMilliseconds: track?.durationMilliseconds ?? 0,
                    isEnabled: track != nil,
                    onSeek: { milliseconds in
                        Task { await playbackViewModel.seek(to: milliseconds) }
                    }
                )
            }
            HStack(spacing: 0) {
                repeatButton
                Spacer(minLength: 0)
                rules.button(CommandPaletteCommandID.previousTrack, font: .title2)
                Spacer(minLength: 0)
                LyricsPopOutPlayPauseButton(playbackViewModel: playbackViewModel, font: .title)
                Spacer(minLength: 0)
                rules.button(CommandPaletteCommandID.nextTrack, font: .title2)
                Spacer(minLength: 0)
                heart
            }
            .foregroundStyle(.white)
        }
    }

    private var repeatButton: some View {
        PlaybackTransportButton(
            accessibilityLabel: PlaybackControlsView.repeatAccessibilityLabel(playbackViewModel.repeatMode),
            accessibilityHint: SpotiglassL10n.string("playback.controls.repeat.hint"),
            tooltip: PlaybackTransportTooltips.repeatTooltip(currentMode: playbackViewModel.repeatMode),
            isEnabled: playbackViewModel.isTransportMutationReady,
            action: { Task { await playbackViewModel.cycleRepeat() } },
            content: {
                Image(systemName: PlaybackControlsView.repeatIcon(playbackViewModel.repeatMode))
                    .font(.body.weight(.medium))
                    .foregroundStyle(
                        playbackViewModel.repeatMode == .off
                            ? AnyShapeStyle(.white.opacity(0.6)) : AnyShapeStyle(SpotiglassAccentStyle())
                    )
            }
        )
    }
}

/// Title over artist: the header of the full window, and the strip while no line is being sung.
private struct LyricsPopOutTitleBlock: View {
    let title: String
    let subtitle: String?
    /// A song's title (not a lyric line) is set in small capitals, spaced a little, as in #977.
    var isHeader = false

    var body: some View {
        VStack(alignment: .leading, spacing: SpotiglassDesign.spacingHalf) {
            Text(title)
                .waxFont(isHeader ? .system(size: 14, weight: .semibold) : .headline)
                .textCase(isHeader ? .uppercase : nil)
                .tracking(isHeader ? 0.6 : 0)
                .foregroundStyle(.white)
                .lineLimit(1)
            if let subtitle {
                Text(subtitle)
                    .waxFont(.subheadline)
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
            }
        }
    }
}

/// The strip's text: the line being sung over "title · artist", or, with no line to show, the
/// usual title over artist (never the title twice).
struct LyricsPopOutStripLine: View {
    let phase: ImmersiveLyricsViewModel.Phase
    let track: PlaybackNowPlaying
    let notice: DisplayError?
    let positionMs: Int
    /// The hold to show; by default the one the strip's `lyricsTimingHold` modifier offers.
    var hold: LyricsTimingHold?
    @Environment(\.lyricsTimingHold) private var offeredHold

    private var timingHold: LyricsTimingHold? { hold ?? offeredHold }

    /// Drag that moves a timing hold in the strip by one line: about the height of its line.
    static let holdLinePitch: CGFloat = 24

    var body: some View {
        if let session = timingHold?.session {
            let held = LyricsPopOutStripText.held(
                session: session,
                rawPositionMs: timingHold?.rawPositionMs() ?? positionMs
            )
            // The box reaches a little past the text without moving it: less than the gap to
            // the artwork, so it never touches it.
            LyricsPopOutTitleBlock(title: held.line ?? track.name, subtitle: held.label)
                .background {
                    LyricsTimingHighlight.box
                        .padding(.horizontal, -SpotiglassDesign.spacingXS)
                        .padding(.vertical, -SpotiglassDesign.spacingXS)
                }
                .accessibilityValue(Text(held.label))
        } else {
            liveLine
        }
    }

    private var liveLine: some View {
        let lyric = LyricsPopOutStripText.lyric(
            phase: phase,
            trackDurationMs: track.durationMilliseconds,
            positionMs: positionMs
        )
        return LyricsPopOutTitleBlock(
            title: lyric ?? track.name,
            subtitle: LyricsPopOutStripText.subtitle(track: track, lyric: lyric, notice: notice),
            isHeader: lyric == nil
        )
        .help(notice?.message ?? "")
        .contentTransition(.opacity)
        .animation(.smooth(duration: 0.25), value: lyric)
    }
}

/// What the strip says, kept apart from the view so it can be tested. It finds the one line it needs
/// instead of laying out the whole song.
enum LyricsPopOutStripText {
    /// Under the line: title · artist under a lyric, the artist under the title, and a refused
    /// play / pause's title in place of either for a moment (#437).
    static func subtitle(track: PlaybackNowPlaying, lyric: String?, notice: DisplayError?) -> String {
        if let notice { return notice.title }
        return lyric == nil ? track.artistText : "\(track.name) · \(track.artistText)"
    }

    /// While the strip's lyrics are held to fix their timing (#643): the held line and what letting
    /// go now would save, as the full window's highlight says it.
    @MainActor
    static func held(session: LyricsTimingHold.Session, rawPositionMs: Int) -> (line: String?, label: String) {
        let line = session.lines[session.heldIndex]
        let trimmed = line.words.trimmingCharacters(in: .whitespacesAndNewlines)
        return (
            trimmed.isEmpty ? nil : trimmed,
            LyricsTimingHold.label(forShiftMs: line.startTimeMs - rawPositionMs)
        )
    }

    /// The line to show for this moment, or nil when there is none (loading, no lyrics, an intro).
    static func lyric(
        phase: ImmersiveLyricsViewModel.Phase,
        trackDurationMs: Int?,
        positionMs: Int
    ) -> String? {
        guard case .ready(let lyrics) = phase else { return nil }
        let line: String
        switch lyrics {
        case .instrumental:
            return SpotiglassL10n.string("lyrics.instrumental")
        case .synced(let lines):
            // Before the first line is sung (an intro), the title shows, not a line still to come.
            guard let first = lines.first, positionMs >= first.startTimeMs else { return nil }
            line = lines[LrcLineParser.activeTimedLineIndex(positionMs: positionMs, lines: lines)].words
        case .unsyncedPlain(let lines):
            guard !lines.isEmpty else { return nil }
            line =
                lines[
                    LrcLineParser.activePlainLineIndex(
                        positionMs: positionMs,
                        durationMs: trackDurationMs ?? 1,
                        lineCount: lines.count
                    )
                ]
        }
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

private struct LyricsPopOutEmptyState: View {
    var message = SpotiglassL10n.string("lyrics.popOut.nothingPlaying.message")

    var body: some View {
        Text(message)
            .waxFont(.body)
            .foregroundStyle(.white.opacity(0.72))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .multilineTextAlignment(.center)
            .padding(.bottom, SpotiglassDesign.spacingL)
    }
}

/// What the pop-out's glass, header and lyrics show of the player (#1289): what plays, without
/// its position or whether it plays, and a refused play/pause. Only a change of this builds them
/// again; Play/Pause, the waveform and the progress bar follow the player themselves.
@MainActor
struct LyricsPopOutShell: Equatable {
    let content: LyricsPopOutContent
    let notice: DisplayError?

    init(_ player: PlaybackSessionViewModel) {
        self.init(
            connectionState: player.connectionState, notice: player.refusedPlayPause,
            playerPushesState: player.playerPushesState, service: player.service)
    }

    init(
        connectionState: PlaybackConnectionState, notice: DisplayError?, playerPushesState: Bool,
        service: MusicService
    ) {
        content = .of(connectionState.ignoringPosition, playerPushesState: playerPushesState, service: service)
        self.notice = notice
    }

    /// The shell after each change of the player that can change it.
    static func changes(of player: PlaybackSessionViewModel) -> AnyPublisher<Self, Never> {
        let playerPushesState = player.playerPushesState
        let service = player.service
        // `$refusedPlayPause` announces the new value before storing it, so the shell is built
        // from what the publishers deliver, not read back from the player.
        return Publishers.CombineLatest(player.connectionStatePublisher, player.$refusedPlayPause)
            .map { state, notice in
                LyricsPopOutShell(
                    connectionState: state, notice: notice, playerPushesState: playerPushesState, service: service)
            }
            .eraseToAnyPublisher()
    }
}

/// What the window has to show for the player's state.
enum LyricsPopOutContent: Equatable {
    /// No player to follow: no service is signed in.
    case nothingPlaying
    /// No song to name: connecting, nothing loaded, an error. The player bar's two lines; the hint
    /// to play something only when nothing is loaded.
    case status(title: String, subtitle: String, invitesPlay: Bool)
    /// Something plays that has no lyrics to look up: a podcast episode, a local file.
    case noLyrics(PlaybackNowPlaying)
    case lyrics(PlaybackNowPlaying)

    static func of(
        _ state: PlaybackConnectionState,
        playerPushesState: Bool = true,
        service: MusicService = .spotify
    ) -> Self {
        if let track = state.currentLyricTrack { return .lyrics(track) }
        if let track = state.currentTrack { return .noLyrics(track) }
        guard
            let lines = PlaybackControlsView.statusLines(
                for: state, playerPushesState: playerPushesState, service: service)
        else {
            return .nothingPlaying
        }
        let invitesPlay: Bool =
            switch state {
            case .ready, .paused: true
            case .disconnected, .connecting, .transferring, .playing, .unavailable, .error: false
            }
        return .status(title: lines.title, subtitle: lines.subtitle, invitesPlay: invitesPlay)
    }

    var track: PlaybackNowPlaying? {
        switch self {
        case .nothingPlaying, .status: nil
        case .noLyrics(let track), .lyrics(let track): track
        }
    }

    var status: (title: String, subtitle: String)? {
        if case .status(let title, let subtitle, _) = self { (title, subtitle) } else { nil }
    }
}

/// Clips above and below, and only `overhang` past the sides.
struct HorizontalOverhangClip: Shape {
    let overhang: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(rect.insetBy(dx: -overhang, dy: 0))
    }
}

/// The top `height` of its frame, wider by `overhang` on both sides; its height animates as a
/// shape's.
struct LyricsPopOutTopPart: Shape {
    var height: CGFloat
    let overhang: CGFloat

    var animatableData: CGFloat {
        get { height }
        set { height = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var part = rect.insetBy(dx: -overhang, dy: 0)
        part.size.height = min(part.height, max(0, height))
        return Path(part)
    }
}
