import AppKit
import SwiftUI

// MARK: - The look you make (#1205)

/// One color of a look: where its handle sits on Edit Look's field.
struct LookColor: Codable, Equatable, Hashable, Sendable {
    /// Around the color wheel, 0 up to 1, red at both ends. Across the field.
    var hue: Double
    /// How much color: 0 is a gray, 1 as much as the shade can hold. Up the field.
    var reach: Double

    /// The hue wrapped into 0..<1 and the reach into 0...1.
    func clamped() -> LookColor {
        let wrapped = hue - hue.rounded(.down)
        return LookColor(hue: wrapped.isFinite ? wrapped : 0, reach: reach.isFinite ? min(1, max(0, reach)) : 0)
    }
}

/// A look made with Edit Look…: up to three colors blended across the window, how much of the
/// desktop glows through, and how much grain lies on top. The light or dark it is worn in is the
/// app's own Appearance setting, so it is not part of the look.
struct AppLook: Codable, Hashable, Sendable {
    static let maxColors = 3

    /// The main color first: the accents take it.
    var colors: [LookColor]
    /// 0 is solid, 1 is full glass.
    var transparency: Double
    /// 0 is none, 1 a clearly printed texture.
    var grain: Double

    init(colors: [LookColor], transparency: Double = AppLook.standardTransparency, grain: Double = 0) {
        self.colors = colors
        self.transparency = transparency
        self.grain = grain
    }

    /// As much glass as the Wax look has, so the first color picked changes the color only.
    static let standardTransparency = 0.35

    /// What the editor starts from when the app still wears the Wax look: its warm peach.
    static let waxStart = AppLook(colors: [LookColor(hue: 0.07, reach: 0.55)])

    var main: LookColor { colors.first ?? AppLook.waxStart.colors[0] }

    /// Every value in range, one to three colors. A file edited by hand can't break the window.
    func clamped() -> AppLook {
        var colors = Array(colors.prefix(Self.maxColors)).map { $0.clamped() }
        if colors.isEmpty { colors = AppLook.waxStart.colors }
        func unit(_ value: Double, _ fallback: Double) -> Double {
            value.isFinite ? min(1, max(0, value)) : fallback
        }
        return AppLook(
            colors: colors, transparency: unit(transparency, Self.standardTransparency), grain: unit(grain, 0))
    }
}

// MARK: - Color math

/// OKLCH, the color space the look is worked out in: its lightness is the lightness the eye sees,
/// so every hue at one lightness reads the same, and text on it stays readable whatever the hue.
enum LookOKLCH {
    /// The sRGB channels for a lightness, chroma and hue (a turn, 0..<1), or nil past sRGB.
    static func srgb(lightness: Double, chroma: Double, hue: Double) -> (red: Double, green: Double, blue: Double)? {
        let angle = hue * 2 * .pi
        let a = chroma * cos(angle)
        let b = chroma * sin(angle)
        let lPrime = lightness + 0.396_337_777_4 * a + 0.215_803_757_3 * b
        let mPrime = lightness - 0.105_561_345_8 * a - 0.063_854_172_8 * b
        let sPrime = lightness - 0.089_484_177_5 * a - 1.291_485_548_0 * b
        let l = lPrime * lPrime * lPrime
        let m = mPrime * mPrime * mPrime
        let s = sPrime * sPrime * sPrime
        let linear = (
            4.076_741_662_1 * l - 3.307_711_591_3 * m + 0.230_969_929_2 * s,
            -1.268_438_004_6 * l + 2.609_757_401_1 * m - 0.341_319_396_5 * s,
            -0.004_196_086_3 * l - 0.703_418_614_7 * m + 1.707_614_701_0 * s
        )
        let slack = 0.000_5
        for channel in [linear.0, linear.1, linear.2] where channel < -slack || channel > 1 + slack {
            return nil
        }
        func encode(_ value: Double) -> Double {
            let clamped = min(1, max(0, value))
            return clamped <= 0.003_130_8 ? 12.92 * clamped : 1.055 * pow(clamped, 1 / 2.4) - 0.055
        }
        return (encode(linear.0), encode(linear.1), encode(linear.2))
    }

