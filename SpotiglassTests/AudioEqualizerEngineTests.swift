import AppKit
import CoreAudio
import SwiftUI
import ViewInspector
import WaxEQTapRendererC
import XCTest

@testable import Spotiglass

/// The equalizer's flow (#1223) the way it ran on a real Mac: Wax's Apple Music player and Spotify
/// web view are separate processes macOS holds Wax responsible for, macOS asks once, and the
/// answer can change later in System Settings. Core Audio and macOS's answer are fakes here; the
/// real ones are checked in `LiveEqualizerAudioHardwareTests` and on a Mac (see the PR).
@MainActor
final class AudioEqualizerEngineTests: XCTestCase {
    private let waxPID: pid_t = 100
    private var permission: FakeCapturePermission!
    private var hardware: FakeEqualizerHardware!
    private var store: SpotiglassSettingsStore!

    override func setUp() async throws {
        try await super.setUp()
        permission = FakeCapturePermission()
        hardware = FakeEqualizerHardware()
        // Wax itself, Apple Music's RemotePlayerService for Wax, and Music.app playing on its own.
        hardware.processList = [
            .init(object: 10, pid: waxPID), .init(object: 11, pid: 200), .init(object: 12, pid: 300),
        ]
        hardware.responsible = [200: waxPID, 300: 300]
        store = try ViewTestHost.makeSettingsStore()
    }

    override func tearDown() {
        ViewTestHost.tearDownAll()
        super.tearDown()
    }

    private func makeEngine() -> AudioEqualizerEngine {
        AudioEqualizerEngine(
            permission: permission, hardware: hardware, ownPID: waxPID, permissionRecheckInterval: 3600)
    }

    private func setSwitch(_ on: Bool) throws {
        try store.mutate { $0.equalizer.enabled = on }
    }

    private func settle(_ engine: AudioEqualizerEngine) async {
        // Route work, then what its result starts (a process change, a restart).
        await engine.settled()
        await engine.settled()
    }

    // MARK: - Launch

    func testLaunchWithTheSwitchOnAndAllowedFiltersOnlyWaxsPlayersOnTheCurrentOutput() async throws {
        try setSwitch(true)
        permission.current = .allowed
        let engine = makeEngine()
        engine.observe(settingsStore: store)
        await settle(engine)

        XCTAssertEqual(engine.state, .live)
        XCTAssertEqual(hardware.tappedProcesses, [11], "Wax's player only: not Wax itself, not Music.app")
        XCTAssertEqual(hardware.aggregateOutputs, ["Speakers"])
        XCTAssertTrue(hardware.lastTapWasMuted)
        XCTAssertEqual(permission.requests, 0)
    }

    func testLaunchWithTheSwitchOnNeverAsks() async throws {
        // After the update from the driver the switch is still on and macOS hasn't asked.
        try setSwitch(true)
        let engine = makeEngine()
        engine.observe(settingsStore: store)
        await settle(engine)

        XCTAssertEqual(engine.state, .needsPermission)
        XCTAssertEqual(permission.requests, 0)
        XCTAssertTrue(hardware.tappedProcesses.isEmpty)

        // The pane's button asks.
        engine.askForPermission()
        XCTAssertEqual(engine.state, .asking)
        XCTAssertEqual(permission.requests, 1)
    }

    func testLaunchWithTheSwitchOnAfterDontAllowWaitsForSystemSettings() async throws {
        try setSwitch(true)
        permission.current = .denied
        let engine = makeEngine()
        engine.observe(settingsStore: store)
        XCTAssertEqual(engine.state, .denied)
        XCTAssertEqual(permission.requests, 0)
    }

    // MARK: - Flipping the switch

    func testTheFirstFlipAsksOnceAndAllowStartsWithoutASecondFlip() async throws {
        let engine = makeEngine()
        engine.observe(settingsStore: store)
        XCTAssertEqual(engine.state, .off)

        try setSwitch(true)
        XCTAssertEqual(engine.state, .asking)
        XCTAssertEqual(permission.requests, 1)

        permission.answer(true)
        await Task.yield()
        await settle(engine)
        XCTAssertEqual(engine.state, .live)
        XCTAssertEqual(hardware.tappedProcesses, [11])
        XCTAssertEqual(permission.requests, 1)
    }

