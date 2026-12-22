import SwiftUI

/// The player bar's title with Paused after it (#496, #678): the title at the
/// width its text needs and Paused right after it, once the whole title fits
/// beside it; a long title cut to the room beside it, once that room is at
/// least `titleMinimumBesideBadge`; otherwise the title alone with all the
/// room. Its subviews are
/// the title and the badge, and the badge is offered no width when it doesn't
/// show. Both stay in place playing or paused, so play/pause only moves them.
struct PlaybackTitleRowLayout: Layout {
    var showsBadge: Bool
    var spacing: CGFloat
    var titleMinimumBesideBadge: CGFloat

    private struct Arrangement {
        var titleSize: CGSize
        var titleBaseline: CGFloat
        /// `nil` when Paused doesn't show.
        var badge: (size: CGSize, baseline: CGFloat)?

        var height: CGFloat {
            guard let badge else { return titleSize.height }
            let ascent = max(titleBaseline, badge.baseline)
            return max(ascent - titleBaseline + titleSize.height, ascent - badge.baseline + badge.size.height)
        }

        var usedWidth: CGFloat {
            titleSize.width + (badge.map { spacingBefore + $0.size.width } ?? 0)
        }

        var spacingBefore: CGFloat = 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let arrangement = arrange(width: proposal.width, subviews: subviews)
        // The free room goes after the title and Paused, as a spacer's would.
        let width = proposal.width.map { max($0, arrangement.usedWidth) } ?? arrangement.usedWidth
        return CGSize(width: width, height: arrangement.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let arrangement = arrange(width: proposal.width ?? bounds.width, subviews: subviews)
        // Title and Paused share their first baseline.
        let ascent = max(arrangement.titleBaseline, arrangement.badge?.baseline ?? 0)
        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + ascent - arrangement.titleBaseline),
            proposal: ProposedViewSize(arrangement.titleSize)
        )
        if let badge = arrangement.badge {
            subviews[1].place(
                at: CGPoint(
                    x: bounds.minX + arrangement.titleSize.width + spacing,
                    y: bounds.minY + ascent - badge.baseline
                ),
                proposal: ProposedViewSize(badge.size)
            )
        } else {
            subviews[1].place(
                at: CGPoint(x: bounds.minX + arrangement.titleSize.width, y: bounds.minY),
                proposal: ProposedViewSize(width: 0, height: 0)
            )
        }
    }

    private func arrange(width: CGFloat?, subviews: Subviews) -> Arrangement {
        guard subviews.count == 2 else {
            return Arrangement(titleSize: .zero, titleBaseline: 0, badge: nil)
        }
        let title = subviews[0]
        let badge = subviews[1]
        // The title is as wide as its text, cut or whole, so Paused follows its last letter.
        // Widened to `titleMinimumBesideBadge`, a title cut a little shorter than that left a
        // gap before Paused.
        func titleArrangement(_ offer: CGFloat?) -> (CGSize, CGFloat) {
            let size = title.sizeThatFits(ProposedViewSize(width: offer, height: nil))
            return (size, title.dimensions(in: ProposedViewSize(size))[.firstTextBaseline])
        }
        if showsBadge {
            let badgeSize = badge.sizeThatFits(.unspecified)
            let badgeBaseline = badge.dimensions(in: ProposedViewSize(badgeSize))[.firstTextBaseline]
            let idealTitle = title.sizeThatFits(.unspecified).width
            let besideBadge = width.map { $0 - spacing - badgeSize.width }
            let titleOffer: CGFloat?? =
                switch besideBadge {
                case nil: .some(nil)
                case let room? where idealTitle <= room: .some(nil)
                case let room? where titleMinimumBesideBadge <= room: .some(room)
                default: .none
                }
            if let titleOffer {
                let (size, baseline) = titleArrangement(titleOffer)
                return Arrangement(
                    titleSize: size,
                    titleBaseline: baseline,
                    badge: (badgeSize, badgeBaseline),
                    spacingBefore: spacing
                )
            }
        }
        let (size, baseline) = titleArrangement(width)
        return Arrangement(titleSize: size, titleBaseline: baseline, badge: nil)
    }
}

