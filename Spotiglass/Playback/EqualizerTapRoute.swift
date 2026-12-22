import CoreAudio
import Foundation

/// The processes that play Wax's music (#1223). Neither service plays in Wax's own process:
/// Apple Music plays in MediaPlayer's RemotePlayerService and Spotify in WebKit's GPU process.
/// macOS starts both for Wax and holds Wax responsible for them, which is how they are told apart
/// from the same services working for other apps. Wax's own process is left out: the equalizer
/// plays from it, and tapping it would feed the filtered sound back into the tap.
enum WaxAudioProcesses {
    struct Process: Equatable {
        let object: AudioObjectID
        let pid: pid_t
    }

    static func objects(
        in processes: [Process],
        ownPID: pid_t,
        responsiblePID: (pid_t) -> pid_t
    ) -> [AudioObjectID] {
        processes
            .filter { $0.pid != ownPID && $0.pid > 0 && responsiblePID($0.pid) == ownPID }
            .map(\.object)
            .sorted()
    }
}

/// Why the equalizer couldn't start or keep playing. The step and the status go to the log; the
/// pane shows one calm line.
struct EqualizerTapError: LocalizedError, Equatable {
    let step: String
    let status: OSStatus

    var errorDescription: String? { SpotiglassL10n.string("eq.error.tapFailed") }
}

/// The Core Audio calls the equalizer's route makes, so its logic is testable without taps.
protocol EqualizerAudioHardware: AnyObject {
    func processes() -> [WaxAudioProcesses.Process]
    func responsiblePID(for pid: pid_t) -> pid_t
    func defaultOutputDeviceUID() -> String?
    func createTap(_ description: CATapDescription) throws -> AudioObjectID
    func updateTap(_ tap: AudioObjectID, to description: CATapDescription) throws
    func destroyTap(_ tap: AudioObjectID)
    func createAggregateDevice(_ description: [String: Any]) throws -> AudioObjectID
    func destroyAggregateDevice(_ device: AudioObjectID)
    /// The tap or aggregate device with this UID, if one exists now.
    func tap(withUID uid: String) -> AudioObjectID?
    func aggregateDevice(withUID uid: String) -> AudioObjectID?
    func nominalSampleRate(of device: AudioObjectID) -> Double?
    /// Starts `renderer` on the device, using only the tap's input stream.
    func startRendering(on device: AudioObjectID, renderer: OpaquePointer) throws -> AudioDeviceIOProcID
    func stopRendering(on device: AudioObjectID, proc: AudioDeviceIOProcID)
    /// How many IO cycles `renderer` has played so far.
    func renderedCycles(of renderer: OpaquePointer) -> UInt64
    /// Calls `changed` on the main queue whenever the process list, the default output or the
    /// default output's sample rate changes, and `serviceRestarted` when the Mac's sound service
    /// (`coreaudiod`) has restarted: every tap, device and process ID from before is gone then.
    func observeChanges(_ changed: @escaping () -> Void, serviceRestarted: @escaping () -> Void)
    func stopObservingChanges()
}

/// One running equalizer: the tap on Wax's sound processes, muted so their unfiltered sound
/// doesn't reach the speakers, and a private aggregate device that plays the filtered sound on
/// the Mac's current output. The output device itself never changes.
/// Used only on the engine's route queue.
final class EqualizerTapRoute: @unchecked Sendable {
    private let hardware: EqualizerAudioHardware
    private let renderer: OpaquePointer
    private let tapUUID = UUID()
    private var tap: AudioObjectID?
    private var device: AudioObjectID?
    private var proc: AudioDeviceIOProcID?
    private(set) var processes: [AudioObjectID] = []
    private(set) var outputDeviceUID: String?

    init(hardware: EqualizerAudioHardware, renderer: OpaquePointer) {
        self.hardware = hardware
        self.renderer = renderer
    }

    var isRunning: Bool { proc != nil }
    /// The renderer's IO cycles at the last ``playedSinceLastLook()``, nil until the first look.
    private var cyclesAtLastLook: UInt64?

    private var deviceUID: String { "com.isaaclins.spotiglass.equalizer.\(tapUUID.uuidString)" }

    /// The rate the running device plays at now, which the filters must be designed for.
    var sampleRate: Double? { device.flatMap(hardware.nominalSampleRate(of:)) }

    /// Starts on `outputDeviceUID` and returns the sample rate the filters must be designed for.
    /// Undoes what it set up when a step fails.
    func start(processes: [AudioObjectID], outputDeviceUID: String) throws -> Double {
        stop()
        do {
            let tap = try hardware.createTap(description(for: processes))
            self.tap = tap
            self.processes = processes
            let device = try hardware.createAggregateDevice([
                kAudioAggregateDeviceNameKey: "Wax Equalizer",
                kAudioAggregateDeviceUIDKey: deviceUID,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceMainSubDeviceKey: outputDeviceUID,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputDeviceUID]],
                kAudioAggregateDeviceTapListKey: [
                    [kAudioSubTapUIDKey: tapUUID.uuidString, kAudioSubTapDriftCompensationKey: true]
                ],
            ])
            self.device = device
            proc = try hardware.startRendering(on: device, renderer: renderer)
            self.outputDeviceUID = outputDeviceUID
            return hardware.nominalSampleRate(of: device) ?? 48_000
        } catch {
            stop()
            throw error
        }
    }

    /// Follows Wax's sound processes as they come and go (Apple Music's player starts with the
    /// first song), without stopping the sound.
    func update(processes: [AudioObjectID]) throws {
        guard let tap, processes != self.processes else { return }
        try hardware.updateTap(tap, to: description(for: processes))
        self.processes = processes
    }

    /// Whether the device played any IO cycle since the last look. A tap and device made while the
    /// sound service is still coming back after a restart can be created and started without
    /// errors and never play (#1237); only the renderer's own cycles show it. The first look after
    /// a start only takes the count, so a device always gets a whole interval between looks.
    func playedSinceLastLook() -> Bool {
        guard isRunning else { return true }
        let cycles = hardware.renderedCycles(of: renderer)
        defer { cyclesAtLastLook = cycles }
        guard let before = cyclesAtLastLook else { return true }
        return cycles != before
    }

    func stop() {
        if let device, let proc { hardware.stopRendering(on: device, proc: proc) }
        if let device { hardware.destroyAggregateDevice(device) }
        if let tap { hardware.destroyTap(tap) }
        forget()
    }

    /// After the sound service restarted: the old tap and device are gone and their IDs may already
    /// name someone else's objects, so they're dropped without a call. Work that was running while
    /// the service came back may have made a new tap or device already; those are found by Wax's
    /// own UIDs and removed, so no muted tap is left behind and the next start can reuse the UIDs.
    func startOverAfterServiceRestart() {
        forget()
        if let device = hardware.aggregateDevice(withUID: deviceUID) { hardware.destroyAggregateDevice(device) }
        if let tap = hardware.tap(withUID: tapUUID.uuidString) { hardware.destroyTap(tap) }
    }

    private func forget() {
        cyclesAtLastLook = nil
        proc = nil
        device = nil
        tap = nil
        processes = []
        outputDeviceUID = nil
    }

    private func description(for processes: [AudioObjectID]) -> CATapDescription {
        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.uuid = tapUUID
        description.name = "Wax Equalizer"
        description.isPrivate = true
        // The tapped sound plays only through the equalizer.
        description.muteBehavior = .muted
        return description
    }
}