    /// The most chroma `hue` can have at `lightness` and stay in sRGB.
    static func maxChroma(lightness: Double, hue: Double) -> Double {
        var low = 0.0
        var high = 0.37
        for _ in 0..<14 {
            let mid = (low + high) / 2
            if srgb(lightness: lightness, chroma: mid, hue: hue) != nil { low = mid } else { high = mid }
        }
        return low
    }

    /// The color at a lightness for a look color: its reach is a share of what the hue can hold
    /// there, at most `cap`.
    static func nsColor(lightness: Double, color: LookColor, cap: Double, alpha: Double = 1) -> NSColor {
        let chroma = color.reach * min(cap, maxChroma(lightness: lightness, hue: color.hue))
        let rgb =
            srgb(lightness: lightness, chroma: chroma, hue: color.hue)
            ?? srgb(lightness: lightness, chroma: 0, hue: 0) ?? (0.5, 0.5, 0.5)
        return NSColor(srgbRed: rgb.red, green: rgb.green, blue: rgb.blue, alpha: alpha)
    }
}

/// What a look paints, worked out for light or dark and the accessibility settings. The window's
/// shades are always very light in light mode and very dark in dark mode, so the text and icons
/// macOS draws on them stay readable on any color (#1205, done means 2); the accent sits in the
/// middle, where both the window and a label on it can be read.
enum LookPaint {
    struct Shade {
        let lightness: Double
        let cap: Double
    }

    static func windowShade(dark: Bool, increasedContrast: Bool) -> Shade {
        switch (dark, increasedContrast) {
        case (true, true): Shade(lightness: 0.20, cap: 0.05)
        case (true, false): Shade(lightness: 0.27, cap: 0.085)
        case (false, true): Shade(lightness: 0.965, cap: 0.05)
        case (false, false): Shade(lightness: 0.935, cap: 0.095)
        }
    }

    static func accentShade(dark: Bool, increasedContrast: Bool) -> Shade {
        switch (dark, increasedContrast) {
        case (true, true): Shade(lightness: 0.80, cap: 0.2)
        case (true, false): Shade(lightness: 0.72, cap: 0.2)
        case (false, true): Shade(lightness: 0.46, cap: 0.2)
        case (false, false): Shade(lightness: 0.54, cap: 0.2)
        }
    }

    /// How much of the window's tint covers the desktop: all of it when solid or with Reduce
    /// Transparency, a third at full glass.
    static func tintOpacity(_ look: AppLook, reduceTransparency: Bool) -> Double {
        reduceTransparency ? 1 : 1 - 0.7 * look.transparency
    }

    static func windowColors(
        _ look: AppLook, dark: Bool, increasedContrast: Bool, reduceTransparency: Bool
    ) -> [Color] {
        let shade = windowShade(dark: dark, increasedContrast: increasedContrast)
        let alpha = tintOpacity(look, reduceTransparency: reduceTransparency)
        return look.colors.map {
            Color(nsColor: LookOKLCH.nsColor(lightness: shade.lightness, color: $0, cap: shade.cap, alpha: alpha))
        }
    }

