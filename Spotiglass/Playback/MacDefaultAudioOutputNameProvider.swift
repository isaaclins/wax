import AudioToolbox
import CoreAudio
import Foundation

protocol MacDefaultAudioOutputProviding: AnyObject {
    var currentOutputDisplayName: String { get }
    func startListening(_ onChange: @escaping () -> Void)
    func stopListening()
}

/// No output to name or to follow, for a session that doesn't read the Mac's own outputs
/// (``PlaybackSessionViewModel/readsMacAudioHardware``).
final class NoMacAudioOutput: MacDefaultAudioOutputProviding {
    var currentOutputDisplayName: String { "" }
    func startListening(_ onChange: @escaping () -> Void) {}
    func stopListening() {}
}

/// Reads the system default **output** device name and notifies when it changes (e.g. Control Center output switch).
final class MacDefaultAudioOutputNameProvider: MacDefaultAudioOutputProviding {
    private(set) var listenerBlock: AudioObjectPropertyListenerBlock?
    private let callbackQueue: DispatchQueue

    init(callbackQueue: DispatchQueue = .main) {
        self.callbackQueue = callbackQueue
    }

    var currentOutputDisplayName: String {
        Self.copyDefaultOutputDeviceName() ?? ""
    }

    func startListening(_ onChange: @escaping () -> Void) {
        stopListening()
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let listener: AudioObjectPropertyListenerBlock = { [callbackQueue] _, _ in
            callbackQueue.async {
                onChange()
            }
        }
        listenerBlock = listener
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        let status = AudioObjectAddPropertyListenerBlock(systemObject, &address, callbackQueue, listener)
        if status != noErr {
            SpotiglassLog.error(
                .playback,
                "Could not watch the Mac's default output (OSStatus \(status)); the output name won't follow a change"
            )
        }
    }

    func stopListening() {
        guard let listenerBlock else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        let status = AudioObjectRemovePropertyListenerBlock(systemObject, &address, callbackQueue, listenerBlock)
        if status != noErr {
            SpotiglassLog.error(.playback, "Could not stop watching the Mac's default output (OSStatus \(status))")
        }
        self.listenerBlock = nil
    }

    deinit {
        stopListening()
    }

    private static func copyDefaultOutputDeviceName() -> String? {
        guard let id = MacAudioOutputHardware.defaultOutputDeviceID() else { return nil }
        return MacAudioOutputHardware.copyDeviceDisplayName(deviceID: id)
    }
}
