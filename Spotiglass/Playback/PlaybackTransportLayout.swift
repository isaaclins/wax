import SwiftUI

/// Tooltip copy for the transport toggles, shared by the now-playing bar, the
/// queue panel and the immersive lyrics column so the same button never
/// explains itself two different ways.
///
/// The convention: a tooltip names the action the next click performs, not the
/// state the control is in. The accessibility label keeps naming the state, so
/// VoiceOver still reports where playback currently stands.
enum PlaybackTransportTooltips {
    static func repeatTooltip(currentMode: MusicRepeatMode) -> String {
        switch currentMode.next {
        case .off:
            SpotiglassL10n.string("tooltip.playback.repeat.toOff")
        case .context:
            SpotiglassL10n.string("tooltip.playback.repeat.toPlaylist")
        case .track:
            SpotiglassL10n.string("tooltip.playback.repeat.toTrack")
        }
    }

    static func shuffleTooltip(isEnabled: Bool) -> String {
        isEnabled
            ? SpotiglassL10n.string("tooltip.playback.shuffle.turnOff")
            : SpotiglassL10n.string("tooltip.playback.shuffle.turnOn")
    }
}

/// Responsive geometry policy for the playback transport.
enum PlaybackTransportLayoutPolicy {
    /// How the bar moves to a new song: the title, the artist line and the cover. A curve that
    /// ends when its time is up, not a spring: `.smooth` springs of the same length kept the
    /// window redrawing every frame for 0.6-0.75 s after a skip, and a key pressed then
    /// waited for the next frame before the app saw it, so a second skip came a frame late (#704).
    /// Ease-out, because it moves fastest at the start as the spring did: 50 ms into a 0.28 s
    /// crossfade the new song is over a quarter in, where ease-in-out would show only 6% of it.
    static func songChangeAnimation(duration: TimeInterval) -> Animation {
        .easeOut(duration: duration)
    }

    static let scrubberMinimumWidth: CGFloat = 180
    /// The scrubber under the controls stops growing here, as Music's and
    /// Spotify's do: in a wide window it stays a reach of the hand under the
    /// buttons instead of running from edge to edge (#496).
    static let scrubberMaximumWidth: CGFloat = 640
    /// Where the song and the right side sit beside the scrubber, it keeps this
    /// share of the bar's width, as Spotify's middle column does (#538).
    static let scrubberShareOfBar: CGFloat = 0.4

    /// The summary keeps the artwork, its gap and a few letters of the title
    /// before the controls give up their place on the bar's centre. Past this
    /// floor the title truncates (#496).
    static let nowPlayingArtworkSize: CGFloat = SpotiglassDesign.Layout.nowPlayingArtworkSize
    static let nowPlayingSummaryTitleMinimumWidth: CGFloat = 56
    /// A title too long to show whole keeps this much beside Paused; in a
    /// narrower bar Paused waits and the title keeps the room (#496).
    static let titleBesidePausedMinimumWidth: CGFloat = 120
    static let nowPlayingSummaryMinimumWidth: CGFloat =
        nowPlayingArtworkSize + SpotiglassDesign.spacingS + nowPlayingSummaryTitleMinimumWidth

    /// The narrowest the bar gets with its padding and margins: the controls, and the song and the
    /// right side at their floors (the right side: Lyrics, the device menu and the compact volume).
    /// A column narrower than this can't hold the bar beside the sidebar (#976).
    /// The tests hold the real bar to it (`testPlayerBarFitsTheWidthItFloatsBesideTheSidebarAt`).
    static let floatingBarMinimumWidth: CGFloat = {
        let button = SpotiglassDesign.Layout.iconButtonSize
        let controls = 5 * button + 4 * SpotiglassDesign.spacingS
        // The device menu is a little wider than its icon: the system's menu button adds its own
        // padding around the label.
        let deviceMenu = button + SpotiglassDesign.spacingS
        let trailing = 2 * button + deviceMenu + SpotiglassDesign.spacingXS + SpotiglassDesign.spacingM
        let side = max(nowPlayingSummaryMinimumWidth, trailing)
        let bar = controls + 2 * (SpotiglassDesign.spacingM + side)
        return bar + 2 * (SpotiglassDesign.spacingS + SpotiglassDesign.spacingM)
    }()

    /// The volume slider's width range.
    static let volumeSliderWidths: (minimum: CGFloat, ideal: CGFloat, maximum: CGFloat) = (100, 120, 140)
}

