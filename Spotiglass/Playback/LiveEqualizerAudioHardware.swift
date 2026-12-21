import CoreAudio
import Foundation

/// The process macOS holds responsible for `pid`: the app an XPC service such as WebKit's GPU
/// process or MediaPlayer's RemotePlayerService works for. In libsystem since macOS 10.14; Apple
/// declares it only in its own headers.
// periphery:ignore - a declaration of libsystem's function; its parameter has no body to use it
@_silgen_name("responsibility_get_pid_responsible_for_pid")
private func responsibilityPIDResponsible(_ pid: pid_t) -> pid_t

/// ``EqualizerAudioHardware`` on the Mac's real Core Audio.
final class LiveEqualizerAudioHardware: EqualizerAudioHardware {
    private let system = AudioObjectID(kAudioObjectSystemObject)
    private var listeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    /// The default output's sample rate, watched while the equalizer runs; moved to the new device
    /// when the default output changes.
    private var rateListener: (device: AudioObjectID, block: AudioObjectPropertyListenerBlock)?

    deinit { stopObservingChanges() }

    func processes() -> [WaxAudioProcesses.Process] {
        objectList(kAudioHardwarePropertyProcessObjectList).compactMap { object in
            var pid: pid_t = -1
            guard read(object, kAudioProcessPropertyPID, into: &pid) else { return nil }
            return WaxAudioProcesses.Process(object: object, pid: pid)
        }
    }

    func responsiblePID(for pid: pid_t) -> pid_t {
        responsibilityPIDResponsible(pid)
    }

    func defaultOutputDeviceUID() -> String? {
        var device = AudioObjectID(kAudioObjectUnknown)
        guard read(system, kAudioHardwarePropertyDefaultOutputDevice, into: &device),
            device != kAudioObjectUnknown
        else { return nil }
        var uid: Unmanaged<CFString>?
        guard read(device, kAudioDevicePropertyDeviceUID, into: &uid), let uid else { return nil }
        return uid.takeRetainedValue() as String
    }

