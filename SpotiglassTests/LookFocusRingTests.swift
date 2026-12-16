import AppKit
import SwiftUI
import XCTest

@testable import Spotiglass

/// With a look of your own, the keyboard focus ring of the app's own controls (the equalizer's
/// band faders, Edit Look's handles) takes the look's accent instead of macOS blue (#1220). These
/// put a focusable control into a real window, give it the keyboard the way a Tab or a click does,
/// and read back what the window draws around it.
@MainActor
final class LookFocusRingTests: XCTestCase {
    private let sunset = AppLook(colors: [LookColor(hue: 0.11, reach: 0.75), LookColor(hue: 0.92, reach: 0.6)])

    @MainActor
    private final class Model: ObservableObject {
        @Published var look: AppLook?
        @Published var focused = 0
        @Published var appearsActive = true
        /// Painted in the window's top left corner, to compare the ring with what the same color
        /// looks like drawn over the same black.
        @Published var reference: NSColor = .clear
    }

    /// Two faders side by side, as the equalizer's bands sit; `model.focused` picks the one with the
    /// keyboard (0 is none).
    private struct Faders: View {
        @ObservedObject var model: Model

        var body: some View {
            HStack(spacing: Self.gap) {
                Fader(index: 1, model: model)
                Fader(index: 2, model: model)
            }
            .padding(Self.margin)
            .background(Color.black)
            .overlay(alignment: .topLeading) {
                Rectangle().fill(Color(nsColor: model.reference)).frame(width: Self.swatch, height: Self.swatch)
            }
            .environment(\.waxCustomLook, model.look)
            .environment(\.appearsActive, model.appearsActive)
        }

        static let width: CGFloat = 28
        static let height: CGFloat = 120
        static let gap: CGFloat = 36
        static let margin: CGFloat = 20
        static let swatch: CGFloat = 10
    }

    private struct Fader: View {
        let index: Int
        @ObservedObject var model: Model
        @FocusState private var hasKeyboard: Bool

        var body: some View {
            Color.black
                .frame(width: Faders.width, height: Faders.height)
                .focusable()
                .focused($hasKeyboard)
                .lookFocusRing(isFocused: hasKeyboard, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .onChange(of: model.focused, initial: true) { _, focused in hasKeyboard = focused == index }
        }
    }

    private var window: NSWindow?

    override func tearDown() {
        window?.orderOut(nil)
        window = nil
        super.tearDown()
    }

    private func show(_ model: Model, appearance: NSAppearance.Name) -> NSView {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 180), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        let host = NSHostingView(rootView: Faders(model: model))
        window.contentView = host
        window.orderFront(nil)
        self.window = window
        settle()
        return host
    }

    private func settle() {
        for _ in 0..<5 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    private func pixel(at point: CGPoint, in view: NSView) throws -> NSColor {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw XCTSkip("can't draw the window")
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        let color = try XCTUnwrap(rep.colorAt(x: Int(point.x * scale), y: Int(point.y * scale)))
        return try XCTUnwrap(color.usingColorSpace(.sRGB))
    }

    /// The color the window draws in the middle of the ring's left edge around fader `index`.
    private func ringPixel(of index: Int, in view: NSView) throws -> NSColor {
        let faderLeft = Faders.margin + CGFloat(index - 1) * (Faders.width + Faders.gap)
        // Halfway through the ring's width, outside the fader's frame.
        let x = faderLeft - LookFocusRing<Rectangle>.outset + LookFocusRing<Rectangle>.lineWidth / 2
        return try pixel(at: CGPoint(x: x, y: view.bounds.height / 2), in: view)
    }

    /// The reference color in the top left corner, as the window draws it over black.
    private func referencePixel(in view: NSView) throws -> NSColor {
        try pixel(at: CGPoint(x: Faders.swatch / 2, y: Faders.swatch / 2), in: view)
    }

    /// The look's accent, as see-through as the system's focus ring: what the ring should be,
    /// worked out here from the pieces rather than from the ring's own style.
    private func expectedRing(_ look: AppLook, appearsActive: Bool) -> NSColor {
        let system = NSColor.keyboardFocusIndicatorColor
        let accent = SpotiglassDesign.accentNSColor(appearsActive: appearsActive, look: look)
        return NSColor(name: nil) { appearance in
            var resolved = accent
            appearance.performAsCurrentDrawingAppearance {
                let alpha = system.usingColorSpace(.sRGB)!.alphaComponent
                resolved = accent.usingColorSpace(.sRGB)!.withAlphaComponent(alpha)
            }
            return resolved
        }
    }

    private func assertSame(_ a: NSColor, _ b: NSColor, _ message: String, line: UInt = #line) {
        let a = a.usingColorSpace(.sRGB)!
        let b = b.usingColorSpace(.sRGB)!
        let distance = max(
            abs(a.redComponent - b.redComponent), abs(a.greenComponent - b.greenComponent),
            abs(a.blueComponent - b.blueComponent))
        XCTAssertLessThan(distance, 0.04, "\(message): drew \(a), expected \(b)", line: line)
    }

    private func isBlack(_ color: NSColor) -> Bool {
        max(color.redComponent, color.greenComponent, color.blueComponent) < 0.02
    }

    func testTheFocusedFaderRingsInTheLooksAccentInLightAndDark() throws {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let model = Model()
            model.look = sunset
            model.focused = 1
            model.reference = expectedRing(sunset, appearsActive: true)
            let view = show(model, appearance: appearance)
            assertSame(
                try ringPixel(of: 1, in: view), try referencePixel(in: view),
                "\(appearance.rawValue): ring in the look's accent")
            XCTAssertTrue(isBlack(try ringPixel(of: 2, in: view)), "the fader without the keyboard has no ring")
            window?.orderOut(nil)
        }
    }

