import CoreAudio
import XCTest

@testable import Spotiglass

/// The player's output name follows the Mac's default output, changed here or in Control Center.
///
/// The change tests follow this process's own input mute instead of the default output: the old test's listener on the
/// real default output was still called after `stopListening()` when the Mac's output changed later in the run, and its
/// over-fulfilled expectation killed the whole test run (#1253). Nothing outside the test process can change its input
/// mute, and every call is counted instead of fulfilling an expectation.
final class MacDefaultAudioOutputNameProviderTests: XCTestCase {
    private let system = AudioObjectID(kAudioObjectSystemObject)
    private let mute = kAudioHardwarePropertyProcessInputMute
    private var originalMute: UInt32 = 0

    override func setUp() {
        super.setUp()
        originalMute = readMute()
    }

    override func tearDown() {
        setMute(originalMute)
        super.tearDown()
    }

    private func readMute() -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: mute, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        XCTAssertEqual(AudioObjectGetPropertyData(system, &address, 0, nil, &size, &value), noErr)
        return value
    }

    private func setMute(_ value: UInt32) {
        var address = AudioObjectPropertyAddress(
            mSelector: mute, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value = value
        XCTAssertEqual(
            AudioObjectSetPropertyData(system, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value), noErr)
    }

    /// Changes the watched property once, for real, and waits until `sentinel`, a listener on it added for this
    /// purpose, has heard it. Core Audio notifies every listener of a change together, so any other listener still on
    /// would have been called by then; `queue` is drained after it.
    private func changeAndWaitForCoreAudio(queue: DispatchQueue) {
        let heard = expectation(description: "the sentinel heard the change")
        heard.assertForOverFulfill = false
        let sentinel = CoreAudioPropertyListener(object: system, selector: mute, queue: queue) { heard.fulfill() }
        XCTAssertEqual(sentinel.status, noErr)
        toggleMute()
        wait(for: [heard], timeout: mustHappenTimeout)
        sentinel.remove()
        queue.sync {}
    }

    private func toggleMute() {
        setMute(readMute() == 0 ? 1 : 0)
    }

    /// A counter whose `heard` waits for the count to reach a number, without failing when it goes past it: a call
    /// too many shows up in the count, never as a crash.
    private final class Calls {
        private let lock = NSLock()
        private var count = 0
        private var waiters: [(Int, XCTestExpectation)] = []

        var value: Int { lock.withLock { count } }

        func record() {
            let ready = lock.withLock {
                count += 1
                let ready = waiters.filter { count >= $0.0 }.map(\.1)
                waiters.removeAll { count >= $0.0 }
                return ready
            }
            for expectation in ready { expectation.fulfill() }
        }

        func reaching(_ target: Int, in test: XCTestCase) -> XCTestExpectation {
            let reached = test.expectation(description: "\(target) calls")
            let now = lock.withLock {
                if count >= target { return true }
                waiters.append((target, reached))
                return false
            }
            if now { reached.fulfill() }
            return reached
        }
    }

    func testItNamesTheCurrentOutput() {
        let provider = MacDefaultAudioOutputNameProvider()
        if let id = MacAudioOutputHardware.defaultOutputDeviceID() {
            XCTAssertEqual(
                provider.currentOutputDisplayName, MacAudioOutputHardware.copyDeviceDisplayName(deviceID: id))
        }
    }

    func testItPassesOnAChange() {
        let queue = DispatchQueue(label: "wax-default-output-test")
        let provider = MacDefaultAudioOutputNameProvider(callbackQueue: queue, selector: mute)
        let calls = Calls()
        provider.startListening { calls.record() }
        defer { provider.stopListening() }

        let heard = calls.reaching(1, in: self)
        toggleMute()
        wait(for: [heard], timeout: mustHappenTimeout)

        let again = calls.reaching(2, in: self)
        toggleMute()
        wait(for: [again], timeout: mustHappenTimeout)
        queue.sync {}
        XCTAssertEqual(calls.value, 2, "one call per change")
    }

    /// The crash in #1253: Core Audio kept calling the listener after `stopListening()` reported a clean removal.
    func testNoCallReachesTheClosureAfterStopListening() {
        let queue = DispatchQueue(label: "wax-default-output-test")
        let provider = MacDefaultAudioOutputNameProvider(callbackQueue: queue, selector: mute)
        let calls = Calls()
        provider.startListening { calls.record() }
        let heard = calls.reaching(1, in: self)
        toggleMute()
        wait(for: [heard], timeout: mustHappenTimeout)

        provider.stopListening()
        XCTAssertNil(provider.listener)
        changeAndWaitForCoreAudio(queue: queue)
        changeAndWaitForCoreAudio(queue: queue)

        XCTAssertEqual(calls.value, 1, "no change may reach the closure after stopListening()")
    }

    /// Starting again drops the earlier listener: only the new closure hears a change.
    func testStartingAgainSilencesTheEarlierListener() {
        let queue = DispatchQueue(label: "wax-default-output-test")
        let provider = MacDefaultAudioOutputNameProvider(callbackQueue: queue, selector: mute)
        let first = Calls()
        let second = Calls()
        provider.startListening { first.record() }
        provider.startListening { second.record() }
        defer { provider.stopListening() }

        let heard = second.reaching(1, in: self)
        toggleMute()
        wait(for: [heard], timeout: mustHappenTimeout)
        queue.sync {}

        XCTAssertEqual(first.value, 0)
        XCTAssertEqual(second.value, 1)
    }

    /// A notification Core Audio sent just before the removal, still waiting on the queue, is dropped too.
    func testANotificationStillQueuedWhenItIsRemovedIsDropped() {
        let queue = DispatchQueue(label: "wax-default-output-test")
        let calls = Calls()
        let listener = CoreAudioPropertyListener(object: system, selector: mute, queue: queue) { calls.record() }
        XCTAssertEqual(listener.status, noErr)

        queue.suspend()
        listener.simulateNotification()
        XCTAssertEqual(listener.remove(), noErr)
        queue.resume()
        queue.sync {}

        XCTAssertEqual(calls.value, 0)
        XCTAssertEqual(listener.remove(), noErr, "removing twice does nothing")
    }

    /// A listener that goes away with its owner stops too: the app's listeners live in objects that come and go.
    func testAListenerThatIsReleasedStops() {
        let queue = DispatchQueue(label: "wax-default-output-test")
        let calls = Calls()
        var listener: CoreAudioPropertyListener? = CoreAudioPropertyListener(
            object: system, selector: mute, queue: queue
        ) { calls.record() }
        XCTAssertEqual(listener?.status, noErr)
        listener = nil

        changeAndWaitForCoreAudio(queue: queue)

        XCTAssertEqual(calls.value, 0)
    }
}