    /// The window's tint: one color flat, two or three blended corner to corner, the main one at
    /// the top left where the light falls in, as the Wax look's gradient.
    static func windowTint(
        _ look: AppLook, dark: Bool, increasedContrast: Bool, reduceTransparency: Bool
    ) -> LinearGradient {
        let colors = windowColors(
            look, dark: dark, increasedContrast: increasedContrast, reduceTransparency: reduceTransparency)
        return LinearGradient(
            colors: colors.count == 1 ? [colors[0], colors[0]] : colors,
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// Glass that floats over the window (the player bar, the pop-out): a shade lighter than the
    /// window in light mode and a little lighter in dark mode, so it lifts off it.
    static func floatingColor(_ look: AppLook, dark: Bool, increasedContrast: Bool, reduceTransparency: Bool)
        -> Color
    {
        let shade = windowShade(dark: dark, increasedContrast: increasedContrast)
        let lightness = dark ? shade.lightness + 0.06 : min(0.985, shade.lightness + 0.04)
        let alpha = reduceTransparency ? 1 : 0.85 - 0.35 * look.transparency
        return Color(nsColor: LookOKLCH.nsColor(lightness: lightness, color: look.main, cap: shade.cap, alpha: alpha))
    }

    /// The main color as an accent, for this light or dark. A gray main color gives a gray accent.
    static func accent(_ look: AppLook, dark: Bool, increasedContrast: Bool) -> NSColor {
        let shade = accentShade(dark: dark, increasedContrast: increasedContrast)
        return LookOKLCH.nsColor(lightness: shade.lightness, color: accentColor(look), cap: shade.cap)
    }

    /// The main color with its reach raised for an accent: the window takes a soft wash of the
    /// color, but a heart or a progress bar has to read as that color at a glance. A gray stays gray.
    static func accentColor(_ look: AppLook) -> LookColor {
        LookColor(hue: look.main.hue, reach: min(1, look.main.reach * 1.5))
    }

    /// A dynamic accent, resolved for each window's light or dark and contrast as AppKit draws it.
    /// The same instance for the same look, so SwiftUI sees no change when a view redraws.
    static func dynamicAccent(_ look: AppLook) -> NSColor {
        LookAccentCache.shared.accents(look).accent
    }

    fileprivate static func makeDynamicAccent(_ look: AppLook) -> NSColor {
        NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [
                .aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
            ])
            let dark = match == .darkAqua || match == .accessibilityHighContrastDarkAqua
            let contrast = match == .accessibilityHighContrastAqua || match == .accessibilityHighContrastDarkAqua
            return accent(look, dark: dark, increasedContrast: contrast)
        }
    }

    /// The accent lifted toward white, for the top of an icon tile. Less in light mode, where the
    /// glyph on it is white and has to stay readable on the lighter top too.
    static func accentTop(_ look: AppLook, dark: Bool) -> NSColor {
        let shade = accentShade(dark: dark, increasedContrast: false)
        return LookOKLCH.nsColor(
            lightness: min(0.9, shade.lightness + (dark ? 0.12 : 0.08)), color: accentColor(look), cap: shade.cap)
    }
}

// MARK: - One look's dynamic colors

/// The dynamic colors one look paints with, built once per look. SwiftUI diffs a view's colors by
/// value, and two dynamic `NSColor`s built from the same look are never equal, so building them in
/// a view's body made every redraw of every tile, scrubber and selected row look like a change
/// (#1205). The same look hands back the same instances.
struct LookAccents {
    /// The main color as an accent, per light or dark and contrast.
    let accent: NSColor
    let accentColor: Color
    /// The accent greyed for a window that is not key.
    let inactiveAccentColor: Color
    /// A label on the accent fill, picked by the fill's own luminance.
    let onAccent: Color
    let onInactiveAccent: Color
    /// The lighter top of an icon tile.
    let tileTop: Color
    /// The keyboard focus ring: the accent, as see-through as the system's ring (#1220).
    let focusRing: NSColor
    let inactiveFocusRing: NSColor

