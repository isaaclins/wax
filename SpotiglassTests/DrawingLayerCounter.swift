import AppKit
import SwiftUI
import XCTest

@testable import Spotiglass

/// Counts how often each of SwiftUI's drawing layers in a window draws in quick succession (#993).
/// A layer that waited longer starts over: the times beside the progress bar, drawn once a second,
/// never add up to something that moves.
@MainActor
final class DrawingLayerCounter {
    private typealias Display = @convention(c) (CALayer, Selector) -> Void

    private(set) var counts: [ObjectIdentifier: Int] = [:]
    var most: Int { counts.values.max() ?? 0 }

    private var lastDrawn: [ObjectIdentifier: Double] = [:]
    private weak var window: NSWindow?
    private var end = Double.infinity
    private let method: Method
    private let original: IMP

    init(window: NSWindow) throws {
        let display = #selector(CALayer.display)
        guard let layer = NSClassFromString("RBLayer"), let method = class_getInstanceMethod(layer, display) else {
            throw XCTSkip("this macOS draws SwiftUI some other way")
        }
        self.window = window
        self.method = method
        original = method_getImplementation(method)
        let draw = unsafeBitCast(original, to: Display.self)
        let counting: @convention(block) (CALayer) -> Void = { [weak self] layer in
            draw(layer, display)
            guard Thread.isMainThread else { return }
            MainActor.assumeIsolated { self?.count(layer) }
        }
        method_setImplementation(method, imp_implementationWithBlock(counting))
    }

    func stop() {
        method_setImplementation(method, original)
    }

    func start(until end: Double) {
        counts = [:]
        lastDrawn = [:]
        self.end = end
    }

    /// A symbol's own effect, which is drawn on every refresh, shows that the counter counts.
    static func assertItSeesSomethingThatMoves() throws {
        let effect = Image(systemName: LyricsPopOutWaveform.symbol)
            .symbolEffect(.variableColor.iterative, isActive: true)
            .environment(\._accessibilityReduceMotion, false)
        let window = try XCTUnwrap(ViewTestHost.host(effect, size: CGSize(width: 40, height: 40)).view.window)
        let drawing = try DrawingLayerCounter(window: window)
        defer {
            drawing.stop()
            window.orderOut(nil)
        }
        XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { drawing.most > 5 }), "the counter saw nothing drawn")
    }

    private func count(_ layer: CALayer) {
        let now = CACurrentMediaTime()
        guard now < end else { return }
        var above: CALayer? = layer
        while let current = above {
            if let view = current.delegate as? NSView {
                if view.window === window {
                    let id = ObjectIdentifier(layer)
                    counts[id] = now - lastDrawn[id, default: 0] < 0.5 ? counts[id, default: 0] + 1 : 1
                    lastDrawn[id] = now
                }
                return
            }
            above = current.superlayer
        }
    }
}
