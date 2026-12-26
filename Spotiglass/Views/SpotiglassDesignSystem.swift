import AppKit
import SwiftUI

enum SpotiglassDesign {
    /// System accent used by native controls (sliders, progress, focus), matching
    /// the Accent color chosen in System Settings.
    static var controlAccent: Color {
        Color(nsColor: .controlAccentColor)
    }

    // MARK: - Inactive window appearance

    /// How much of the accent's color survives while its window is not the key window.
    /// Zero matches AppKit, which paints a background window's controls in grey rather
    /// than in a washed out tint.
    static let inactiveWindowAccentSaturation: CGFloat = 0

    /// The accent a custom drawn control should paint with, given whether its window is key.
    ///
    /// macOS colors only the key window's controls, so a background window's accents turn
    /// grey. AppKit does that for its own controls and SwiftUI does it for the standard
    /// ones; anything this app draws by hand has to opt in, and this is where it opts in.
    /// Prefer `SpotiglassAccentStyle` at the call site so the environment read stays here.
    static func accent(appearsActive: Bool) -> Color {
        appearsActive ? controlAccent : inactiveAccent
    }

    /// The accent for a look made with Edit Look… (#1205): its main color, greyed the same way
    /// while the window is not key. Nil is the Wax look, the system accent.
    static func accent(appearsActive: Bool, look: AppLook?) -> Color {
        guard let look else { return accent(appearsActive: appearsActive) }
        let accents = LookAccentCache.shared.accents(look)
        return appearsActive ? accents.accentColor : accents.inactiveAccentColor
    }

    /// The brightest a background window's grey accent gets in light mode. Most accents are nearly
    /// as bright as they can be, the default blue fully, so without their color they came out white
    /// or close to it and the playing bars vanished on the light list (#1453). This grey reaches
    /// 3:1, WCAG's floor for user interface components, on the list and on the marked row.
    static let inactiveAccentLightModeBrightness: CGFloat = 0.4

    /// `controlAccent` as a background window paints it, see ``greyedForInactiveWindow(_:)``.
    ///
    /// Stored rather than computed so repeated reads compare equal: SwiftUI diffs a view's
    /// colors by value, and a freshly built dynamic color would look like a change on every
    /// update.
    static let inactiveAccent = Color(nsColor: greyedForInactiveWindow(.controlAccentColor))

