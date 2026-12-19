import AppKit
import Combine
import SwiftUI

/// The font Wax draws its text in, picked in Settings › Appearance (#1206).
///
/// Saved as one string: `system`, `rounded`, `serif`, `mono`, or the family name of a font
/// installed on the Mac. A family that is later removed stays saved, so it comes back when the
/// font is installed again; until then ``WaxTypeface/resolve(_:isInstalled:)`` falls back to System.
enum AppFontChoice: Hashable, Codable {
    case system
    case rounded
    case serif
    case mono
    case installed(family: String)

    /// The four built-in choices, in the order Settings shows them.
    static let presets: [AppFontChoice] = [.system, .rounded, .serif, .mono]

    init(storedValue: String) {
        switch storedValue {
        case "system", "": self = .system
        case "rounded": self = .rounded
        case "serif": self = .serif
        case "mono": self = .mono
        default: self = .installed(family: storedValue)
        }
    }

    var storedValue: String {
        switch self {
        case .system: "system"
        case .rounded: "rounded"
        case .serif: "serif"
        case .mono: "mono"
        case .installed(let family): family
        }
    }

    init(from decoder: Decoder) throws {
        self.init(storedValue: try decoder.singleValueContainer().decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(storedValue)
    }

    var displayName: String {
        switch self {
        case .system: SpotiglassL10n.string("settings.appearance.font.system")
        case .rounded: SpotiglassL10n.string("settings.appearance.font.rounded")
        case .serif: SpotiglassL10n.string("settings.appearance.font.serif")
        case .mono: SpotiglassL10n.string("settings.appearance.font.mono")
        case .installed(let family): family
        }
    }

    var installedFamily: String? {
        if case .installed(let family) = self { return family }
        return nil
    }
}

/// The font families installed on this Mac, looked up once and again whenever macOS says
/// fonts were added or removed.
@MainActor
enum InstalledFontFamilies {
    private static var cached: [String]?

    /// Every family, sorted the way Font Book lists them. Families whose name starts with a
    /// dot are macOS's private system faces and can't be picked.
    static var all: [String] {
        if let cached { return cached }
        let families = NSFontManager.shared.availableFontFamilies
            .filter { !$0.hasPrefix(".") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        cached = families
        return families
    }

    static func contains(_ family: String) -> Bool {
        NSFont(name: family, size: NSFont.systemFontSize) != nil || all.contains(family)
    }

    /// Forgets the list, so the next lookup sees fonts installed or removed since.
    static func invalidate() {
        cached = nil
        WaxTypeface.forgetInkScales()
    }
}

/// The resolved font family every text in Wax is drawn in.
enum WaxTypeface: Hashable {
    case system(Font.Design)
    case family(String)

    /// What Wax used before the choice existed, and what it uses when nothing was picked.
    static let standard = WaxTypeface.system(.default)

    /// The typeface for `choice`, and the family that was picked but isn't installed any more
    /// (then the typeface is System).
    static func resolve(
        _ choice: AppFontChoice,
        isInstalled: (String) -> Bool
    ) -> (typeface: WaxTypeface, missingFamily: String?) {
        switch choice {
        case .system: (.standard, nil)
        case .rounded: (.system(.rounded), nil)
        case .serif: (.system(.serif), nil)
        case .mono: (.system(.monospaced), nil)
        case .installed(let family):
            isInstalled(family) ? (.family(family), nil) : (.standard, family)
        }
    }

    /// `spec` drawn in this typeface. System builds exactly the font Wax used before (#1206).
    /// A decorative family is drawn smaller so its letters stay on their line (``inkScale(_:)``).
    func font(_ spec: WaxFontSpec) -> Font {
        var font: Font
        switch (self, spec.size) {
        case (.system(.default), .style(let style)):
            font = spec.systemDesign.map { Font.system(style, design: $0) } ?? Font.system(style)
            if let weight = spec.weight { font = font.weight(weight) }
        case (.system(.default), .points(let size)):
            font = .system(size: size, weight: spec.weight ?? .regular)
        case (.system(let design), .style(let style)):
            font = .system(style, design: design)
            if let weight = spec.weight { font = font.weight(weight) }
        case (.system(let design), .points(let size)):
            font = .system(size: size, weight: spec.weight ?? .regular, design: design)
        case (.family(let name), .style(let style)):
            font = .custom(name, size: Self.pointSize(style) * Self.inkScale(name), relativeTo: style)
            // The system headline is bold; a custom face has to be asked for it.
            if let weight = spec.weight ?? (style == .headline ? .bold : nil) { font = font.weight(weight) }
        case (.family(let name), .points(let size)):
            font = .custom(name, fixedSize: size * Self.inkScale(name))
            if let weight = spec.weight { font = font.weight(weight) }
        }
        if spec.alignsDigits { font = font.monospacedDigit() }
        return font
    }