    init(_ look: AppLook) {
        let live = LookPaint.makeDynamicAccent(look)
        let inactive = NSColor(name: nil) { appearance in
            var resolved = live
            appearance.performAsCurrentDrawingAppearance {
                resolved = SpotiglassDesign.subduedForInactiveWindow(live)
            }
            return resolved
        }
        func label(on fill: NSColor) -> Color {
            Color(
                nsColor: NSColor(name: nil) { appearance in
                    var label = NSColor.white
                    appearance.performAsCurrentDrawingAppearance {
                        // The plain WCAG crossover: a look's accent is light in dark mode, where
                        // the Mac-like white label of the system accent would not read.
                        label = SpotiglassDesign.contrastingLabel(on: fill, threshold: 0.179)
                    }
                    return label
                })
        }
        func ring(_ accent: NSColor) -> NSColor {
            NSColor(name: nil) { appearance in
                var resolved = accent
                appearance.performAsCurrentDrawingAppearance {
                    let system = NSColor.keyboardFocusIndicatorColor
                    let ringAlpha = system.usingColorSpace(.sRGB)?.alphaComponent ?? 0.5
                    resolved = (accent.usingColorSpace(.sRGB) ?? accent).withAlphaComponent(ringAlpha)
                }
                return resolved
            }
        }
        accent = live
        accentColor = Color(nsColor: live)
        inactiveAccentColor = Color(nsColor: inactive)
        focusRing = ring(live)
        inactiveFocusRing = ring(inactive)
        onAccent = label(on: live)
        onInactiveAccent = label(on: inactive)
        tileTop = Color(
            nsColor: NSColor(name: nil) { appearance in
                LookPaint.accentTop(look, dark: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
            })
    }
}

/// Keeps the colors of the looks in use. A drag passes through a new look every frame, so the
/// cache starts over once it holds more than a few; the saved look is built again on its next read.
final class LookAccentCache: @unchecked Sendable {
    static let shared = LookAccentCache()
    static let limit = 16

    private let lock = NSLock()
    private var entries: [AppLook: LookAccents] = [:]

    func accents(_ look: AppLook) -> LookAccents {
        lock.lock()
        defer { lock.unlock() }
        if let hit = entries[look] { return hit }
        if entries.count >= Self.limit { entries.removeAll(keepingCapacity: true) }
        let made = LookAccents(look)
        entries[look] = made
        return made
    }

    // periphery:ignore - only the test bundle reads it, and the scan doesn't build the tests.
    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }
}

// MARK: - Ready-made looks

/// The row of ready-made looks under the field, a page of nine at a time.
enum LookPresets {
    struct Preset: Equatable, Identifiable {
        let id: String
        let look: AppLook

        /// The name VoiceOver reads.
        var name: String { SpotiglassL10n.string(forKey: "look.preset.\(id)") }
    }

    static let pageSize = 9

    private static func make(_ id: String, _ colors: [(Double, Double)]) -> Preset {
        Preset(id: id, look: AppLook(colors: colors.map { LookColor(hue: $0.0 / 360, reach: $0.1) }))
    }

    /// Hues in degrees of the OKLCH wheel: red near 25, yellow near 100, green near 145, blue
    /// near 260, purple near 305.
    static let all: [Preset] = [
        make("peach", [(55, 0.6)]),
        make("rose", [(10, 0.6)]),
        make("lilac", [(305, 0.55)]),
        make("ocean", [(245, 0.65)]),
        make("mint", [(165, 0.6)]),
        make("sand", [(85, 0.5)]),
        make("forest", [(145, 0.7)]),
        make("berry", [(340, 0.85)]),
        make("graphite", [(260, 0)]),
        make("sunset", [(40, 0.75), (330, 0.6)]),
        make("aurora", [(170, 0.7), (290, 0.7)]),
        make("citrus", [(105, 0.8), (145, 0.7)]),
        make("dusk", [(270, 0.7), (20, 0.6)]),
        make("lagoon", [(200, 0.8), (150, 0.6)]),
        make("candy", [(350, 0.7), (230, 0.6)]),
        make("ember", [(30, 0.9), (60, 0.8), (350, 0.7)]),
        make("tide", [(240, 0.7), (190, 0.6), (290, 0.5)]),
        make("meadow", [(130, 0.7), (95, 0.6), (180, 0.5)]),
    ]

    static var pageCount: Int { (all.count + pageSize - 1) / pageSize }

    static func page(_ index: Int) -> ArraySlice<Preset> {
        let start = min(all.count, max(0, index) * pageSize)
        return all[start..<min(all.count, start + pageSize)]
    }
}

// MARK: - A look being dragged

/// The look while a drag in Edit Look… moves it (#1205). A drag changes the look every frame; going
/// through the settings store each time ran every view that watches any setting (the palette, the
/// lyrics, Settings) and took a frame past 50 ms. Only the windows' look follows this, and the
/// settings take the look once, when the drag ends.
@MainActor
final class LookDrag: ObservableObject {
    static let shared = LookDrag()