/// Geometry and motion policy for the horizontally scrollable artist credits.
/// The view uses these pure calculations both to decide when the scroll view
/// can move and to keep its animation speed independent of the summary width.
enum PlaybackArtistLineScrollPolicy {
    static func maxScrollOffset(contentWidth: CGFloat, viewportWidth: CGFloat) -> CGFloat {
        max(0, contentWidth - viewportWidth)
    }

    static func clampedScrollOffset(_ offset: CGFloat, maxScrollOffset: CGFloat) -> CGFloat {
        let upperBound = max(0, maxScrollOffset)
        return min(max(0, offset), upperBound)
    }

    static func duration(for scrollDistance: CGFloat) -> TimeInterval {
        guard scrollDistance > 0 else { return 0 }
        let distanceDuration = Double(
            scrollDistance / SpotiglassDesign.nowPlayingArtistLineScrollPointsPerSecond
        )
        return max(distanceDuration, SpotiglassDesign.nowPlayingArtistLineMinimumScrollDuration)
    }

    static func shouldAutoScroll(
        maxScrollOffset: CGFloat,
        reduceMotion: Bool,
        isUserInteracting: Bool = false
    ) -> Bool {
        maxScrollOffset > 0 && !reduceMotion && !isUserInteracting
    }

    static func animation(duration: TimeInterval, reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .linear(duration: duration)
    }

    static func resetOffset(previousResetID: String, resetID: String) -> CGFloat? {
        previousResetID == resetID ? nil : 0
    }
}

private struct PlaybackArtistLineScrollTaskID: Equatable {
    let resetID: String
    let maxScrollOffset: CGFloat
    let reduceMotion: Bool
    let isUserInteracting: Bool

    /// Periphery cannot infer that SwiftUI consumes an Equatable task ID. Make
    /// the dependency explicit so every part of the key participates in task
    /// cancellation when the scroll state changes.
    var signature: String {
        "\(resetID)\u{1F}\(maxScrollOffset)\u{1F}\(reduceMotion)\u{1F}\(isUserInteracting)"
    }
}

/// A one-line artist credit surface that stays horizontally scrollable while
/// preserving each artist Button. Automatic movement pauses for real user
/// scrolling and is disabled entirely when Reduce Motion is enabled (#210).
struct PlaybackArtistLine: View {
    let targets: [ArtistTapTarget]
    let resetID: String
    let openArtist: (ArtistTapTarget) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scrollPosition = ScrollPosition()
    @State private var maxScrollOffset: CGFloat = 0
    @State private var isUserInteracting = false

    private var autoScrollTaskID: String {
        PlaybackArtistLineScrollTaskID(
            resetID: resetID,
            maxScrollOffset: maxScrollOffset,
            reduceMotion: reduceMotion,
            isUserInteracting: isUserInteracting
        ).signature
    }

