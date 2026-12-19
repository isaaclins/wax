import CoreAudio
import Foundation

/// The Mac's outputs, as removing the old equalizer device needs them.
protocol LegacyEqualizerOutputs {
    /// Every output device with its UID.
    func outputDevices() -> [(id: AudioObjectID, uid: String)]
    func defaultOutputDevice() -> AudioObjectID?
    func setDefaultOutputDevice(_ device: AudioObjectID) throws
}

/// The equalizer driver that releases before #1223 installed (`SpotiglassEQDriver.driver` in
/// /Library/Audio/Plug-Ins/HAL, put there by a root helper registered in Login Items, showing up
/// as the "Wax EQ" output). The equalizer doesn't need either any more. After the update Wax
/// removes both once by itself: it moves the Mac's sound off "Wax EQ" if it is still there, has
/// the already approved helper delete the driver, then unregisters the helper. A Mac that never
/// had the driver sees none of this.
final class LegacyEqualizerDriver: @unchecked Sendable {
    enum Outcome: Equatable {
        /// Nothing of the old equalizer is on this Mac.
        case nothingLeft
        case removed
        /// The sound couldn't leave "Wax EQ"; deleting it now could leave the Mac silent.
        case outputStuck
        /// The helper isn't approved, so the driver can't be deleted without an admin. It stays;
        /// it does nothing while no output uses it.
        case helperNotApproved
        case failed(String)
    }

    static let driverURL = URL(fileURLWithPath: "/Library/Audio/Plug-Ins/HAL/SpotiglassEQDriver.driver")
    /// The old device's UID, set by the driver.
    static let deviceUID = "com.isaaclins.spotiglass.eqdevice"
    /// Every Mac has built-in speakers or a headphone jack under this UID.
    static let builtInOutputUID = "BuiltInSpeakerDevice"

    private let fileManager: FileManager
    private let helper: LegacyEqualizerHelper
    private let outputs: LegacyEqualizerOutputs
    private let leftovers: [URL]
    /// The device the driver forwarded to, and the one the Mac played on before.
    private let forwardingTargetURL: URL
    private let previousOutputURL: URL

    init(
        fileManager: FileManager = .default,
        helper: LegacyEqualizerHelper = EqualizerPrivilegedHelperClient(),
        outputs: LegacyEqualizerOutputs = CoreAudioLegacyEqualizerOutputs(),
        forwardingTargetURL: URL = URL(fileURLWithPath: "/tmp/com.isaaclins.spotiglass.eq.target"),
        previousOutputURL: URL = LegacyEqualizerDriver.supportFile("eq-default-output.uid"),
        leftovers: [URL] = [
            URL(fileURLWithPath: "/tmp/com.isaaclins.spotiglass.eq.coeffs.v1"),
            URL(fileURLWithPath: "/tmp/com.isaaclins.spotiglass.eq.router.status"),
            EqualizerPrivilegedHelperIdentity.helperVersionURL,
        ]
    ) {
        self.fileManager = fileManager
        self.helper = helper
        self.outputs = outputs
        self.forwardingTargetURL = forwardingTargetURL
        self.previousOutputURL = previousOutputURL
        self.leftovers = leftovers
    }

    static func supportFile(_ name: String) -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Spotiglass", isDirectory: true)
            .appendingPathComponent(name, isDirectory: false)
    }

    /// Removes whatever is left. Blocks for a few seconds while the helper deletes the driver and
    /// restarts Core Audio, so it runs off the main thread.
    @discardableResult
    func removeIfPresent() -> Outcome {
        let devices = outputs.outputDevices()
        let deviceID = devices.first { $0.uid == Self.deviceUID }?.id
        let driverPresent = fileManager.fileExists(atPath: Self.driverURL.path) || deviceID != nil
        guard driverPresent || helper.isRegistered else {
            removeLeftovers()
            return .nothingLeft
        }
        if let deviceID, outputs.defaultOutputDevice() == deviceID, !moveOutput(off: deviceID, devices: devices) {
            return .outputStuck
        }
        if driverPresent {
            guard helper.isApproved else { return .helperNotApproved }
            do {
                try helper.removeDriver()
            } catch {
                SpotiglassLog.error(
                    .playback, "The old equalizer driver stays for now: \(SpotiglassLog.describe(error))")
                return .failed(SpotiglassLog.describe(error))
            }
        }
        if helper.isRegistered {
            do {
                try helper.unregister()
            } catch {
                SpotiglassLog.error(
                    .playback, "The old equalizer helper stays registered for now: \(SpotiglassLog.describe(error))")
                return .failed(SpotiglassLog.describe(error))
            }
        }
        removeLeftovers()
        return .removed
    }

    /// Back to the device the Mac played on before the equalizer, else the one the driver
    /// forwarded to, else the built-in output, else any other output.
    private func moveOutput(off deviceID: AudioObjectID, devices: [(id: AudioObjectID, uid: String)]) -> Bool {
        let saved = [previousOutputURL, forwardingTargetURL].compactMap { url in
            // try?: a missing or unreadable file just means nothing was saved there.
            (try? String(contentsOf: url, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let preferred = (saved + [Self.builtInOutputUID]).compactMap { uid in devices.first { $0.uid == uid }?.id }
        for candidate in preferred + devices.map(\.id) where candidate != deviceID {
            do {
                try outputs.setDefaultOutputDevice(candidate)
                return true
            } catch {
                SpotiglassLog.info(
                    .playback, "Moving the sound off the old equalizer device: \(SpotiglassLog.describe(error))")
            }
        }
        return false
    }

    private func removeLeftovers() {
        for url in leftovers + [forwardingTargetURL, previousOutputURL] where fileManager.fileExists(atPath: url.path) {
            do {
                try fileManager.removeItem(at: url)
            } catch {
                SpotiglassLog.info(
                    .playback,
                    "Could not delete the old equalizer's \(url.lastPathComponent): \(SpotiglassLog.describe(error))")
            }
        }
    }
}

/// ``LegacyEqualizerOutputs`` on Core Audio.
struct CoreAudioLegacyEqualizerOutputs: LegacyEqualizerOutputs {
    func outputDevices() -> [(id: AudioObjectID, uid: String)] {
        MacAudioOutputHardware.enumerateOutputDevices().compactMap { device in
            MacAudioOutputHardware.deviceUID(device.id).map { (device.id, $0) }
        }
    }

    func defaultOutputDevice() -> AudioObjectID? {
        MacAudioOutputHardware.defaultOutputDeviceID()
    }

    func setDefaultOutputDevice(_ device: AudioObjectID) throws {
        let status = MacAudioOutputHardware.setDefaultOutputDevice(device)
        guard status == noErr else { throw EqualizerTapError(step: "choose another output", status: status) }
    }
}
