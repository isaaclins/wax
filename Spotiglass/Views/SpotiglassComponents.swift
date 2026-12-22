import SwiftUI

// MARK: - Motion

/// App-wide motion tokens. Reuse instead of defining one-off `Animation` constants.
///
/// These springs were tuned alongside the immersive lyrics teleprompter; they
/// share the same feel so settings, palette pills, and lyrics motion all match.
enum SpotiglassMotion {
    /// Snappy spring for interactive control feedback (hover scale, press scale,
    /// pill selection changes). Settles in ~0.35s with no overshoot.
    static let controlSpring: Animation = .spring(response: 0.32, dampingFraction: 0.86)

    /// Slightly slower spring for surface / card content changes (size pickers,
    /// settings tab swaps).
    static let surfaceSpring: Animation = .spring(response: 0.42, dampingFraction: 0.82)

    /// Spring used for transitions that swap one view for another (pill enter/exit).
    static let transitionSpring: Animation = .spring(response: 0.46, dampingFraction: 0.82)
}

// MARK: - Glass button style

/// The one look every button and pill in Wax has: the Liquid Glass capsule of the window's
/// top bar buttons (sidebar, Back, queue, Refresh), at their height, with the glass's own
/// hover and press (#1202).
///
/// Places used to draw their own: Search's filters were lower and flatter, the command
/// palette's chips a flat tint, the queue's and Settings' buttons the system bordered look,
/// the lyrics' "Return to current line" pill a hand-made gradient. Use this for any button
/// that shows chrome; `.plain` and ``SpotiglassTextLinkStyle`` stay for rows, cards and names.
///
/// A selected pill (Search's "All", a palette filter) is the same pill with the glass tinted
/// in the accent, not a pill of its own.
struct SpotiglassGlassButtonStyle: ButtonStyle {
    /// The selected one in a row of pills: the same glass, tinted with the accent.
    var isSelected = false
    /// A glyph alone: the top bar's circle instead of a capsule around a title.
    var isIconOnly = false
    /// Smaller, for a panel of tools that can't fit the top bar's size (Edit Look…).
    var isCompact = false

    /// A selected pill's title color: the one that reads on ``selectedTint(appearsActive:look:)``.
    static func selectedTitle(appearsActive: Bool, look: AppLook? = nil) -> Color {
        appearsActive ? SpotiglassDesign.onAccent(look: look) : backgroundSelectedTitle
    }

    /// What a selected pill's glass is tinted with: the accent (or my own look's), and in a
    /// background window the grey macOS gives a selection there.
    static func selectedTint(appearsActive: Bool, look: AppLook? = nil) -> Color {
        appearsActive ? SpotiglassDesign.accent(appearsActive: true, look: look) : backgroundSelectedTint
    }

    /// In a background window macOS 27 leaves the tint's color out and draws every accent as the
    /// same grey: dark in dark mode, light in light mode. A title picked for the accent is wrong
    /// there (black on dark grey, #1243), so both come from the system's own pair for a selection
    /// in a window that isn't active, which reads whether or not the tint is drawn.
    private static let backgroundSelectedTint = Color(nsColor: .unemphasizedSelectedContentBackgroundColor)
    private static let backgroundSelectedTitle = Color(nsColor: .unemphasizedSelectedTextColor)

    func makeBody(configuration: Configuration) -> some View {
        SpotiglassGlassButtonBody(
            label: configuration.label, isSelected: isSelected, isIconOnly: isIconOnly, isCompact: isCompact)
    }
}

/// Reads what the face needs from the environment and hands it in, so the face itself draws
/// only from what it is given and a test can set a background window and a look on it (#1250).
/// Generic over its label, so a test can build it with a window state and look of its own too.
struct SpotiglassGlassButtonBody<Label: View>: View {
    let label: Label
    let isSelected: Bool
    let isIconOnly: Bool
    let isCompact: Bool

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.appearsActive) private var appearsActive
    /// A look of your own sets the accent (#1205).
    @Environment(\.waxCustomLook) private var customLook

    var body: some View {
        SpotiglassGlassButtonFace(
            label: label, isSelected: isSelected, isIconOnly: isIconOnly, isCompact: isCompact,
            isEnabled: isEnabled, appearsActive: appearsActive, look: customLook)
    }
}