    var body: some View {
        #if DEBUG
            let _ = ViewBodyTally.record("PlaybackArtistLine")
        #endif
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                ForEach(Array(targets.enumerated()), id: \.element.stableID) { index, target in
                    if index > 0 {
                        Text(SpotiglassL10n.string("common.comma"))
                            .waxFont(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    Button {
                        openArtist(target)
                    } label: {
                        Text(target.name)
                            .waxFont(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            // Do not let the scroll view's viewport proposal
                            // ellipsize a credit that it is meant to reveal.
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.spotiglassTextLink)
                    .accessibilityLabel(
                        String(
                            format: SpotiglassL10n.string("playback.controls.openArtist"),
                            target.name
                        )
                    )
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(
                targets.map(\.name).joined(separator: SpotiglassL10n.string("common.comma"))
            )
        }
        // Changing identity is a second line of defence for track changes: it
        // prevents the native scroll view from retaining an old content offset
        // while the explicit reset below takes effect.
        .id(resetID)
        .frame(maxWidth: .infinity, alignment: .leading)
        .scrollPosition($scrollPosition)
        .scrollDisabled(maxScrollOffset <= 0)
        .transaction { transaction in
            // The marquee and content transition must not introduce motion when
            // Reduce Motion is enabled. User-driven scrolling also needs an
            // animation-free transaction so it cannot fight the gesture.
            if reduceMotion || isUserInteracting {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
        .animation(
            reduceMotion || isUserInteracting ? nil : PlaybackTransportLayoutPolicy.songChangeAnimation(duration: 0.28),
            value: resetID
        )
        .onScrollGeometryChange(
            for: CGFloat.self,
            of: { geometry in
                PlaybackArtistLineScrollPolicy.maxScrollOffset(
                    contentWidth: geometry.contentSize.width,
                    viewportWidth: geometry.containerSize.width
                )
            }
        ) { _, newValue in
            guard newValue != maxScrollOffset else { return }
            maxScrollOffset = newValue
        }
        .onScrollPhaseChange { _, newPhase in
            switch newPhase {
            case .tracking, .interacting, .decelerating:
                isUserInteracting = true
            case .idle:
                isUserInteracting = false
            case .animating:
                // Programmatic marquee movement must not disable itself.
                break
            }
        }
        .onAppear {
            scrollPosition.scrollTo(x: 0)
        }
        .onChange(of: resetID) { oldID, newID in
            guard
                let resetOffset = PlaybackArtistLineScrollPolicy.resetOffset(
                    previousResetID: oldID,
                    resetID: newID
                )
            else { return }
            // Track changes should never inherit the previous song's offset.
            // Keep the measured range: a different track can have the same
            // content width, in which case GeometryChange quite correctly has
            // no new value to report.
            isUserInteracting = false
            scroll(to: resetOffset)
        }
        .onChange(of: reduceMotion) { _, nowReduced in
            guard nowReduced else { return }
            // Stop an in-flight marquee immediately and without an animated
            // jump when the system setting changes while the view is visible.
            scroll(to: 0)
        }
        .task(id: autoScrollTaskID) {
            guard
                PlaybackArtistLineScrollPolicy.shouldAutoScroll(
                    maxScrollOffset: maxScrollOffset,
                    reduceMotion: reduceMotion,
                    isUserInteracting: isUserInteracting
                )
            else { return }
            await autoScroll(to: maxScrollOffset)
        }
    }

    private func scroll(to requestedOffset: CGFloat, animation: Animation? = nil) {
        let offset = PlaybackArtistLineScrollPolicy.clampedScrollOffset(
            requestedOffset,
            maxScrollOffset: maxScrollOffset
        )
        if let animation {
            withAnimation(animation) {
                scrollPosition.scrollTo(x: offset)
            }
        } else {
            var transaction = Transaction()
            transaction.animation = nil
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                scrollPosition.scrollTo(x: offset)
            }
        }
    }

    private func autoScroll(to maxOffset: CGFloat) async {
        let clampedMaxOffset = PlaybackArtistLineScrollPolicy.clampedScrollOffset(
            maxOffset,
            maxScrollOffset: maxScrollOffset
        )
        guard
            PlaybackArtistLineScrollPolicy.shouldAutoScroll(
                maxScrollOffset: clampedMaxOffset,
                reduceMotion: reduceMotion,
                isUserInteracting: isUserInteracting
            ),
            let animation = PlaybackArtistLineScrollPolicy.animation(
                duration: PlaybackArtistLineScrollPolicy.duration(for: clampedMaxOffset),
                reduceMotion: reduceMotion
            )
        else { return }

        let duration = PlaybackArtistLineScrollPolicy.duration(for: clampedMaxOffset)
        do {
            while !Task.isCancelled {
                try await Task.sleep(for: SpotiglassDesign.nowPlayingArtistLineScrollPause)
                guard !Task.isCancelled else { return }

                scroll(to: clampedMaxOffset, animation: animation)
                try await Task.sleep(for: .seconds(duration))
                guard !Task.isCancelled else { return }

                try await Task.sleep(for: SpotiglassDesign.nowPlayingArtistLineScrollPause)
                guard !Task.isCancelled else { return }

                scroll(to: 0, animation: animation)
                try await Task.sleep(for: .seconds(duration))
            }
        } catch is CancellationError {
            // Cancellation is the normal path when the user scrolls, the
            // track changes, the view disappears, or Reduce Motion is enabled.
        } catch {
            // Task.sleep only throws on cancellation; anything else ends the scroll.
            SpotiglassLog.debug(.playback, "Artist line scroll stopped: \(SpotiglassLog.describe(error))")
        }
    }
}
