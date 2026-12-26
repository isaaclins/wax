import AppKit
import XCTest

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
