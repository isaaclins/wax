import CoreAudio
import XCTest

@testable import Spotiglass

/// Updating from a release that installed the equalizer driver removes the driver and its helper
/// once, without asking (#1223), and never leaves the Mac's sound on a device that is going away.
final class LegacyEqualizerDriverTests: XCTestCase {
    private var directory: URL!
    private var helper: FakeLegacyHelper!
    private var outputs: FakeLegacyOutputs!

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("legacy-eq-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        helper = FakeLegacyHelper()
        outputs = FakeLegacyOutputs()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        try super.tearDownWithError()
    }

    private func file(_ name: String, _ contents: String = "x") -> URL {
        let url = directory.appendingPathComponent(name)
        FileManager.default.createFile(atPath: url.path, contents: Data(contents.utf8))
        return url
    }

    private func makeDriver(previous: URL? = nil, target: URL? = nil, leftovers: [URL] = []) -> LegacyEqualizerDriver {
        LegacyEqualizerDriver(
            helper: helper,
            outputs: outputs,
            forwardingTargetURL: target ?? directory.appendingPathComponent("target"),
            previousOutputURL: previous ?? directory.appendingPathComponent("previous"),
            leftovers: leftovers)
    }

    func testAMacThatNeverHadTheDriverIsLeftAlone() {
        outputs.devices = [(1, "BuiltInSpeakerDevice")]
        let stale = file("coeffs")
        XCTAssertEqual(makeDriver(leftovers: [stale]).removeIfPresent(), .nothingLeft)
        XCTAssertEqual(helper.removed + helper.unregistered, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
    }

    func testTheSoundGoesBackToTheDeviceItPlayedOnBeforeThenDriverAndHelperGo() {
        outputs.devices = [(1, "BuiltInSpeakerDevice"), (2, LegacyEqualizerDriver.deviceUID), (3, "Headphones")]
        outputs.defaultDevice = 2
        helper.registered = true
        helper.approved = true
        let previous = file("previous", "Headphones\n")
        let target = file("target", "BuiltInSpeakerDevice")
        let coeffs = file("coeffs")

        XCTAssertEqual(makeDriver(previous: previous, target: target, leftovers: [coeffs]).removeIfPresent(), .removed)
        XCTAssertEqual(outputs.defaultDevice, 3)
        XCTAssertEqual(helper.removed, 1)
        XCTAssertEqual(helper.unregistered, 1)
        for url in [previous, target, coeffs] { XCTAssertFalse(FileManager.default.fileExists(atPath: url.path)) }
    }

    func testWithNothingSavedTheBuiltInOutputOrAnyOtherTakesTheSound() {
        outputs.devices = [(2, LegacyEqualizerDriver.deviceUID), (3, "Display"), (1, "BuiltInSpeakerDevice")]
        outputs.defaultDevice = 2
        outputs.refused = [1]
        helper.registered = true
        helper.approved = true
        XCTAssertEqual(makeDriver().removeIfPresent(), .removed)
        XCTAssertEqual(outputs.defaultDevice, 3, "the built-in output refused, the display took it")
    }

    func testTheDriverStaysWhenTheSoundCanNotLeaveIt() {
        outputs.devices = [(2, LegacyEqualizerDriver.deviceUID)]
        outputs.defaultDevice = 2
        helper.registered = true
        helper.approved = true
        XCTAssertEqual(makeDriver().removeIfPresent(), .outputStuck)
        XCTAssertEqual(helper.removed, 0)
    }

    func testAnUnapprovedHelperIsNeverAskedForAnything() {
        outputs.devices = [(1, "BuiltInSpeakerDevice"), (2, LegacyEqualizerDriver.deviceUID)]
        outputs.defaultDevice = 1
        helper.registered = true
        XCTAssertEqual(makeDriver().removeIfPresent(), .helperNotApproved)
        XCTAssertEqual(helper.removed + helper.unregistered, 0)
    }

    func testAHelperWithoutADriverIsOnlyUnregistered() {
        outputs.devices = [(1, "BuiltInSpeakerDevice")]
        helper.registered = true
        XCTAssertEqual(makeDriver().removeIfPresent(), .removed)
        XCTAssertEqual(helper.removed, 0)
        XCTAssertEqual(helper.unregistered, 1)
    }

    func testAFailureIsReportedAndTriedAgainNextLaunch() {
        outputs.devices = [(1, "BuiltInSpeakerDevice"), (2, LegacyEqualizerDriver.deviceUID)]
        helper.registered = true
        helper.approved = true
        helper.fails = true
        guard case .failed = makeDriver().removeIfPresent() else { return XCTFail("expected a failure") }
        helper.fails = false
        XCTAssertEqual(makeDriver().removeIfPresent(), .removed)

        helper.registered = true
        helper.unregisterFails = true
        outputs.devices = [(1, "BuiltInSpeakerDevice")]
        guard case .failed = makeDriver().removeIfPresent() else { return XCTFail("expected a failure") }
    }

    func testTheRealOutputsCanBeRead() {
        let outputs = CoreAudioLegacyEqualizerOutputs()
        let devices = outputs.outputDevices()
        if let current = outputs.defaultOutputDevice() {
            XCTAssertTrue(devices.contains { $0.id == current })
        }
    }
}

private final class FakeLegacyHelper: LegacyEqualizerHelper {
    var registered = false
    var approved = false
    var fails = false
    var unregisterFails = false
    var removed = 0
    var unregistered = 0