    init() {}

    /// The look under the hand; nil while nothing is dragged.
    @Published private(set) var look: AppLook?

    func move(to look: AppLook) {
        self.look = look.clamped()
    }

    /// The drag ended: the settings take the look and are written, in the same update that drops
    /// the drag's own, so nothing flickers back.
    func end(in store: SpotiglassSettingsStore) {
        guard let look else { return }
        store.update { $0.appearance.look = look }
        self.look = nil
    }

    /// A change made by a click (a ready-made look, a color more or fewer, Reset): the settings
    /// take it at once, and a drag the system cut off before it ended (the window lost focus
    /// mid-drag) is dropped with it, so it can't hide the new look.
    func commit(_ look: AppLook?, in store: SpotiglassSettingsStore) {
        store.update { $0.appearance.look = look?.clamped() }
        self.look = nil
    }

    /// Drops the dragged look without keeping it.
    func cancel() {
        look = nil
    }

    /// The look the windows wear: the one under the hand, else the saved one.
    func effective(in store: SpotiglassSettingsStore) -> AppLook? {
        look ?? store.settings.appearance.look
    }
}

// MARK: - The look in the environment

private struct WaxCustomLookKey: EnvironmentKey {
    static let defaultValue: AppLook? = nil
}

extension EnvironmentValues {
    /// The look every window wears; nil is the Wax look. Set at each window's root from
    /// Settings (``View/spotiglassLanguage(_:)``), so every place that draws reads the same one.
    var waxCustomLook: AppLook? {
        get { self[WaxCustomLookKey.self] }
        set { self[WaxCustomLookKey.self] = newValue }
    }
}

/// The tint native controls (switches, sliders, the sidebar's selection) take: the look's accent,
/// or the system accent with the Wax look.
struct SpotiglassTintStyle: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color {
        guard let look = environment.waxCustomLook else { return SpotiglassDesign.controlAccent }
        return SpotiglassDesign.accent(appearsActive: environment.appearsActive, look: look)
    }
}

/// The keyboard focus ring of the app's own controls (#1220): the system's ring color with the Wax
/// look, and the look's accent with a look of your own, as see-through as the system's ring. macOS
/// paints the ring `.focusable()` draws in the system accent itself, and `.tint` doesn't reach it.
/// Edit Look's own rings turn gray in it while the window is in the background, like the other
/// accents; the equalizer's ring (``LookFocusRing``) is gone there instead, as the system's is.
struct SpotiglassFocusRingStyle: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color {
        Color(
            nsColor: SpotiglassDesign.focusRingNSColor(
                appearsActive: environment.appearsActive, look: environment.waxCustomLook))
    }
}

extension ShapeStyle where Self == SpotiglassFocusRingStyle {
    /// See ``SpotiglassFocusRingStyle``.
    static var spotiglassFocusRing: SpotiglassFocusRingStyle { SpotiglassFocusRingStyle() }
}

extension SpotiglassDesign {
    /// See ``SpotiglassFocusRingStyle``. Nil is the Wax look.
    static func focusRingNSColor(appearsActive: Bool, look: AppLook?) -> NSColor {
        guard let look else { return .keyboardFocusIndicatorColor }
        let accents = LookAccentCache.shared.accents(look)
        return appearsActive ? accents.focusRing : accents.inactiveFocusRing
    }
}

/// Makes a view focusable, with our own ring in the look's accent while a look of your own is worn
/// (#1220): the system's ring is switched off there and the same ring drawn in its place. With the
/// Wax look the system's ring shows exactly as before. Use it in place of `.focusable()`.
///
/// Where a container switched focus effects off for what it holds, macOS draws no ring, and
/// neither does the look (#1224). Search results' stack switches off only its own ring, so its
/// rows show theirs (#1227).
struct LookFocusable<RingShape: InsettableShape>: ViewModifier {
    let shape: RingShape
    @Environment(\.waxCustomLook) private var look
    /// Read here, outside the view's own `focusEffectDisabled`, so it says what the container wants.
    @Environment(\.isFocusEffectEnabled) private var isFocusEffectEnabled