    func testDontAllowOffersSystemSettingsAndAllowingThereStartsByItself() async throws {
        let engine = makeEngine()
        engine.observe(settingsStore: store)
        try setSwitch(true)
        permission.answer(false)
        await Task.yield()
        await settle(engine)
        XCTAssertEqual(engine.state, .denied)
        XCTAssertTrue(hardware.tappedProcesses.isEmpty)

        engine.openSystemSettings()
        XCTAssertEqual(permission.settingsOpened, 1)

        // Allowed in System Settings; back in Wax.
        permission.current = .allowed
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        await settle(engine)
        XCTAssertEqual(engine.state, .live)
        XCTAssertEqual(hardware.tappedProcesses, [11])
    }

    func testTakingThePermissionAwayStopsTheTapSoWaxIsNotLeftSilent() async throws {
        try setSwitch(true)
        permission.current = .allowed
        let engine = makeEngine()
        engine.observe(settingsStore: store)
        await settle(engine)
        XCTAssertTrue(hardware.isRendering)

        permission.current = .denied
        engine.recheckPermission()
        await settle(engine)
        XCTAssertEqual(engine.state, .denied)
        XCTAssertFalse(hardware.isRendering)
        XCTAssertEqual(hardware.liveTaps, 0)

        permission.current = .notAsked
        engine.recheckPermission()
        XCTAssertEqual(engine.state, .denied, "nothing to do until it is allowed")
    }

    func testAnAnswerThatArrivesAfterTheSwitchWentOffIsIgnored() async throws {
        let engine = makeEngine()
        engine.observe(settingsStore: store)
        try setSwitch(true)
        try setSwitch(false)
        XCTAssertEqual(engine.state, .off)
        permission.answer(true)
        await Task.yield()
        await settle(engine)
        XCTAssertEqual(engine.state, .off)
        XCTAssertTrue(hardware.tappedProcesses.isEmpty)
    }

    func testSwitchingOffPutsTheUnfilteredSoundBack() async throws {
        try setSwitch(true)
        permission.current = .allowed
        let engine = makeEngine()
        engine.observe(settingsStore: store)
        await settle(engine)

        try setSwitch(false)
        await settle(engine)
        XCTAssertEqual(engine.state, .off)
        XCTAssertFalse(hardware.isRendering)
        XCTAssertEqual(hardware.liveTaps, 0)
        XCTAssertEqual(hardware.liveAggregates, 0)
        XCTAssertFalse(hardware.isObserving)
    }

    // MARK: - Following Wax's sound

    func testWaxsPlayersStartingLaterAndAnOutputChangeAreFollowed() async throws {
        // Nothing played yet: Apple Music's player isn't running.
        hardware.processList = [.init(object: 10, pid: waxPID)]
        try setSwitch(true)
        permission.current = .allowed
        let engine = makeEngine()
        engine.observe(settingsStore: store)
        await settle(engine)
        XCTAssertEqual(engine.state, .live)
        XCTAssertTrue(hardware.tappedProcesses.isEmpty, "nothing to tap until Wax plays")

        // The first song starts RemotePlayerService.
        hardware.processList.append(.init(object: 11, pid: 200))
        hardware.changed?()
        await settle(engine)
        XCTAssertEqual(hardware.tappedProcesses, [11])

        // Spotify's web view starts playing too: the tap changes without starting over.
        hardware.processList.append(.init(object: 13, pid: 400))
        hardware.responsible[400] = waxPID
        hardware.changed?()
        await settle(engine)
        XCTAssertEqual(hardware.tappedProcesses, [11, 13])
        XCTAssertEqual(hardware.tapsCreated, 1)

        // Headphones picked in Control Center: the equalizer moves with the Mac's output.
        hardware.defaultOutput = "Headphones"
        hardware.changed?()
        await settle(engine)
        XCTAssertEqual(hardware.aggregateOutputs, ["Speakers", "Headphones"])
        XCTAssertEqual(hardware.liveAggregates, 1)
        XCTAssertEqual(hardware.liveTaps, 1)

        // The same process list again changes nothing.
        hardware.changed?()
        await settle(engine)
        XCTAssertEqual(hardware.tapsCreated, 2)

        engine.stopForQuit()
        XCTAssertFalse(hardware.isRendering)
        XCTAssertEqual(hardware.liveTaps, 0)
    }