    /// `accent` with the color drained out: in dark mode as bright as the accent, so a subdued
    /// control keeps its visual weight, and in light mode a grey dark enough to see on a light
    /// surface. The provider resolves the live accent per appearance, so each gets its own grey.
    static func greyedForInactiveWindow(_ accent: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            var resolved = accent
            appearance.performAsCurrentDrawingAppearance {
                resolved = subduedForInactiveWindow(
                    accent, maximumBrightness: isDark ? 1 : inactiveAccentLightModeBrightness)
            }
            return resolved
        }
    }

    /// Scales the saturation of `nsColor` while keeping its hue and alpha, and its brightness up to
    /// `maximumBrightness`. Split out from ``greyedForInactiveWindow(_:)`` because the accent itself
    /// is a live system color, so this is the part that can be pinned down in a test.
    static func subduedForInactiveWindow(
        _ nsColor: NSColor,
        saturationScale: CGFloat = inactiveWindowAccentSaturation,
        maximumBrightness: CGFloat = 1
    ) -> NSColor {
        guard let rgb = nsColor.usingColorSpace(.sRGB) else { return nsColor }
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 0
        rgb.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return NSColor(
            hue: hue,
            saturation: max(0, min(1, saturation * saturationScale)),
            brightness: min(brightness, maximumBrightness),
            alpha: alpha
        )
    }

    /// The contrast a white label needs against the accent itself. Glass draws the accent lighter
    /// than the color it is tinted with, so white at 3.5:1 on the color still reaches 3:1 on the
    /// drawn pill, WCAG's floor for user interface components (measured on macOS 27: pink and dark
    /// mode's red are 3.2:1 on paper and 2.6:1 on the glass).
    static let minimumWhiteLabelContrast: CGFloat = 3.5

    /// The brightest fill a white label still reaches ``minimumWhiteLabelContrast`` on:
    /// (1 + 0.05) / 3.5 - 0.05 = 0.25. Black on anything brighter reaches at least 6:1.
    static let whiteLabelLuminanceLimit: CGFloat = (1 + 0.05) / minimumWhiteLabelContrast - 0.05

    /// Foreground for label content drawn on top of the live accent (or a look's), picked by the
    /// accent's own luminance: a fixed white label doesn't read on orange, yellow or green.
    static func onAccent(look: AppLook? = nil) -> Color {
        if let look { return LookAccentCache.shared.accents(look).onAccent }
        return onControlAccent
    }

    private static let onControlAccent = Color(
        nsColor: NSColor(name: nil) { appearance in
            var label = NSColor.white
            appearance.performAsCurrentDrawingAppearance {
                label = contrastingLabel(on: .controlAccentColor)
            }
            return label
        })

    /// Where a label on a look's accent turns from white to black: the plain WCAG crossover
    /// (#1205). The look's accent is light in dark mode, where a white label would not read.
    static let lookLabelThreshold: CGFloat = 0.179

    /// A light or dark label, whichever stays legible on `background`.
    ///
    /// White as long as white reaches ``minimumWhiteLabelContrast`` on the fill, black past that.
    /// Deliberately not the raw WCAG crossover at 0.179: macOS paints white on
    /// `controlAccentColor`, and the default blue sits at luminance 0.2, so the strict crossover
    /// would flip every accent control to black text and stop looking like a Mac. The flip used to
    /// wait until 0.5, which left orange (0.36) and green (0.38) with a white title at about 2:1
    /// (#1243).
    static func contrastingLabel(
        on background: NSColor, threshold: CGFloat = whiteLabelLuminanceLimit
    ) -> NSColor {
        guard let rgb = background.usingColorSpace(.sRGB) else { return .white }
        func linear(_ component: CGFloat) -> CGFloat {
            component <= 0.03928 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        let luminance =
            0.2126 * linear(rgb.redComponent)
            + 0.7152 * linear(rgb.greenComponent)
            + 0.0722 * linear(rgb.blueComponent)
        return luminance > threshold ? .black : .white
    }

    // MARK: - Layout grid

    /// Every spacing, margin and size in the app is a multiple of this (#428).
    /// The old scale (6, 10, 16, 24, 36) was off the grid and views picked their
    /// own numbers next to it, so edges and centre lines drifted between sections.
    /// `LayoutGridTests` fails when a view hard-codes a spacing number again.
    static let gridUnit: CGFloat = 4

    /// Half a grid step. Only for the gap inside one label: a title over its
    /// subtitle, or a badge's vertical inset. Never between two separate things.
    static let spacingHalf: CGFloat = gridUnit / 2
    static let spacingXXS: CGFloat = gridUnit
    static let spacingXS: CGFloat = gridUnit * 2
    static let spacingS: CGFloat = gridUnit * 3
    static let spacingM: CGFloat = gridUnit * 4
    static let spacingL: CGFloat = gridUnit * 6
    static let spacingXL: CGFloat = gridUnit * 8

    /// Fixed layout values for the things that repeat across surfaces. A view
    /// that needs one of these sizes uses the value here, so two surfaces showing
    /// the same kind of thing can't drift apart.
    enum Layout {
        // MARK: Pages

        /// Inset from a page's edge to its content. Page titles, section titles,
        /// cards and the leading edge of track rows all start on this line.
        static let contentMargin: CGFloat = spacingL
        /// The horizontal inset a macOS `.inset` `List` adds to every row on its own.
        static let insetListMargin: CGFloat = spacingM
        /// What content inside an `.inset` `List` (track lists, the artist page) adds
        /// on top of the list's own inset to land on `contentMargin`.
        static let insetListContentInset: CGFloat = contentMargin - insetListMargin
        /// How far in from a `.inset` `List`'s edges macOS draws a selected row, over the row's
        /// whole height (macOS 26). The system's number, not one of ours, so it is off the grid.
        /// A highlight Wax draws itself in such a list (the playing song, the pointer) covers the
        /// same frame, so only its colour tells it from the selection (#1204).
        static let insetListSelectionMargin: CGFloat = 10
        /// Gap between two sections of a page.
        static let sectionSpacing: CGFloat = spacingL
        /// Gap between a section's title and its content.
        static let sectionTitleSpacing: CGFloat = spacingS
        /// Inset of the narrow side panels (queue, sidebar header) from their edges.
        static let panelMargin: CGFloat = spacingM

        // MARK: Rows

        /// Height of every row that renders a track: artwork plus the row's padding.
        static let trackRowHeight: CGFloat = trackRowArtworkSize + 2 * spacingXS
        static let trackRowArtworkSize: CGFloat = 40
        /// The track number or play button column in front of a track's artwork.
        static let trackNumberColumnWidth: CGFloat = 40
        /// Room for `m:ss` and `mm:ss` durations, so resizing doesn't reflow the trailing edge.
        static let durationColumnWidth: CGFloat = 48
        /// The cover or symbol tile at the leading edge of every sidebar row: Search, Home,
        /// pins, Liked Songs and playlists all use this one size (#444).
        static let sidebarRowArtworkSize: CGFloat = 32
        /// Height of every sidebar row: its tile plus a grid step above and below, which also
        /// fits a title over a subtitle.
        static let sidebarRowHeight: CGFloat = sidebarRowArtworkSize + 2 * spacingXXS
        /// Artwork of command palette results; rows without artwork reserve the same width.
        static let smallArtworkSize: CGFloat = 28
        /// Artwork of a pinned item's drag preview and other inline thumbnails.
        static let thumbnailSize: CGFloat = 24
        /// Widest a pinned item's drag preview gets before its title truncates.
        static let dragPreviewMaxWidth: CGFloat = 260
        /// Artwork of the up-next rows beside the lyrics.
        static let compactRowArtworkSize: CGFloat = 36
        /// The cover at the leading edge of the player bar. Also the player bar's
        /// content height, so a bar that stands in for it keeps the same height.
        static let nowPlayingArtworkSize: CGFloat = 44
        /// Height of a home quick-access tile, which is also its artwork size.
        static let quickAccessTileHeight: CGFloat = 56
        static let quickAccessTileMinWidth: CGFloat = 220
        /// Smallest height a section keeps while it loads or shows a notice, so it doesn't jump.
        static let sectionNoticeMinHeight: CGFloat = 56

        // MARK: Cards

        /// Width of every album, playlist and artist card (Home, Search, artist pages).
        static let cardWidth: CGFloat = 152
        /// Artwork of the large now-playing cover beside the lyrics.
        static let lyricsArtworkSize: CGFloat = 220
        /// The small cover beside the title above the lyrics in a narrow window.
        static let lyricsCompactArtworkSize: CGFloat = 64
        /// Smallest height the lyrics column keeps while it loads, so the layout doesn't jump.
        static let lyricsStatusMinHeight: CGFloat = 160
        /// Smallest height of the "instrumental" note in place of lyrics.
        static let lyricsInstrumentalMinHeight: CGFloat = 120
        /// Widest the now-playing column beside the lyrics gets.
        static let lyricsSideColumnMaxWidth: CGFloat = 320
        /// Smallest height the lyrics column keeps in a short window.
        static let lyricsColumnMinHeight: CGFloat = 200
        /// The pop-out player (#439, #977): three heights (slim, medium, with lyrics) and a width
        /// you set by dragging a side (#1131), between the smallest and the biggest here.
        static let lyricsPopOutWidth: CGFloat = 320
        static let lyricsPopOutMinWidth: CGFloat = 288
        static let lyricsPopOutMaxWidth: CGFloat = 640
        static let lyricsPopOutSlimHeight: CGFloat = 64
        static let lyricsPopOutMediumHeight: CGFloat = 148
        static let lyricsPopOutLyricsHeight: CGFloat = 432
        /// Its header (cover, title, artist) and its controls (progress bar, buttons), measured from
        /// the top and the bottom edge: a swipe there resizes it even with the lyrics showing. The
        /// header runs down to where the lyrics start: the top inset, the cover and the spacing.
        static let lyricsPopOutHeaderHeight: CGFloat =
            SpotiglassDesign.spacingM + lyricsPopOutArtworkSize + SpotiglassDesign.spacingS
        static let lyricsPopOutControlsHeight: CGFloat = 88
        static let lyricsPopOutCornerRadius: CGFloat = 24
        static let lyricsPopOutSlimArtworkSize: CGFloat = 44
        static let lyricsPopOutArtworkSize: CGFloat = 52
        /// Clear room around its glass in the window, for the shadow the glass draws (#993): more
        /// below, where the shadow falls.
        static let lyricsPopOutShadowRoomTop: CGFloat = 24
        static let lyricsPopOutShadowRoomSide: CGFloat = 32
        static let lyricsPopOutShadowRoomBottom: CGFloat = 48
        /// The light hairline just inside the glass's edge.
        static let lyricsPopOutRimWidth: CGFloat = 1
        /// Artwork on the service choice buttons of the welcome screen.
        static let serviceChoiceLogoSize: CGFloat = 44
        static let serviceChoiceWidth: CGFloat = 192

        // MARK: Controls

        /// Square hit area of an icon button (player bar, palette, queue).
        static let iconButtonSize: CGFloat = 28
        static let iconButtonFrame = CGSize(width: iconButtonSize, height: iconButtonSize)
        /// Height of every glass button and pill: the window's top bar buttons are this tall,
        /// and everything else matches them (#1202). An icon-only one is a circle this wide.
        static let glassButtonHeight: CGFloat = 36
        /// The same glass button in a panel of tools too small for the top bar's size, Edit Look…
        /// (#1205): the same glass, hover, press and chosen tint, only smaller.
        static let compactGlassButtonHeight: CGFloat = 24
        /// Inset from a glass button's edge to its title, as the top bar's Refresh has.
        static let glassButtonPadding: CGFloat = spacingM
        /// How much a disabled glass button's title fades; the glass itself stays.
        static let glassButtonDisabledOpacity: Double = 0.4
        /// Square frame of a small glyph next to a label (palette rows, toolbar).
        static let iconSize: CGFloat = 16
        /// Smallest width of the elapsed and remaining times beside the scrubber.
        static let timeLabelMinWidth: CGFloat = 40
        /// Width of the player bar's recovery and device buttons.
        static let wideButtonWidth: CGFloat = 168
        static let wideButtonFrame = CGSize(width: wideButtonWidth, height: iconButtonSize)
        /// Inset of a small text badge ("Explicit", "Unavailable", "Owner").
        static let badgeInsets = EdgeInsets(
            top: spacingHalf, leading: spacingXS, bottom: spacingHalf, trailing: spacingXS
        )
        /// Smallest width of a value readout beside a slider or field.
        static let valueLabelMinWidth: CGFloat = 48
        /// The All Fonts list in Settings › Appearance (#1206).
        static let fontListWidth: CGFloat = 280
        static let fontListHeight: CGFloat = 360
        static let fontListRowHeight: CGFloat = 24

        // MARK: Readable widths

        /// Widest a short message (empty and error states) runs before it wraps.
        static let messageMaxWidth: CGFloat = 360
        /// Widest a longer explanation runs before it wraps.
        static let paragraphMaxWidth: CGFloat = 420
        /// Widest a centered panel (welcome, sign-in) gets.
        static let panelMaxWidth: CGFloat = 560
        /// Tallest a popover of text (a playlist's whole description, #1178) gets before it scrolls.
        static let textPopoverMaxHeight: CGFloat = 400

        /// Width of the library prefetch progress bar in the toolbar.
        static let toolbarProgressWidth: CGFloat = 72

        // MARK: Settings

        /// Widest a pop-up picker in a Settings row gets.
        static let pickerMaxWidth: CGFloat = 240
        /// Width of a signed gain readout ("-12.0 dB") in the equalizer.
        static let gainLabelWidth: CGFloat = 64
        /// Smallest width of one equalizer band column, so frequency labels don't clip.
        static let equalizerBandMinWidth: CGFloat = 52
        /// Height of an equalizer band's vertical slider.
        static let equalizerSliderHeight: CGFloat = 200
        /// Width of a small sheet (save preset, rename).
        static let sheetWidth: CGFloat = 380
        /// Smallest a shortcut field gets, so assigned and empty fields read as one control.
        /// Width of every shortcut field in Settings > Keyboard, bound or not.
        /// Fits the longest state in every language ("Zum Aufzeichnen klicken",
        /// or recording with all four modifiers held), so no row grows.
        static let shortcutFieldWidth: CGFloat = 176
        static let shortcutFieldMinHeight: CGFloat = 28
        /// Smallest height of a multi-line text editor in Settings.
        static let textEditorMinHeight: CGFloat = 200
        /// Smallest size of the keyboard settings when shown in a window of their own.
        static let standaloneSettingsMinWidth: CGFloat = 720
        static let standaloneSettingsMinHeight: CGFloat = 520

        // MARK: Command palette

        static let paletteMaxWidth: CGFloat = 760
        /// Most space above the palette, so it sits near the top like Spotlight (#472).
        static let paletteTopInset: CGFloat = 96
        static let paletteResultsHeight: CGFloat = 360
        /// Widest the palette's prefetch progress bar gets.
        static let paletteProgressMaxWidth: CGFloat = 140
    }

    // MARK: - Dynamic typography

    /// Semantic fonts for compact custom chrome. Text styles follow the user's
    /// accessibility text-size setting; fixed-point `Font.system(size:)` does not.
    enum Typography {
        static let commandPaletteIcon = Font.body.weight(.medium)
        static let commandPaletteArtworkFallback = Font.footnote.weight(.medium)
        static let pinRemove = Font.body.weight(.bold)
        static let pinArtistFallback = Font.title3.weight(.semibold)
        static let pinKind = Font.caption.weight(.semibold)
        static let settingsHeaderIcon = Font.body.weight(.semibold)
        static let settingsSidebarIcon = Font.caption.weight(.semibold)
        static let appearanceSliderSmall = WaxFontSpec.caption.weight(.semibold)
        static let appearanceSliderLarge = WaxFontSpec.title3.weight(.semibold)
    }

    // MARK: - Settings chrome

    /// Geometry shared by the Settings shell and its native controls.
    /// Keeping these values here prevents the shell from becoming a second
    /// source of spacing, card and window-size rules.
    static let settingsWindowWidth: CGFloat = 980
    static let settingsWindowMinHeight: CGFloat = 660
    /// The Settings window's height, titlebar included: what the `Settings` scene gave it.
    static let settingsWindowHeight: CGFloat = 748
    static let settingsSidebarMinWidth: CGFloat = 220
    static let settingsSidebarIdealWidth: CGFloat = 240
    static let settingsSidebarMaxWidth: CGFloat = 280
    static let settingsProfileAvatarSize: CGFloat = 32
    static let settingsHeaderIconSize: CGFloat = 28
    static let settingsSidebarIconSize: CGFloat = 24

    // MARK: - Playback chrome

    /// Width of the accent rail that marks a selected track without reusing the
    /// current-track waveform affordance.
    static let trackSelectionIndicatorWidth: CGFloat = 3

    /// Marquee speed for an overflowing now-playing artist line. Keeping the
    /// value with the other visual tokens prevents a view from inventing its
    /// own motion scale.
    static let nowPlayingArtistLineScrollPointsPerSecond: CGFloat = 24
    static let nowPlayingArtistLineMinimumScrollDuration: TimeInterval = 2
    static let nowPlayingArtistLineScrollPause: Duration = .seconds(1)

    /// Artwork size for the playlist, Liked Songs and artist detail headers.
    /// One value so equivalent headers cannot drift apart (#145).
    static let detailHeaderArtworkSize: CGFloat = 120
    static let cornerS: CGFloat = 8
    static let cornerM: CGFloat = 14
    static let cornerL: CGFloat = 22

    static let sidebarWidth: CGFloat = 320

    // MARK: - Narrow window (playlist sidebar + queue + detail)

    static let playlistSidebarMinWidth: CGFloat = 280
    static let detailColumnMinWidth: CGFloat = 360
    static let queuePanelMinWidth: CGFloat = 280

    /// Below this content width the playlist sidebar, at the width it really has, and the detail
    /// column at its minimum don't both fit, so the browser collapses the sidebar. The split view
    /// keeps the sidebar at its width while the window shrinks (320 pt unless you drag it) and
    /// never squeezes it to its 280 pt minimum, so a breakpoint from the minimum left a band
    /// where the window cut off both columns (#459). `sidebarWidth` is the measured width.
    static func playlistSidebarAndDetailMinWidth(sidebarWidth: CGFloat) -> CGFloat {
        max(sidebarWidth, playlistSidebarMinWidth) + detailColumnMinWidth + splitViewChromeWidth
    }

    /// What the split view needs beyond its two columns. On macOS 26 it lays out 8 pt wider than
    /// the sidebar and the detail column together (4 pt past each edge of a window exactly that
    /// wide); macOS 27 needs none. Counting it everywhere costs 8 pt of sidebar on macOS 27.
    private static let splitViewChromeWidth: CGFloat = 8

    /// The widest the sidebar can be dragged in a browser this wide: the browser stays at least
    /// ``playlistSidebarAndDetailMinWidth(sidebarWidth:)`` and, with the queue open,
    /// ``dualSidebarComfortableMinWidth(sidebarWidth:)``. Without a limit a drag pushed the split
    /// view past the window and cut off both sides (#459). A limit below the queue's breakpoint
    /// would let a drag make the window narrow without crossing into it, and a narrower window
    /// then closed neither the sidebar nor the queue.
    static func playlistSidebarMaxWidth(browserWidth: CGFloat, isQueueVisible: Bool) -> CGFloat {
        let others =
            detailColumnMinWidth + splitViewChromeWidth
            + (isQueueVisible ? queuePanelMinWidth + dualSidebarSlack : 0)
        return max(playlistSidebarMinWidth, browserWidth - others)
    }

    /// The narrowest the browser gets while the queue panel is open: the detail column and the
    /// queue side by side at their minimums. The window can't be made narrower than this with
    /// the queue showing, so the panel is never cut off at the window's edge (#413).
    static let detailAndQueueMinWidth: CGFloat = detailColumnMinWidth + queuePanelMinWidth

    /// Below this width the playlist sidebar and queue panel are mutually exclusive (opening one closes the other),
    /// so neither side ever clips off-screen. Computed from the sidebar's measured width (as
    /// ``playlistSidebarAndDetailMinWidth(sidebarWidth:)``, #459), the queue's minimum and some
    /// slack for dividers and rounding, so a wider sidebar or tuned minimums move it along. With
    /// the default sidebar it's 1000 pt, as before.
    static func dualSidebarComfortableMinWidth(sidebarWidth: CGFloat) -> CGFloat {
        playlistSidebarAndDetailMinWidth(sidebarWidth: sidebarWidth) + queuePanelMinWidth + dualSidebarSlack
    }

    private static let dualSidebarSlack: CGFloat = 32

    static func glassPanelBorderColor(
        contrast: ColorSchemeContrast,
        colorScheme: ColorScheme
    ) -> Color {
        if contrast == .increased {
            return .primary.opacity(0.35)
        }
        switch colorScheme {
        case .dark:
            return .white.opacity(0.18)
        default:
            return .black.opacity(0.10)
        }
    }

    static func artworkBorderColor(colorScheme: ColorScheme) -> Color {
        switch colorScheme {
        case .dark:
            return .white.opacity(0.14)
        default:
            return .black.opacity(0.10)
        }
    }

    static func mediaBadgeForegroundColor(colorScheme: ColorScheme) -> Color {
        .white
    }

    static func mediaBadgeBackgroundColor(colorScheme: ColorScheme) -> Color {
        switch colorScheme {
        case .dark:
            return .black.opacity(0.55)
        default:
            return .black.opacity(0.48)
        }
    }

    /// Unplayed portion of the scrubber. This used to be a fixed 35% neutral
    /// gray, the only one in the view layer: very low contrast on the light-mode
    /// control background, and blind to increased contrast, while the thumb
    /// right next to it already branched on both.
    static func scrubberTrackColor(colorScheme: ColorScheme, contrast: ColorSchemeContrast) -> Color {
        let opacity: Double = contrast == .increased ? 0.55 : 0.30
        switch colorScheme {
        case .dark:
            return .white.opacity(opacity)
        default:
            return .black.opacity(opacity)
        }
    }

    static func scrubberThumbFillColor(colorScheme: ColorScheme) -> Color {
        switch colorScheme {
        case .dark:
            return .white
        default:
            return Color(nsColor: .controlBackgroundColor)
        }
    }

    static func scrubberThumbBorderColor(colorScheme: ColorScheme) -> Color {
        switch colorScheme {
        case .dark:
            return .black.opacity(0.18)
        default:
            return .black.opacity(0.14)
        }
    }
}

