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
    private(set) var listener: CoreAudioPropertyListener?
    private let callbackQueue: DispatchQueue
    /// The object whose property it follows: the Mac's audio system. Tests pass one that doesn't exist to see Core
    /// Audio refuse the listener.
    private let object: AudioObjectID
    /// The property it follows. Tests pass one only their own process can change, so the Mac's real output switching
    /// during a run can't reach them (#1253).
    private let selector: AudioObjectPropertySelector

    init(
        callbackQueue: DispatchQueue = .main,
        object: AudioObjectID = AudioObjectID(kAudioObjectSystemObject),
        selector: AudioObjectPropertySelector = kAudioHardwarePropertyDefaultOutputDevice
    ) {
        self.callbackQueue = callbackQueue
        self.object = object
        self.selector = selector
    }

    var currentOutputDisplayName: String {
        Self.copyDefaultOutputDeviceName() ?? ""
    }

    func startListening(_ onChange: @escaping () -> Void) {
        stopListening()
        let listener = CoreAudioPropertyListener(
            object: object, selector: selector, queue: callbackQueue,
            onChange: onChange)
        if listener.status != noErr {
            SpotiglassLog.error(
                .playback,
                "Could not watch the Mac's default output (OSStatus \(listener.status)); the output name won't follow a change"
            )
            return
        }
        self.listener = listener
    }

    /// No call reaches the closure once this returns.
    func stopListening() {
        guard let listener else { return }
        self.listener = nil
        let status = listener.remove()
        if status != noErr {
            SpotiglassLog.error(.playback, "Could not stop watching the Mac's default output (OSStatus \(status))")
        }
    }

    deinit {
        stopListening()
    }

    private static func copyDefaultOutputDeviceName() -> String? {
        guard let id = MacAudioOutputHardware.defaultOutputDeviceID() else { return nil }
        return MacAudioOutputHardware.copyDeviceDisplayName(deviceID: id)
    }
}