    var isRegistered: Bool { registered }
    var isApproved: Bool { approved }

    func removeDriver() throws {
        if fails { throw EqualizerDriverInstallError.helperUnavailable(message: "test") }
        removed += 1
    }

    func unregister() throws {
        if unregisterFails { throw EqualizerDriverInstallError.unregistrationFailed(status: 1) }
        unregistered += 1
        registered = false
        approved = false
    }
}

private final class FakeLegacyOutputs: LegacyEqualizerOutputs {
    var devices: [(id: AudioObjectID, uid: String)] = []
    var defaultDevice: AudioObjectID?
    var refused: Set<AudioObjectID> = []

    func outputDevices() -> [(id: AudioObjectID, uid: String)] { devices }
    func defaultOutputDevice() -> AudioObjectID? { defaultDevice }

    func setDefaultOutputDevice(_ device: AudioObjectID) throws {
        if refused.contains(device) { throw EqualizerTapError(step: "choose another output", status: -1) }
        defaultDevice = device
    }
}

/// On one Mac the helper's own line in the system log read "this helper is not inside an app
/// bundle (/Contents/Library/PrivilegedHelperTools/SpotiglassEQPrivilegedHelper)". launchd had
/// started it with the plist's app-relative path as its first argument and "/" as its folder,
/// and the helper took its place on disk from there, so it refused the app's request to remove
/// the old driver.
final class EqualizerPrivilegedHelperLocationTests: XCTestCase {
    func testAHelperStartedTheWayLaunchdStartsItStillFindsItsOwnFile() throws {
        let launchdArgument = "Contents/Library/PrivilegedHelperTools/SpotiglassEQPrivilegedHelper"
        let pid = try spawn("/bin/sleep", arguments: [launchdArgument, "60"], workingDirectory: "/")
        defer {
            kill(pid, SIGKILL)
            waitpid(pid, nil, 0)
        }

        // What the helper used to believe, and why it refused its own app.
        let fromArgument = URL(fileURLWithPath: launchdArgument, relativeTo: URL(fileURLWithPath: "/"))
        XCTAssertEqual(
            fromArgument.path, "/Contents/Library/PrivilegedHelperTools/SpotiglassEQPrivilegedHelper")
        XCTAssertNil(EqualizerPrivilegedHelperLocation.appBundleURL(containingHelperAt: fromArgument))

        let executable = try XCTUnwrap(EqualizerPrivilegedHelperLocation.executableURL(ofProcess: pid))
        XCTAssertEqual(executable.resolvingSymlinksInPath().path, "/bin/sleep")
    }

    func testAHelperInsideTheAppBelongsToThatApp() {
        let helper = URL(
            fileURLWithPath: "/Applications/Wax.app/Contents/Library/PrivilegedHelperTools/SpotiglassEQPrivilegedHelper"
        )
        XCTAssertEqual(
            EqualizerPrivilegedHelperLocation.appBundleURL(containingHelperAt: helper)?.path,
            "/Applications/Wax.app")
        XCTAssertNil(
            EqualizerPrivilegedHelperLocation.appBundleURL(
                containingHelperAt: URL(fileURLWithPath: "/usr/local/bin/SpotiglassEQPrivilegedHelper")))
        XCTAssertNil(EqualizerPrivilegedHelperLocation.executableURL(ofProcess: -1))
    }

    private func spawn(_ path: String, arguments: [String], workingDirectory: String) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addchdir_np(&actions, workingDirectory)

        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) }
        argv.append(nil)
        defer { for argument in argv { free(argument) } }

        var pid: pid_t = 0
        let status = posix_spawn(&pid, path, &actions, nil, argv, nil)
        guard status == 0 else { throw POSIXError(POSIXErrorCode(rawValue: status) ?? .EIO) }
        return pid
    }
}