/// Lays the player bar out the way Music and Spotify do (#496): the transport
/// buttons centred on the bar, so play/pause sits on the window's centre line
/// at every width, the song on the left, the device menu and the volume on the
/// right, and the scrubber centred under the buttons. The song and the right
/// side sit on the middle line of those two rows together (#538).
///
/// The bar spans the window with equal margins, so its centre is the
/// window's whether the sidebar shows or not. The controls view is
/// symmetric around play/pause (Lyrics mirrors Repeat), so centring the view
/// centres the button. Each side gets the same half of what is left: the
/// summary and any Reconnect or Retry button share the left one, and the
/// title truncates before the controls move; the device menu and the volume
/// take the right one, the volume falling back to its compact button when the
/// slider no longer fits.
///
/// One set of subviews at every width, each carrying its `Part`, so a layout
/// pass only moves them and never rebuilds the scrubber (#394), and every
/// choice is a pure function of the offered width.
///
/// That makes the frames for a width the same until a part changes, so they
/// are worked out once per width and kept until SwiftUI says a part changed
/// (#726). Before, every size query, placement and alignment query of one
/// frame measured every part again, a dozen measurements each: on a play or
/// pause the window asks several times, and that alone took most of the
/// press's 50 ms.
struct PlaybackTransportArrangementLayout: Layout {
    enum Part: Equatable {
        case summary, recovery, controls, device, volume, scrubber
    }

    struct PartKey: LayoutValueKey {
        static let defaultValue = Part.controls
    }

    var spacing: CGFloat
    var rowSpacing: CGFloat

    /// The summary's share of an ideal-size query.
    static let summaryIdealWidth: CGFloat = 280

    /// The frames worked out for each offered width since a part last changed.
    struct Cache {
        var frames: [CGFloat?: Frames] = [:]
    }

    /// How many widths the cache keeps before it starts over.
    static let cachedWidthLimit = 8

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    /// SwiftUI calls this when a part changed (a new song, the play state, a resize of a part):
    /// every width is worked out again.
    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        #if DEBUG
            MainActor.assumeIsolated { ViewBodyTally.record("PlaybackTransportArrangementLayout.changed") }
        #endif
        cache = Cache()
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        frames(forWidth: proposal.width, subviews: subviews, cache: &cache).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let frames = frames(forWidth: proposal.width ?? bounds.width, subviews: subviews, cache: &cache)
        for (subview, frame) in zip(subviews, frames.subviews) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    /// The bar lines its parts up itself, so it has no guides of its own. Without this, SwiftUI
    /// asks every part for its guides, measuring and placing each again, whenever the panel
    /// around the bar centres it (#726).
    func explicitAlignment(
        of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
        cache: inout Cache
    ) -> CGFloat? {
        nil
    }

    func explicitAlignment(
        of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
        cache: inout Cache
    ) -> CGFloat? {
        nil
    }

    struct Frames {
        var size: CGSize
        /// One frame per subview, in subview order, relative to the layout's origin.
        var subviews: [CGRect]
    }

    private func frames(forWidth proposedWidth: CGFloat?, subviews: Subviews, cache: inout Cache) -> Frames {
        if let frames = cache.frames[proposedWidth] { return frames }
        let frames = frames(forWidth: proposedWidth, subviews: subviews)
        // One update asks about a handful of widths. A window dragged wider while nothing in the
        // bar changes would add one per step, so start over past that.
        if cache.frames.count >= Self.cachedWidthLimit { cache.frames.removeAll(keepingCapacity: true) }
        cache.frames[proposedWidth] = frames
        return frames
    }

