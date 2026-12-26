import SwiftUI

/// The waveform in the corner of the pop-out's bigger sizes. While music plays its bars light up
/// one after the other, exactly as the symbol's own effect (`.variableColor.iterative`) does it.
///
/// Core Animation moves it, outside the app. The effect drew the symbol again on every refresh of
/// the display, on the main thread, for as long as music played, and a key or a resize then waited
/// with it for one of SwiftUI's few drawing buffers (#1415, #993). The song rows' icon moved for the
/// same reason (#394).
struct LyricsPopOutWaveform: View {
    var isMoving: Bool

    static let symbol = "waveform"

    var body: some View {
        // The symbol itself, unseen, gives the size and the place.
        Self.still
            .hidden()
            .overlay { LyricsPopOutWaveformBars(isMoving: isMoving) }
    }

    /// The symbol as it looks while nothing moves.
    static var still: some View {
        Image(systemName: symbol)
            .font(.body.weight(.medium))
            .foregroundStyle(.white.opacity(0.8))
    }
}

private struct LyricsPopOutWaveformBars: NSViewRepresentable {
    var isMoving: Bool

    func makeNSView(context: Context) -> LyricsPopOutWaveformView { LyricsPopOutWaveformView() }

    func updateNSView(_ nsView: LyricsPopOutWaveformView, context: Context) { nsView.isMoving = isMoving }
}

/// The symbol's bars, each a layer with a picture drawn once; only the layers' opacity changes.
final class LyricsPopOutWaveformView: NSView {
    /// The symbol effect's timing, measured from it frame by frame.
    enum Timing {
        static let dim: Float = 0.3
        /// Starting, all bars dim together before the first one lights up.
        static let dimming: CFTimeInterval = 1.0 / 3
        /// One bar after the other lights up and dims, and the next round starts after a short rest.
        static let round: CFTimeInterval = 5.0 / 3
        static let stagger: CFTimeInterval = 0.125
        static let lightingUp: CFTimeInterval = 0.125
        static let fading: CFTimeInterval = 7.0 / 12
        static let curve = CAMediaTimingFunction(controlPoints: 1.0 / 3, 0, 2.0 / 3, 1)
    }

    static let dimmingKey = "waveform.dimming"
    static let roundsKey = "waveform.rounds"

    private(set) var bars: [CALayer] = []
    private var drawnScale: CGFloat?
    /// When the bars started to dim. Kept after a stop, whose last round still counts from it.
    private var startedAt: CFTimeInterval = 0

    var isMoving = false {
        didSet {
            guard isMoving != oldValue else { return }
            if isMoving { start() } else { finishRound() }
        }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Decoration: clicks and drags belong to what is around it.
    override func isAccessibilityElement() -> Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The pop-out keeps its views when it closes, but layers lose their animations with the window.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        drawBars()
        if isMoving { start() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        drawBars()
    }

    override func layout() {
        super.layout()
        placeBars()
    }

    // MARK: - Moving

    private func start() {
        startedAt = CACurrentMediaTime()
        // Started again within the last round of a stop, the bars dim from where they are.
        let from = bars.map { $0.presentation()?.opacity ?? 1 }
        rest(at: Timing.dim)
        for (index, bar) in bars.enumerated() {
            let dimming = CABasicAnimation(keyPath: "opacity")
            dimming.fromValue = from[index]
            dimming.toValue = Timing.dim
            dimming.duration = Timing.dimming
            dimming.beginTime = bar.convertTime(startedAt, from: nil)
            dimming.timingFunction = Timing.curve
            bar.add(dimming, forKey: Self.dimmingKey)
            bar.add(rounds(.infinity, bar: index), forKey: Self.roundsKey)
        }
    }

    /// Paused, the round under way plays to its end and then every bar is lit again. Before the first
    /// round the bars finish dimming and light up together.
    private func finishRound() {
        let playing = CACurrentMediaTime() - startedAt - Timing.dimming
        rest(at: 1)
        for (index, bar) in bars.enumerated() {
            if playing < 0 {
                let lighting = CABasicAnimation(keyPath: "opacity")
                lighting.fromValue = Timing.dim
                lighting.toValue = 1
                lighting.duration = Timing.dimming
                lighting.beginTime = bar.convertTime(startedAt + Timing.dimming, from: nil)
                lighting.timingFunction = Timing.curve
                bar.add(lighting, forKey: Self.roundsKey)
            } else {
                let count = max(1, (playing / Timing.round).rounded(.up))
                bar.add(rounds(Float(count), bar: index), forKey: Self.roundsKey)
            }
        }
    }

    /// The opacity the bars have whenever no animation runs.
    private func rest(at opacity: Float) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for bar in bars { bar.opacity = opacity }
        CATransaction.commit()
    }