/// What ``SpotiglassGlassButtonStyle`` draws: the label in its glass capsule.
struct SpotiglassGlassButtonFace<Label: View>: View {
    let label: Label
    let isSelected: Bool
    let isIconOnly: Bool
    let isCompact: Bool
    let isEnabled: Bool
    let appearsActive: Bool
    let look: AppLook?

    var body: some View {
        sized
            .contentShape(Capsule(style: .continuous))
            .glassEffect(glass, in: Capsule(style: .continuous))
    }

    @ViewBuilder private var sized: some View {
        let height =
            isCompact ? SpotiglassDesign.Layout.compactGlassButtonHeight : SpotiglassDesign.Layout.glassButtonHeight
        if isIconOnly {
            title
                .labelStyle(.iconOnly)
                .frame(width: height, height: height)
        } else {
            title
                .lineLimit(1)
                .padding(
                    .horizontal, isCompact ? SpotiglassDesign.spacingS : SpotiglassDesign.Layout.glassButtonPadding
                )
                .frame(minWidth: height, minHeight: height)
        }
    }

    /// The title is the primary color, as on the top bar, wherever the button sits: a Settings
    /// row hands its trailing controls the secondary color, which made "Save preset…" read as
    /// disabled. The selected pill's title is the color that reads on its tint. A color the call site sets on its label still wins
    /// (Shuffle's glyph when it is on, the lyrics' white).
    private var title: some View {
        label
            .foregroundStyle(titleStyle)
            .opacity(isEnabled ? 1 : SpotiglassDesign.Layout.glassButtonDisabledOpacity)
    }

    var titleStyle: SpotiglassGlassTitleStyle {
        SpotiglassGlassTitleStyle(
            selected: isSelected
                ? SpotiglassGlassButtonStyle.selectedTitle(appearsActive: appearsActive, look: look) : nil)
    }

    private var glass: Glass {
        let base: Glass =
            isSelected
            ? .regular.tint(SpotiglassGlassButtonStyle.selectedTint(appearsActive: appearsActive, look: look))
            : .regular
        return isEnabled ? base.interactive() : base
    }
}

/// A glass button's title color: `selected` on a tinted pill, otherwise the primary style. Its
/// own type rather than an `AnyShapeStyle`, so a test can read the color the face paints the
/// title with (#1250).
struct SpotiglassGlassTitleStyle: ShapeStyle {
    let selected: Color?

    func resolve(in environment: EnvironmentValues) -> some ShapeStyle {
        if let selected {
            return AnyShapeStyle(selected)
        }
        return AnyShapeStyle(.primary)
    }
}

extension View {
    /// The glass of ``SpotiglassGlassButtonStyle`` behind something that is not a button (a
    /// notice, a "Refreshing…" line), so a capsule in Wax always looks like the top bar's (#1202).
    func spotiglassGlassCapsule() -> some View {
        frame(minHeight: SpotiglassDesign.Layout.glassButtonHeight)
            .glassEffect(.regular, in: Capsule(style: .continuous))
    }
}

extension ButtonStyle where Self == SpotiglassGlassButtonStyle {
    /// The top bar's glass button, for every button that shows chrome (#1202).
    static var spotiglassGlass: SpotiglassGlassButtonStyle { SpotiglassGlassButtonStyle() }

    /// The top bar's round glass button, for a glyph with no title (Autoplay, Shuffle).
    static var spotiglassGlassIcon: SpotiglassGlassButtonStyle { SpotiglassGlassButtonStyle(isIconOnly: true) }

    /// The top bar's glass button as one pill in a row of choices; the chosen one is tinted.
    static func spotiglassGlass(selected: Bool) -> SpotiglassGlassButtonStyle {
        SpotiglassGlassButtonStyle(isSelected: selected)
    }