    func createTap(_ description: CATapDescription) throws -> AudioObjectID {
        var tap = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(description, &tap), "create the tap")
        return tap
    }

    func updateTap(_ tap: AudioObjectID, to description: CATapDescription) throws {
        var address = Self.address(kAudioTapPropertyDescription)
        var value: CATapDescription = description
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectSetPropertyData(tap, &address, 0, nil, UInt32(MemoryLayout<CATapDescription>.size), $0)
        }
        try check(status, "change the tapped processes")
    }

    func destroyTap(_ tap: AudioObjectID) {
        log(AudioHardwareDestroyProcessTap(tap), "remove the tap")
    }

    func createAggregateDevice(_ description: [String: Any]) throws -> AudioObjectID {
        var device = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &device), "create its output device")
        return device
    }

    func destroyAggregateDevice(_ device: AudioObjectID) {
        log(AudioHardwareDestroyAggregateDevice(device), "remove its output device")
    }

    func tap(withUID uid: String) -> AudioObjectID? {
        object(withUID: uid, kAudioHardwarePropertyTranslateUIDToTap)
    }

    func aggregateDevice(withUID uid: String) -> AudioObjectID? {
        object(withUID: uid, kAudioHardwarePropertyTranslateUIDToDevice)
    }

    private func object(withUID uid: String, _ selector: AudioObjectPropertySelector) -> AudioObjectID? {
        var address = Self.address(selector)
        var qualifier = uid as CFString
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &qualifier) {
            AudioObjectGetPropertyData(system, &address, UInt32(MemoryLayout<CFString>.size), $0, &size, &object)
        }
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    func nominalSampleRate(of device: AudioObjectID) -> Double? {
        var rate: Float64 = 0
        guard read(device, kAudioDevicePropertyNominalSampleRate, into: &rate), rate > 0 else { return nil }
        return rate
    }

    func startRendering(on device: AudioObjectID, renderer: OpaquePointer) throws -> AudioDeviceIOProcID {
        var proc: AudioDeviceIOProcID?
        try check(
            AudioDeviceCreateIOProcID(device, EQTapRenderer_IOProc, UnsafeMutableRawPointer(renderer), &proc),
            "set up its sound")
        guard let proc else {
            throw EqualizerTapError(step: "set up its sound", status: kAudioHardwareUnspecifiedError)
        }
        do {
            try check(EQTapRenderer_UseOnlyLastInputStream(device, proc), "leave the output's inputs off")
            try check(AudioDeviceStart(device, proc), "start its sound")
        } catch {
            log(AudioDeviceDestroyIOProcID(device, proc), "remove its sound")
            throw error
        }
        return proc
    }

    func stopRendering(on device: AudioObjectID, proc: AudioDeviceIOProcID) {
        log(AudioDeviceStop(device, proc), "stop its sound")
        log(AudioDeviceDestroyIOProcID(device, proc), "remove its sound")
    }

    func observeChanges(_ changed: @escaping () -> Void, serviceRestarted: @escaping () -> Void) {
        stopObservingChanges()
        for selector in [
            kAudioHardwarePropertyProcessObjectList, kAudioHardwarePropertyDefaultOutputDevice,
            kAudioHardwarePropertyServiceRestarted,
        ] {
            var address = Self.address(selector)
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                switch selector {
                case kAudioHardwarePropertyServiceRestarted:
                    // AudioHardware.h asks to add every listener again after a restart, but these
                    // three on the system object survive it (checked on macOS 26.6 and 27.0), and
                    // adding them again makes every later notice arrive twice. The output's rate
                    // listener is on a device ID that went with the old service, so that one moves.
                    self?.watchOutputRate(changed, quietly: true)
                    serviceRestarted()
                case kAudioHardwarePropertyDefaultOutputDevice:
                    self?.watchOutputRate(changed)
                    changed()
                default:
                    changed()
                }
            }
            if AudioObjectAddPropertyListenerBlock(system, &address, DispatchQueue.main, block) == noErr {
                listeners.append((address, block))
            }
        }
        watchOutputRate(changed)
    }

    func stopObservingChanges() {
        for (address, block) in listeners {
            var address = address
            log(
                AudioObjectRemovePropertyListenerBlock(system, &address, DispatchQueue.main, block),
                "stop watching Wax's sound")
        }
        listeners = []
        stopWatchingOutputRate()
    }

    /// Watches the current default output's sample rate, so a rate changed in Audio MIDI Setup
    /// gets filters designed for it.
    private func watchOutputRate(_ changed: @escaping () -> Void, quietly: Bool = false) {
        stopWatchingOutputRate(quietly: quietly)
        var device = AudioObjectID(kAudioObjectUnknown)
        guard read(system, kAudioHardwarePropertyDefaultOutputDevice, into: &device), device != kAudioObjectUnknown
        else { return }
        var address = Self.address(kAudioDevicePropertyNominalSampleRate)
        let block: AudioObjectPropertyListenerBlock = { _, _ in changed() }
        if AudioObjectAddPropertyListenerBlock(device, &address, DispatchQueue.main, block) == noErr {
            rateListener = (device, block)
        }
    }

    /// `quietly`: after the sound service restarted the old device may be gone, and failing to
    /// stop watching it is expected.
    private func stopWatchingOutputRate(quietly: Bool = false) {
        guard let (device, block) = rateListener else { return }
        var address = Self.address(kAudioDevicePropertyNominalSampleRate)
        let status = AudioObjectRemovePropertyListenerBlock(device, &address, DispatchQueue.main, block)
        if !quietly { log(status, "stop watching the output's sample rate") }
        rateListener = nil
    }

    // MARK: - Helpers

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, into value: inout T) -> Bool
    {
        var address = Self.address(selector)
        var size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) == noErr
        }
    }

    func renderedCycles(of renderer: OpaquePointer) -> UInt64 {
        EQTapRenderer_RenderedCycles(renderer)
    }

    private func objectList(_ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var address = Self.address(selector)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &objects) == noErr else { return [] }
        return Array(objects.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private func check(_ status: OSStatus, _ step: String) throws {
        guard status != noErr else { return }
        throw EqualizerTapError(step: step, status: status)
    }

    private func log(_ status: OSStatus, _ step: String) {
        guard status != noErr else { return }
        SpotiglassLog.error(.playback, "The equalizer could not \(step) (OSStatus \(status))")
    }
}
