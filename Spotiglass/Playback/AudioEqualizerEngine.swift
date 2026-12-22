import AppKit
import Combine
import CoreAudio
import Foundation

/// Where the equalizer stands, for Settings › Equalizer (#1223).
enum EqualizerState: Equatable {
    case off
    /// The switch is on, but macOS hasn't asked yet. Wax asks only when the switch is flipped or
    /// the pane's button is pressed, never at launch: after an update from the driver the switch
    /// is still on.
    case needsPermission
    /// macOS's question is on screen.
    case asking
    /// "Don't Allow": the equalizer comes on by itself once it is allowed in System Settings.
    case denied
    /// Filtering Wax's sound whenever Wax plays.
    case live
    case failed(DisplayError)

    /// The state for the playback log, without the user-facing message.
    var logDescription: String {
        switch self {
        case .off: "off"
        case .needsPermission: "waiting to ask"
        case .asking: "asking"
        case .denied: "not allowed"
        case .live: "live"
        case .failed: "failed"
        }
    }
}

/// The realtime 10-band equalizer (#1223). It filters only Wax's own sound: a Core Audio process
/// tap takes the sound of the processes that play for Wax (Apple Music's player, Spotify's web
/// view), mutes their unfiltered copy, runs it through the band cascade and plays it on the Mac's
/// current output. Nothing is installed, the output device never changes and other apps sound as
/// before. macOS asks once whether Wax may capture this computer's audio; the microphone is never
/// used.
@MainActor
final class AudioEqualizerEngine: ObservableObject {
    @Published private(set) var state: EqualizerState = .off {
        didSet {
            guard state != oldValue else { return }
            AudioOutputTrace.shared.log(
                reason: "equalizer \(oldValue.logDescription) -> \(state.logDescription)")
            updatePermissionWatch()
        }
    }

    private let permission: EqualizerAudioCapturePermitting
    private let hardware: EqualizerAudioHardware
    private let ownPID: pid_t
    private let permissionRecheckInterval: TimeInterval
    private let renderer: OpaquePointer
    private let route: EqualizerTapRoute
    /// Core Audio's device calls can take a while; they run here, one at a time, so the switch
    /// and the sliders answer at once.
    private let routeQueue = DispatchQueue(label: "com.isaaclins.spotiglass.equalizer.route", qos: .userInitiated)
    private var settingsCancellable: AnyCancellable?
    private var permissionTimer: Timer?
    private var activationObserver: NSObjectProtocol?
    private var currentSettings = EqualizerSettings()
    /// Counts the starts. Route work finishes late; a result from before the switch went off and
    /// on again belongs to the old start and must not stop the new one.
    private var activation = 0
    /// Counts the sound service's restarts. Route work that began before the latest restart ran
    /// against Core Audio objects that are gone; its result, failure included, means nothing (#1237).
    private var serviceRestarts = 0
    /// The rate the published filters are designed for.
    private(set) var sampleRate: UInt32 = 48_000

    init(
        permission: EqualizerAudioCapturePermitting = SystemAudioCapturePermission(),
        hardware: EqualizerAudioHardware = LiveEqualizerAudioHardware(),
        ownPID: pid_t = ProcessInfo.processInfo.processIdentifier,
        permissionRecheckInterval: TimeInterval = 2
    ) {
        self.permission = permission
        self.hardware = hardware
        self.ownPID = ownPID
        self.permissionRecheckInterval = permissionRecheckInterval
        renderer = EQTapRenderer_Create()
        route = EqualizerTapRoute(hardware: hardware, renderer: renderer)
    }

    isolated deinit {
        permissionTimer?.invalidate()
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        hardware.stopObservingChanges()
        // The IO thread uses the renderer until the route has stopped.
        let route = route
        let renderer = renderer
        routeQueue.sync {
            route.stop()
            EQTapRenderer_Destroy(renderer)
        }
    }

    // MARK: - Settings