    /// The round glass button at the compact size, for a panel of tools (Edit Look…); `selected`
    /// tints it like a chosen pill.
    static func spotiglassGlassCompactIcon(selected: Bool = false) -> SpotiglassGlassButtonStyle {
        SpotiglassGlassButtonStyle(isSelected: selected, isIconOnly: true, isCompact: true)
    }
}

// MARK: - Surface (card) modifier

/// Rounded-rectangle card chrome used for settings tiles, preview tiles, and
/// tab buttons. Replaces the repeated
/// `RoundedRectangle(cornerRadius:, style: .continuous).fill(...).strokeBorder(...)`
/// pattern.
struct SpotiglassSurfaceModifier: ViewModifier {
    enum CornerSize {
        case s, m, l

        var radius: CGFloat {
            switch self {
            case .s: return SpotiglassDesign.cornerS
            case .m: return SpotiglassDesign.cornerM
            case .l: return SpotiglassDesign.cornerL
            }
        }
    }

    let corner: CornerSize
    let fill: AnyShapeStyle
    let strokeStyle: AnyShapeStyle
    let strokeWidth: CGFloat

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: corner.radius, style: .continuous)
                    .fill(fill)
            }
            .overlay {
                RoundedRectangle(cornerRadius: corner.radius, style: .continuous)
                    .strokeBorder(strokeStyle, lineWidth: strokeWidth)
            }
    }
}

extension View {
    /// Applies a rounded-rectangle surface with a fill and stroke.
    /// Use the default styling for "settings tile" feel, or override for
    /// selection / emphasis states.
    func spotiglassSurface(
        corner: SpotiglassSurfaceModifier.CornerSize = .m,
        fill: some ShapeStyle = .background.secondary,
        stroke: some ShapeStyle = AnyShapeStyle(HierarchicalShapeStyle.quaternary),
        strokeWidth: CGFloat = 0.5
    ) -> some View {
        modifier(
            SpotiglassSurfaceModifier(
                corner: corner,
                fill: AnyShapeStyle(fill),
                strokeStyle: AnyShapeStyle(stroke),
                strokeWidth: strokeWidth
            ))
    }
}

// MARK: - Card hover and press

/// The small grow under the pointer that Home's tiles and cards have. Hover only: the press is
/// ``PressableCardButtonStyle``'s.
struct HoverScaleModifier: ViewModifier {
    var scale: CGFloat = 1.03

    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(isHovering ? scale : 1.0)
            .onHover { isHovering = $0 }
            .animation(SpotiglassMotion.controlSpring, value: isHovering)
    }
}

/// A plain button that shrinks a little while it is pressed. The press comes from the button
/// itself: the cards read it from a drag gesture of their own, which took every mouse drag that
/// started on them, so a card could never be dragged to the sidebar (#1136).
struct PressableCardButtonStyle: ButtonStyle {
    var pressScale: CGFloat = 0.97

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressScale : 1.0)
            .animation(SpotiglassMotion.controlSpring, value: configuration.isPressed)
    }
}

extension View {
    /// Grows the view a little under the pointer, as Home's tiles and cards do.
    func hoverScale(_ scale: CGFloat = 1.03) -> some View {
        modifier(HoverScaleModifier(scale: scale))
    }
}

// MARK: - Text links

/// A name that opens something (an artist, an album): plain text that underlines and shows
/// the link pointer under the mouse, like a link on the web (#478).
struct SpotiglassTextLinkStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SpotiglassTextLinkLabel(configuration: configuration)
    }
}

private struct SpotiglassTextLinkLabel: View {
    let configuration: ButtonStyleConfiguration
    @State private var isHovering = false

    var body: some View {
        #if DEBUG
            let _ = ViewBodyTally.record("SpotiglassTextLink")
        #endif
        configuration.label
            .underline(isHovering)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
            .pointerStyle(.link)
    }
}

extension ButtonStyle where Self == SpotiglassTextLinkStyle {
    static var spotiglassTextLink: SpotiglassTextLinkStyle { SpotiglassTextLinkStyle() }
}
