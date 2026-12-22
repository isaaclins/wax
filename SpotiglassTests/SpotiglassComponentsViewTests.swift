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

    /// #1212 came back if the glass pill's body painted a selected title with anything but
    /// `selectedTitle`: in a background window a fixed white vanishes on the white tint. This
    /// reads the color the body hands the title, for a background and a key window, light and
    /// dark, the Wax look and a look of my own, without drawing the glass (#1250).
    func testTheSelectedGlassPillPaintsItsTitleWithTheSelectedTitleColor() throws {
        let style = SpotiglassGlassButtonStyle(isSelected: true)
        let body = try style.inspect(isPressed: false)
            .find(SpotiglassGlassButtonBody<ButtonStyleConfiguration.Label>.self).actualView()
        XCTAssertTrue(body.isSelected, "the style's body draws the selected pill")

        // A light look's accent takes a dark title, the Wax accent a white one, so a title
        // fixed to either color fails somewhere below.
        let light = AppLook(colors: [LookColor(hue: 0.15, reach: 0.9)])
        var titles: Set<String> = []
        for look in [nil, light] {
            for active in [false, true] {
                let label = "active \(active), look \(look == nil ? "Wax" : "own")"
                // The body hands the face the window state and look it is shown in.
                let face = try SpotiglassGlassButtonBody(
                    label: Text("All"), isSelected: true, isIconOnly: false, isCompact: false
                )
                .environment(\.appearsActive, active)
                .environment(\.waxCustomLook, look)
                .inspect().find(SpotiglassGlassButtonFace<Text>.self).actualView()
                XCTAssertEqual(face.appearsActive, active, label)
                XCTAssertEqual(face.look, look, label)

                let paint = try XCTUnwrap(
                    try face.inspect().find(text: "All")
                        .foregroundStyleShapeStyle(SpotiglassGlassTitleStyle.self).selected, label)
                for name in [NSAppearance.Name.darkAqua, .aqua] {
                    let appearance = try XCTUnwrap(NSAppearance(named: name))
                    var got: NSColor?
                    var want: NSColor?
                    appearance.performAsCurrentDrawingAppearance {
                        got = NSColor(paint).usingColorSpace(.sRGB)
                        want = NSColor(SpotiglassGlassButtonStyle.selectedTitle(appearsActive: active, look: look))
                            .usingColorSpace(.sRGB)
                    }
                    let gotColor = try XCTUnwrap(got, "\(name.rawValue), \(label)")
                    let wantColor = try XCTUnwrap(want, "\(name.rawValue), \(label)")
                    XCTAssertEqual(
                        gotColor.redComponent, wantColor.redComponent, accuracy: 0.002, "\(name.rawValue), \(label)")
                    XCTAssertEqual(
                        gotColor.greenComponent, wantColor.greenComponent, accuracy: 0.002, "\(name.rawValue), \(label)"
                    )
                    XCTAssertEqual(
                        gotColor.blueComponent, wantColor.blueComponent, accuracy: 0.002, "\(name.rawValue), \(label)")
                    XCTAssertEqual(
                        gotColor.alphaComponent, wantColor.alphaComponent, accuracy: 0.002, "\(name.rawValue), \(label)"
                    )
                    titles.insert(String(format: "%.2f", wantColor.brightnessComponent))
                }
            }
        }
        XCTAssertGreaterThan(titles.count, 1, "the cases cover a light and a dark title")

        let unselected = SpotiglassGlassButtonFace(
            label: Text("All"), isSelected: false, isIconOnly: false, isCompact: false, isEnabled: true,
            appearsActive: false, look: nil)
        XCTAssertNil(
            try unselected.inspect().find(text: "All").foregroundStyleShapeStyle(SpotiglassGlassTitleStyle.self)
                .selected,
            "an unselected title stays primary")
    }

    /// The title style paints exactly what it holds: a title drawn with it is the same bitmap as
    /// one drawn with that color, or with `.primary` when it holds none. Only text is rendered,
    /// no glass, so this doesn't depend on the machine's window server (#1250).
    func testTheGlassTitleStylePaintsTheColorItHolds() throws {
        func bitmap(_ style: some ShapeStyle, _ scheme: ColorScheme) throws -> Data {
            let renderer = ImageRenderer(
                content: Text("All").font(.system(size: 20, weight: .bold)).foregroundStyle(style)
                    .padding(4).environment(\.colorScheme, scheme))
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.cgImage)
            return try XCTUnwrap(image.dataProvider?.data as Data?)
        }

        let light = AppLook(colors: [LookColor(hue: 0.15, reach: 0.9)])
        let colors =
            [Color.white, .black]
            + [nil, light].flatMap { look in
                [false, true].map { SpotiglassGlassButtonStyle.selectedTitle(appearsActive: $0, look: look) }
            }
        for scheme in [ColorScheme.dark, .light] {
            for color in colors {
                XCTAssertEqual(
                    try bitmap(SpotiglassGlassTitleStyle(selected: color), scheme), try bitmap(color, scheme),
                    "\(scheme): the title is painted \(color)")
            }
            XCTAssertEqual(
                try bitmap(SpotiglassGlassTitleStyle(selected: nil), scheme), try bitmap(.primary, scheme),
                "\(scheme): an unselected title is painted primary")
            XCTAssertNotEqual(
                try bitmap(SpotiglassGlassTitleStyle(selected: .white), scheme),
                try bitmap(SpotiglassGlassTitleStyle(selected: .black), scheme),
                "\(scheme): the renders show the title's color")
        }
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
        let fills: [NSColor] = [
            .white,
            .black,
            NSColor(srgbRed: 0.0, green: 0.478, blue: 1.0, alpha: 1),
            NSColor(srgbRed: 1.0, green: 0.8, blue: 0.0, alpha: 1),
            NSColor(srgbRed: 0.35, green: 0.35, blue: 0.35, alpha: 1),
        ]
        for fill in fills {
            let label = SpotiglassDesign.contrastingLabel(on: fill)
            let ratio = try label.contrastRatio(with: fill)
            XCTAssertGreaterThanOrEqual(ratio, 3.0, "label on \(fill) only reaches \(ratio):1")
        }
    }

    /// With orange or green the selected pill's white title sat at about 2:1 (#1243). `accent` is
    /// what macOS resolves `controlAccentColor` to for each accent in System Settings, `drawn` the
    /// color its glass really has on screen, which is lighter (both read on macOS 27).
    func testSelectedPillTitleReadsOnEveryMacAccent() throws {
        func srgb(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> NSColor {
            NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
        }
        let blue = srgb(0, 0.4784, 1)
        let fills: [(name: String, accent: NSColor, drawn: NSColor)] = [
            ("red, light", srgb(0.8784, 0.2196, 0.2431), srgb(0.90, 0.30, 0.30)),
            ("red, dark", srgb(1, 0.3216, 0.3412), srgb(1, 0.46, 0.45)),
            ("orange, light", srgb(0.9686, 0.5098, 0.1059), srgb(0.97, 0.57, 0.13)),
            ("orange, dark", srgb(0.9686, 0.5098, 0.1059), srgb(0.98, 0.60, 0.18)),
            ("yellow, light", srgb(1, 0.7804, 0.1490), srgb(0.99, 0.80, 0.18)),
            ("yellow, dark", srgb(1, 0.7765, 0), srgb(1, 0.81, 0)),
            ("green, light", srgb(0.3843, 0.7294, 0.2745), srgb(0.44, 0.75, 0.34)),
            ("green, dark", srgb(0.3843, 0.7294, 0.2745), srgb(0.47, 0.77, 0.37)),
            ("blue, light", blue, srgb(0, 0.56, 0.99)),
            ("blue, dark", blue, srgb(0, 0.58, 1)),
            ("purple, light", srgb(0.5843, 0.2392, 0.5882), srgb(0.65, 0.33, 0.64)),
            ("purple, dark", srgb(0.6471, 0.3137, 0.6549), srgb(0.72, 0.43, 0.72)),
            ("pink, light", srgb(0.9686, 0.3098, 0.6196), srgb(0.98, 0.40, 0.67)),
            ("pink, dark", srgb(0.9686, 0.3098, 0.6196), srgb(0.98, 0.46, 0.70)),
            ("graphite, light", srgb(0.5961, 0.5961, 0.5961), srgb(0.80, 0.79, 0.79)),
            ("graphite, dark", srgb(0.5490, 0.5490, 0.5490), srgb(0.58, 0.57, 0.57)),
        ]
        for fill in fills {
            let label = SpotiglassDesign.contrastingLabel(on: fill.accent)
            for (surface, color) in [("accent", fill.accent), ("drawn glass", fill.drawn)] {
                let ratio = try label.contrastRatio(with: color)
                XCTAssertGreaterThanOrEqual(ratio, 3, "\(fill.name), \(surface): the title only reaches \(ratio):1")
            }
        }

        // The default blue keeps the white title macOS itself puts on the accent.
        XCTAssertEqual(SpotiglassDesign.contrastingLabel(on: blue), .white)
    }

    /// In a background window macOS draws the selected pill as one grey, whatever the accent or
    /// look: a dark one in dark mode, a light one in light mode (read on macOS 27). The title has
    /// to read on that grey, not on the accent it no longer shows (#1243).
    func testSelectedPillTitleReadsOnTheGreyOfABackgroundWindow() throws {
        let looks = [nil, AppLook(colors: [LookColor(hue: 0.15, reach: 0.9)])]
        let drawn: [(NSAppearance.Name, NSColor)] = [
            (.aqua, NSColor(srgbRed: 0.87, green: 0.85, blue: 0.83, alpha: 1)),
            (.darkAqua, NSColor(srgbRed: 0.49, green: 0.46, blue: 0.46, alpha: 1)),
        ]
        for look in looks {
            for (name, grey) in drawn {
                var title: NSColor?
                try XCTUnwrap(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
                    title = NSColor(SpotiglassGlassButtonStyle.selectedTitle(appearsActive: false, look: look))
                        .usingColorSpace(.sRGB)
                }
                let ratio = try XCTUnwrap(title).contrastRatio(with: grey)
                XCTAssertGreaterThanOrEqual(ratio, 4, "\(name.rawValue): the title only reaches \(ratio):1")
                XCTAssertEqual(try XCTUnwrap(title).brightnessComponent, name == .darkAqua ? 1 : 0, accuracy: 0.01)
            }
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
    /// preview, the timing readout over a held lyric line and the value over a held Edit Look slider.
    func testNoViewPaintsAPillOfItsOwn() throws {
        let notPills: [(file: String, snippet: String)] = [
            ("", ".background(.secondary.opacity(0.15), in: Capsule())"),  // "Explicit" badges
            ("PinnedRowView.swift", ".background(.quaternary, in: Capsule())"),  // "Unavailable" badge
            ("PinnedRowView.swift", ".background(.regularMaterial, in: Capsule(style: .continuous))"),  // drag preview
            ("CatalogSearchView.swift", ".background(.quaternary.opacity(0.5), in: Capsule())"),  // search field
            ("ImmersiveLyricsScrollViews.swift", ".background(.black.opacity(0.55), in: Capsule())"),  // timing readout
            ("LookEditorView.swift", ".background(.primary, in: Capsule())"),  // Edit Look slider's value readout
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

    /// A button with no style at all is macOS's push button, a look of its own: Search's "Load
    /// more results" was one, right under the glass filters, and the scans above can't see a style
    /// that isn't named. Every button needs a style, on itself or on a view around it in the same
    /// file, unless it is a menu item, an alert's button, a toolbar item or an accessibility
    /// action, which the system draws.
    func testNoButtonFallsBackToTheSystemPushButton() throws {
        var found: [String] = []
        for (file, text) in try Self.sourceFiles() {
            // Settings sets the glass on all of its panes at once (SpotiglassSettingsView).
            if file.contains("/Settings/") || file.hasSuffix("CommandPaletteSettingsView.swift") { continue }
            let code = Array(SwiftSourceScan.blankingCommentsAndStrings(text))
            for start in SwiftSourceScan.buttonStarts(in: code)
            where !SwiftSourceScan.buttonHasALook(at: start, in: code) {
                let line = code[..<start].filter { $0 == "\n" }.count + 1
                found.append("\(file):\(line)")
            }
        }
        XCTAssertTrue(
            found.isEmpty, "Give these a style, e.g. .buttonStyle(.spotiglassGlass):\n\(found.joined(separator: "\n"))")
    }

    /// The scan finds the button #1202 missed, and lets one through that is styled on itself, by a
    /// view around it, or sits in a menu or an alert.
    func testTheButtonScanFindsAnUnstyledButton() {
        func unstyled(_ source: String) -> Int {
            let code = Array(SwiftSourceScan.blankingCommentsAndStrings(source))
            return SwiftSourceScan.buttonStarts(in: code).filter { !SwiftSourceScan.buttonHasALook(at: $0, in: code) }
                .count
        }
        XCTAssertEqual(
            unstyled(#"var a: some View { Button { load() } label: { Text("Load more") }.frame(maxWidth: 9) }"#), 1)
        XCTAssertEqual(unstyled(#"var a: some View { Button("Go") {}.help("x").buttonStyle(.spotiglassGlass) }"#), 0)
        XCTAssertEqual(unstyled("var a: some View { HStack { Button(\"Go\") {} }\n.buttonStyle(.spotiglassGlass) }"), 0)
        XCTAssertEqual(unstyled(#"var a: some View { Text("").contextMenu { Button("Go") {} } }"#), 0)
        XCTAssertEqual(
            unstyled("var a: some View { Text(\"\").alert(\n\"T\", isPresented: $b\n) { Button(\"OK\") {} } }"), 0)
        XCTAssertEqual(unstyled(#"var a: some View { Text("{").overlay { Button("Go") {} } } // Button("x") {}"#), 1)
    }

    /// `(file, text)` for every Swift source of the app.
    private static func sourceFiles() throws -> [(String, String)] {
        let repositoryURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let sourceURL = repositoryURL.appendingPathComponent("Spotiglass", isDirectory: true)
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: sourceURL, includingPropertiesForKeys: nil))
        var files: [(String, String)] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let relative = url.path.replacingOccurrences(of: repositoryURL.path + "/", with: "")
            files.append((relative, try String(contentsOf: url, encoding: .utf8)))
        }
        return files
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

/// Just enough of a Swift reader to tell whether a `Button` gets a style (#1202): it skips comments
/// and string literals, matches brackets, and reads the modifiers after an expression.
enum SwiftSourceScan {
    /// Where an enclosing `{` opens a place the system draws its buttons itself.
    private static let systemDrawn = try! NSRegularExpression(
        pattern:
            #"(accessibilityActions|contextMenu|\bMenu\b|\.toolbar\b|ToolbarItem|CommandGroup|CommandMenu|\.commands\b|\.alert\b|confirmationDialog|[Mm]enu[A-Z]\w*|\w*[Mm]enu\s*[:(]|func \w*[Mm]enu\w*|var \w*[Mm]enu\w*)"#
    )
    /// Views that style the buttons handed to them (BannerLine makes them links).
    private static let stylingContainers = try! NSRegularExpression(pattern: #"\bBannerLine\b"#)
    /// Views whose button is put in the toolbar or the menu bar by another file, where the system
    /// draws it.
    private static let toolbarAndMenuBarViews: Set<String> = [
        "CheckForUpdatesView", "NavigationToolbarChrome", "QueuePanelToolbarButton",
        "PlaylistBrowserSidebarToggleButton",
    ]

    /// `text` with every comment and string literal turned into spaces (newlines kept), so their
    /// brackets and words don't count.
    static func blankingCommentsAndStrings(_ text: String) -> String {
        let chars = Array(text)
        var out: [Character] = []
        out.reserveCapacity(chars.count)
        var i = 0
        func blank(to end: Int) {
            for c in chars[i..<end] { out.append(c == "\n" ? "\n" : " ") }
            i = end
        }
        func starts(_ s: String, at index: Int) -> Bool {
            var k = index
            for c in s {
                guard k < chars.count, chars[k] == c else { return false }
                k += 1
            }
            return true
        }
        while i < chars.count {
            if starts("//", at: i) {
                var j = i
                while j < chars.count, chars[j] != "\n" { j += 1 }
                blank(to: j)
            } else if starts("/*", at: i) {
                var j = i + 2
                while j < chars.count, !starts("*/", at: j) { j += 1 }
                blank(to: min(j + 2, chars.count))
            } else if starts("\"\"\"", at: i) {
                var j = i + 3
                while j < chars.count, !starts("\"\"\"", at: j) { j += 1 }
                blank(to: min(j + 3, chars.count))
            } else if chars[i] == "#", i + 1 < chars.count, chars[i + 1] == "\"" {
                var j = i + 2
                while j < chars.count, !starts("\"#", at: j), chars[j] != "\n" { j += 1 }
                blank(to: min(j + 2, chars.count))
            } else if chars[i] == "\"" {
                var j = i + 1
                while j < chars.count, chars[j] != "\"", chars[j] != "\n" { j += chars[j] == "\\" ? 2 : 1 }
                blank(to: min(j + 1, chars.count))
            } else {
                out.append(chars[i])
                i += 1
            }
        }
        return String(out)
    }

    /// Index of the `(` or `{` right after each `Button` (not `NSButton`, `.Button`, `ButtonStyle`).
    static func buttonStarts(in code: [Character]) -> [Int] {
        let word = Array("Button")
        var starts: [Int] = []
        var i = 0
        while i + word.count < code.count {
            defer { i += 1 }
            guard code[i] == "B", code[i..<i + word.count].elementsEqual(word) else { continue }
            if i > 0, code[i - 1].isLetter || code[i - 1].isNumber || code[i - 1] == "_" || code[i - 1] == "." {
                continue
            }
            var j = i + word.count
            while j < code.count, code[j] == " " { j += 1 }
            if j < code.count, code[j] == "(" || code[j] == "{" { starts.append(j) }
        }
        return starts
    }

    static func buttonHasALook(at start: Int, in code: [Character]) -> Bool {
        if modifiers(after: matching(start, in: code) + 1, in: code).contains("buttonStyle") { return true }
        let text = String(code[..<start])
        if let name = lastMatch(of: #"struct (\w+)"#, in: text), toolbarAndMenuBarViews.contains(name) { return true }
        for open in enclosingBraces(before: start, in: code).reversed() {
            let head = callHead(before: open, in: code)
            if matches(systemDrawn, head) || matches(stylingContainers, head) { return true }
            if modifiers(after: matching(open, in: code) + 1, in: code).contains("buttonStyle") { return true }
        }
        return false
    }

    /// The `{` still open at `index`, outermost first.
    private static func enclosingBraces(before index: Int, in code: [Character]) -> [Int] {
        var stack: [Int] = []
        for i in 0..<index {
            if code[i] == "{" {
                stack.append(i)
            } else if code[i] == "}", !stack.isEmpty {
                stack.removeLast()
            }
        }
        return stack
    }

    /// The line that opens the call a `{` belongs to: for `.alert(` over several lines, `) {` is
    /// followed back to `.alert(`.
    private static func callHead(before open: Int, in code: [Character]) -> String {
        var k = open - 1
        while k > 0, code[k] == " " || code[k] == "\n" || code[k] == "\t" { k -= 1 }
        if k > 0, code[k] == ")" {
            var depth = 0
            while k > 0 {
                if code[k] == ")" { depth += 1 }
                if code[k] == "(" {
                    depth -= 1
                    if depth == 0 { break }
                }
                k -= 1
            }
        }
        var lineStart = k
        while lineStart > 0, code[lineStart - 1] != "\n" { lineStart -= 1 }
        return String(code[lineStart..<open])
    }

    /// The bracket that closes the one at `open`.
    private static func matching(_ open: Int, in code: [Character]) -> Int {
        let close: Character = code[open] == "(" ? ")" : "}"
        var depth = 0
        for i in open..<code.count {
            if code[i] == code[open] { depth += 1 }
            if code[i] == close {
                depth -= 1
                if depth == 0 { return i }
            }
        }
        return code.count - 1
    }

    /// Names of the modifiers chained after `index`, skipping trailing closures (`} label: {`).
    private static func modifiers(after index: Int, in code: [Character]) -> [String] {
        var names: [String] = []
        var i = index
        func skipSpace(newlines: Bool) {
            while i < code.count, code[i] == " " || code[i] == "\t" || (newlines && code[i] == "\n") { i += 1 }
        }
        /// A trailing closure, with its label if it has one.
        func skipClosure(newlines: Bool) -> Bool {
            let saved = i
            skipSpace(newlines: newlines)
            var j = i
            while j < code.count, code[j].isLetter || code[j].isNumber || code[j] == "_" { j += 1 }
            if j > i {
                var k = j
                while k < code.count, code[k] == " " { k += 1 }
                guard k < code.count, code[k] == ":" else {
                    i = saved
                    return false
                }
                k += 1
                while k < code.count, code[k] == " " { k += 1 }
                j = k
            }
            guard j < code.count, code[j] == "{" else {
                i = saved
                return false
            }
            i = matching(j, in: code) + 1
            return true
        }
        while skipClosure(newlines: names.isEmpty) {}
        while true {
            skipSpace(newlines: true)
            guard i < code.count, code[i] == "." else { return names }
            i += 1
            var name = ""
            while i < code.count, code[i].isLetter || code[i].isNumber || code[i] == "_" {
                name.append(code[i])
                i += 1
            }
            guard !name.isEmpty else { return names }
            names.append(name)
            skipSpace(newlines: false)
            if i < code.count, code[i] == "(" { i = matching(i, in: code) + 1 }
            while skipClosure(newlines: false) {}
        }
    }

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func lastMatch(of pattern: String, in text: String) -> String? {
        let regex = try! NSRegularExpression(pattern: pattern)
        guard let match = regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).last,
            let range = Range(match.range(at: 1), in: text)
        else { return nil }
        return String(text[range])
    }
}