    /// The line height `spec` gets: a picked family keeps the one the system font has at that
    /// size, so rows, bars and toolbar labels keep their heights in fonts with a tall line box
    /// (Avenir Next, Noteworthy, Zapfino); nil leaves the font's own, as System always had.
    @MainActor
    func lineHeight(_ spec: WaxFontSpec) -> AttributedString.LineHeight? {
        guard case .family = self else { return nil }
        let size =
            switch spec.size {
            case .style(let style): Self.pointSize(style)
            case .points(let points): points
            }
        return .exact(points: Self.systemLineHeight(size))
    }

    /// The height SwiftUI gives one line of the system font at `size`. SwiftUI rounds the
    /// system font's line in its own way (13 pt is 16, 16 pt is 19, 17 pt is 20), which no
    /// font metric gives, so it is measured once per size.
    @MainActor
    static func systemLineHeight(_ size: CGFloat) -> CGFloat {
        let key = (size * 2).rounded() / 2
        if let height = systemLineHeights[key] { return height }
        let height = NSHostingView(rootView: Text(verbatim: "Hg").font(.system(size: key)).fixedSize())
            .fittingSize.height
        if systemLineHeights.count > 64 { systemLineHeights.removeAll() }
        systemLineHeights[key] = height
        return height
    }

    @MainActor private static var systemLineHeights: [CGFloat: CGFloat] = [:]

    /// The same choice for text AppKit draws itself (the shortcut recorder in Settings).
    func nsFont(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        switch self {
        case .system(.default):
            return base
        case .system(let design):
            let systemDesign: NSFontDescriptor.SystemDesign =
                switch design {
                case .rounded: .rounded
                case .serif: .serif
                case .monospaced: .monospaced
                default: .default
                }
            guard let descriptor = base.fontDescriptor.withDesign(systemDesign) else { return base }
            return NSFont(descriptor: descriptor, size: size) ?? base
        case .family(let name):
            let descriptor = NSFontDescriptor(fontAttributes: [
                .family: name,
                .traits: [NSFontDescriptor.TraitKey.weight: weight.rawValue],
            ])
            return NSFont(descriptor: descriptor, size: size * Self.inkScale(name)) ?? base
        }
    }

    /// How much smaller `family` is drawn so its letters fit the line the system font has: 1 for
    /// almost every font; less for the few decorative ones whose letters reach far above and below
    /// (Zapfino, Chalkduster, Papyrus), which would otherwise run into the line below or be cut
    /// off. SF Symbols that take their size from the window's default font follow it, like the
    /// text beside them. Measured once per family, again after fonts are installed or removed.
    static func inkScale(_ family: String) -> CGFloat {
        inkScaleLock.lock()
        defer { inkScaleLock.unlock() }
        if let scale = inkScales[family] { return scale }
        let size: CGFloat = 100
        func inkHeight(_ font: NSFont) -> CGFloat {
            NSAttributedString(string: "Hdgyl", attributes: [.font: font])
                .boundingRect(with: .zero, options: [.usesDeviceMetrics, .usesFontLeading]).height
        }
        var scale: CGFloat = 1
        if let font = NSFont(descriptor: NSFontDescriptor(fontAttributes: [.family: family]), size: size) {
            let ratio = inkHeight(font) / inkHeight(.systemFont(ofSize: size))
            if ratio > maxInkRatio { scale = maxInkRatio / ratio }
        }
        inkScales[family] = scale
        return scale
    }

    /// How much taller than the system font's a family's letters may be before it is drawn smaller.
    private static let maxInkRatio: CGFloat = 1.25
    private static let inkScaleLock = NSLock()
    nonisolated(unsafe) private static var inkScales: [String: CGFloat] = [:]

    static func forgetInkScales() {
        inkScaleLock.lock()
        inkScales = [:]
        inkScaleLock.unlock()
    }

    /// The size macOS gives a text style, so a custom face matches the system one's size.
    static func pointSize(_ style: Font.TextStyle) -> CGFloat {
        let appKitStyle: NSFont.TextStyle =
            switch style {
            case .largeTitle: .largeTitle
            case .title: .title1
            case .title2: .title2
            case .title3: .title3
            case .headline: .headline
            case .subheadline: .subheadline
            case .callout: .callout
            case .footnote: .footnote
            case .caption: .caption1
            case .caption2: .caption2
            default: .body
            }
        return NSFont.preferredFont(forTextStyle: appKitStyle).pointSize
    }
}

/// A font as Wax's views ask for it: a text style or a size, a weight, and whether digits line
/// up. Spelled like SwiftUI's `Font` (`.caption.weight(.semibold)`), so `.waxFont(...)` reads
/// like the `.font(...)` it replaces; the family comes from the picked typeface.
struct WaxFontSpec: Hashable {
    enum Size: Hashable {
        case style(Font.TextStyle)
        case points(CGFloat)
    }

