import AppKit
import CoreAudio
import SwiftUI

extension PlaybackControlsView {

    var controlsCluster: some View {
        HStack(spacing: SpotiglassDesign.spacingS) {
            // Repeat mirrors Like, so play/pause is the middle of the cluster and the bar centres
            // it on the window (#496, #976).
            PlaybackTransportButton(
                accessibilityLabel: repeatAccessibilityLabel,
                accessibilityHint: SpotiglassL10n.string("playback.controls.repeat.hint"),
                tooltip: PlaybackTransportTooltips.repeatTooltip(currentMode: viewModel.repeatMode),
                size: SpotiglassDesign.Layout.iconButtonFrame,
                isEnabled: viewModel.isTransportMutationReady,
                action: { Task { await viewModel.cycleRepeat() } }
            ) {
                Image(systemName: repeatButtonIcon)
                    .foregroundStyle(
                        repeatButtonUsesAccent
                            ? AnyShapeStyle(SpotiglassAccentStyle())
                            : AnyShapeStyle(.tertiary)
                    )
            }
            .frame(width: SpotiglassDesign.Layout.iconButtonSize, height: SpotiglassDesign.Layout.iconButtonSize)

            PlaybackTransportButton(
                accessibilityLabel: SpotiglassL10n.string("playback.controls.previous"),
                accessibilityHint: Self.serviceString(
                    "playback.controls.previous.hint", appleMusic: "playback.controls.previous.appleMusic.hint",
                    service: shownService),
                tooltip: SpotiglassL10n.string("tooltip.playback.previous"),
                size: SpotiglassDesign.Layout.iconButtonFrame,
                isEnabled: canSkip && !viewModel.isSkipCommandPending,
                action: { Task { await viewModel.previous() } }
            ) {
                Image(systemName: "backward.fill")
                    .font(.title3)
                    // Nothing loaded, nothing to skip from (#500): off, and it looks off like Play.
                    .opacity(canSkip ? 1 : 0.45)
            }
            .frame(width: SpotiglassDesign.Layout.iconButtonSize, height: SpotiglassDesign.Layout.iconButtonSize)

            PlaybackTransportButton(
                accessibilityLabel: playPauseAccessibilityLabel,
                accessibilityHint: Self.serviceString(
                    "playback.controls.playPause.hint", appleMusic: "playback.controls.playPause.appleMusic.hint",
                    service: shownService),
                // Label and tooltip agree here: the state and the next action are
                // the same word, so "Pause" shows while something is playing.
                tooltip: playPauseAccessibilityLabel,
                size: SpotiglassDesign.Layout.iconButtonFrame,
                isEnabled: viewModel.isPlaybackToggleReady,
                action: { viewModel.requestTogglePlayPause() }
            ) {
                ZStack {
                    if viewModel.isStartingPlay {
                        // A song that was started and isn't playing yet (still being looked
                        // up) shows at once that it is on its way (#679).
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: playPauseIcon)
                            .font(.title2)
                            .contentTransition(.symbolEffect(.replace))
                            .animation(.smooth(duration: 0.18), value: playPauseIcon)
                            // Apple Music's Play is off while nothing is loaded (#396): it must look off.
                            .opacity(viewModel.isPlaybackToggleReady ? 1 : 0.45)
                    }
                }
                // The log says how long a press took to show (#645), the spinner too (#679).
                // On the ZStack, which stays while the two take turns: the icon coming back after
                // a start is a new view, and anything on it wouldn't see the change.
                .background {
                    PlayPauseShownReporter(shown: playPauseShown) { shown in
                        switch shown {
                        case "starting": trace.barShowsStarting()
                        case "pause.fill": trace.barShows("playing")
                        default: trace.barShows("paused")
                        }
                    }
                }
            }
            .frame(width: SpotiglassDesign.Layout.iconButtonSize, height: SpotiglassDesign.Layout.iconButtonSize)

            PlaybackTransportButton(
                accessibilityLabel: SpotiglassL10n.string("playback.controls.next"),
                accessibilityHint: Self.serviceString(
                    "playback.controls.next.hint", appleMusic: "playback.controls.next.appleMusic.hint",
                    service: shownService),
                tooltip: SpotiglassL10n.string("tooltip.playback.next"),
                size: SpotiglassDesign.Layout.iconButtonFrame,
                isEnabled: canSkip
                    && !viewModel.isSkipCommandPending
                    && !viewModel.isNextCommandLockedOut,
                action: { Task { await viewModel.next() } }
            ) {
                Image(systemName: "forward.fill")
                    .font(.title3)
                    .opacity(canSkip ? 1 : 0.45)
            }
            .frame(width: SpotiglassDesign.Layout.iconButtonSize, height: SpotiglassDesign.Layout.iconButtonSize)

            // The heart beside Next (#976), the same one the pop-out shows (#1003). The slot keeps
            // its room while the other service plays, or without the app's Liked Songs state
            // (previews, tests), so play/pause never moves.
            ZStack {
                if otherService == nil {
                    NowPlayingLikeButton(service: viewModel.service, playing: nowPlaying, placement: .playerBar)
                }
            }
            .frame(width: SpotiglassDesign.Layout.iconButtonSize, height: SpotiglassDesign.Layout.iconButtonSize)
        }
        .controlSize(.regular)
    }

    private var repeatButtonIcon: String {
        Self.repeatIcon(viewModel.repeatMode)
    }

    /// The Repeat button's symbol for `mode`, here and in the pop-out player.
    static func repeatIcon(_ mode: MusicRepeatMode) -> String {
        switch mode {
        case .off, .context:
            "repeat"
        case .track:
            "repeat.1"
        }
    }

    private var repeatButtonUsesAccent: Bool {
        viewModel.repeatMode != .off
    }

    private var repeatAccessibilityLabel: String {
        Self.repeatAccessibilityLabel(viewModel.repeatMode)
    }

    /// What VoiceOver says for the Repeat button in `mode`.
    static func repeatAccessibilityLabel(_ mode: MusicRepeatMode) -> String {
        switch mode {
        case .off:
            SpotiglassL10n.string("playback.repeat.off")
        case .context:
            SpotiglassL10n.string("playback.repeat.playlist")
        case .track:
            SpotiglassL10n.string("playback.repeat.one")
        }
    }

    @ViewBuilder
    var connectDeviceMenuGroup: some View {
        if viewModel.deviceID != nil {
            Menu {
                Group {
                    if viewModel.supportsDeviceTransfer {
                        Picker(selection: connectDeviceSelection) {
                            ForEach(viewModel.connectDevices) { device in
                                Label(
                                    device.name,
                                    systemImage: connectDeviceRowSymbol(for: device)
                                )
                                .lineLimit(1)
                                .tag(device.deviceID)
                                .disabled(device.isRestricted)
                            }
                        } label: {
                            // A failed refresh keeps the last list; the heading says it may be old (#598).
                            Text(
                                SpotiglassL10n.string(
                                    viewModel.connectDevicesRefreshFailed
                                        ? "playback.controls.connectDevices.stale"
                                        : "playback.controls.connectDevices"
                                ))
                        }
                        .pickerStyle(.inline)

                        Divider()
                    } else {
                        // Services without device transfer only list Mac outputs.
                        EmptyView()
                    }

                    Picker(selection: macAudioOutputSelection) {
                        ForEach(viewModel.macAudioOutputDevices) { device in
                            Label(
                                device.name,
                                systemImage: macAudioOutputRowSymbol(for: device)
                            )
                            .lineLimit(1)
                            .tag(device.id)
                        }
                    } label: {
                        Text(SpotiglassL10n.string("playback.controls.macAudioOutputs"))
                    }
                    .pickerStyle(.inline)
                }
                .onAppear {
                    Task { @MainActor in
                        await viewModel.refreshConnectDevices()
                        viewModel.refreshMacAudioOutputDevices()
                    }
                }
            } label: {
                // The icon alone, like Lyrics beside it (#1203): no circle, and the button style
                // below keeps the system's menu box off it, so it is never one shape in another.
                Label(
                    SpotiglassL10n.string("playback.controls.device"),
                    systemImage: viewModel.trayOutputSymbolName
                )
                .labelStyle(.iconOnly)
                .foregroundStyle(.secondary)
                .frame(width: SpotiglassDesign.Layout.iconButtonSize, height: SpotiglassDesign.Layout.iconButtonSize)
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(PlaybackIconMenuButtonStyle())
            .menuIndicator(.hidden)
            .disabled(!hasReadyDevice)
            .opacity(hasReadyDevice ? 1 : 0.45)
            .help(SpotiglassL10n.string("tooltip.playback.device"))
            .accessibilityLabel(SpotiglassL10n.string("playback.controls.device"))
            .accessibilityHint(
                Self.serviceString(
                    "playback.controls.device.hint", appleMusic: "playback.controls.device.appleMusic.hint",
                    service: shownService))
        }
    }

    private var connectDeviceSelection: Binding<String> {
        Binding(
            get: {
                viewModel.connectDevices.first(where: \.isActive)?.deviceID ?? ""
            },
            set: { deviceID in
                guard
                    let device = viewModel.connectDevices.first(where: { $0.deviceID == deviceID }),
                    !device.isRestricted
                else { return }
                Task { await viewModel.transferPlayback(toConnectDevice: deviceID) }
            }
        )
    }

    private var macAudioOutputSelection: Binding<AudioDeviceID> {
        Binding(
            get: { viewModel.systemDefaultOutputDeviceID ?? 0 },
            set: { deviceID in
                guard deviceID != 0 else { return }
                viewModel.setSystemDefaultOutputDevice(deviceID)
            }
        )
    }

    private func connectDeviceRowSymbol(for device: MusicPlaybackDevice) -> String {
        PlaybackOutputSFResolver.symbolName(deviceName: device.name, spotifyDeviceType: device.type)
    }

    private func macAudioOutputRowSymbol(for device: MacAudioOutputDevice) -> String {
        PlaybackOutputSFResolver.symbolName(deviceName: device.name, spotifyDeviceType: nil)
    }

    /// Reconnect or Retry beside the line that says what went wrong, or the
    /// spinner while the player connects. Off the transport cluster, so it
    /// never pushes play/pause off the bar's centre (#496).
    @ViewBuilder
    var recoveryControl: some View {
        switch viewModel.connectionState {
        case .disconnected, .unavailable:
            // Apple Music's player is this Mac: there is no connection to restore (#430).
            if viewModel.canReconnectPlayer {
                recoveryButton(
                    title: SpotiglassL10n.string("playback.controls.reconnect"),
                    systemImage: "dot.radiowaves.left.and.right",
                    accessibilityLabel: SpotiglassL10n.string("playback.controls.reconnect.label"),
                    accessibilityHint: SpotiglassL10n.string("playback.controls.reconnect.hint"),
                    action: { viewModel.start() }
                )
            }
        case .connecting:
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel(SpotiglassL10n.string("playback.controls.connecting"))
        case .error(let error):
            switch error.action {
            case .reconnect:
                recoveryButton(
                    title: SpotiglassL10n.string("playback.controls.reconnect"),
                    systemImage: "dot.radiowaves.left.and.right",
                    accessibilityLabel: SpotiglassL10n.string("playback.controls.reconnect.label"),
                    accessibilityHint: SpotiglassL10n.string("playback.controls.reconnect.sdk.hint"),
                    action: { viewModel.start() }
                )
            case .retryTransfer, .retry:
                recoveryButton(
                    title: SpotiglassL10n.string("playback.controls.retry"),
                    systemImage: "arrow.clockwise",
                    // A failed command is sent again; a failed move of playback here is retried.
                    accessibilityLabel: SpotiglassL10n.string(
                        viewModel.retriesFailedCommand
                            ? "playback.controls.retryCommand.label"
                            : "playback.controls.retry.label"),
                    accessibilityHint: SpotiglassL10n.string(
                        viewModel.retriesFailedCommand
                            ? "playback.controls.retryCommand.hint"
                            : "playback.controls.retry.hint"),
                    action: { Task { await viewModel.retryAfterError() } }
                )
            case .reauthenticate:
                // Reads `openWaxSettings` itself: the bar's body reading it ran again whenever the
                // window passed its environment down anew, as when the lyrics take the keyboard (#674).
                OpenSettingsReader { openSettings in
                    recoveryButton(
                        title: SpotiglassL10n.string("auth.reconnect.button"),
                        systemImage: "gear",
                        accessibilityLabel: SpotiglassL10n.string("auth.reconnect.button"),
                        accessibilityHint: error.message,
                        action: { openSettings() }
                    )
                }
            case .none:
                EmptyView()
            }
        case .ready, .transferring, .playing, .paused:
            EmptyView()
        }
    }

    /// The button with its title while the left half of the bar has room for
    /// it beside the summary, its symbol alone otherwise; the tooltip and
    /// VoiceOver keep the title either way.
    private func recoveryButton(
        title: String,
        systemImage: String,
        accessibilityLabel: String,
        accessibilityHint: String,
        action: @escaping () -> Void
    ) -> some View {
        ViewThatFits(in: .horizontal) {
            PlaybackTransportButton(
                accessibilityLabel: accessibilityLabel,
                accessibilityHint: accessibilityHint,
                tooltip: title,
                size: SpotiglassDesign.Layout.wideButtonFrame,
                action: action
            ) {
                Label(title, systemImage: systemImage)
            }
            .frame(width: SpotiglassDesign.Layout.wideButtonWidth, height: SpotiglassDesign.Layout.iconButtonSize)

            PlaybackTransportButton(
                accessibilityLabel: accessibilityLabel,
                accessibilityHint: accessibilityHint,
                tooltip: title,
                action: action
            ) {
                Image(systemName: systemImage)
            }
            .frame(width: SpotiglassDesign.Layout.iconButtonSize, height: SpotiglassDesign.Layout.iconButtonSize)
        }
    }
}

/// Hands `content` the Settings opener, so only the view that offers it depends on it (#674).
private struct OpenSettingsReader<Content: View>: View {
    @Environment(\.openWaxSettings) private var openSettings
    let content: (OpenWaxSettingsAction) -> Content

    var body: some View {
        content(openSettings)
    }
}

/// Calls `report` each time Play/Pause shows something new, for the log (#645, #679). An AppKit
/// view's update instead of `onChange`: SwiftUI skipped `onChange` for a play state that changed
/// again right after the last change, while it still drew the new state and updated the button
/// beside it (#1034), so the log went without that change's line.
private struct PlayPauseShownReporter: NSViewRepresentable {
    let shown: String
    let report: (String) -> Void

    final class Coordinator {
        var reported: String?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        // What the bar shows when it appears isn't a change.
        context.coordinator.reported = shown
        return NSView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard context.coordinator.reported != shown else { return }
        context.coordinator.reported = shown
        report(shown)
    }
}

/// The output menu's button: the icon as it is, at rest and while pressed, like the borderless
/// buttons beside it, which draw no box and don't dim on press (#1203).
struct PlaybackIconMenuButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}