/// The app's accent as a `ShapeStyle`, greyed automatically while its window is not key.
///
/// This is the single place the inactive window decision is made for custom drawn UI.
/// Because a `ShapeStyle` resolves against the environment it is handed, every call site
/// gets the behavior without reading `\.appearsActive` itself, which keeps the rule in one
/// file instead of scattered across two dozen views.
///
/// Use it anywhere a `ShapeStyle` is accepted: `.foregroundStyle(.spotiglassAccent)`,
/// `.fill(.spotiglassAccent)`, or `SpotiglassAccentStyle().opacity(0.18)` when it needs
/// to be softened.
struct SpotiglassAccentStyle: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color {
        SpotiglassDesign.accent(appearsActive: environment.appearsActive, look: environment.waxCustomLook)
    }
}

extension ShapeStyle where Self == SpotiglassAccentStyle {
    /// The system accent, greyed automatically while its window is not the key window.
    static var spotiglassAccent: SpotiglassAccentStyle { SpotiglassAccentStyle() }
}

struct GlassPanel<Content: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme

    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .background(panelBackground)
            .clipShape(RoundedRectangle(cornerRadius: SpotiglassDesign.cornerL, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: SpotiglassDesign.cornerL, style: .continuous)
                    .strokeBorder(borderStyle, lineWidth: contrast == .increased ? 1.5 : 1)
            }
            .shadow(color: .black.opacity(reduceTransparency ? 0 : 0.12), radius: 18, y: 10)
    }

    @Environment(\.waxCustomLook) private var look

    @ViewBuilder
    private var panelBackground: some View {
        ZStack {
            if reduceTransparency {
                Color(nsColor: .windowBackgroundColor)
            } else {
                Rectangle().fill(.regularMaterial)
            }
            if let look { LookTintLayer(look: look, floating: true) }
        }
    }

    private var borderStyle: Color {
        SpotiglassDesign.glassPanelBorderColor(contrast: contrast, colorScheme: colorScheme)
    }
}

