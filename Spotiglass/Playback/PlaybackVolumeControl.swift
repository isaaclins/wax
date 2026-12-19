import SwiftUI

/// How far one Volume Up or Down moves the slider, from the keyboard, the Playback menu or
/// VoiceOver: twenty steps from silent to full (#1063).
enum PlaybackVolumeStep {
    static let fraction = 0.05
}

/// The bar's volume: the slider where it fits, a button with the slider in a
/// popover otherwise. Its own view, run again only when the volume or whether
/// it can be changed does: given new closures on every run of the bar, the
/// slot's `ViewThatFits` built the slider and the button again and measured
/// both on every play/pause press (#678).
struct PlaybackVolumeControl: View, Equatable {
    let viewModel: PlaybackSessionViewModel
    let volume: Double
    let isReady: Bool
    @State private var isVolumePopoverPresented = false

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.viewModel === rhs.viewModel && lhs.volume == rhs.volume && lhs.isReady == rhs.isReady
    }

    var body: some View {
        #if DEBUG
            let _ = ViewBodyTally.record("PlaybackVolumeControl")
        #endif
        PlaybackTransportVolumeSlot {
            volumeGroup
        } compact: {
            compactVolumeGroup
        }
    }

    private var compactVolumeGroup: some View {
        PlaybackTransportButton(
            accessibilityLabel: SpotiglassL10n.string("playback.controls.volume"),
            accessibilityHint: SpotiglassL10n.string("playback.controls.volume.hint"),
            size: SpotiglassDesign.Layout.iconButtonFrame,
            isEnabled: isReady,
            action: { isVolumePopoverPresented.toggle() }
        ) {
            Image(systemName: "speaker.wave.2")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(
            width: PlaybackTransportVolumeSlot<EmptyView, EmptyView>.compactWidth,
            height: PlaybackTransportVolumeSlot<EmptyView, EmptyView>.compactHeight
        )
        .popover(isPresented: $isVolumePopoverPresented) {
            Slider(value: playbackVolumeBinding, in: 0...1)
                .controlSize(.small)
                .frame(width: PlaybackTransportLayoutPolicy.volumeSliderWidths.maximum)
                .padding()
                .lookPopoverBackground()
        }
        .help(SpotiglassL10n.string("playback.controls.volume"))
        .accessibilityLabel(SpotiglassL10n.string("playback.controls.volume"))
        .accessibilityValue(
            volume.formatted(.percent.precision(.fractionLength(0)))
        )
        .accessibilityHint(SpotiglassL10n.string("playback.controls.volume.hint"))
    }

    private var volumeGroup: some View {
        HStack(spacing: SpotiglassDesign.spacingS) {
            Image(systemName: "speaker.wave.2")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            Slider(value: playbackVolumeBinding, in: 0...1)
                .controlSize(.small)
                .frame(
                    minWidth: PlaybackTransportLayoutPolicy.volumeSliderWidths.minimum,
                    idealWidth: PlaybackTransportLayoutPolicy.volumeSliderWidths.ideal,
                    maxWidth: PlaybackTransportLayoutPolicy.volumeSliderWidths.maximum
                )
                .disabled(!isReady)
        }
        .disabled(!isReady)
        .accessibilityElement(children: .combine)
        .help(SpotiglassL10n.string("playback.controls.volume"))
        .accessibilityLabel(SpotiglassL10n.string("playback.controls.volume"))
        // Combining the group swallowed the Slider's own value, so VoiceOver
        // named the control but never said how loud it was (#116).
        .accessibilityValue(
            volume.formatted(.percent.precision(.fractionLength(0)))
        )
        .accessibilityHint(SpotiglassL10n.string("playback.controls.volume.hint"))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                viewModel.stepPlaybackVolume(by: PlaybackVolumeStep.fraction)
            case .decrement:
                viewModel.stepPlaybackVolume(by: -PlaybackVolumeStep.fraction)
            @unknown default:
                break
            }
        }
    }

    private var playbackVolumeBinding: Binding<Double> {
        Binding(
            get: { volume },
            set: { viewModel.setPlaybackVolume($0) }
        )
    }
}

/// The volume as one part of `PlaybackTransportArrangementLayout`: the slider
/// whenever it is offered at least `switchOverWidth`, the compact button
/// otherwise.
///
/// `ViewThatFits` compares ideal widths, so the slider reports a width below
/// its real floor as its ideal here. That lets the arrangement give it any
/// width from its floor up without the button taking over.
struct PlaybackTransportVolumeSlot<Full: View, Compact: View>: View {
    /// The narrowest slider and its gap, less than the control's real floor
    /// whatever width the speaker icon takes.
    static var switchOverWidth: CGFloat {
        PlaybackTransportLayoutPolicy.volumeSliderWidths.minimum + SpotiglassDesign.spacingS
    }

    /// The compact button's size: the arrangement uses it without measuring.
    static var compactWidth: CGFloat { SpotiglassDesign.Layout.iconButtonSize }
    static var compactHeight: CGFloat { SpotiglassDesign.Layout.iconButtonSize }

    @ViewBuilder var full: Full
    @ViewBuilder var compact: Compact

    var body: some View {
        ViewThatFits(in: .horizontal) {
            full.frame(idealWidth: Self.switchOverWidth)
            compact
        }
    }
}

/// Hands its content the current volume and re-renders only that content when it changes (#798).
struct PlaybackVolumeReader<Content: View>: View {
    @ObservedObject var volume: PlaybackVolumeModel
    @ViewBuilder let content: (Double) -> Content

    var body: some View {
        #if DEBUG
            let _ = ViewBodyTally.record("PlaybackVolumeReader")
        #endif
        content(volume.value)
    }
}