    func testTheRingIsNotTheSystemBlueWithALook() throws {
        let model = Model()
        model.look = sunset
        model.focused = 1
        let view = show(model, appearance: .darkAqua)
        let drawn = try ringPixel(of: 1, in: view)
        // macOS blue is all blue; the Sunset accent is orange.
        XCTAssertGreaterThan(drawn.redComponent, drawn.blueComponent, "ring is \(drawn), still the system blue")
    }

    func testTheRingMovesWithTheKeyboardAtOnce() throws {
        let model = Model()
        model.look = sunset
        model.focused = 1
        let view = show(model, appearance: .darkAqua)
        XCTAssertFalse(isBlack(try ringPixel(of: 1, in: view)))
        model.focused = 2
        // One pass of the run loop: the ring follows in the same update as the focus (#656).
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        XCTAssertTrue(isBlack(try ringPixel(of: 1, in: view)), "the ring left the first fader")
        XCTAssertFalse(isBlack(try ringPixel(of: 2, in: view)), "the ring is on the second fader")
    }

    func testTheRingIsGrayWhileTheWindowIsInTheBackground() throws {
        let model = Model()
        model.look = sunset
        model.focused = 1
        model.appearsActive = false
        model.reference = expectedRing(sunset, appearsActive: false)
        let view = show(model, appearance: .darkAqua)
        let drawn = try ringPixel(of: 1, in: view)
        assertSame(drawn, try referencePixel(in: view), "ring in the background window's gray")
        let spread =
            max(drawn.redComponent, drawn.greenComponent, drawn.blueComponent)
            - min(drawn.redComponent, drawn.greenComponent, drawn.blueComponent)
        XCTAssertLessThan(spread, 0.04, "the background ring is gray, not \(drawn)")
    }

    func testTheWaxLookDrawsNoRingOfItsOwn() throws {
        // With the Wax look macOS draws its own ring as before; nothing of ours is drawn on top.
        let model = Model()
        model.focused = 1
        let view = show(model, appearance: .darkAqua)
        XCTAssertTrue(isBlack(try ringPixel(of: 1, in: view)))
        XCTAssertEqual(
            SpotiglassDesign.focusRingNSColor(appearsActive: true, look: nil), .keyboardFocusIndicatorColor,
            "Edit Look's own rings keep the system's ring color with the Wax look")
    }

    func testTheRingIsAsSeeThroughAsTheSystemRing() {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
                let ring = SpotiglassDesign.focusRingNSColor(appearsActive: true, look: sunset).usingColorSpace(.sRGB)!
                let system = NSColor.keyboardFocusIndicatorColor.usingColorSpace(.sRGB)!
                XCTAssertEqual(ring.alphaComponent, system.alphaComponent, accuracy: 0.01)
            }
        }
    }
}
