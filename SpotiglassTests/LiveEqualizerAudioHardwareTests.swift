import CoreAudio
import WaxEQTapRendererC
import XCTest

@testable import Spotiglass

/// The equalizer's Core Audio calls on this Mac's real audio system, short of a tap: making a tap
/// is what makes macOS ask its question, which a test host must never show.
final class LiveEqualizerAudioHardwareTests: XCTestCase {
    func testItListsTheMacsSoundProcessesAndWhoIsResponsibleForThem() {
        let hardware = LiveEqualizerAudioHardware()
        for process in hardware.processes() {
            XCTAssertNotEqual(process.object, AudioObjectID(kAudioObjectUnknown))
        }
        let pid = ProcessInfo.processInfo.processIdentifier
        XCTAssertGreaterThan(hardware.responsiblePID(for: pid), 0)
    }

    func testThePrivateOutputDeviceRendersOnTheMacsCurrentOutput() throws {
        let hardware = LiveEqualizerAudioHardware()
        guard let output = hardware.defaultOutputDeviceUID() else { throw XCTSkip("no output device") }
        // The equalizer's device without a tap: the renderer plays silence.
        let device = try hardware.createAggregateDevice([
            kAudioAggregateDeviceNameKey: "Wax Equalizer test",
            kAudioAggregateDeviceUIDKey: "com.isaaclins.spotiglass.equalizer.test.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceMainSubDeviceKey: output,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: output]],
        ])
        defer { hardware.destroyAggregateDevice(device) }
        XCTAssertGreaterThan(hardware.nominalSampleRate(of: device) ?? 0, 0)

        let renderer = EQTapRenderer_Create()
        defer { EQTapRenderer_Destroy(renderer) }
        let proc = try hardware.startRendering(on: device, renderer: renderer)
        let deadline = Date().addingTimeInterval(2)
        while EQTapRenderer_RenderedCycles(renderer) == 0, Date() < deadline {
            RunLoop.current.run(until: Date() + 0.01)
        }
        hardware.stopRendering(on: device, proc: proc)
        XCTAssertGreaterThan(EQTapRenderer_RenderedCycles(renderer), 0, "Core Audio called the renderer")
    }

    func testItFindsItsOwnPrivateDeviceByUIDAndNothingForAnUnknownUID() throws {
        // After a sound service restart Wax looks up what it made by UID instead of by old IDs.
        let hardware = LiveEqualizerAudioHardware()
        guard let output = hardware.defaultOutputDeviceUID() else { throw XCTSkip("no output device") }
        let uid = "com.isaaclins.spotiglass.equalizer.test.\(UUID().uuidString)"
        // Core Audio finds a new device by UID only once it has published it, a moment after making
        // it (about 10 ms on macOS 26, at once on 27). Its device-list notice says when that is.
        let found = expectation(description: "the device is found by its UID")
        found.assertForOverFulfill = false
        let queue = DispatchQueue(label: "LiveEqualizerAudioHardwareTests.devices")
        var made = AudioObjectID(kAudioObjectUnknown)
        let lookUp = {
            if made != kAudioObjectUnknown, hardware.aggregateDevice(withUID: uid) == made { found.fulfill() }
        }
        let devices = CoreAudioPropertyListener(
            object: AudioObjectID(kAudioObjectSystemObject), selector: kAudioHardwarePropertyDevices, queue: queue,
            onChange: lookUp)
        defer { devices.remove() }
        XCTAssertEqual(devices.status, noErr)
        let device = try hardware.createAggregateDevice([
            kAudioAggregateDeviceNameKey: "Wax Equalizer test",
            kAudioAggregateDeviceUIDKey: uid,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceMainSubDeviceKey: output,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: output]],
        ])
        defer { hardware.destroyAggregateDevice(device) }
        queue.sync {
            made = device
            lookUp()
        }
        wait(for: [found], timeout: 10)
        XCTAssertNil(hardware.aggregateDevice(withUID: "com.isaaclins.spotiglass.equalizer.test.\(UUID().uuidString)"))
        XCTAssertNil(hardware.tap(withUID: UUID().uuidString))
    }

    func testFailuresCarryTheStepAndTheStatus() {
        let hardware = LiveEqualizerAudioHardware()
        let unknown = AudioObjectID(kAudioObjectUnknown)
        XCTAssertThrowsError(try hardware.updateTap(unknown, to: CATapDescription(stereoMixdownOfProcesses: []))) {
            XCTAssertEqual(($0 as? EqualizerTapError)?.step, "change the tapped processes")
        }
        XCTAssertThrowsError(try hardware.createAggregateDevice([:]))
        XCTAssertThrowsError(try hardware.startRendering(on: unknown, renderer: EQTapRenderer_Create()))
        XCTAssertNil(hardware.nominalSampleRate(of: unknown))
        // Removing what isn't there is logged, not thrown.
        hardware.destroyTap(unknown)
        hardware.destroyAggregateDevice(unknown)
    }

    func testWatchingStartsAndStops() {
        let hardware = LiveEqualizerAudioHardware()
        hardware.observeChanges({}, serviceRestarted: {})
        hardware.observeChanges({}, serviceRestarted: {})
        hardware.stopObservingChanges()
        hardware.stopObservingChanges()
    }
}

/// macOS's permission answer through TCC, with TCC's functions swapped for the test's own.
final class SystemAudioCapturePermissionTests: XCTestCase {
    func testTCCsAnswersMapToAllowedDeniedAndNotAsked() {
        XCTAssertEqual(SystemAudioCapturePermission.access(preflightResult: 0), .allowed)
        XCTAssertEqual(SystemAudioCapturePermission.access(preflightResult: 1), .denied)
        XCTAssertEqual(SystemAudioCapturePermission.access(preflightResult: 2), .notAsked)
    }

    func testItAsksTCCAndPassesTheAnswerOn() {
        let preflight: SystemAudioCapturePermission.Preflight = { _, _ in 1 }
        let request: SystemAudioCapturePermission.Request = { service, _, answered in
            answered(service as String == "kTCCServiceAudioCapture")
        }
        let permission = SystemAudioCapturePermission(lookUp: { name in
            switch name {
            case "TCCAccessPreflight": unsafeBitCast(preflight, to: UnsafeMutableRawPointer.self)
            case "TCCAccessRequest": unsafeBitCast(request, to: UnsafeMutableRawPointer.self)
            default: nil
            }
        })
        XCTAssertEqual(permission.access(), .denied)
        let answered = expectation(description: "answered")
        permission.request { granted in
            XCTAssertTrue(granted)
            answered.fulfill()
        }
        wait(for: [answered], timeout: 1)
    }

    func testWithoutTCCsFunctionsItReadsAsNotAllowedSoNoTapCanPlaySilence() {
        let permission = SystemAudioCapturePermission(lookUp: { _ in nil })
        XCTAssertEqual(permission.access(), .denied)
        let answered = expectation(description: "answered")
        permission.request { granted in
            XCTAssertFalse(granted)
            answered.fulfill()
        }
        wait(for: [answered], timeout: 1)
    }

    func testTheButtonOpensSystemAudioRecordingInPrivacyAndSecurity() {
        final class Opened: @unchecked Sendable { var urls: [URL] = [] }
        let opened = Opened()
        SystemAudioCapturePermission(open: { opened.urls.append($0) }).openSystemSettings()
        XCTAssertEqual(
            opened.urls.map(\.absoluteString),
            ["x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture"])
    }

    func testTheRealAnswerCanBeRead() {
        // Reading never asks; whatever this test host's answer is, it is one of the three.
        _ = SystemAudioCapturePermission().access()
    }
}