    func testTheFiltersFollowARateChangeOnTheSameOutput() async throws {
        try setSwitch(true)
        permission.current = .allowed
        let engine = makeEngine()
        engine.observe(settingsStore: store)
        await settle(engine)
        XCTAssertEqual(engine.sampleRate, 44_100, "filters for the rate the device plays at")

        // The speakers' rate changed in Audio MIDI Setup; the output stays the same.
        hardware.sampleRate = 96_000
        hardware.changed?()
        await settle(engine)
        XCTAssertEqual(engine.sampleRate, 96_000)
        XCTAssertEqual(hardware.tapsCreated, 1, "the route keeps playing; only the filters change")
    }

    func testATapThatCanNotChangeStartsOver() async throws {
        try setSwitch(true)
        permission.current = .allowed
        let engine = makeEngine()
        engine.observe(settingsStore: store)
        await settle(engine)

        hardware.updateFails = true
        hardware.processList.append(.init(object: 13, pid: 400))
        hardware.responsible[400] = waxPID
        hardware.changed?()
        await settle(engine)
        XCTAssertEqual(engine.state, .live)
        XCTAssertEqual(hardware.tapsCreated, 2)
        XCTAssertEqual(hardware.tappedProcesses, [11, 13])
        XCTAssertEqual(hardware.liveTaps, 1)
    }

    func testTheSoundServiceRestartingUnderALiveEqualizerBuildsANewTapAndDevice() async throws {
        // #1237: the launch after the update removes the old driver, which restarts coreaudiod
        // while the equalizer is already live.
        try setSwitch(true)
        permission.current = .allowed
        let engine = makeEngine()
        engine.observe(settingsStore: store)
        await settle(engine)
        XCTAssertEqual(hardware.tapsCreated, 1)
        XCTAssertTrue(hardware.isRendering)

        // The rebuild starts right away on the route queue: hold it until the test has looked.
        let gate = DispatchSemaphore(value: 0)
        hardware.aggregateGate = gate
        hardware.restartSoundService()
        XCTAssertFalse(hardware.isRendering, "the music plays unfiltered now")
        gate.signal()
        await settle(engine)

        XCTAssertEqual(engine.state, .live)
        XCTAssertEqual(hardware.tapsCreated, 2, "a new tap, without waiting for a song or output change")
        XCTAssertEqual(hardware.tappedProcesses, [11])
        XCTAssertEqual(hardware.aggregateOutputs, ["Speakers", "Speakers"])
        XCTAssertEqual(hardware.liveTaps, 1)
        XCTAssertEqual(hardware.liveAggregates, 1)
        XCTAssertTrue(hardware.isRendering, "filtering again")
        XCTAssertEqual(hardware.callsOnGoneObjects, 0, "the old IDs may name someone else's objects now")

        // Later changes follow the new tap, not the old one.
        hardware.processList.append(.init(object: 13, pid: 400))
        hardware.responsible[400] = waxPID
        hardware.changed?()
        await settle(engine)
        XCTAssertEqual(hardware.tappedProcesses, [11, 13])
        XCTAssertEqual(hardware.tapsCreated, 2)

        engine.stopForQuit()
        XCTAssertFalse(hardware.isRendering)
        XCTAssertEqual(hardware.liveTaps, 0)
        XCTAssertEqual(hardware.callsOnGoneObjects, 0)
    }

    func testAFailedRebuildRightAfterTheRestartWaitsForCoreAudiosNextChange() async throws {
        // Core Audio can still be coming back when it says it restarted. Its process and output
        // notices follow within seconds, so one failed rebuild must not switch the equalizer off.
        try setSwitch(true)
        permission.current = .allowed
        let engine = makeEngine()
        engine.observe(settingsStore: store)
        await settle(engine)

        hardware.aggregateFailuresLeft = 1
        hardware.restartSoundService()
        await settle(engine)
        XCTAssertEqual(engine.state, .live, "no error for a service that is still starting")
        XCTAssertFalse(hardware.isRendering)
        XCTAssertEqual(hardware.liveTaps, 0, "the half-built tap would mute the players")
        XCTAssertTrue(hardware.isObserving)

        hardware.changed?()
        await settle(engine)
        XCTAssertEqual(engine.state, .live)
        XCTAssertTrue(hardware.isRendering, "filtering again")
        XCTAssertEqual(hardware.liveTaps, 1)
        XCTAssertEqual(hardware.liveAggregates, 1)
    }