    var size: Size
    var weight: Font.Weight?
    var alignsDigits = false
    /// A design kept only while the typeface is System, for the few readouts that were
    /// monospaced before the choice existed; any picked font replaces it.
    var systemDesign: Font.Design?

    static func style(_ style: Font.TextStyle) -> WaxFontSpec { WaxFontSpec(size: .style(style)) }
    static func system(size: CGFloat, weight: Font.Weight = .regular) -> WaxFontSpec {
        WaxFontSpec(size: .points(size), weight: weight)
    }

    static var largeTitle: WaxFontSpec { .style(.largeTitle) }
    static var title2: WaxFontSpec { .style(.title2) }
    static var title3: WaxFontSpec { .style(.title3) }
    static var headline: WaxFontSpec { .style(.headline) }
    static var subheadline: WaxFontSpec { .style(.subheadline) }
    static var body: WaxFontSpec { .style(.body) }
    static var callout: WaxFontSpec { .style(.callout) }
    static var caption: WaxFontSpec { .style(.caption) }
    static var caption2: WaxFontSpec { .style(.caption2) }

    func weight(_ weight: Font.Weight) -> WaxFontSpec {
        var copy = self
        copy.weight = weight
        return copy
    }

    /// Keeps `design` while the typeface is System (see ``systemDesign``).
    func whenSystem(design: Font.Design) -> WaxFontSpec {
        var copy = self
        copy.systemDesign = design
        return copy
    }

    func monospacedDigit() -> WaxFontSpec {
        var copy = self
        copy.alignsDigits = true
        return copy
    }
}

private struct WaxTypefaceKey: EnvironmentKey {
    static let defaultValue = WaxTypeface.standard
}

extension EnvironmentValues {
    /// The typeface picked in Settings › Appearance, put into every window by ``View/waxTypography(_:)``.
    var waxTypeface: WaxTypeface {
        get { self[WaxTypefaceKey.self] }
        set { self[WaxTypefaceKey.self] = newValue }
    }
}

extension View {
    /// Text in the font picked in Settings › Appearance (#1206). Use it for every text instead of
    /// `.font(...)`; only SF Symbols keep `.font`, since a symbol has no family.
    func waxFont(_ spec: WaxFontSpec) -> some View {
        modifier(WaxFontModifier(spec: spec))
    }

    /// For text macOS styles itself (a sidebar's or a grouped form's section headers): System
    /// leaves the system's own font, so it looks as it always did; a picked font takes `spec`,
    /// the size and weight that style has.
    func waxFontWhenPicked(_ spec: WaxFontSpec) -> some View {
        modifier(WaxFontModifier(spec: spec, onlyWhenPicked: true))
    }

    /// Puts the picked typeface into a window's content, and makes it the default for text and
    /// controls that ask for no font. A switch only changes the font: like the language, the
    /// content keeps its identity, page, scroll position and selection.
    func waxTypography(_ settingsStore: SpotiglassSettingsStore) -> some View {
        modifier(WaxTypographyEnvironment(settingsStore: settingsStore))
    }
}

private struct WaxFontModifier: ViewModifier {
    let spec: WaxFontSpec
    var onlyWhenPicked = false
    @Environment(\.waxTypeface) private var typeface

    func body(content: Content) -> some View {
        if onlyWhenPicked && typeface == .standard {
            content
        } else {
            content.font(typeface.font(spec)).lineHeight(typeface.lineHeight(spec))
        }
    }
}

private struct WaxTypographyEnvironment: ViewModifier {
    @ObservedObject var settingsStore: SpotiglassSettingsStore
    /// Bumped when fonts are installed or removed, so a removed pick falls back to System.
    @State private var fontSetGeneration = 0

    func body(content: Content) -> some View {
        let _ = fontSetGeneration
        let typeface = settingsStore.resolvedTypeface.typeface
        content
            .environment(\.waxTypeface, typeface)
            // System leaves the default alone, so controls keep the sizes macOS gives them.
            .environment(\.font, typeface == .standard ? nil : typeface.font(.body))
            .environment(\.lineHeight, typeface.lineHeight(.body))
            .onReceive(NotificationCenter.default.publisher(for: NSFont.fontSetChangedNotification)) { _ in
                InstalledFontFamilies.invalidate()
                fontSetGeneration += 1
            }
    }
}

extension SpotiglassSettingsStore {
    /// The typeface the picked font resolves to now, and the picked family when it is missing.
    var resolvedTypeface: (typeface: WaxTypeface, missingFamily: String?) {
        WaxTypeface.resolve(settings.appearance.font, isInstalled: InstalledFontFamilies.contains)
    }
}

// MARK: - Controls macOS draws

/// A push button's title in the picked font. A bordered or prominent button is drawn by AppKit,
/// which ignores the window's default font and takes only a font set on the title itself; with
/// System nothing is set, so the button looks as it always did (#1206).
struct WaxButtonTitle: View {
    let title: String
    @Environment(\.controlSize) private var controlSize

