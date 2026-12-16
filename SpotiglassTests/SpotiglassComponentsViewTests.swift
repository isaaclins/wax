import SwiftUI
import ViewInspector
import XCTest

@testable import Spotiglass

@MainActor
final class SpotiglassComponentsViewTests: XCTestCase {
    override func tearDown() {
        ViewTestHost.tearDownAll()
        super.tearDown()
    }

    func testGlassButtonRendersLabelSelectedAndDisabled() throws {
        let plain = Button("Action") {}
            .buttonStyle(.spotiglassGlass)
        ViewTestHost.host(plain)
        XCTAssertNoThrow(try plain.inspect().find(text: "Action"))

        let selected = Button("All") {}
            .buttonStyle(.spotiglassGlass(selected: true))
        ViewTestHost.host(selected)
        XCTAssertNoThrow(try selected.inspect().find(text: "All"))

        let disabled = Button("Delete") {}
            .buttonStyle(.spotiglassGlass)
            .disabled(true)
        ViewTestHost.host(disabled)
        XCTAssertNoThrow(try disabled.inspect().find(text: "Delete"))
    }

    func testSurfaceModifiers() throws {
        let surface = Text("Tile")
            .spotiglassSurface(corner: .s, fill: .blue.opacity(0.2), stroke: .primary, strokeWidth: 1)
        ViewTestHost.host(surface)
        XCTAssertNoThrow(try surface.inspect().find(text: "Tile"))

        for corner: SpotiglassSurfaceModifier.CornerSize in [.s, .m, .l] {
            let sized = Text("C")
                .spotiglassSurface(corner: corner)
            ViewTestHost.host(sized)
            XCTAssertNoThrow(try sized.inspect())
        }
    }

    func testHoverScaleAndPressableCardStyle() throws {
        let view = Button("Drag me") {}
            .buttonStyle(PressableCardButtonStyle(pressScale: 0.92))
            .hoverScale(1.05)
        ViewTestHost.host(view)
        XCTAssertNoThrow(try view.inspect().find(text: "Drag me"))
    }

    /// A background window drains the accent's saturation but keeps its brightness, so the
    /// default blue accent resolves to white. The selected pill used to inherit a light
    /// label there and became unreadable, which no unit test could see.
    func testContrastingLabelFlipsWithBackgroundLuminance() {
        XCTAssertEqual(SpotiglassDesign.contrastingLabel(on: .white), .black)
        XCTAssertEqual(SpotiglassDesign.contrastingLabel(on: .black), .white)

        let systemBlue = NSColor(srgbRed: 0.0, green: 0.478, blue: 1.0, alpha: 1)
        XCTAssertEqual(
            SpotiglassDesign.contrastingLabel(on: systemBlue), .white,
            "macOS paints white on the accent; a strict WCAG crossover would flip this to black")

        let drained = SpotiglassDesign.subduedForInactiveWindow(systemBlue)
        XCTAssertEqual(
            SpotiglassDesign.contrastingLabel(on: drained), .black,
            "Zero saturation keeps the accent's brightness, so the inactive fill needs a dark label")
    }

    /// 3:1 is the WCAG AA floor for user interface components, which is the right bar here:
    /// the point is that the label never disappears, not that it beats body-text contrast.
    func testContrastingLabelStaysLegibleOnAccentFills() throws {
        func luminance(_ color: NSColor) throws -> CGFloat {
            let rgb = try XCTUnwrap(color.usingColorSpace(.sRGB))
            func linear(_ component: CGFloat) -> CGFloat {
                component <= 0.03928 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(rgb.redComponent)
                + 0.7152 * linear(rgb.greenComponent)
                + 0.0722 * linear(rgb.blueComponent)
        }

        let fills: [NSColor] = [
            .white,
            .black,
            NSColor(srgbRed: 0.0, green: 0.478, blue: 1.0, alpha: 1),
            NSColor(srgbRed: 1.0, green: 0.8, blue: 0.0, alpha: 1),
            NSColor(srgbRed: 0.35, green: 0.35, blue: 0.35, alpha: 1),
        ]
        for fill in fills {
            let label = SpotiglassDesign.contrastingLabel(on: fill)
            let first = try luminance(label)
            let second = try luminance(fill)
            let ratio = (max(first, second) + 0.05) / (min(first, second) + 0.05)
            XCTAssertGreaterThanOrEqual(ratio, 3.0, "label on \(fill) only reaches \(ratio):1")
        }
    }
}

/// Every button and pill in Wax has the look of the window's top bar buttons (#1202).
///
/// Search's filters used to be lower and flatter than the glass buttons right above them, the
/// command palette's chips were a flat tint, the queue's and Settings' buttons the system's
/// bordered look and the lyrics' pill a gradient of its own. These fail as soon as a place
/// draws its own again.
@MainActor
final class UniformButtonLookTests: XCTestCase {
    private func size(of view: some View) -> CGSize {
        let host = NSHostingView(rootView: view.fixedSize())
        host.layoutSubtreeIfNeeded()
        return host.fittingSize
    }