    func testAFailureOfWorkStartedBeforeTheRestartDoesNotSwitchTheEqualizerOff() async throws {
        // The output changes, and the new device is still being made when coreaudiod restarts
        // under it: that work fails against the old service, and the rebuild after it works.
        try setSwitch(true)
        permission.current = .allowed
        let engine = makeEngine()
        engine.observe(settingsStore: store)
        await settle(engine)

        let gate = DispatchSemaphore(value: 0)
        let entered = DispatchSemaphore(value: 0)
        hardware.aggregateGate = gate
        hardware.aggregateEntered = entered
        hardware.aggregateFailuresLeft = 1
        hardware.defaultOutput = "Headphones"
        hardware.changed?()
        XCTAssertEqual(entered.wait(timeout: .now() + 10), .success, "the new device is being made")
        hardware.restartSoundService()
        gate.signal()
        await settle(engine)

        XCTAssertEqual(engine.state, .live, "a failure from before the restart means nothing now")
        XCTAssertTrue(hardware.isObserving)
        XCTAssertTrue(hardware.isRendering, "filtering again")
        XCTAssertEqual(hardware.liveTaps, 1)
        XCTAssertEqual(hardware.liveAggregates, 1)
        XCTAssertEqual(hardware.aggregateOutputs.last, "Headphones")
    }

    func testWhatWorkFromBeforeTheRestartMadeInTheNewServiceIsRemoved() async throws {
        // The output changes and the new tap is made just before coreaudiod goes down; the new
        // service is already back when the output device is made, so that device is real and
        // running, and nothing in the route knows it after the restart.
        try setSwitch(true)
        permission.current = .allowed
        let engine = makeEngine()
        engine.observe(settingsStore: store)
        await settle(engine)

        let gate = DispatchSemaphore(value: 0)
        let entered = DispatchSemaphore(value: 0)
        hardware.aggregateGate = gate
        hardware.aggregateEntered = entered
        hardware.defaultOutput = "Headphones"
        hardware.changed?()
        XCTAssertEqual(entered.wait(timeout: .now() + 10), .success, "the new device is being made")
        hardware.restartSoundService()
        gate.signal()
        await settle(engine)

        XCTAssertEqual(engine.state, .live)
        XCTAssertTrue(hardware.isRendering, "filtering again")
        XCTAssertEqual(hardware.liveTaps, 1)
        XCTAssertEqual(hardware.liveAggregates, 1, "the device made during the restart is gone")
        XCTAssertEqual(hardware.callsOnGoneObjects, 0)

        try setSwitch(false)
        await settle(engine)
        XCTAssertEqual(hardware.liveTaps, 0)
        XCTAssertEqual(hardware.liveAggregates, 0, "nothing is left playing after the switch went off")
        XCTAssertFalse(hardware.isRendering)
    }

    func testADeviceMadeBeforeCoreAudioIsBackIsStartedOverByTheNextCheck() async throws {
        // On a real Mac the tap and device made right at the restart notice were created and started
        // without an error, and never played: Apple Music came back unfiltered.
        try setSwitch(true)
        permission.current = .allowed
        let engine = makeEngine()
        engine.observe(settingsStore: store)
        await settle(engine)

        hardware.startsThatNeverPlay = 1
        hardware.restartSoundService()
        await settle(engine)
        XCTAssertEqual(hardware.tapsCreated, 2)
        XCTAssertFalse(hardware.isPlaying, "made too early: started, and silent")

        engine.checkTheEqualizerPlays()
        await settle(engine)
        XCTAssertEqual(hardware.tapsCreated, 2, "the first look only counts")
        engine.checkTheEqualizerPlays()
        await settle(engine)
        XCTAssertEqual(engine.state, .live)
        XCTAssertEqual(hardware.tapsCreated, 3, "no cycle since the last look: a new tap and device")
        XCTAssertTrue(hardware.isPlaying, "filtering again")
        XCTAssertEqual(hardware.liveTaps, 1)
        XCTAssertEqual(hardware.liveAggregates, 1)
        XCTAssertEqual(hardware.callsOnGoneObjects, 0)

        engine.checkTheEqualizerPlays()
        engine.checkTheEqualizerPlays()
        await settle(engine)
        XCTAssertEqual(hardware.tapsCreated, 3, "a playing device is left alone")
    }