    func body(content: Content) -> some View {
        content
            // Inside the focusable view, so the ring reads its focus from the environment: no
            // `@FocusState` binding, which made every Tab between the bands a frame slower (#656).
            .overlay { LookFocusRing(shape: shape, isEffectEnabled: isFocusEffectEnabled) }
            .focusable()
            // `false` adds nothing to a container that switched focus effects off: inside such a
            // container the system's ring stays off with the Wax look too.
            .focusEffectDisabled(look != nil)
    }
}

/// The ring ``LookFocusable`` draws: as wide as the system's and standing as far out of the view,
/// and like the system's ring gone while the window is in the background.
struct LookFocusRing<RingShape: InsettableShape>: View {
    let shape: RingShape
    /// False where the container switched focus effects off: no ring, as macOS draws none there.
    var isEffectEnabled = true
    @Environment(\.isFocused) private var isFocused
    @Environment(\.waxCustomLook) private var look
    @Environment(\.appearsActive) private var appearsActive

    /// The system ring's width and how far it stands out of the view's frame, measured on its ring
    /// around the equalizer's bands.
    static var lineWidth: CGFloat { 4 }
    static var outset: CGFloat { 3.5 }

    var body: some View {
        if look != nil, isEffectEnabled, isFocused, appearsActive {
            shape.strokeBorder(.spotiglassFocusRing, lineWidth: Self.lineWidth)
                .padding(-Self.outset)
                .allowsHitTesting(false)
                .modifier(LookRingRoomReport())
        } else if look == nil, isEffectEnabled, isFocused, appearsActive {
            // With the Wax look macOS draws the ring, as far out of the view, and it needs the same
            // room at the edges of search results (#1320).
            Color.clear
                .allowsHitTesting(false)
                .modifier(LookRingRoomReport())
        }
    }
}

extension View {
    /// See ``LookFocusable``.
    func focusable<RingShape: InsettableShape>(withLookRing shape: RingShape) -> some View {
        modifier(LookFocusable(shape: shape))
    }
}

/// A vertical scroll view that shows the look's or macOS's ring around what it holds, which stands
/// ``LookFocusRing/outset`` out of its view: a scroll view cuts off what reaches past it, so a
/// full-width row's ring lost its sides (#1227), and a row at the top or bottom of what's in view,
/// such as the last one scrolled to the end, lost its top or bottom (#1304). It clips to its own
/// edges as any scroll view does, except in the band around each ring, so the ring shows past them
/// and nothing else does. The scroll view and its content keep their size and place: room made by
/// padding moved the content by half a point on a 1x screen, and at the top and bottom it made the
/// rows' lazy stack build rows far below the window.
struct LookRingRoomScrollView<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var room = LookRingRoom()

    var body: some View {
        ScrollView { content.environment(\.lookRingRoom, room) }
            .scrollClipDisabled()
            .coordinateSpace(.named(LookRingRoom.space))
            .mask(alignment: .topLeading) { LookRingRoomMask(room: room) }
    }
}

/// Where the rings inside a ``LookRingRoomScrollView`` stand, in its coordinate space. Only
/// its mask reads them, so a ring that moves with the scrolling redraws the mask and nothing else.
@MainActor @Observable
final class LookRingRoom {
    static let space = "LookRingRoomScrollView"
    var rings: [UUID: CGRect] = [:]
}

extension EnvironmentValues {
    @Entry var lookRingRoom: LookRingRoom? = nil
}

/// Tells the ``LookRingRoomScrollView`` the ring is in where it stands, while it shows.
private struct LookRingRoomReport: ViewModifier {
    @Environment(\.lookRingRoom) private var room
    @State private var id = UUID()

    func body(content: Content) -> some View {
        if let room {
            content
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .named(LookRingRoom.space))
                } action: { frame in
                    // Outset padding leaves this view the size of the view it rings; the ring
                    // reaches past that by its outset.
                    let outset = LookFocusRing<Rectangle>.outset
                    room.rings[id] = frame.insetBy(dx: -outset, dy: -outset)
                }
                .onDisappear { room.rings[id] = nil }
        } else {
            content
        }
    }
}

