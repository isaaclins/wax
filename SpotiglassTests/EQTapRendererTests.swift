import CoreAudio
import WaxEQTapRendererC
import XCTest

@testable import Spotiglass

/// The equalizer's IO callback (#1223) on the buffer layouts Core Audio hands it: the tap's stereo
/// input (interleaved, or one buffer per channel) behind the output device's own inputs, and
/// outputs with one, two or more channels.
final class EQTapRendererTests: XCTestCase {
    private var renderer: OpaquePointer!

    override func setUp() {
        super.setUp()
        renderer = EQTapRenderer_Create()
    }

    override func tearDown() {
        EQTapRenderer_Destroy(renderer)
        renderer = nil
        super.tearDown()
    }

    func testSoundPassesThroughUnchangedBeforeAnyCurveIsPublished() {
        let input = Self.ramp(frames: 64)
        XCTAssertEqual(Self.render(renderer, input: input, cycleFrames: 64), input)
    }

    func testThePreampScalesTheSoundAndANewCurveTakesEffectOnTheNextCycle() {
        publish(preampDB: -12)
        let first = Self.render(renderer, input: [Float](repeating: 0.8, count: 128), cycleFrames: 64)
        XCTAssertEqual(first[0], 0.8 * 0.2512, accuracy: 0.001)

        publish(preampDB: 0)
        let second = Self.render(renderer, input: [Float](repeating: 0.8, count: 128), cycleFrames: 64)
        XCTAssertEqual(second[0], 0.8, accuracy: 0.0001)
    }

    func testACycleLongerThanOneFilterStepIsFilteredWhole() {
        publish(preampDB: -6)
        let output = Self.render(renderer, input: [Float](repeating: 1, count: 2 * 2000), cycleFrames: 2000)
        XCTAssertEqual(output.count, 4000)
        XCTAssertTrue(output.allSatisfy { abs($0 - 0.5012) < 0.001 }, "every frame of a 2000-frame cycle")
    }

