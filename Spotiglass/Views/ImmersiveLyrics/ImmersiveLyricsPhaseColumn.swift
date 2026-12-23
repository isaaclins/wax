import SwiftUI

struct ImmersiveLyricsLyricsPhaseColumn: View {
    @ObservedObject var lyricsModel: ImmersiveLyricsViewModel
    let currentTrack: PlaybackNowPlaying?
    let positionMs: Int
    let reduceMotion: Bool
    let usesLyricsScrollEdgeFade: Bool
    let lyricsTextSize: LyricsTextMetrics
    let maxHeight: CGFloat
    /// Forwarded down to synced-lyrics rows so tapping a line seeks playback.
    /// nil → lines remain non-interactive (current behaviour for callers that
    /// don't supply a seek action).
    var onSeek: ((Int) -> Void)? = nil

    var body: some View {
        Group {
            switch lyricsModel.phase {
            case .idle:
                Color.clear
                    .frame(maxWidth: .infinity, minHeight: SpotiglassDesign.Layout.lyricsStatusMinHeight)
            case .loading:
                ProgressView(SpotiglassL10n.string("lyrics.loading"))
                    .controlSize(.large)
                    .tint(.white)
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(
                        maxWidth: .infinity, minHeight: SpotiglassDesign.Layout.lyricsStatusMinHeight,
                        alignment: .center)
            case .failed(let error):
                // The lyrics column's page error, in the column's own white type.
                VStack(alignment: .leading, spacing: SpotiglassDesign.spacingS) {
                    Text(error.message)
                        .waxFont(.body)
                        .foregroundStyle(.white.opacity(0.9))
                    if let track = currentTrack {
                        Button {
                            // Immediate: loading shows in the tap's own turn, before any wait or fetch.
                            Task.immediate { await lyricsModel.retry(track: track) }
                        } label: {
                            // White like the rest of the column, over the artwork in either appearance.
                            Text(SpotiglassL10n.string("lyrics.tryAgain"))
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.spotiglassGlass)
                        // The lyrics sit on darkened artwork in either appearance, so the glass is the
                        // dark one under the white title, as in the pop-out (#1202).
                        .environment(\.colorScheme, .dark)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            case .ready(let lyrics):
                ImmersiveLyricsReadyContentView(
                    lyrics: lyrics,
                    maxHeight: maxHeight,
                    positionMs: positionMs,
                    trackDurationMs: currentTrack?.durationMilliseconds,
                    songID: currentTrack?.uri,
                    reduceMotion: reduceMotion,
                    usesLyricsScrollEdgeFade: usesLyricsScrollEdgeFade,
                    lyricsTextSize: lyricsTextSize,
                    onSeek: onSeek
                )
            }
        }
    }
}

struct ImmersiveLyricsReadyContentView: View {
    let lyrics: FetchedLyrics
    let maxHeight: CGFloat
    let positionMs: Int
    let trackDurationMs: Int?
    /// The song a clicked line seeks in.
    var songID: String?
    let reduceMotion: Bool
    let usesLyricsScrollEdgeFade: Bool
    let lyricsTextSize: LyricsTextMetrics
    var onSeek: ((Int) -> Void)? = nil
    @Environment(\.lyricsTimingHold) private var timingHold

    /// The held line while the lyrics are held to fix their timing (#640).
    private var hold: LyricsScrollRenderModel.Hold? {
        guard let session = timingHold?.session else { return nil }
        return LyricsScrollRenderModel.Hold(
            lineID: session.lines[session.heldIndex].id,
            // Read on every frame the lyrics draw, so the label follows the music.
            rawPositionMs: timingHold?.rawPositionMs() ?? positionMs
        )
    }

    var body: some View {
        switch ImmersiveLyricsReadyContentModel.renderModel(
            for: lyrics,
            positionMs: positionMs,
            trackDurationMs: trackDurationMs,
            hold: hold
        ) {
        case .instrumental:
            Text(SpotiglassL10n.string("lyrics.instrumental"))
                .waxFont(.title3.weight(.medium))
                .foregroundStyle(.white.opacity(0.85))
                .frame(
                    maxWidth: .infinity, minHeight: SpotiglassDesign.Layout.lyricsInstrumentalMinHeight,
                    alignment: .leading)
        case .timed(let renderModel):
            ImmersiveLyricsTimedLyricsScrollView(
                renderModel: renderModel,
                maxHeight: maxHeight,
                reduceMotion: reduceMotion,
                usesLyricsScrollEdgeFade: usesLyricsScrollEdgeFade,
                lyricsTextSize: lyricsTextSize,
                songID: songID,
                onSeek: onSeek
            )
            .equatable()
        case .plain(let renderModel):
            ImmersiveLyricsPlainLyricsScrollView(
                renderModel: renderModel,
                maxHeight: maxHeight,
                reduceMotion: reduceMotion,
                usesLyricsScrollEdgeFade: usesLyricsScrollEdgeFade,
                lyricsTextSize: lyricsTextSize
            )
            .equatable()
        }
    }
}