    func testAPlayingEqualizerIsNeverStartedOverByTheCheck() async throws {
        try setSwitch(true)
        permission.current = .allowed
        let engine = makeEngine()
        engine.observe(settingsStore: store)
        await settle(engine)
        for _ in 0..<4 {
            engine.checkTheEqualizerPlays()
            await settle(engine)
        }
        XCTAssertEqual(hardware.tapsCreated, 1)
        XCTAssertTrue(hardware.isPlaying)
    }

    func testASoundServiceRestartWhileTheEqualizerIsOffChangesNothing() async throws {
        try setSwitch(true)
        permission.current = .allowed
        let engine = makeEngine()
        engine.observe(settingsStore: store)
        await settle(engine)
        // A notification already on its way when the switch goes off.
        let restarted = try XCTUnwrap(hardware.serviceRestarted)
        try setSwitch(false)
        await settle(engine)

        restarted()
        await settle(engine)
        XCTAssertEqual(engine.state, .off)
        XCTAssertEqual(hardware.tapsCreated, 1)
        XCTAssertEqual(hardware.liveTaps, 0)
    }

    func testWithoutAnOutputDeviceThereIsNothingToPlayOn() async throws {
        hardware.defaultOutput = nil
        try setSwitch(true)
        permission.current = .allowed
        let engine = makeEngine()
        engine.observe(settingsStore: store)
        await settle(engine)
        XCTAssertEqual(engine.state, .live)
        XCTAssertFalse(hardware.isRendering)
    }

    // MARK: - Failures

    func testAFailedStartSaysSoCleansUpAndFlippingAgainRetries() async throws {
        hardware.aggregateFails = true
        try setSwitch(true)
        permission.current = .allowed
        let engine = makeEngine()
        engine.observe(settingsStore: store)
        await settle(engine)

        guard case .failed(let shown) = engine.state else { return XCTFail("expected failed, got \(engine.state)") }
        XCTAssertEqual(shown.message, SpotiglassL10n.string("eq.error.tapFailed"))
        XCTAssertEqual(hardware.liveTaps, 0, "the tap made before the failure is removed, so nothing stays muted")
        XCTAssertFalse(hardware.isObserving)

        hardware.aggregateFails = false
        try setSwitch(false)
        try setSwitch(true)
        await settle(engine)
        XCTAssertEqual(engine.state, .live)
        XCTAssertTrue(hardware.isRendering)
    }

    func testALateFailureOfAnEarlierStartDoesNotStopTheNewOne() async throws {
        // The first start is still in Core Audio when the switch goes off and on again; it fails
        // only after the second start was asked for, and the second one works.
        permission.current = .allowed
        let engine = makeEngine()
        engine.observe(settingsStore: store)
        let gate = DispatchSemaphore(value: 0)
        hardware.aggregateGate = gate
        hardware.aggregateFailuresLeft = 1

        try setSwitch(true)
        try setSwitch(false)
        try setSwitch(true)
        XCTAssertEqual(engine.state, .live)
        gate.signal()
        await settle(engine)

        XCTAssertEqual(engine.state, .live, "the old start's failure must not stop the new one")
        XCTAssertTrue(hardware.isRendering)
        XCTAssertTrue(hardware.isObserving)
        XCTAssertEqual(hardware.liveAggregates, 1)
    }

    func testTheErrorLineNamesNoStepOrStatus() {
        let error = EqualizerTapError(step: "create the tap", status: -50)
        XCTAssertEqual(error.errorDescription, SpotiglassL10n.string("eq.error.tapFailed"))
        XCTAssertFalse(error.errorDescription!.contains("-50"))
    }

    // MARK: - Curve

    func testSlidersChangeTheCurveWithoutTouchingTheRoute() async throws {
        try setSwitch(true)
        permission.current = .allowed
        let engine = makeEngine()
        engine.observe(settingsStore: store)
        await settle(engine)
        let created = hardware.tapsCreated

        engine.setPreamp(dB: -40)
        engine.setBandGain(0, dB: 6)
        engine.setBandGain(99, dB: 6)
        try store.mutate { $0.equalizer.bands[3] = 4 }
        await settle(engine)
        XCTAssertEqual(hardware.tapsCreated, created)
        XCTAssertEqual(engine.state, .live)
    }