/// Behind the full-window cards: the welcome screen, signing in, Apple Music access and loading.
/// Each card carries the app's name as its heading, so the bar above it shows no title; the
/// window keeps the name for the Window menu and VoiceOver (#495).
struct ShellBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.waxCustomLook) private var look

    var body: some View {
        ZStack {
            Color(nsColor: reduceTransparency ? .windowBackgroundColor : .underPageBackgroundColor)
            if let look { LookTintLayer(look: look) }
        }
        .ignoresSafeArea()
        .toolbar(removing: .title)
    }
}

// MARK: - The Wax look (#783)

/// The look the main window has since #976, and Settings and the pop-out next: warm translucent
/// glass that picks up the wallpaper, glossy squircle icons, and near-white cards on it. Every
/// value of that look lives here, so the surfaces that take it on later use the same ones.
enum WaxLook {
    /// A color from 0-255 channels, as the mockups give them.
    private static func rgb(_ red: Double, _ green: Double, _ blue: Double, _ opacity: Double = 1) -> Color {
        Color(.sRGB, red: red / 255, green: green / 255, blue: blue / 255, opacity: opacity)
    }

    // MARK: Window glass

    /// The tint over the blurred wallpaper: peach at the top, lilac lower down; in dark mode a
    /// smoky warm brown going plum. Translucent, so the wallpaper still shows through.
    static func windowTint(colorScheme: ColorScheme) -> LinearGradient {
        let stops: [Gradient.Stop] =
            colorScheme == .dark
            ? [
                .init(color: rgb(52, 40, 34, 0.80), location: 0),
                .init(color: rgb(44, 36, 40, 0.78), location: 0.6),
                .init(color: rgb(40, 36, 54, 0.76), location: 1),
            ]
            : [
                .init(color: rgb(252, 236, 224, 0.80), location: 0),
                .init(color: rgb(246, 232, 226, 0.74), location: 0.55),
                .init(color: rgb(232, 224, 240, 0.70), location: 1),
            ]
        // A little off vertical, like light falling in from the top left.
        return LinearGradient(
            stops: stops, startPoint: UnitPoint(x: 0.42, y: 0), endPoint: UnitPoint(x: 0.58, y: 1))
    }