/// The scroll view's own bounds, and the band between each ring's outer edge and the view it rings,
/// as far as it lies within the ring's outset of those bounds: a row scrolled partly out of view
/// takes no more of its ring along than that.
private struct LookRingRoomMask: View {
    let room: LookRingRoom

    var body: some View {
        ZStack(alignment: .topLeading) {
            Rectangle()
            ForEach(Array(room.rings.keys), id: \.self) { id in
                if let ring = room.rings[id] {
                    Rectangle()
                        .strokeBorder(lineWidth: LookFocusRing<Rectangle>.outset)
                        .frame(width: ring.width, height: ring.height)
                        .offset(x: ring.minX, y: ring.minY)
                }
            }
        }
        .clipShape(Rectangle().inset(by: -LookFocusRing<Rectangle>.outset))
    }
}

/// Puts the look into a window's content and has its native controls take the accent. With the
/// Wax look it sets no tint at all, so those controls stay exactly as they were. Follows a drag in
/// Edit Look… frame by frame without the settings changing (``LookDrag``).
struct WaxLookEnvironment: ViewModifier {
    @ObservedObject var settingsStore: SpotiglassSettingsStore
    @ObservedObject private var drag = LookDrag.shared

    func body(content: Content) -> some View {
        let look = drag.effective(in: settingsStore)
        content
            .environment(\.waxCustomLook, look)
            .tint(look == nil ? nil : SpotiglassTintStyle())
    }
}

// MARK: - Grain

/// The grain's texture: fine specks, half light and half dark so it shows on light and dark
/// looks alike. Made once and tiled, so it costs nothing per frame however big the window is.
enum LookGrain {
    static let tileSize = 128

    static let image: CGImage? = {
        let size = tileSize
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(seed >> 33) / Double(1 << 31)
        }
        for index in 0..<(size * size) {
            let light = next() < 0.5
            let alpha = pow(next(), 2.2)
            let value: UInt8 = light ? 255 : 0
            // Premultiplied: the color channels carry the alpha.
            let premultiplied = UInt8(Double(value) * alpha)
            pixels[index * 4] = premultiplied
            pixels[index * 4 + 1] = premultiplied
            pixels[index * 4 + 2] = premultiplied
            pixels[index * 4 + 3] = UInt8(255 * alpha)
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }()

    /// How strongly the specks print at a grain of `amount`.
    static func opacity(_ amount: Double) -> Double { 0.55 * amount }
}

/// The grain over a surface, at the look's amount. Nothing at all with none.
struct LookGrainLayer: View {
    let amount: Double

    var body: some View {
        if amount > 0, let image = LookGrain.image {
            // Two pixels a speck on a Retina screen: fine, like print.
            Image(decorative: image, scale: 2)
                .resizable(resizingMode: .tile)
                .opacity(LookGrain.opacity(amount))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// A look's tint and grain over a surface: the window, a card, a popover.
struct LookTintLayer: View {
    let look: AppLook
    var floating = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            if floating {
                LookPaint.floatingColor(
                    look, dark: colorScheme == .dark, increasedContrast: contrast == .increased,
                    reduceTransparency: reduceTransparency)
            } else {
                LookPaint.windowTint(
                    look, dark: colorScheme == .dark, increasedContrast: contrast == .increased,
                    reduceTransparency: reduceTransparency)
            }
            LookGrainLayer(amount: look.grain)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    /// The look's tint behind a popover's content, reaching under its arrow too. Nothing with the
    /// Wax look, where popovers stay as macOS draws them.
    func lookPopoverBackground() -> some View {
        modifier(LookPopoverBackground())
    }
}

private struct LookPopoverBackground: ViewModifier {
    @Environment(\.waxCustomLook) private var look

    func body(content: Content) -> some View {
        content.background {
            if let look {
                LookTintLayer(look: look, floating: true).ignoresSafeArea()
            }
        }
    }
}