    private func rounds(_ count: Float, bar index: Int) -> CAKeyframeAnimation {
        let lights = Double(index) * Timing.stagger
        let animation = CAKeyframeAnimation(keyPath: "opacity")
        animation.values = [Timing.dim, Timing.dim, 1, Timing.dim, Timing.dim]
        animation.keyTimes = [
            0, lights, lights + Timing.lightingUp, lights + Timing.lightingUp + Timing.fading, Timing.round,
        ].map { NSNumber(value: $0 / Timing.round) }
        animation.timingFunctions = Array(repeating: Timing.curve, count: 4)
        animation.duration = Timing.round
        animation.repeatCount = count
        animation.beginTime = bars[index].convertTime(startedAt + Timing.dimming, from: nil)
        return animation
    }

    // MARK: - Drawing

    /// Draws the symbol once for this display, cut into its bars.
    private func drawBars() {
        let scale = window?.backingScaleFactor ?? 2
        guard scale != drawnScale else { return }
        let images = Self.barImages(scale: scale)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if bars.count != images.count {
            for bar in bars { bar.removeFromSuperlayer() }
            bars = images.map { _ in CALayer() }
            for bar in bars { layer?.addSublayer(bar) }
        }
        for (bar, image) in zip(bars, images) {
            bar.contents = image
            bar.contentsScale = scale
        }
        CATransaction.commit()
        drawnScale = scale
        placeBars()
    }

    private func placeBars() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for bar in bars { bar.frame = bounds }
        CATransaction.commit()
    }

    /// The pictures for each scale: growing the pop-out from slim makes a new view, and drawing them
    /// again would cost the resize a frame.
    private static var drawn: [CGFloat: [CGImage]] = [:]

    /// One picture the size of the symbol for each bar, with only that bar in it. Laid over each other
    /// they are the symbol. SwiftUI draws it, since AppKit spaces the bars differently on Retina.
    static func barImages(scale: CGFloat) -> [CGImage] {
        if let images = drawn[scale] { return images }
        let zoom: CGFloat = 10
        guard let symbol = symbolImage(scale: scale), let large = symbolImage(scale: zoom),
            let context = drawing(large, scale: zoom, clip: 0...CGFloat(large.width) / zoom), let data = context.data
        else { return [] }
        // Where one bar ends and the next begins, found in a large picture: on a display that isn't
        // Retina two bars share a column of pixels.
        let pixels = data.bindMemory(to: UInt8.self, capacity: context.bytesPerRow * context.height)
        let columns = (0..<context.width).split { x in
            (0..<context.height).allSatisfy { pixels[$0 * context.bytesPerRow + x * 4 + 3] == 0 }
        }
        let cuts = zip(columns, columns.dropFirst()).map { CGFloat($0.endIndex + $1.startIndex) / 2 / zoom }
        let images = zip([0] + cuts, cuts + [CGFloat(symbol.width) / scale]).compactMap {
            drawing(symbol, scale: scale, clip: $0...$1)?.makeImage()
        }
        drawn[scale] = images
        return images
    }

    private static func symbolImage(scale: CGFloat) -> CGImage? {
        let renderer = ImageRenderer(content: LyricsPopOutWaveform.still)
        renderer.scale = scale
        return renderer.cgImage
    }

    private static func drawing(_ image: CGImage, scale: CGFloat, clip: ClosedRange<CGFloat>) -> CGContext? {
        guard
            let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.clip(
            to: CGRect(
                x: clip.lowerBound * scale, y: 0, width: (clip.upperBound - clip.lowerBound) * scale,
                height: bounds.height))
        // SwiftUI's picture is rounded to pixels from the bottom, a view from the top. The symbol is the
        // same both ways up, so turned over it is what a view shows, to the pixel.
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: bounds)
        return context
    }
}
