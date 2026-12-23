import SwiftUI

struct ImmersiveLyricsView: View {
    @ObservedObject var playbackViewModel: PlaybackSessionViewModel
    @ObservedObject var queueViewModel: QueueViewModel
    @ObservedObject var lyricsModel: ImmersiveLyricsViewModel
    let navigateToArtist: (ArtistTapTarget) -> Void
    let navigateToAlbum: (AlbumTapTarget, String, URL?) -> Void
    let onDismiss: () -> Void
    /// The bar shows the other service's song (#486): its queue, artists and album are not in
    /// the library on screen, so the lyrics show the song without them.
    var followsOtherService = false

    @EnvironmentObject private var settingsStore: SpotiglassSettingsStore
    /// Each song's own lyric timing, fixed by holding the lyrics (#640). Not observed here: only
    /// the lyrics' ``LyricsPositionReader`` follows it, and closed lyrics don't (#867).
    private let timingStore = LyricsTimingStore.shared
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isLyricsListFocused: Bool
    /// Focus goes to each lyrics list once; a later song must not take it back from wherever
    /// the user moved it (``LyricsKeyboardFocusProbe``).
    @State private var hasPlacedInitialFocus = false
    @Environment(\.lyricsKeyboardFocus) private var keyboardFocus
    /// Closed, the lyrics stay built (#674): they load no lyrics or queue and leave the keyboard
    /// alone. Noted by ``LyricsShowingObserver``: read here, opening ran the whole view again, with
    /// every line of the lyrics (#1289).
    @State private var showing = LyricsShowing()

    /// Soft fade at scroll top/bottom; off when legibility or calm motion is preferred.
    private var usesLyricsScrollEdgeFade: Bool {
        !reduceTransparency && !reduceMotion
    }

    private var lyricsTextSize: LyricsTextMetrics {
        settingsStore.settings.appearance.lyricsTextMetrics
    }

