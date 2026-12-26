import AppKit
import SwiftUI
import ViewInspector
import XCTest

@testable import Spotiglass

/// macOS colors only the key window's controls. AppKit and the standard SwiftUI controls
/// do that themselves; everything this app draws by hand goes through
/// `SpotiglassDesign.accent(appearsActive:)` and `SpotiglassAccentStyle`, so these tests
/// pin down that decision rather than the rendering it feeds.
@MainActor
final class InactiveWindowAppearanceTests: XCTestCase {
    override func tearDown() {
        ViewTestHost.tearDownAll()
        super.tearDown()
    }

    // MARK: - The decision

    func testAccentKeepsTheSystemAccentWhileTheWindowIsKey() {
        XCTAssertEqual(SpotiglassDesign.accent(appearsActive: true), SpotiglassDesign.controlAccent)
    }

    func testAccentDiffersFromTheSystemAccentWhileTheWindowIsInactive() {
        XCTAssertNotEqual(SpotiglassDesign.accent(appearsActive: false), SpotiglassDesign.controlAccent)
        XCTAssertEqual(SpotiglassDesign.accent(appearsActive: false), SpotiglassDesign.inactiveAccent)
    }

    func testInactiveAccentCarriesNoColor() throws {
        let resolved = try XCTUnwrap(
            NSColor(SpotiglassDesign.accent(appearsActive: false)).usingColorSpace(.sRGB)
        )
        XCTAssertEqual(resolved.saturationComponent, 0, accuracy: 0.001)
    }

    func testInactiveAccentStaysOpaqueSoSubduedControlsKeepTheirWeight() throws {
        let resolved = try XCTUnwrap(
            NSColor(SpotiglassDesign.accent(appearsActive: false)).usingColorSpace(.sRGB)
        )
        XCTAssertEqual(resolved.alphaComponent, 1, accuracy: 0.001)
        XCTAssertGreaterThan(resolved.brightnessComponent, 0)
    }

    // MARK: - The desaturation itself

    func testSubduingDrainsSaturationAndKeepsHueBrightnessAndAlpha() throws {
        let vivid = NSColor(hue: 0.6, saturation: 0.9, brightness: 0.7, alpha: 0.8)
        let subdued = try XCTUnwrap(
            SpotiglassDesign.subduedForInactiveWindow(vivid).usingColorSpace(.sRGB)
        )

        XCTAssertEqual(subdued.saturationComponent, 0, accuracy: 0.001)
        XCTAssertEqual(subdued.brightnessComponent, 0.7, accuracy: 0.01)
        XCTAssertEqual(subdued.alphaComponent, 0.8, accuracy: 0.01)
    }

    func testSubduingWithAFullScaleLeavesAColorAlone() throws {
        let vivid = NSColor(hue: 0.1, saturation: 0.8, brightness: 0.6, alpha: 1)
        let untouched = try XCTUnwrap(
            SpotiglassDesign.subduedForInactiveWindow(vivid, saturationScale: 1).usingColorSpace(.sRGB)
        )

        XCTAssertEqual(untouched.saturationComponent, 0.8, accuracy: 0.01)
        XCTAssertEqual(untouched.hueComponent, 0.1, accuracy: 0.01)
    }

    func testSubduingWithAPartialScaleFadesRatherThanGreys() throws {
        let vivid = NSColor(hue: 0.35, saturation: 0.8, brightness: 0.6, alpha: 1)
        let faded = try XCTUnwrap(
            SpotiglassDesign.subduedForInactiveWindow(vivid, saturationScale: 0.25).usingColorSpace(.sRGB)
        )

        XCTAssertEqual(faded.saturationComponent, 0.2, accuracy: 0.01)
    }

    func testSubduingClampsAScaleThatWouldOversaturate() throws {
        let vivid = NSColor(hue: 0.35, saturation: 0.8, brightness: 0.6, alpha: 1)
        let clamped = try XCTUnwrap(
            SpotiglassDesign.subduedForInactiveWindow(vivid, saturationScale: 4).usingColorSpace(.sRGB)
        )

        XCTAssertEqual(clamped.saturationComponent, 1, accuracy: 0.001)
    }

    func testTheInactiveSaturationTokenGreysRatherThanFades() {
        XCTAssertEqual(SpotiglassDesign.inactiveWindowAccentSaturation, 0)
    }

    // MARK: - Readable in light mode (#1453)