    // MARK: - The pane

    func testThePaneSaysWhereTheEqualizerStands() async throws {
        let engine = makeEngine()
        engine.observe(settingsStore: store)
        try setSwitch(true)
        try expectPane(engine, shows: "settings.eq.asking")

        permission.answer(false)
        await Task.yield()
        await settle(engine)
        try expectPane(engine, shows: "settings.eq.denied", button: "settings.eq.openPrivacySettings")
        try paneButton(engine, "settings.eq.openPrivacySettings").tap()
        XCTAssertEqual(permission.settingsOpened, 1)

        permission.current = .allowed
        engine.recheckPermission()
        await settle(engine)
        try expectPane(engine, shows: "settings.eq.live")
    }

    func testThePaneAsksOnlyWhenItsButtonIsPressedAfterAnUpdate() async throws {
        try setSwitch(true)
        let engine = makeEngine()
        engine.observe(settingsStore: store)
        try expectPane(engine, shows: "settings.eq.needsPermission", button: "settings.eq.needsPermission.continue")
        XCTAssertEqual(permission.requests, 0)
        try paneButton(engine, "settings.eq.needsPermission.continue").tap()
        XCTAssertEqual(permission.requests, 1)
    }

    func testThePaneShowsAFailureAsOneLine() async throws {
        hardware.tapFails = true
        try setSwitch(true)
        permission.current = .allowed
        let engine = makeEngine()
        engine.observe(settingsStore: store)
        await settle(engine)
        try expectPane(engine, shows: "eq.error.tapFailed")
    }

    private func pane(_ engine: AudioEqualizerEngine) -> EqualizerSettingsView {
        let view = EqualizerSettingsView(settingsStore: store, engine: engine)
        ViewTestHost.host(view, size: CGSize(width: 980, height: 641))
        return view
    }

    private func expectPane(_ engine: AudioEqualizerEngine, shows key: String, button: String? = nil) throws {
        let view = pane(engine)
        XCTAssertNoThrow(try view.inspect().find(text: SpotiglassL10n.string(key)), key)
        if let button { XCTAssertNoThrow(try view.inspect().find(button: SpotiglassL10n.string(button)), button) }
    }

    private func paneButton(_ engine: AudioEqualizerEngine, _ key: String) throws -> InspectableView<ViewType.Button> {
        try pane(engine).inspect().find(button: SpotiglassL10n.string(key))
    }
}

/// macOS's answer, set by the test; the question stays up until the test answers it.
final class FakeCapturePermission: EqualizerAudioCapturePermitting, @unchecked Sendable {
    private let lock = NSLock()
    private var _current = EqualizerAudioCaptureAccess.notAsked
    private var pending: (@Sendable (Bool) -> Void)?
    private(set) var requests = 0
    private(set) var settingsOpened = 0

    var current: EqualizerAudioCaptureAccess {
        get { lock.withLock { _current } }
        set { lock.withLock { _current = newValue } }
    }

    func access() -> EqualizerAudioCaptureAccess { current }

    func request(_ answered: @escaping @Sendable (Bool) -> Void) {
        lock.withLock {
            requests += 1
            pending = answered
        }
    }

    func answer(_ granted: Bool) {
        current = granted ? .allowed : .denied
        let answered = lock.withLock { pending }
        answered?(granted)
    }

    func openSystemSettings() { settingsOpened += 1 }
}

/// Core Audio for the route: records taps, aggregate devices and rendering. Called from the
/// engine's route queue and from the main actor, so everything sits behind a lock.
final class FakeEqualizerHardware: EqualizerAudioHardware, @unchecked Sendable {
    private let lock = NSLock()
    private var state = State()