    private func frames(forWidth proposedWidth: CGFloat?, subviews: Subviews) -> Frames {
        #if DEBUG
            // SwiftUI lays views out on the main thread.
            MainActor.assumeIsolated {
                ViewBodyTally.record(
                    "PlaybackTransportArrangementLayout.frames:\(proposedWidth.map { "\($0)" } ?? "ideal")")
            }
        #endif
        func index(of part: Part) -> Int? { subviews.firstIndex { $0[PartKey.self] == part } }
        guard let summary = index(of: .summary),
            let controls = index(of: .controls),
            let scrubber = index(of: .scrubber)
        else {
            return Frames(size: .zero, subviews: subviews.map { _ in .zero })
        }
        let recovery = index(of: .recovery)
        let device = index(of: .device)
        let volume = index(of: .volume)

        func measuredWidth(_ index: Int?, _ offer: CGFloat?) -> CGFloat {
            guard let index else { return 0 }
            return subviews[index].sizeThatFits(ProposedViewSize(width: offer, height: nil)).width
        }
        // The compact volume button isn't measured either (see `compactVolume`).
        var volumeIsCompact = false
        func height(_ index: Int, _ width: CGFloat) -> CGFloat {
            if index == volume, volumeIsCompact {
                return PlaybackTransportVolumeSlot<EmptyView, EmptyView>.compactHeight
            }
            return subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        }
        /// The gap before a part that takes room; a part with nothing to show takes none.
        func gap(_ width: CGFloat) -> CGFloat { width > 0 ? spacing : 0 }

        let controlsWidth = measuredWidth(controls, nil)
        // Offered its switch-over width (see `PlaybackTransportVolumeSlot`), the
        // volume shows the slider at its narrowest: that is the slider's floor.
        let sliderMinimum = measuredWidth(volume, PlaybackTransportVolumeSlot<EmptyView, EmptyView>.switchOverWidth)
        let sliderMaximum = measuredWidth(volume, .infinity)
        // The compact button's width is fixed. Measured instead, the slot's
        // `ViewThatFits` built the button anew to size it on every pass while
        // the slider showed, and the other way round (#678).
        let compactVolume = volume == nil ? 0 : PlaybackTransportVolumeSlot<EmptyView, EmptyView>.compactWidth
        let deviceMinimum = measuredWidth(device, 0)
        let deviceIdeal = measuredWidth(device, nil)

        // The narrowest each side can be: the summary's floor, or with a
        // Reconnect or Retry button, the artwork and the button's compact form.
        let recoveryMinimum = measuredWidth(recovery, 0)
        let leadingMinimum =
            recoveryMinimum > 0
            ? PlaybackTransportLayoutPolicy.nowPlayingArtworkSize + spacing + recoveryMinimum
            : PlaybackTransportLayoutPolicy.nowPlayingSummaryMinimumWidth
        let trailingMinimum = deviceMinimum + gap(compactVolume) + compactVolume
        let sliderIdeal =
            sliderMinimum
            + PlaybackTransportLayoutPolicy.volumeSliderWidths.ideal
            - PlaybackTransportLayoutPolicy.volumeSliderWidths.minimum
        let trailingIdeal = deviceIdeal + gap(sliderIdeal) + sliderIdeal

        func barWidth(side: CGFloat) -> CGFloat { controlsWidth + 2 * (spacing + side) }
        let minimumWidth = barWidth(side: max(leadingMinimum, trailingMinimum))
        let width = max(
            proposedWidth ?? barWidth(side: max(Self.summaryIdealWidth, trailingIdeal)),
            minimumWidth
        )
        // Where the bar stacks depends on the width and the service only, not on
        // what plays: Reconnect or Retry needs less room than a song, so without
        // the song's floor here a song starting in a bar just wide enough for
        // Reconnect would stack it, and the scrubber and the sides would move.
        let sideMinimum = max(
            leadingMinimum,
            PlaybackTransportLayoutPolicy.nowPlayingSummaryMinimumWidth,
            trailingMinimum
        )
        let scrubberMinimum = measuredWidth(scrubber, 0)

        // Where the bar has room, the song and the right side sit on the middle
        // of the bar, the middle line of the buttons and the scrubber together,
        // not on the buttons' row (#538). The scrubber then keeps to the middle
        // column between them, as Spotify's does: two fifths of the bar, so a
        // window half a screen wide still has a scrubber you can aim at. The
        // column depends on the width only, so a song starting or a long title
        // never moves it; the title truncates instead. In a bar too narrow for
        // that column beside both sides at their narrowest, the bar stacks: the
        // song and the right side join the buttons' row and the scrubber runs
        // under all of them.
        let centredScrubberWidth = min(
            max(width * PlaybackTransportLayoutPolicy.scrubberShareOfBar, scrubberMinimum),
            PlaybackTransportLayoutPolicy.scrubberMaximumWidth
        )
        let centredSide = (width - max(controlsWidth, centredScrubberWidth)) / 2 - spacing
        let isStacked = centredSide < sideMinimum
        // Stacked, each side keeps the room it has where the bar stops
        // stacking, so the title and the volume never lose room as the window
        // widens past that point.
        let side =
            isStacked
            ? min((width - controlsWidth) / 2 - spacing, sideMinimum)
            : centredSide

        var widths = [CGFloat](repeating: 0, count: subviews.count)
        widths[controls] = controlsWidth
        // The right side: the slider when it fits beside the device menu at its
        // narrowest, the compact volume button otherwise.
        if let volume {
            let sliderFits = side >= deviceMinimum + spacing + sliderMinimum
            volumeIsCompact = !sliderFits
            widths[volume] =
                sliderFits
                ? measuredWidth(volume, min(max(side - deviceIdeal - spacing, sliderMinimum), sliderMaximum))
                : compactVolume
        }
        let volumeWidth = volume.map { widths[$0] } ?? 0
        if let device {
            widths[device] = measuredWidth(device, max(side - gap(volumeWidth) - volumeWidth, 0))
        }
        // The left side. The text that says what went wrong comes first: the
        // Reconnect or Retry button shows its title only once that text fits
        // whole beside it, its symbol alone otherwise. The summary then takes
        // only the room its text needs, so the button sits right after the
        // line it belongs to instead of at the far end of the left half.
        let summaryIdeal = measuredWidth(summary, nil)
        if let recovery {
            let fullFits = side >= summaryIdeal + spacing + measuredWidth(recovery, nil)
            widths[recovery] = measuredWidth(recovery, fullFits ? nil : 0)
        }
        let recoveryWidth = recovery.map { widths[$0] } ?? 0
        let summaryRoom = max(side - gap(recoveryWidth) - recoveryWidth, 0)
        widths[summary] =
            recoveryWidth > 0
            ? measuredWidth(summary, min(summaryIdeal, summaryRoom))
            : measuredWidth(summary, summaryRoom)

        let scrubberWidth =
            isStacked
            ? max(min(width, PlaybackTransportLayoutPolicy.scrubberMaximumWidth), scrubberMinimum)
            : centredScrubberWidth
        let controlsHeight = height(controls, controlsWidth)
        let scrubberHeight = height(scrubber, scrubberWidth)
        let sides = [summary, recovery, device, volume].compactMap { $0 }
        // The sides are as tall as the cover at least, so the bar keeps its
        // height when a song starts and its cover replaces the shorter status
        // line: nothing moves.
        let sidesHeight = max(
            sides.map { height($0, widths[$0]) }.max() ?? 0,
            PlaybackTransportLayoutPolicy.nowPlayingArtworkSize
        )
        // The bar is as tall at every width as it is stacked, its top row as
        // tall as its tallest part, so the bar and the buttons keep their
        // height when the window crosses the width where it stacks. Beside the
        // scrubber, the buttons and the scrubber sit on the bar's middle as one
        // block, and so do the sides.
        let topHeight = max(controlsHeight, sidesHeight)
        let barHeight = topHeight + rowSpacing + scrubberHeight
        let buttonsRowHeight = isStacked ? topHeight : controlsHeight
        let middleHeight = buttonsRowHeight + rowSpacing + scrubberHeight
        let middleTop = (barHeight - middleHeight) / 2
        // The line the sides are centred on.
        let sidesMidY = isStacked ? topHeight / 2 : barHeight / 2

        var frames = [CGRect](repeating: .zero, count: subviews.count)
        func placeSide(_ index: Int, x: CGFloat) {
            let partHeight = height(index, widths[index])
            frames[index] = CGRect(x: x, y: sidesMidY - partHeight / 2, width: widths[index], height: partHeight)
        }
        placeSide(summary, x: 0)
        if let recovery { placeSide(recovery, x: widths[summary] + gap(recoveryWidth)) }
        if let volume { placeSide(volume, x: width - volumeWidth) }
        if let device { placeSide(device, x: width - volumeWidth - gap(volumeWidth) - widths[device]) }
        frames[controls] = CGRect(
            x: (width - controlsWidth) / 2,
            y: middleTop + (buttonsRowHeight - controlsHeight) / 2,
            width: controlsWidth,
            height: controlsHeight
        )
        // Under the controls, centred on the same line as play/pause.
        frames[scrubber] = CGRect(
            x: (width - scrubberWidth) / 2,
            y: middleTop + buttonsRowHeight + rowSpacing,
            width: scrubberWidth,
            height: scrubberHeight
        )
        return Frames(size: CGSize(width: width, height: barHeight), subviews: frames)
    }
}