    /// What makes the sidebar a touch lighter than the content beside it (darker in dark mode).
    static func sidebarWash(colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? .black.opacity(0.08) : .white.opacity(0.16)
    }

    /// The hairline between the sidebar and the content.
    static func hairline(colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? .white.opacity(0.08) : rgb(60, 40, 20, 0.10)
    }

    /// The hairline without the warm tone, for a look of your own.
    static func neutralHairline(colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? .white.opacity(0.08) : .black.opacity(0.10)
    }

    // MARK: Cards

    static let cardCornerRadius: CGFloat = 12

    /// A card on the glass: nearly white in light mode, a soft lighter pane in dark mode.
    static func cardFill(colorScheme: ColorScheme, contrast: ColorSchemeContrast) -> Color {
        switch (colorScheme, contrast) {
        case (.dark, .increased): .white.opacity(0.14)
        case (.dark, _): .white.opacity(0.075)
        case (_, .increased): .white
        default: .white.opacity(0.86)
        }
    }

    static func cardRim(colorScheme: ColorScheme, contrast: ColorSchemeContrast) -> Color {
        if contrast == .increased { return .primary.opacity(0.35) }
        return colorScheme == .dark ? .white.opacity(0.05) : rgb(60, 30, 10, 0.06)
    }

    // MARK: Small keyboard shortcut cap