    /// What macOS resolves `controlAccentColor` to in light mode for each accent in System
    /// Settings, and in dark mode where that is another color (read on macOS 27).
    private static let macAccents: [(name: String, light: NSColor, dark: NSColor)] = [
        ("red", srgb(0.8784, 0.2196, 0.2431), srgb(1, 0.3216, 0.3412)),
        ("orange", srgb(0.9686, 0.5098, 0.1059), srgb(0.9686, 0.5098, 0.1059)),
        ("yellow", srgb(1, 0.7804, 0.1490), srgb(1, 0.7765, 0)),
        ("green", srgb(0.3843, 0.7294, 0.2745), srgb(0.3843, 0.7294, 0.2745)),
        ("blue", srgb(0, 0.4784, 1), srgb(0, 0.4784, 1)),
        ("purple", srgb(0.5843, 0.2392, 0.5882), srgb(0.6471, 0.3137, 0.6549)),
        ("pink", srgb(0.9686, 0.3098, 0.6196), srgb(0.9686, 0.3098, 0.6196)),
        ("graphite", srgb(0.5961, 0.5961, 0.5961), srgb(0.5490, 0.5490, 0.5490)),
    ]

    /// The song list and its marked row in a light background window, read off the screen.
    private static let lightSurfaces: [(name: String, color: NSColor)] = [
        ("list", srgb(0.937, 0.906, 0.906)),
        ("marked row", srgb(0.871, 0.831, 0.824)),
    ]

    private static let looks = [
        AppLook(colors: [LookColor(hue: 0.05, reach: 0.8)]),
        AppLook(colors: [LookColor(hue: 0.28, reach: 1)]),
        AppLook(colors: [LookColor(hue: 0.68, reach: 0.65)]),
        AppLook(colors: [LookColor(hue: 0.5, reach: 0)]),
    ]

    private static func srgb(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    }

    private func resolved(_ color: NSColor, in name: NSAppearance.Name) throws -> NSColor {
        var out: NSColor?
        try XCTUnwrap(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
            out = color.usingColorSpace(.sRGB)
        }
        return try XCTUnwrap(out)
    }

    private func assertReadsInLightMode(_ grey: NSColor, _ name: String, line: UInt = #line) throws {
        XCTAssertEqual(grey.saturationComponent, 0, accuracy: 0.001, name, line: line)
        for surface in Self.lightSurfaces {
            let ratio = try grey.contrastRatio(with: surface.color)
            XCTAssertGreaterThanOrEqual(
                ratio, 3, "\(name) on the \(surface.name) only reaches \(ratio):1", line: line)
        }
    }

    func testEveryMacAccentsGreyReadsInALightBackgroundWindow() throws {
        for accent in Self.macAccents {
            let grey = SpotiglassDesign.greyedForInactiveWindow(accent.light)
            for name in [NSAppearance.Name.aqua, .accessibilityHighContrastAqua] {
                try assertReadsInLightMode(resolved(grey, in: name), "\(accent.name), \(name.rawValue)")
            }
        }
    }

    func testALooksGreyReadsInALightBackgroundWindow() throws {
        for look in Self.looks {
            let grey = NSColor(SpotiglassDesign.accent(appearsActive: false, look: look))
            try assertReadsInLightMode(resolved(grey, in: .aqua), "look with hue \(look.main.hue)")
        }
    }

    func testDarkModeKeepsTheAccentsBrightness() throws {
        for accent in Self.macAccents {
            let grey = try resolved(SpotiglassDesign.greyedForInactiveWindow(accent.dark), in: .darkAqua)
            XCTAssertEqual(grey.saturationComponent, 0, accuracy: 0.001, accent.name)
            XCTAssertEqual(
                grey.brightnessComponent, accent.dark.brightnessComponent, accuracy: 0.005, accent.name)
        }
    }

    /// The color the bars are really painted with, in a window of that appearance.
    private func barColor<Content: View>(of view: Content, scheme: ColorScheme, active: Bool) throws -> NSColor {
        func bars(in view: NSView) -> WaveformBarsView? {
            (view as? WaveformBarsView) ?? view.subviews.lazy.compactMap { bars(in: $0) }.first
        }
        let host = NSHostingView(
            rootView: view.environment(\.colorScheme, scheme).environment(\.appearsActive, active))
        host.frame = CGRect(x: 0, y: 0, width: 40, height: 40)
        host.layoutSubtreeIfNeeded()
        let color = try XCTUnwrap(bars(in: host)?.layer?.sublayers?.first?.backgroundColor)
        return try XCTUnwrap(NSColor(cgColor: color)?.usingColorSpace(.sRGB))
    }

