import CoreAudio
import Dispatch

@MainActor
extension PlaybackSessionViewModel {
    func installAudioHardwareDevicesListener() {
        guard readsMacAudioHardware else { return }
        removeAudioHardwareDevicesListenerForTeardown()
        let listener = CoreAudioPropertyListener(
            object: AudioObjectID(kAudioObjectSystemObject), selector: kAudioHardwarePropertyDevices, queue: .main
        ) { [weak self] in
            Task { @MainActor in
                self?.refreshMacAudioOutputDevices()
            }
        }
        Self.logListenerStatus(
            listener.status,
            "Could not watch the Mac's output devices",
            consequence: "; the output list won't update when one is plugged in"
        )
        if listener.status == noErr { hardwareDevicesListener = listener }
    }

    /// Core Audio's listener calls return a status that used to be dropped (#602).
    nonisolated static func logListenerStatus(_ status: OSStatus, _ failure: String, consequence: String = "") {
        guard status != noErr else { return }
        SpotiglassLog.error(.playback, "\(failure) (OSStatus \(status))\(consequence)")
    }

    func refreshMacAudioOutputDevices() {
        guard readsMacAudioHardware else { return }
        macAudioOutputDevices = MacAudioOutputHardware.enumerateOutputDevices()
        systemDefaultOutputDeviceID = MacAudioOutputHardware.defaultOutputDeviceID()
    }

    /// Makes the pick the Mac's output. The equalizer follows it by itself (#1223).
    func setSystemDefaultOutputDevice(
        _ audioDeviceID: AudioDeviceID,
        setDefault: (AudioDeviceID) -> OSStatus = MacAudioOutputHardware.setDefaultOutputDevice
    ) {
        let status = setDefault(audioDeviceID)
        if status != noErr {
            // Usually the device went away after the menu was built: the refreshed list drops it.
            SpotiglassLog.error(
                .playback,
                "Choosing Mac output device \(audioDeviceID) failed (OSStatus \(status)); the output stays as it was and the list is refreshed"
            )
        }
        refreshMacAudioOutputDevices()
        refreshTrayOutputSymbol()
    }

    /// The Mac's output changed here or elsewhere (Control Center, another app).
    func handleMacAudioOutputChange() {
        refreshTrayOutputSymbol()
        refreshMacAudioOutputDevices()
    }

    func refreshTrayOutputSymbol() {
        let localID = deviceID
        let active = latestPlayerSnapshot?.activeDevice

        if let localID, let active, active.deviceID == localID {
            trayOutputSymbolName = PlaybackOutputSFResolver.symbolName(
                deviceName: macAudioOutput.currentOutputDisplayName,
                spotifyDeviceType: "computer"
            )
            return
        }

        if let active {
            trayOutputSymbolName = PlaybackOutputSFResolver.symbolName(
                deviceName: active.name,
                spotifyDeviceType: active.type
            )
            return
        }

        if localID != nil {
            trayOutputSymbolName = PlaybackOutputSFResolver.symbolName(
                deviceName: macAudioOutput.currentOutputDisplayName,
                spotifyDeviceType: "computer"
            )
            return
        }

        trayOutputSymbolName = "headphones"
    }

    nonisolated func removeAudioHardwareDevicesListenerForTeardown() {
        guard let listener = hardwareDevicesListener else { return }
        hardwareDevicesListener = nil
        Self.logListenerStatus(listener.remove(), "Could not stop watching the Mac's output devices")
    }
}
