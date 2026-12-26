import SwiftUI

/// The sparkles the palette shows while it waits for a search: they dim and light up again, exactly
/// as the symbol's own effect (`.variableColor.iterative.reversing`) does it.
///
/// Core Animation moves them, outside the app. The effect drew the symbol again on every refresh of
/// the display, on the main thread, and each letter typed meanwhile showed about 12 ms later (#1425).
/// The pop-out's waveform moved for the same reason (#1415).
struct CommandPaletteSearchingIcon: View {
    let isMoving: Bool

    var body: some View {
        if isMoving {
            // The symbol itself, unseen, gives the size and the place.
            Self.still
                .hidden()
                .overlay { CommandPaletteDimmingIcon(icon: Self.still) }
        } else {
            Self.still
        }
    }

    static var still: some View {
        Image(systemName: "sparkles")
            .font(SpotiglassDesign.Typography.commandPaletteEmptyState)
            .foregroundStyle(.secondary)
            .symbolRenderingMode(.hierarchical)
    }
}

private struct CommandPaletteDimmingIcon<Icon: View>: NSViewRepresentable {
    let icon: Icon

    func makeNSView(context: Context) -> CommandPaletteDimmingView {
        CommandPaletteDimmingView(content: hosted(context))
    }

    func updateNSView(_ nsView: CommandPaletteDimmingView, context: Context) {
        nsView.content.rootView = hosted(context)
    }

    /// With the palette's surroundings, so its material and light or dark mode color the icon as they
    /// do around it.
    private func hosted(_ context: Context) -> AnyView {
        AnyView(icon.environment(\.self, context.environment))
    }
}

/// Draws its content once and lets Core Animation dim it and light it up again.
final class CommandPaletteDimmingView: NSView {
    /// The symbol effect's timing, measured from it frame by frame.
    enum Timing {
        static let dim: Float = 0.26
        /// Lit when it appears, before it dims for the first time.
        static let wait: CFTimeInterval = 1.0 / 3
        /// From lit to dim, and as long back.
        static let dimming: CFTimeInterval = 1.0 / 3
        static let curve = CAMediaTimingFunction(controlPoints: 1.0 / 3, 0, 2.0 / 3, 1)
    }

    static let dimmingKey = "searching.dimming"

    let content: NSHostingView<AnyView>

    init(content: AnyView) {
        self.content = NSHostingView(rootView: content)
        super.init(frame: .zero)
        wantsLayer = true
        self.content.frame = bounds
        self.content.autoresizingMask = [.width, .height]
        addSubview(self.content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Decoration: clicks belong to what is around it, and the placeholder has the label.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Layers lose their animations with their window.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, let layer else { return }
        let dimming = CABasicAnimation(keyPath: "opacity")
        dimming.fromValue = 1
        dimming.toValue = Timing.dim
        dimming.duration = Timing.dimming
        dimming.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + Timing.wait
        dimming.timingFunction = Timing.curve
        dimming.autoreverses = true
        dimming.repeatCount = .infinity
        layer.add(dimming, forKey: Self.dimmingKey)
    }
}
