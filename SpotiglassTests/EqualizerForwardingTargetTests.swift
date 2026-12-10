import XCTest

@testable import Spotiglass

/// Round-trip + precedence coverage for the forwarding-target UID that
/// `EqualizerHALPluginController` persists across enable→disable cycles.
/// The static decision rule and the target file I/O are tested directly so
/// the test process doesn't need a loaded `Spotiglass EQ` HAL device.
final class EqualizerForwardingTargetTests: XCTestCase {
    /// A file of this test's own: the real one in /tmp is shared with other test runs and a running Wax (#1149).
    private var forwardingTargetURL: URL!

    override func setUp() {
        super.setUp()
        forwardingTargetURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("spotiglass-eq-target-\(UUID().uuidString)")
    }

    override func tearDown() {
        EqualizerHALPluginController.clearForwardingTarget(at: forwardingTargetURL)
        super.tearDown()
    }

    // MARK: - Precedence

    func testResolvePrefersExplicitlyPersistedPick() {
        let resolved = EqualizerHALPluginController.resolveForwardingTargetUID(
            preferred: "AirPodsMaxUID",
            previousUID: "BuiltInSpeakerDevice"
        )
        XCTAssertEqual(resolved, "AirPodsMaxUID")
    }

    func testResolveFallsBackToPreviousDefaultWhenNoPick() {
        let resolved = EqualizerHALPluginController.resolveForwardingTargetUID(
            preferred: nil,
            previousUID: "ExternalUSBDevice"
        )
        XCTAssertEqual(resolved, "ExternalUSBDevice")
    }

    func testResolveTreatsEmptyPreferredAsNoPick() {
        let resolved = EqualizerHALPluginController.resolveForwardingTargetUID(
            preferred: "",
            previousUID: "ExternalUSBDevice"
        )
        XCTAssertEqual(resolved, "ExternalUSBDevice")
    }

    func testResolveFallsBackToBuiltInSpeakerWhenNeitherSet() {
        let resolved = EqualizerHALPluginController.resolveForwardingTargetUID(
            preferred: nil,
            previousUID: nil
        )
        XCTAssertEqual(resolved, EqualizerHALPluginController.fallbackForwardingUID)
    }

    // MARK: - File round-trip

    func testWritingTargetUIDPersistsItToDisk() {
        EqualizerHALPluginController.writeForwardingTarget(uid: "AirPodsMaxUID", to: forwardingTargetURL)
        let controller = EqualizerHALPluginController(forwardingTargetURL: forwardingTargetURL)
        XCTAssertEqual(controller.currentForwardingTargetUID(), "AirPodsMaxUID")
    }

    func testClearForwardingTargetRemovesIt() {
        EqualizerHALPluginController.writeForwardingTarget(uid: "AirPodsMaxUID", to: forwardingTargetURL)
        EqualizerHALPluginController.clearForwardingTarget(at: forwardingTargetURL)
        let controller = EqualizerHALPluginController(forwardingTargetURL: forwardingTargetURL)
        XCTAssertNil(controller.currentForwardingTargetUID())
    }

    func testDisableEnableRoundTripPreservesSavedPick() {
        // Simulates the lifecycle: user picks UID → disable() clears the
        // file → re-enable() with the persisted UID rewrites it. We exercise
        // the steps directly (no real device required) to confirm the saved
        // pick is what ends up on disk.
        let savedUID = "AirPodsMaxUID"
        EqualizerHALPluginController.writeForwardingTarget(uid: savedUID, to: forwardingTargetURL)
        EqualizerHALPluginController.clearForwardingTarget(at: forwardingTargetURL)
        let recomputed = EqualizerHALPluginController.resolveForwardingTargetUID(
            preferred: savedUID,
            previousUID: nil
        )
        EqualizerHALPluginController.writeForwardingTarget(uid: recomputed, to: forwardingTargetURL)
        let controller = EqualizerHALPluginController(forwardingTargetURL: forwardingTargetURL)
        XCTAssertEqual(controller.currentForwardingTargetUID(), savedUID)
    }
}