    static let capHeight: CGFloat = 20
    static let capCornerRadius: CGFloat = 6
    static let capHorizontalPadding: CGFloat = SpotiglassDesign.spacingXS

    static func capFill(colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? .white.opacity(0.10) : rgb(60, 40, 20, 0.075)
    }

    // MARK: Floating glass (the player bar)

    static let floatingGlassCornerRadius: CGFloat = 16

    static func floatingGlassFill(colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? rgb(60, 50, 46, 0.66) : rgb(255, 252, 248, 0.72)
    }

    static func floatingGlassRim(colorScheme: ColorScheme, contrast: ColorSchemeContrast) -> Color {
        if contrast == .increased { return .primary.opacity(0.35) }
        return colorScheme == .dark ? .black.opacity(0.5) : rgb(60, 40, 20, 0.12)
    }

    /// The thin light edge along the top of a piece of glass.
    static func glassHighlight(colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? .white.opacity(0.12) : .white.opacity(0.9)
    }

    static func floatingGlassShadow(colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? .black.opacity(0.35) : rgb(40, 20, 10, 0.14)
    }

    static let floatingGlassShadowRadius: CGFloat = 15
    static let floatingGlassShadowY: CGFloat = 10

    // MARK: Icon tiles

    /// One color per kind of place, a gradient lighter at the top, as on the icons in Radian's
    /// settings. `accent` follows the system accent color (Liked Songs). With a look of your own
    /// every tile takes its main color (#1205).
    enum TileColor: Equatable {
        case orange, purple, blue, pink, indigo, teal, green, gray, yellow, red, accent

