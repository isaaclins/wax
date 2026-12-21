import CoreAudio
import XCTest

@testable import Spotiglass

/// The player's output name follows the Mac's default output, changed here or in Control Center.
final class MacDefaultAudioOutputNameProviderTests: XCTestCase {
    func testItNamesTheCurrentOutputAndPassesOnAChange() {
        let callbackQueue = DispatchQueue(label: "wax-default-output-test")
        let provider = MacDefaultAudioOutputNameProvider(callbackQueue: callbackQueue)
        let change = expectation(description: "default output change")
        defer { provider.stopListening() }

        if let id = MacAudioOutputHardware.defaultOutputDeviceID() {
            XCTAssertEqual(
                provider.currentOutputDisplayName, MacAudioOutputHardware.copyDeviceDisplayName(deviceID: id))
        }

        provider.startListening { change.fulfill() }
        guard let listener = provider.listenerBlock else {
            return XCTFail("the provider should retain its Core Audio listener")
        }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        withUnsafePointer(to: &address) { listener(1, $0) }

        wait(for: [change], timeout: mustHappenTimeout)
        provider.stopListening()
        XCTAssertNil(provider.listenerBlock)
    }
}