    private struct State {
        var processes: [WaxAudioProcesses.Process] = []
        var responsible: [pid_t: pid_t] = [:]
        var defaultOutput: String? = "Speakers"
        var nextID: AudioObjectID = 1000
        var taps: [AudioObjectID: [AudioObjectID]] = [:]
        var tapsCreated = 0
        var lastTapProcesses: [AudioObjectID] = []
        var lastTapWasMuted = false
        var aggregates: Set<AudioObjectID> = []
        var uids: [AudioObjectID: String] = [:]
        var cycles: UInt64 = 0
        var silent: Set<AudioObjectID> = []
        var startsThatNeverPlay = 0
        var aggregateOutputs: [String] = []
        var rendering: Set<AudioObjectID> = []
        var tapFails = false
        var aggregateFails = false
        var aggregateFailuresLeft = 0
        var aggregateGate: DispatchSemaphore?
        var aggregateEntered: DispatchSemaphore?
        var updateFails = false
        var sampleRate: Double = 44_100
        var changed: (() -> Void)?
        var serviceRestarted: (() -> Void)?
        /// Taps and devices that went with a restarted sound service.
        var gone: Set<AudioObjectID> = []
        var callsOnGoneObjects = 0
    }

    private func with<T>(_ body: (inout State) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body(&state)
    }

    var processList: [WaxAudioProcesses.Process] {
        get { with { $0.processes } }
        set { with { $0.processes = newValue } }
    }
    var responsible: [pid_t: pid_t] {
        get { with { $0.responsible } }
        set { with { $0.responsible = newValue } }
    }
    var defaultOutput: String? {
        get { with { $0.defaultOutput } }
        set { with { $0.defaultOutput = newValue } }
    }
    var sampleRate: Double {
        get { with { $0.sampleRate } }
        set { with { $0.sampleRate = newValue } }
    }
    var tapFails: Bool {
        get { with { $0.tapFails } }
        set { with { $0.tapFails = newValue } }
    }
    var aggregateFails: Bool {
        get { with { $0.aggregateFails } }
        set { with { $0.aggregateFails = newValue } }
    }
    /// The next `n` output devices fail, then they work again.
    var aggregateFailuresLeft: Int {
        get { with { $0.aggregateFailuresLeft } }
        set { with { $0.aggregateFailuresLeft = newValue } }
    }
    /// Holds the route queue inside the next output-device creation until the test signals it.
    var aggregateGate: DispatchSemaphore? {
        get { with { $0.aggregateGate } }
        set { with { $0.aggregateGate = newValue } }
    }
    /// Signalled when the route queue reaches the gate, so a test knows the work is inside Core Audio.
    var aggregateEntered: DispatchSemaphore? {
        get { with { $0.aggregateEntered } }
        set { with { $0.aggregateEntered = newValue } }
    }
    var updateFails: Bool {
        get { with { $0.updateFails } }
        set { with { $0.updateFails = newValue } }
    }
    var changed: (() -> Void)? { with { $0.changed } }
    var serviceRestarted: (() -> Void)? { with { $0.serviceRestarted } }
    var callsOnGoneObjects: Int { with { $0.callsOnGoneObjects } }

    /// `coreaudiod` restarts, as removing the old equalizer driver makes it: every tap, device and
    /// IO proc is gone and their IDs stop working. Nothing else changes: the same output, and the
    /// players come back under the same process IDs. Then Core Audio says it restarted.
    func restartSoundService() {
        let restarted = with { state -> (() -> Void)? in
            state.gone.formUnion(state.taps.keys)
            state.gone.formUnion(state.aggregates)
            state.taps = [:]
            state.aggregates = []
            state.rendering = []
            return state.serviceRestarted
        }
        restarted?()
    }
    var isObserving: Bool { changed != nil }
    var tappedProcesses: [AudioObjectID] { with { $0.taps.isEmpty ? [] : $0.lastTapProcesses } }
    var tapsCreated: Int { with { $0.tapsCreated } }
    var lastTapWasMuted: Bool { with { $0.lastTapWasMuted } }
    var liveTaps: Int { with { $0.taps.count } }
    var liveAggregates: Int { with { $0.aggregates.count } }
    var aggregateOutputs: [String] { with { $0.aggregateOutputs } }
    var isRendering: Bool { with { !$0.rendering.isEmpty } }
    /// Started devices that really play: a started device can stay silent (see `startsThatNeverPlay`).
    var isPlaying: Bool { with { !$0.rendering.subtracting($0.silent).isEmpty } }
    /// The next `n` devices start without an error and never play, as devices made while the sound
    /// service is still coming back after a restart do.
    var startsThatNeverPlay: Int {
        get { with { $0.startsThatNeverPlay } }
        set { with { $0.startsThatNeverPlay = newValue } }
    }