    /// The top bar's glass buttons are 36 pt tall (measured on a macOS 26 window); Search's
    /// filters were 31 pt. A pill and a selected pill are both that tall, and an icon-only
    /// button is the top bar's circle.
    func testPillsAreAsTallAsTheTopBarButtons() {
        let topBarHeight: CGFloat = 36
        XCTAssertEqual(SpotiglassDesign.Layout.glassButtonHeight, topBarHeight)

        let tracks = size(of: Button("Tracks") {}.buttonStyle(.spotiglassGlass(selected: false)))
        let all = size(of: Button("Tracks") {}.buttonStyle(.spotiglassGlass(selected: true)))
        XCTAssertEqual(tracks.height, topBarHeight)
        XCTAssertEqual(all, tracks, "the selected pill is the same pill, only tinted")

        let shuffle = Button {
        } label: {
            Label("Shuffle", systemImage: "shuffle")
        }
        let icon = size(of: shuffle.buttonStyle(.spotiglassGlassIcon))
        XCTAssertEqual(icon, CGSize(width: topBarHeight, height: topBarHeight), "the top bar's circle")

        let disabled = size(of: Button("Delete") {}.buttonStyle(.spotiglassGlass).disabled(true))
        XCTAssertEqual(disabled.height, topBarHeight)
    }

    // MARK: - No look of its own

    /// The button styles the app may use. A new one is a look of its own: the glass style
    /// covers buttons and pills, the others are rows, cards, names and lyric lines, which
    /// show no chrome.
    func testNoViewDefinesAButtonLookOfItsOwn() throws {
        let allowed: Set<String> = [
            "SpotiglassGlassButtonStyle", "PressableCardButtonStyle", "SpotiglassTextLinkStyle",
            "TappableLyricButtonStyle",
        ]
        var found: [String] = []
        for (file, line, text) in try Self.sourceLines() {
            guard let range = text.range(of: #"struct (\w+): (Primitive)?ButtonStyle"#, options: .regularExpression)
            else { continue }
            let name = text[range].split(separator: " ")[1].dropLast()
            if !allowed.contains(String(name)) { found.append("\(file):\(line): \(text)") }
        }
        XCTAssertTrue(found.isEmpty, "Use SpotiglassGlassButtonStyle instead:\n\(found.joined(separator: "\n"))")
    }

    /// The system's bordered looks are not the top bar's glass. `.borderless` is left only to
    /// the top bar itself, whose glass the toolbar draws around it.
    func testNoViewUsesTheSystemsBorderedButtons() throws {
        var found: [String] = []
        for (file, line, text) in try Self.sourceLines() {
            if text.contains(".buttonStyle(.bordered") || text.contains(".buttonStyle(.borderedProminent")
                || text.contains(".buttonStyle(.glass") || text.contains("CommandPaletteFilterChipStyle")
            {
                found.append("\(file):\(line): \(text)")
            }
            if text.contains(".buttonStyle(.borderless)"), !file.hasSuffix("PlaylistBrowserView+Toolbar.swift") {
                found.append("\(file):\(line): \(text)")
            }
        }
        XCTAssertTrue(
            found.isEmpty, "Use .buttonStyle(.spotiglassGlass) instead:\n\(found.joined(separator: "\n"))")
    }

    /// A hand-drawn capsule behind a control or notice is a pill of its own. The ones left
    /// are not buttons or pills: text badges inside a row, the search field, the drag
    /// preview and the timing readout over a held lyric line.
    func testNoViewPaintsAPillOfItsOwn() throws {
        let notPills: [(file: String, snippet: String)] = [
            ("", ".background(.secondary.opacity(0.15), in: Capsule())"),  // "Explicit" badges
            ("PinnedRowView.swift", ".background(.quaternary, in: Capsule())"),  // "Unavailable" badge
            ("PinnedRowView.swift", ".background(.regularMaterial, in: Capsule(style: .continuous))"),  // drag preview
            ("CatalogSearchView.swift", ".background(.quaternary.opacity(0.5), in: Capsule())"),  // search field
            ("ImmersiveLyricsScrollViews.swift", ".background(.black.opacity(0.55), in: Capsule())"),  // timing readout
        ]
        var found: [String] = []
        for (file, line, text) in try Self.sourceLines() where text.contains("in: Capsule") {
            guard !text.hasPrefix(".glassEffect(") else { continue }
            let known = notPills.contains { text == $0.snippet && ($0.file.isEmpty || file.hasSuffix($0.file)) }
            if !known { found.append("\(file):\(line): \(text)") }
        }
        XCTAssertTrue(
            found.isEmpty,
            "Use .spotiglassGlassCapsule() or a glass button instead:\n\(found.joined(separator: "\n"))")
    }

    /// `(file, line number, trimmed text)` for every line of the app's Swift sources.
    private static func sourceLines() throws -> [(String, Int, String)] {
        let repositoryURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let sourceURL = repositoryURL.appendingPathComponent("Spotiglass", isDirectory: true)
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: sourceURL, includingPropertiesForKeys: nil))
        var lines: [(String, Int, String)] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let relative = url.path.replacingOccurrences(of: repositoryURL.path + "/", with: "")
            let text = try String(contentsOf: url, encoding: .utf8)
            for (index, line) in text.components(separatedBy: "\n").enumerated() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.hasPrefix("//") else { continue }
                lines.append((relative, index + 1, trimmed))
            }
        }
        return lines
    }
}