    private var loadedLyrics: FetchedLyrics? {
        if case .ready(let lyrics) = lyricsModel.phase { lyrics } else { nil }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black
                .ignoresSafeArea()

            ImmersiveLyricsBackgroundLayer(
                reduceTransparency: reduceTransparency,
                albumArtURL: currentTrack?.albumArtURL
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                lyricsMainLayout
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Right-click and hold anywhere on the lyrics to fix the song's timing (#640).
        .lyricsTimingHold(
            playbackViewModel: playbackViewModel,
            songID: currentTrack?.uri,
            lyrics: loadedLyrics,
            textSize: lyricsTextSize,
            store: timingStore
        )
        // The lyrics fill the main column only: the sidebar, the toolbar (with Close lyrics) and
        // the player bar stay usable next to them, so this is not a modal surface (#438).
        .accessibilityElement(children: .contain)
        .environment(\.lyricsListFocus, $isLyricsListFocused)
        .onAppear { placeInitialFocusIfReady() }
        .onChange(of: lyricsModel.phase) { _, phase in
            // A new song loads its lyrics in place of the list, which takes the keyboard with
            // it; the next list gets it back unless the user moved it elsewhere meanwhile.
            if !Self.showsLyricsList(phase) { hasPlacedInitialFocus = false }
            placeInitialFocusIfReady()
        }
        .background {
            LyricsShowingObserver(taskID: lyricsTaskID, showing: showing, changed: showingChanged, load: load)
        }
        .onDisappear { lyricsModel.stopWaitingForConnection() }
        .onExitCommand(perform: onDismiss)
    }

    private func showingChanged() {
        guard showing.isOn else {
            // Closed, they stay built (#674), so `onDisappear` doesn't run: stop waiting for
            // the connection here, or a song that failed offline would load in the background.
            lyricsModel.stopWaitingForConnection()
            return
        }
        // Each open puts the keyboard in the lyrics, as when each open built them anew.
        hasPlacedInitialFocus = false
        placeInitialFocusIfReady()
    }

    private func load() async {
        guard let track = currentTrack else {
            // Starting music on the on-screen service makes it the one you hear before its
            // song arrives (#486): the lyrics wait for that song instead of closing. A play
            // that fails or times out ends the wait, and the lyrics close.
            if isAwaitingSong {
                lyricsModel.waitForTrack()
            } else {
                onDismiss()
            }
            return
        }
        guard !followsOtherService else {
            await lyricsModel.load(track: track)
            return
        }
        async let lyricsLoad: Void = lyricsModel.load(track: track)
        async let queuePrefetch: Void = queueViewModel.prefetchQueueForLyricsOverlay()
        await lyricsLoad
        await queuePrefetch
    }

    /// The lyrics list exists only once lyrics are ready (not while loading or for an
    /// instrumental), so focus is placed when it first appears. A request made while the
    /// lyrics are still being laid out is dropped, so it is repeated for a moment until the
    /// list has the keyboard, unless the user has moved it somewhere else meanwhile.
    private func placeInitialFocusIfReady() {
        guard showing.isOn, !hasPlacedInitialFocus, Self.showsLyricsList(lyricsModel.phase) else { return }
        hasPlacedInitialFocus = true
        let probe = keyboardFocus
        Task { @MainActor in
            await Self.requestListFocus(
                isFocused: { isLyricsListFocused },
                // The lyrics can take seconds to load; by then you may be typing in the
                // sidebar or the queue, and the keyboard stays there.
                movedAway: { probe?.userMovedFocusAway == true },
                focus: { isLyricsListFocused = true }
            )
        }
    }

    /// A focus request made while the list is still being laid out is dropped, so it is
    /// repeated for a moment until the list has the keyboard or the user put it elsewhere.
    static func requestListFocus(
        isFocused: () -> Bool,
        movedAway: () -> Bool,
        focus: () -> Void
    ) async {
        for delay in [0, 150, 400, 800] {
            try? await Task.sleep(for: .milliseconds(delay))
            if isFocused() || movedAway() { return }
            focus()
        }
    }

    static func showsLyricsList(_ phase: ImmersiveLyricsViewModel.Phase) -> Bool {
        guard case .ready(let lyrics) = phase else { return false }
        if case .instrumental = lyrics { return false }
        return true
    }

    private var currentTrack: PlaybackNowPlaying? {
        playbackViewModel.currentLyricTrack
    }

    /// A play started on this player is on its way and nothing is loaded yet.
    private var isAwaitingSong: Bool {
        playbackViewModel.connectionState.currentTrack == nil
            && playbackViewModel.pendingPlayTransition != nil
    }

    /// Not a song URI: the lyrics task runs again when the wait for a song starts or ends.
    private static let awaitingSongTaskID = "awaiting-song"

    private var lyricsTaskID: String? {
        isAwaitingSong ? Self.awaitingSongTaskID : currentTrack?.uri
    }

    /// Follows each new position from the player; the session publishes only track and state
    /// changes (#409).
    private var lyricsMainLayout: some View {
        LyricsPositionReader(
            playbackViewModel: playbackViewModel,
            songID: currentTrack?.uri,
            timingStore: timingStore
        ) { positionMs in
            immersiveMainLayout(positionMs: positionMs)
        }
    }

    private func immersiveMainLayout(positionMs: Int) -> some View {
        ImmersiveLyricsMainLayout(
            playbackViewModel: playbackViewModel,
            queueViewModel: queueViewModel,
            lyricsModel: lyricsModel,
            navigateToArtist: navigateToArtist,
            navigateToAlbum: navigateToAlbum,
            currentTrack: currentTrack,
            followsOtherService: followsOtherService,
            positionMs: positionMs,
            reduceMotion: reduceMotion,
            usesLyricsScrollEdgeFade: usesLyricsScrollEdgeFade,
            lyricsTextSize: lyricsTextSize,
            timingStore: timingStore
        )
    }
}

/// Whether the lyrics are open. Not observed.
@MainActor
final class LyricsShowing {
    var isOn = false
}

/// Tells the lyrics when they open and close, and loads what they show while they are open, without
/// running their view again for it (#1289). Draws nothing.
private struct LyricsShowingObserver: View {
    /// Changes when there is something else to load.
    let taskID: String?
    let showing: LyricsShowing
    let changed: () -> Void
    let load: () async -> Void
    @Environment(\.lyricsAreShowing) private var isShowing

    /// What the task runs for: opening runs it again, and closed it does nothing.
    private struct Load: Equatable {
        let isShowing: Bool
        let taskID: String?
    }

    var body: some View {
        Color.clear
            .accessibilityHidden(true)
            .allowsHitTesting(false)
            .onChange(of: isShowing, initial: true) { _, isShowing in
                showing.isOn = isShowing
                changed()
            }
            .task(id: Load(isShowing: isShowing, taskID: isShowing ? taskID : nil)) {
                guard isShowing else { return }
                await load()
            }
    }
}