    func processes() -> [WaxAudioProcesses.Process] { processList }
    func responsiblePID(for pid: pid_t) -> pid_t { with { $0.responsible[pid] ?? pid } }
    func defaultOutputDeviceUID() -> String? { defaultOutput }

    func createTap(_ description: CATapDescription) throws -> AudioObjectID {
        try with { state in
            if state.tapFails { throw EqualizerTapError(step: "create the tap", status: -1) }
            state.nextID += 1
            let processes = description.processes
            state.taps[state.nextID] = processes
            state.uids[state.nextID] = description.uuid.uuidString
            state.tapsCreated += 1
            state.lastTapProcesses = processes
            state.lastTapWasMuted = description.muteBehavior == .muted
            return state.nextID
        }
    }

    func updateTap(_ tap: AudioObjectID, to description: CATapDescription) throws {
        try with { state in
            if state.updateFails || state.gone.contains(tap) {
                throw EqualizerTapError(step: "change the tapped processes", status: -2)
            }
            let processes = description.processes
            state.taps[tap] = processes
            state.lastTapProcesses = processes
        }
    }

    func destroyTap(_ tap: AudioObjectID) {
        with { state in
            if state.gone.contains(tap) { state.callsOnGoneObjects += 1 }
            _ = state.taps.removeValue(forKey: tap)
        }
    }

    func createAggregateDevice(_ description: [String: Any]) throws -> AudioObjectID {
        if let gate = with({ state in
            defer { state.aggregateGate = nil }
            return state.aggregateGate
        }) {
            with { $0.aggregateEntered }?.signal()
            gate.wait()
        }
        return try with { state in
            if state.aggregateFails { throw EqualizerTapError(step: "create its output device", status: -3) }
            if state.aggregateFailuresLeft > 0 {
                state.aggregateFailuresLeft -= 1
                throw EqualizerTapError(step: "create its output device", status: -3)
            }
            state.nextID += 1
            state.aggregates.insert(state.nextID)
            state.uids[state.nextID] = description[kAudioAggregateDeviceUIDKey] as? String
            state.aggregateOutputs.append(description[kAudioAggregateDeviceMainSubDeviceKey] as? String ?? "?")
            return state.nextID
        }
    }

    func destroyAggregateDevice(_ device: AudioObjectID) {
        with { state in
            if state.gone.contains(device) { state.callsOnGoneObjects += 1 }
            _ = state.aggregates.remove(device)
            _ = state.rendering.remove(device)
        }
    }

    func tap(withUID uid: String) -> AudioObjectID? {
        with { state in state.taps.keys.first { state.uids[$0] == uid } }
    }

    func aggregateDevice(withUID uid: String) -> AudioObjectID? {
        with { state in state.aggregates.first { state.uids[$0] == uid } }
    }
    func nominalSampleRate(of device: AudioObjectID) -> Double? { with { $0.sampleRate } }

    func startRendering(on device: AudioObjectID, renderer: OpaquePointer) throws -> AudioDeviceIOProcID {
        with { state in
            state.rendering.insert(device)
            if state.startsThatNeverPlay > 0 {
                state.startsThatNeverPlay -= 1
                state.silent.insert(device)
            }
        }
        return EQTapRenderer_IOProc
    }

    /// A playing device has played more cycles every time someone looks.
    func renderedCycles(of renderer: OpaquePointer) -> UInt64 {
        with { state in
            if !state.rendering.subtracting(state.silent).isEmpty { state.cycles += 1 }
            return state.cycles
        }
    }

    func stopRendering(on device: AudioObjectID, proc: AudioDeviceIOProcID) {
        with { state in
            if state.gone.contains(device) { state.callsOnGoneObjects += 1 }
            _ = state.rendering.remove(device)
        }
    }

    func observeChanges(_ changed: @escaping () -> Void, serviceRestarted: @escaping () -> Void) {
        with {
            $0.changed = changed
            $0.serviceRestarted = serviceRestarted
        }
    }
    func stopObservingChanges() {
        with {
            $0.changed = nil
            $0.serviceRestarted = nil
        }
    }
}