    var body: some View {
        Text(verbatim: title).waxFontWhenPicked(.system(size: Self.pointSize(controlSize)))
    }

    /// The size AppKit gives a button's title at `controlSize` (13 pt regular, 11 pt small).
    static func pointSize(_ controlSize: ControlSize) -> CGFloat {
        let appKitSize: NSControl.ControlSize =
            switch controlSize {
            case .mini: .mini
            case .small: .small
            case .large: .large
            case .extraLarge: .extraLarge
            default: .regular
            }
        return NSFont.systemFontSize(for: appKitSize)
    }
}

extension Button where Label == WaxButtonTitle {
    /// `Button(title) { … }` whose title follows Settings › Appearance › Font.
    init(waxTitle title: String, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.init(role: role, action: action) { WaxButtonTitle(title: title) }
    }
}

/// A segmented switch whose labels follow Settings › Appearance › Font. SwiftUI's segmented
/// picker keeps the system font whatever font it is given, so this is the same AppKit control
/// with its font set: with System it is the font the picker used, so the switch looks as before.
/// `selection` nil selects no segment (the Font switch while an installed font is in use).
/// Labels are set again on every update, so a language switch retitles the segments in place
/// (SwiftUI's picker kept its first titles, "Hell / Dunkel" after a switch to English, #460).
struct WaxSegmentedPicker<Value: Hashable>: NSViewRepresentable {
    let title: String
    let options: [Value]
    let label: (Value) -> String
    @Binding var selection: Value?
    @Environment(\.waxTypeface) private var typeface

    init(_ title: String, options: [Value], selection: Binding<Value?>, label: @escaping (Value) -> String) {
        self.title = title
        self.options = options
        self._selection = selection
        self.label = label
    }

    init(_ title: String, options: [Value], selection: Binding<Value>, label: @escaping (Value) -> String) {
        self.init(
            title, options: options,
            selection: Binding<Value?>(
                get: { selection.wrappedValue }, set: { if let value = $0 { selection.wrappedValue = value } }),
            label: label)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(
            labels: [], trackingMode: .selectOne, target: context.coordinator,
            action: #selector(Coordinator.changed(_:)))
        // Every segment as wide as the widest label, as SwiftUI's segmented picker draws them.
        control.segmentDistribution = .fillEqually
        control.setContentHuggingPriority(.required, for: .horizontal)
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.picker = self
        control.setAccessibilityLabel(title)
        let labels = options.map(label)
        let font = typeface.nsFont(size: NSFont.systemFontSize)
        var changedSize = false
        if control.font != font {
            control.font = font
            changedSize = true
        }
        if control.segmentCount != labels.count {
            control.segmentCount = labels.count
            changedSize = true
        }
        for (index, text) in labels.enumerated() where control.label(forSegment: index) != text {
            control.setLabel(text, forSegment: index)
            changedSize = true
        }
        // The segments fit their labels again in the new font or language.
        if changedSize { control.invalidateIntrinsicContentSize() }
        let selected = (context.coordinator.pending ?? selection).flatMap { options.firstIndex(of: $0) } ?? -1
        if control.selectedSegment != selected { control.selectedSegment = selected }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSegmentedControl, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }

    @MainActor
    final class Coordinator: NSObject {
        var picker: WaxSegmentedPicker
        /// A pick shown on the switch but not saved yet, so a redraw before it is saved keeps it.
        var pending: Value?

        init(_ picker: WaxSegmentedPicker) { self.picker = picker }

        /// The switch shows the new pick in this frame; the pick is saved right after it. Saving
        /// can redraw every window (a font, the look, the language), and done in the click it
        /// held the switch back until all of them had redrawn (#1206, #656).
        @objc func changed(_ control: NSSegmentedControl) {
            let index = control.selectedSegment
            guard picker.options.indices.contains(index) else { return }
            let selection = picker.$selection
            let value = picker.options[index]
            pending = value
            MainRunLoop.afterThisFrame { [weak self] in
                selection.wrappedValue = value
                if self?.pending == value { self?.pending = nil }
            }
        }
    }
}