    func testTheTapIsTheLastInputWithDataAfterTheOutputDevicesOwnInputs() {
        // A headset's microphone stream comes first with its usage off (no data), then the tap.
        var tap: [Float] = [0.1, 0.2, 0.3, 0.4]
        var output = [Float](repeating: 9, count: 4)
        let input = AudioBufferList.allocate(maximumBuffers: 2)
        defer { free(input.unsafeMutablePointer) }
        tap.withUnsafeMutableBytes { tapBytes in
            output.withUnsafeMutableBytes { outBytes in
                input[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 0, mData: nil)
                input[1] = AudioBuffer(
                    mNumberChannels: 2, mDataByteSize: UInt32(tapBytes.count), mData: tapBytes.baseAddress)
                var out = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: 2, mDataByteSize: UInt32(outBytes.count), mData: outBytes.baseAddress))
                EQTapRenderer_Render(renderer, input.unsafePointer, &out)
            }
        }
        XCTAssertEqual(output, [0.1, 0.2, 0.3, 0.4])
    }

    func testATapSplitIntoOneBufferPerChannelPlaysOnASplitOutput() {
        var left: [Float] = [0.1, 0.2]
        var right: [Float] = [-0.1, -0.2]
        var outLeft = [Float](repeating: 9, count: 2)
        var outRight = [Float](repeating: 9, count: 2)
        let input = AudioBufferList.allocate(maximumBuffers: 2)
        let output = AudioBufferList.allocate(maximumBuffers: 2)
        defer {
            free(input.unsafeMutablePointer)
            free(output.unsafeMutablePointer)
        }
        left.withUnsafeMutableBytes { l in
            right.withUnsafeMutableBytes { r in
                outLeft.withUnsafeMutableBytes { ol in
                    outRight.withUnsafeMutableBytes { orr in
                        input[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 8, mData: l.baseAddress)
                        input[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 8, mData: r.baseAddress)
                        output[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 8, mData: ol.baseAddress)
                        output[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 8, mData: orr.baseAddress)
                        EQTapRenderer_Render(renderer, input.unsafePointer, output.unsafeMutablePointer)
                    }
                }
            }
        }
        XCTAssertEqual(outLeft, [0.1, 0.2])
        XCTAssertEqual(outRight, [-0.1, -0.2])
    }

    func testAMonoTapPlaysOnBothSidesAndAMonoOutputGetsTheMix() {
        // Mono tap → stereo output: the same sound on both sides.
        var mono: [Float] = [0.5, 0.25]
        var stereoOut = [Float](repeating: 9, count: 4)
        mono.withUnsafeMutableBytes { m in
            stereoOut.withUnsafeMutableBytes { o in
                var input = AudioBufferList(
                    mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: 8, mData: m.baseAddress)
                )
                var out = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: 16, mData: o.baseAddress))
                EQTapRenderer_Render(renderer, &input, &out)
            }
        }
        XCTAssertEqual(stereoOut, [0.5, 0.5, 0.25, 0.25])

        // Stereo tap → a one-channel output: left and right mixed.
        var stereo: [Float] = [0.4, 0.2, 1.0, 0.0]
        var monoOut = [Float](repeating: 9, count: 2)
        stereo.withUnsafeMutableBytes { s in
            monoOut.withUnsafeMutableBytes { o in
                var input = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: 16, mData: s.baseAddress))
                var out = AudioBufferList(
                    mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: 8, mData: o.baseAddress)
                )
                EQTapRenderer_Render(renderer, &input, &out)
            }
        }
        XCTAssertEqual(monoOut[0], 0.3, accuracy: 0.0001)
        XCTAssertEqual(monoOut[1], 0.5, accuracy: 0.0001)
    }

    func testAnOutputWithMoreChannelsGetsTheMusicOnTheFirstTwoAndSilenceOnTheRest() {
        var stereo: [Float] = [0.1, 0.2]
        var out = [Float](repeating: 9, count: 4)
        stereo.withUnsafeMutableBytes { s in
            out.withUnsafeMutableBytes { o in
                var input = AudioBufferList(
                    mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: 8, mData: s.baseAddress)
                )
                var output = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(mNumberChannels: 4, mDataByteSize: 16, mData: o.baseAddress))
                XCTAssertEqual(
                    EQTapRenderer_IOProc(
                        0, &Self.time, &input, &Self.time, &output, &Self.time, UnsafeMutableRawPointer(renderer)),
                    noErr)
            }
        }
        XCTAssertEqual(out, [0.1, 0.2, 0, 0])
    }

    func testACycleWithoutTapDataIsSilentAndStillCounts() {
        var out = [Float](repeating: 9, count: 4)
        out.withUnsafeMutableBytes { o in
            var output = AudioBufferList(
                mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: 16, mData: o.baseAddress))
            EQTapRenderer_Render(renderer, nil, &output)
            var empty = AudioBufferList(mNumberBuffers: 0, mBuffers: AudioBuffer())
            EQTapRenderer_Render(renderer, &empty, &output)
        }
        XCTAssertEqual(out, [0, 0, 0, 0])
        XCTAssertEqual(EQTapRenderer_RenderedCycles(renderer), 2)
    }

    func testOnlyTheTapsInputStreamRuns() {
        // An unknown device has no streams to switch off: Core Audio says so.
        XCTAssertNotEqual(EQTapRenderer_UseOnlyLastInputStream(AudioObjectID(kAudioObjectUnknown), nil), noErr)
        // Speakers have no inputs at all, so there is nothing to switch off.
        if let speakers = MacAudioOutputHardware.defaultOutputDeviceID(), Self.inputStreamCount(speakers) == 0 {
            XCTAssertEqual(EQTapRenderer_UseOnlyLastInputStream(speakers, nil), noErr)
        }
    }

    // MARK: - Helpers

    private static var time = AudioTimeStamp()

    private func publish(preampDB: Double) {
        let settings = EqualizerSettings(enabled: true, preamp: preampDB)
        let frame = EQCoefficientFrame.build(settings: settings, sampleRateHz: 48_000)
        frame.bands.withUnsafeBufferPointer { bands in
            EQTapRenderer_Publish(
                renderer, bands.baseAddress!, frame.preampLinear, frame.sampleRateHz, frame.enabledMask)
        }
    }

    private static func ramp(frames: Int) -> [Float] {
        (0..<(frames * 2)).map { Float($0) / Float(frames * 2) - 0.5 }
    }

    private static func inputStreamCount(_ device: AudioObjectID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size)
        return Int(size) / MemoryLayout<AudioStreamID>.size
    }

    /// Feeds interleaved stereo `input` through `renderer` in IO cycles of `cycleFrames`, the tap as
    /// one interleaved buffer and the output as one interleaved stereo buffer.
    static func render(_ renderer: OpaquePointer, input: [Float], cycleFrames: Int) -> [Float] {
        var output = [Float](repeating: 0, count: input.count)
        var source = input
        let frames = input.count / 2
        source.withUnsafeMutableBufferPointer { src in
            output.withUnsafeMutableBufferPointer { dst in
                var offset = 0
                while offset < frames {
                    let count = min(cycleFrames, frames - offset)
                    var tap = AudioBufferList(
                        mNumberBuffers: 1,
                        mBuffers: AudioBuffer(
                            mNumberChannels: 2, mDataByteSize: UInt32(count * 8),
                            mData: UnsafeMutableRawPointer(src.baseAddress! + offset * 2)))
                    var out = AudioBufferList(
                        mNumberBuffers: 1,
                        mBuffers: AudioBuffer(
                            mNumberChannels: 2, mDataByteSize: UInt32(count * 8),
                            mData: UnsafeMutableRawPointer(dst.baseAddress! + offset * 2)))
                    EQTapRenderer_Render(renderer, &tap, &out)
                    offset += count
                }
            }
        }
        return output
    }
}
