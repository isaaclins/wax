import SwiftUI

enum ImmersiveLyricsLayout {
    /// Full-window overlays often report `safeAreaInsets.top == 0`; still clear title bar + unified toolbar.
    static let minimumTopClearance: CGFloat = 52

    /// Idle window after the user stops scrolling before auto-centering re-engages.
    static let autoCenterResumeDelay: Duration = .seconds(2)

    /// The share of the visible height Page Up and Page Down scroll: the lines at the edges fade
    /// out, so less than a full page keeps some of them in view.
    static let keyScrollPageShare: CGFloat = 0.8
    /// The share of the way a key scrolls at once; the rest glides.
    static let keyScrollFirstShare: CGFloat = 0.1

    static let resumePillBottomInset: CGFloat = SpotiglassDesign.spacingM
    static let resumePillCornerRadius: CGFloat = 999

    static let scrollEdgeFadeGradient = LinearGradient(
        stops: [
            .init(color: .clear, location: 0),
            .init(color: .black, location: 0.07),
            .init(color: .black, location: 0.93),
            .init(color: .clear, location: 1),
        ],
        startPoint: .top,
        endPoint: .bottom
    )

    /// Opaque down to the last few points, which fade out: content that runs past the bottom
    /// of its frame softens away instead of ending in a cut.
    static var bottomEdgeFade: some View {
        VStack(spacing: 0) {
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: SpotiglassDesign.spacingL)
        }
    }
}