        /// The glyph on a tile: white on the Wax look's colors. A look's accent is light in dark
        /// mode, where a white glyph wouldn't read, so there the glyph is picked by the color's own
        /// luminance, like a label on an accent fill (#1205).
        static func glyph(look: AppLook?) -> Color {
            look.map { SpotiglassDesign.onAccent(look: $0) } ?? .white
        }

        func gradient(look: AppLook?) -> (top: Color, bottom: Color) {
            if let look {
                let accents = LookAccentCache.shared.accents(look)
                return (accents.tileTop, accents.accentColor)
            }
            return gradient
        }

        var gradient: (top: Color, bottom: Color) {
            switch self {
            case .orange: (rgb(255, 173, 92), rgb(255, 127, 31))
            case .purple: (rgb(195, 139, 255), rgb(154, 76, 242))
            case .blue: (rgb(95, 176, 255), rgb(22, 119, 255))
            case .pink: (rgb(255, 122, 168), rgb(240, 61, 124))
            case .indigo: (rgb(143, 139, 255), rgb(91, 76, 240))
            case .teal: (rgb(87, 214, 232), rgb(20, 169, 198))
            case .green: (rgb(105, 219, 134), rgb(45, 187, 85))
            case .gray: (rgb(169, 166, 171), rgb(127, 124, 131))
            case .yellow: (rgb(255, 210, 94), rgb(243, 167, 18))
            case .red: (rgb(255, 123, 114), rgb(242, 66, 58))
            case .accent: (WaxLook.accentTileTop, SpotiglassDesign.controlAccent)
            }
        }
    }

    /// The system accent lifted toward white, for the top of an accent tile.
    private static let accentTileTop = Color(
        nsColor: NSColor(name: nil) { appearance in
            var top = NSColor.controlAccentColor
            appearance.performAsCurrentDrawingAppearance {
                top = NSColor.controlAccentColor.blended(withFraction: 0.32, of: .white) ?? .controlAccentColor
            }
            return top
        })

    /// A tile's corners, as a share of its size: the squircle of an app icon.
    static let tileCornerShare: CGFloat = 0.275
    /// The symbol's point size as a share of its tile.
    static let tileGlyphShare: CGFloat = 0.55

    /// The tile next to a page's title.
    static let pageTileSize: CGFloat = 28
    /// Gap between a page's tile and its title.
    static let pageTitleSpacing: CGFloat = SpotiglassDesign.spacingXS
}

/// The window's glass: the wallpaper behind the window, blurred, under the warm tint. With
/// Reduce Transparency on it is the plain window background under the same tint, solid.
struct WaxWindowGlass: View {
    enum Region {
        case content, sidebar
    }

    var region: Region = .content

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.displayScale) private var displayScale
    @Environment(\.waxCustomLook) private var look

    var body: some View {
        ZStack(alignment: .trailing) {
            if reduceTransparency {
                Color(nsColor: .windowBackgroundColor)
            } else {
                WaxBehindWindowBlur()
            }
            if let look {
                LookTintLayer(look: look)
            } else {
                WaxLook.windowTint(colorScheme: colorScheme)
            }
            if region == .sidebar {
                WaxLook.sidebarWash(colorScheme: colorScheme)
                // The hairline between the sidebar and the content: one pixel. Neutral with a look
                // of your own, so no warm brown is left on another color.
                (look == nil
                    ? WaxLook.hairline(colorScheme: colorScheme) : WaxLook.neutralHairline(colorScheme: colorScheme))
                    .frame(width: 1 / displayScale)
            }
        }
        .accessibilityHidden(true)
    }
}