    /// Follows the settings store. The first reading is the launch: a switch left on starts the
    /// equalizer when macOS already allows it, and otherwise waits for the user without asking.
    /// Every later change to the switch comes from the user, who may be asked.
    func observe(settingsStore: SpotiglassSettingsStore) {
        settingsCancellable?.cancel()
        reconcile(settings: settingsStore.settings.equalizer, mayAsk: false)
        settingsCancellable = settingsStore.$settings
            .map(\.equalizer)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] settings in self?.reconcile(settings: settings, mayAsk: true) }
    }

    private func reconcile(settings: EqualizerSettings, mayAsk: Bool) {
        apply(settings: settings)
        guard settings.enabled else {
            if state != .off { switchOff() }
            return
        }
        switch state {
        case .off, .failed: switchOn(mayAsk: mayAsk)
        case .needsPermission, .asking, .denied, .live: break
        }
    }

    private func switchOn(mayAsk: Bool) {
        switch permission.access() {
        case .allowed: startFiltering()
        case .denied: state = .denied
        case .notAsked: if mayAsk { askForPermission() } else { state = .needsPermission }
        }
    }

    /// Shows macOS's question. Settings' button for it, and the switch's first flip.
    func askForPermission() {
        guard state != .asking, state != .live else { return }
        state = .asking
        permission.request { [weak self] granted in
            Task { @MainActor [weak self] in self?.permissionAnswered(granted) }
        }
    }

    private func permissionAnswered(_ granted: Bool) {
        // The switch may have been turned off while the question was up.
        guard state == .asking else { return }
        if granted { startFiltering() } else { state = .denied }
    }

    func openSystemSettings() {
        permission.openSystemSettings()
    }

    private func switchOff() {
        state = .off
        hardware.stopObservingChanges()
        onRouteQueue { route in route.stop() }
    }

    /// Puts the unfiltered sound back before Wax quits.
    func stopForQuit() {
        hardware.stopObservingChanges()
        let route = route
        routeQueue.sync { route.stop() }
    }

    // MARK: - Filtering

    private func startFiltering() {
        activation += 1
        state = .live
        hardware.observeChanges { [weak self] in
            MainActor.assumeIsolated { self?.followWaxSound() }
        } serviceRestarted: { [weak self] in
            MainActor.assumeIsolated { self?.soundServiceRestarted() }
        }
        followWaxSound()
    }

    /// The Mac's sound service restarted (removing the old equalizer driver after an update does
    /// that, #1237): the tap and Wax's output device went with it, and the players' sound plays
    /// unfiltered. Nothing else may change afterwards, so the route is built again right here. If
    /// Core Audio isn't ready yet, that device never plays, and ``checkTheEqualizerPlays()``
    /// builds it once more a few seconds later.
    private func soundServiceRestarted() {
        guard state == .live else { return }
        SpotiglassLog.info(.playback, "The Mac's sound service restarted; the equalizer starts over")
        serviceRestarts += 1
        onRouteQueue { route in route.startOverAfterServiceRestart() }
        followWaxSound(rightAfterRestart: true)
    }

    /// Puts the tap on the processes that play for Wax now, on the output the Mac uses now, with
    /// filters for the rate it plays at. Runs when the equalizer starts, when one of Wax's players
    /// starts or ends, when the Mac's output or its sample rate changes, and after the Mac's sound
    /// service restarted. `rightAfterRestart`: Core Audio may still be coming back, so a failure
    /// waits for its process and output notices (they follow a restart within seconds, #1237)
    /// instead of switching the equalizer off. `startOver`: a new tap and device even when the
    /// route runs on the current output (its device stopped playing).
    private func followWaxSound(rightAfterRestart: Bool = false, startOver: Bool = false) {
        guard state == .live else { return }
        let hardware = hardware
        let ownPID = ownPID
        let startedBy = activation
        let restartsBefore = serviceRestarts
        onRouteQueue { route -> Double? in
            let processes = WaxAudioProcesses.objects(
                in: hardware.processes(), ownPID: ownPID, responsiblePID: hardware.responsiblePID(for:))
            let output = hardware.defaultOutputDeviceUID()
            if !startOver, route.isRunning, route.outputDeviceUID == output {
                do {
                    try route.update(processes: processes)
                    return route.sampleRate
                } catch {
                    // A tap that can't change starts over below.
                    SpotiglassLog.info(.playback, "The equalizer starts over: \(SpotiglassLog.describe(error))")
                }
            }
            // Until Wax plays there is nothing to filter.
            guard let output, !processes.isEmpty else {
                route.stop()
                return nil
            }
            return try route.start(processes: processes, outputDeviceUID: output)
        } done: { [weak self] result in
            guard let self, state == .live, activation == startedBy, serviceRestarts == restartsBefore else { return }
            switch result {
            case .success(let rate?):
                let rate = UInt32(rate.rounded())
                guard rate != sampleRate else { return }
                sampleRate = rate
                publishCoefficients()
            case .success(nil):
                break
            case .failure(let error) where rightAfterRestart:
                SpotiglassLog.info(
                    .playback,
                    "The equalizer tries again on Core Audio's next change: \(SpotiglassLog.describe(error))")
            case .failure(let error):
                fail(error)
            }
        }
    }

    private func fail(_ error: Error) {
        hardware.stopObservingChanges()
        onRouteQueue { route in route.stop() }
        let details = (error as? EqualizerTapError).map { "\($0.step) (OSStatus \($0.status))" }
        state = .failed(
            ErrorReporting.report(
                error,
                while: "filtering Wax's sound with the equalizer",
                in: .playback,
                context: details.map { [.public("details", $0)] } ?? [],
                showing: ErrorMessage(message: SpotiglassL10n.string("eq.error.tapFailed"))
            ))
    }

    // MARK: - Permission changes in System Settings

    /// While the switch is on and the answer can change in System Settings, Wax looks again when
    /// it comes to the front and every few seconds: a "Don't Allow" turned on there starts the
    /// equalizer, and one turned off stops it before the muted sound goes silent.
    private func updatePermissionWatch() {
        let watching = state == .denied || state == .needsPermission || state == .live
        guard watching != (permissionTimer != nil) else { return }
        if watching {
            let timer = Timer(timeInterval: permissionRecheckInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.recheckPermission()
                    self?.checkTheEqualizerPlays()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            permissionTimer = timer
            activationObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.recheckPermission() }
            }
        } else {
            permissionTimer?.invalidate()
            permissionTimer = nil
            if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
            activationObserver = nil
        }
    }

    func recheckPermission() {
        let access = permission.access()
        switch (state, access) {
        case (.denied, .allowed), (.needsPermission, .allowed):
            startFiltering()
        case (.live, .denied), (.live, .notAsked):
            hardware.stopObservingChanges()
            onRouteQueue { route in route.stop() }
            state = access == .denied ? .denied : .needsPermission
        default:
            break
        }
    }

    /// Every few seconds while live (with the permission check's timer): a device that played no
    /// IO cycle since the last check is started over. After the Mac's sound service restarts, a
    /// device made too early is created and started without an error and never plays, and the
    /// players' sound then goes out unfiltered (#1237).
    func checkTheEqualizerPlays() {
        guard state == .live else { return }
        let startedBy = activation
        onRouteQueue { route in
            route.playedSinceLastLook()
        } done: { [weak self] result in
            guard let self, state == .live, activation == startedBy, case .success(false) = result else { return }
            SpotiglassLog.info(.playback, "The equalizer's device stopped playing; the equalizer starts over")
            followWaxSound(startOver: true)
        }
    }

    // MARK: - Coefficients

    /// Replaces the curve and filters with it from the next IO cycle.
    func apply(settings: EqualizerSettings) {
        currentSettings = settings
        publishCoefficients()
    }

    /// One slider moving; the settings file is the view's business.
    func setPreamp(dB: Float) {
        currentSettings.preamp = EqualizerSettings.clampPreamp(Double(dB))
        publishCoefficients()
    }

    func setBandGain(_ index: Int, dB: Float) {
        guard currentSettings.bands.indices.contains(index) else { return }
        currentSettings.bands[index] = EqualizerSettings.clampGain(Double(dB))
        publishCoefficients()
    }

    private func publishCoefficients() {
        var curve = currentSettings
        curve.enabled = true
        let frame = EQCoefficientFrame.build(settings: curve, sampleRateHz: sampleRate)
        frame.bands.withUnsafeBufferPointer { bands in
            guard let coefficients = bands.baseAddress else { return }
            EQTapRenderer_Publish(renderer, coefficients, frame.preampLinear, frame.sampleRateHz, frame.enabledMask)
        }
    }

    // MARK: - Route queue

    /// Runs `work` on the route queue and `done` with its result on the main actor.
    private func onRouteQueue<T>(
        _ work: @escaping (EqualizerTapRoute) throws -> T,
        done: @escaping @MainActor (Result<T, Error>) -> Void = { _ in }
    ) {
        let route = route
        nonisolated(unsafe) let work = work
        routeQueue.async {
            nonisolated(unsafe) let result = Result { try work(route) }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(result) } }
        }
    }

    /// Waits until the route work asked for so far is done and its result is in.
    // periphery:ignore - the tests wait on the route queue with it
    func settled() async {
        await withCheckedContinuation { continuation in
            routeQueue.async { DispatchQueue.main.async { continuation.resume() } }
        }
    }
}