    func testThePlayingBarsReadInALightBackgroundWindow() throws {
        for look in [nil] + Self.looks {
            let view = PlayingWaveformIcon(isPlaying: false).environment(\.waxCustomLook, look)
            try assertReadsInLightMode(barColor(of: view, scheme: .light, active: false), "bars")
        }
    }

    /// The queue's bars sit on a dark chip in light mode too: there they stay the light grey.
    func testTheQueuesBarsStayLightOnTheirDarkChip() throws {
        for look in [nil] + Self.looks {
            let badge = PlayingArtworkBadge(isPlaying: false).environment(\.waxCustomLook, look)
            let bars = PlayingWaveformIcon(isPlaying: false).environment(\.waxCustomLook, look)
            let onLight = try barColor(of: badge, scheme: .light, active: false)
            let inDark = try barColor(of: bars, scheme: .dark, active: false)
            XCTAssertEqual(onLight.saturationComponent, 0, accuracy: 0.001)
            XCTAssertEqual(onLight.brightnessComponent, inDark.brightnessComponent, accuracy: 0.005)

            // In front, the badge keeps light mode's own accent.
            let front = try barColor(of: badge, scheme: .light, active: true)
            let frontBars = try barColor(of: bars, scheme: .light, active: true)
            XCTAssertEqual(front, frontBars)
        }
    }

    // MARK: - The shared shape style

    func testAccentStyleResolvesToTheSystemAccentInAKeyWindow() {
        var environment = EnvironmentValues()
        environment.appearsActive = true

        XCTAssertEqual(SpotiglassAccentStyle().resolve(in: environment), SpotiglassDesign.controlAccent)
    }

    func testAccentStyleResolvesToTheSubduedAccentInAnInactiveWindow() {
        var environment = EnvironmentValues()
        environment.appearsActive = false

        XCTAssertEqual(SpotiglassAccentStyle().resolve(in: environment), SpotiglassDesign.inactiveAccent)
        XCTAssertNotEqual(SpotiglassAccentStyle().resolve(in: environment), SpotiglassDesign.controlAccent)
    }

    func testAccentStyleFollowsTheWindowRatherThanAFixedColor() {
        var key = EnvironmentValues()
        key.appearsActive = true
        var inactive = EnvironmentValues()
        inactive.appearsActive = false

        XCTAssertNotEqual(
            SpotiglassAccentStyle().resolve(in: key),
            SpotiglassAccentStyle().resolve(in: inactive)
        )
    }

    func testShorthandAccentStyleIsTheSameDecision() {
        var environment = EnvironmentValues()
        environment.appearsActive = false
        let shorthand: SpotiglassAccentStyle = .spotiglassAccent

        XCTAssertEqual(shorthand.resolve(in: environment), SpotiglassAccentStyle().resolve(in: environment))
    }

    // MARK: - Custom drawn surfaces still render either way

    func testScrubberRendersInAnInactiveWindow() throws {
        let view = ScrubberView(
            progress: ScrubberProgress(
                anchor: PlaybackProgressAnchor(
                    positionMilliseconds: 96_000,
                    anchorDate: Date(),
                    durationMilliseconds: 240_000,
                    isAdvancing: false
                ),
                durationMilliseconds: 240_000
            ),
            onSeek: { _ in },
            onDragUpdate: { _ in }
        )
        .environment(\.appearsActive, false)

        ViewTestHost.host(view, size: CGSize(width: 320, height: 24))
        XCTAssertNoThrow(try view.inspect())
    }

    func testWaveformIconRendersInAnInactiveWindow() throws {
        let view = PlayingWaveformIcon(isPlaying: true).environment(\.appearsActive, false)

        ViewTestHost.host(view, size: CGSize(width: 24, height: 24))
        XCTAssertNoThrow(try view.inspect())
    }

    func testWaveformIconStillHonorsAnExplicitColorOverride() throws {
        let view = PlayingWaveformIcon(isPlaying: false, color: .red)

        ViewTestHost.host(view, size: CGSize(width: 24, height: 24))
        XCTAssertNoThrow(try view.inspect())
    }
}