/// The blurred wallpaper behind the window. Drawn by the window server, so it costs the app
/// nothing per frame.
private struct WaxBehindWindowBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// A glossy squircle icon: a colored gradient, lighter at the top, a thin light rim and a tiny
/// shadow, with a white symbol on it. Used for places that have no cover of their own.
struct WaxIconTile: View {
    let systemImage: String
    var color: WaxLook.TileColor
    var size: CGFloat
    /// The tile's corners; the app icon squircle unless a caller lines it up with covers.
    var cornerRadius: CGFloat?
    var glyphShare: CGFloat = WaxLook.tileGlyphShare

    @Environment(\.waxCustomLook) private var look

    private var radius: CGFloat { cornerRadius ?? size * WaxLook.tileCornerShare }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let colors = color.gradient(look: look)
        shape
            .fill(LinearGradient(colors: [colors.top, colors.bottom], startPoint: .top, endPoint: .bottom))
            .overlay {
                Image(systemName: systemImage)
                    .font(.system(size: size * glyphShare, weight: .semibold))
                    .foregroundStyle(WaxLook.TileColor.glyph(look: look))
                    .symbolRenderingMode(.monochrome)
            }
            .overlay {
                // The rim: brighter along the top edge, where light catches it.
                shape.strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.5), .white.opacity(0.2)], startPoint: .top, endPoint: .bottom),
                    lineWidth: 0.5
                )
            }
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.18), radius: 0.75, y: 0.5)
            .accessibilityHidden(true)
    }
}

/// A card on the window's glass (Home's quick tiles, and Settings' groups later).
struct WaxCardModifier: ViewModifier {
    var cornerRadius: CGFloat = WaxLook.cardCornerRadius

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(shape.fill(WaxLook.cardFill(colorScheme: colorScheme, contrast: contrast)))
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(
                    WaxLook.cardRim(colorScheme: colorScheme, contrast: contrast),
                    lineWidth: contrast == .increased ? 1 : 0.5)
            }
    }
}

extension View {
    /// Puts the view on a card on the window's glass, clipped to its rounded corners.
    func waxCard(cornerRadius: CGFloat = WaxLook.cardCornerRadius) -> some View {
        modifier(WaxCardModifier(cornerRadius: cornerRadius))
    }
}

/// A small grey cap showing a keyboard shortcut next to what it opens, like ⌘K beside Search.
struct WaxShortcutCap: View {
    let shortcut: CommandShortcut

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(verbatim: shortcut.displayChips.joined())
            .waxFont(.callout.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, WaxLook.capHorizontalPadding)
            .frame(height: WaxLook.capHeight)
            .background(
                RoundedRectangle(cornerRadius: WaxLook.capCornerRadius, style: .continuous)
                    .fill(WaxLook.capFill(colorScheme: colorScheme))
            )
            .fixedSize()
    }
}

/// A piece of glass floating over the window: rounded, inset from the edges, with a light rim
/// and a soft shadow. The player bar sits on one.
struct WaxFloatingGlass<Content: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.waxCustomLook) private var look

    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: WaxLook.floatingGlassCornerRadius, style: .continuous)
        content
            .background {
                if let look {
                    ZStack {
                        if reduceTransparency {
                            shape.fill(Color(nsColor: .windowBackgroundColor))
                        } else {
                            shape.fill(.thinMaterial)
                        }
                        LookTintLayer(look: look, floating: true).clipShape(shape)
                    }
                } else if reduceTransparency {
                    shape.fill(Color(nsColor: .windowBackgroundColor))
                } else {
                    ZStack {
                        shape.fill(.thinMaterial)
                        shape.fill(WaxLook.floatingGlassFill(colorScheme: colorScheme))
                    }
                }
            }
            .clipShape(shape)
            .overlay {
                ZStack {
                    shape.strokeBorder(
                        WaxLook.floatingGlassRim(colorScheme: colorScheme, contrast: contrast),
                        lineWidth: contrast == .increased ? 1.5 : 0.5)
                    // The light along the top edge.
                    shape.inset(by: 0.5)
                        .stroke(
                            LinearGradient(
                                stops: [
                                    .init(color: WaxLook.glassHighlight(colorScheme: colorScheme), location: 0),
                                    .init(color: .clear, location: 0.3),
                                ],
                                startPoint: .top, endPoint: .bottom),
                            lineWidth: 0.5)
                }
                .allowsHitTesting(false)
            }
            .shadow(
                color: reduceTransparency ? .clear : WaxLook.floatingGlassShadow(colorScheme: colorScheme),
                radius: WaxLook.floatingGlassShadowRadius, y: WaxLook.floatingGlassShadowY)
    }
}
