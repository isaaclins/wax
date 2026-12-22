import AppKit
import SwiftUI
import XCTest

@testable import Spotiglass

/// The font picked in Settings › Appearance reaches every text Wax draws (#1206).
@MainActor
final class WaxTypographyTests: XCTestCase {
    override func tearDown() {
        ViewTestHost.tearDownAll()
        super.tearDown()
    }

    // MARK: - The setting

    /// A settings file from before the choice existed opens with System, and a picked font is
    /// saved under its family name and read back.
    func testFontIsSavedAndAFileWithoutItOpensWithSystem() throws {
        let old = Data(#"{"language":"en","colorScheme":"dark","lyricsTextSize":"medium","lyricsTextScale":1}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(AppearanceSettings.self, from: old).font, .system)
        XCTAssertEqual(AppearanceSettings().font, .system, "System stays the default")

        for choice in AppFontChoice.presets + [.installed(family: "Avenir Next")] {
            var settings = AppearanceSettings()
            settings.font = choice
            let data = try JSONEncoder().encode(settings)
            XCTAssertEqual(try JSONDecoder().decode(AppearanceSettings.self, from: data).font, choice)
        }
        let saved = try JSONEncoder().encode(AppearanceSettings(font: .installed(family: "Avenir Next")))
        XCTAssertTrue(String(decoding: saved, as: UTF8.self).contains(#""font":"Avenir Next""#))
    }

    /// A change through the store is in its settings at once, which is what the windows draw from.
    func testPickingAFontReachesTheStoreAndTheResolvedTypeface() throws {
        let store = try ViewTestHost.makeSettingsStore()
        XCTAssertEqual(store.resolvedTypeface.typeface, .standard)
        store.update { $0.appearance.font = .serif }
        XCTAssertEqual(store.resolvedTypeface.typeface, .system(.serif))
        store.update { $0.appearance.font = .installed(family: "Helvetica Neue") }
        XCTAssertEqual(store.resolvedTypeface.typeface, .family("Helvetica Neue"))
        XCTAssertNil(store.resolvedTypeface.missingFamily)
    }

    /// A picked font that is no longer installed falls back to System and names itself, so
    /// Settings can say so; the pick stays saved for when the font comes back.
    func testARemovedFontFallsBackToSystemAndIsNamed() throws {
        let store = try ViewTestHost.makeSettingsStore()
        store.update { $0.appearance.font = .installed(family: "Wax Removed Font 1206") }
        XCTAssertEqual(store.resolvedTypeface.typeface, .standard)
        XCTAssertEqual(store.resolvedTypeface.missingFamily, "Wax Removed Font 1206")
        XCTAssertEqual(store.settings.appearance.font, .installed(family: "Wax Removed Font 1206"))

        let resolved = WaxTypeface.resolve(.installed(family: "Avenir Next"), isInstalled: { _ in false })
        XCTAssertEqual(resolved.typeface, .standard)
        XCTAssertEqual(resolved.missingFamily, "Avenir Next")
    }

    // MARK: - System looks exactly as before

    /// With System every spec builds the very font the call site used before (#1206 point 5).
    func testSystemBuildsTheFontsWaxUsedBefore() {
        let pairs: [(WaxFontSpec, Font)] = [
            (.caption, .caption),
            (.headline, .headline),
            (.title2.weight(.semibold), .title2.weight(.semibold)),
            (.callout.monospacedDigit(), .callout.monospacedDigit()),
            (.caption.weight(.medium).monospacedDigit(), .caption.weight(.medium).monospacedDigit()),
            (.system(size: 15, weight: .semibold), .system(size: 15, weight: .semibold)),
            (.caption2.whenSystem(design: .monospaced), .system(.caption2, design: .monospaced)),
        ]
        for (spec, old) in pairs {
            XCTAssertEqual(WaxTypeface.standard.font(spec), old, "\(spec)")
        }
    }

    // MARK: - Text follows the pick

    /// The real path: a window's content under `.waxTypography`, the store switched in place.
    /// Text with an explicit `.waxFont` and text with no font at all both change width, and a
    /// switch back to System gives the old widths back.
    func testSwitchingTheFontRedrawsTextInPlace() throws {
        let store = try ViewTestHost.makeSettingsStore()
        let sample = "Midnight City Night Drive"
        let styled = Self.host(Text(sample).waxFont(.headline).fixedSize(), store)
        let plain = Self.host(Text(sample).fixedSize(), store)

        let systemStyled = styled.view.fittingSize.width
        let systemPlain = plain.view.fittingSize.width
        XCTAssertEqual(
            systemStyled, NSHostingView(rootView: Text(sample).font(.headline).fixedSize()).fittingSize.width,
            accuracy: 0.5)

        Self.pick(.mono, in: store, styled, plain)
        XCTAssertGreaterThan(
            styled.view.fittingSize.width, systemStyled + 10, "the headline is drawn in the monospaced face")
        XCTAssertGreaterThan(plain.view.fittingSize.width, systemPlain + 10, "text without its own font follows too")

        Self.pick(.installed(family: "Times New Roman"), in: store, styled)
        if let times = NSFont(name: "Times New Roman Bold", size: WaxTypeface.pointSize(.headline)) {
            let expected = (sample as NSString).size(withAttributes: [.font: times]).width
            XCTAssertEqual(styled.view.fittingSize.width, expected, accuracy: 3, "the headline is bold Times New Roman")
        }

        Self.pick(.system, in: store, styled, plain)
        XCTAssertEqual(styled.view.fittingSize.width, systemStyled, accuracy: 0.5)
        XCTAssertEqual(plain.view.fittingSize.width, systemPlain, accuracy: 0.5)
    }

    /// A row keeps the height it has with System: with a one-line limit a long name in any
    /// font shortens instead of wrapping.
    func testALongNameShortensInEveryFont() throws {
        let store = try ViewTestHost.makeSettingsStore()
        let long = String(repeating: "A very long playlist name ", count: 8)
        let row = Self.host(Text(long).waxFont(.body).lineLimit(1).frame(width: 200), store)
        let systemHeight = row.view.fittingSize.height
        for choice in AppFontChoice.presets + [.installed(family: "Times New Roman")] {
            Self.pick(choice, in: store, row)
            XCTAssertEqual(row.view.fittingSize.width, 200, accuracy: 0.5, "\(choice)")
            XCTAssertEqual(row.view.fittingSize.height, systemHeight, accuracy: 2, "\(choice) stays one line")
        }
    }

    /// A sidebar row (a name over a detail line) keeps the exact height it has with System in
    /// fonts whose line box is taller than the system font's (Avenir Next, Noteworthy) or whose
    /// letters reach far above and below (Zapfino). Before, a Zapfino row grew by half and the
    /// toolbar's Refresh was cut off; Avenir Next rows grew a few points each.
    func testARowKeepsItsHeightInATallFont() throws {
        let store = try ViewTestHost.makeSettingsStore()
        let row = Self.host(
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "Liked Songs").waxFont(.body.weight(.medium)).lineLimit(1)
                Text(verbatim: "You • Saved tracks").waxFont(.caption).lineLimit(1)
            }
            .frame(width: 240, alignment: .leading), store)
        let systemHeight = row.view.fittingSize.height
        for family in ["Avenir Next", "Noteworthy", "Zapfino", "Chalkduster"]
        where InstalledFontFamilies.contains(family) {
            Self.pick(.installed(family: family), in: store, row)
            XCTAssertEqual(row.view.fittingSize.height, systemHeight, accuracy: 0.5, family)
        }
    }

    /// The few decorative families whose letters would run into the next line are drawn smaller;
    /// ordinary ones keep the size the text style has, and so do the SF Symbols beside them.
    func testOnlyOversizedLettersAreDrawnSmaller() throws {
        XCTAssertEqual(WaxTypeface.inkScale("Helvetica Neue"), 1)
        XCTAssertEqual(WaxTypeface.inkScale("Avenir Next"), 1)
        XCTAssertEqual(WaxTypeface.inkScale("Times New Roman"), 1)
        if InstalledFontFamilies.contains("Zapfino") {
            XCTAssertLessThan(WaxTypeface.inkScale("Zapfino"), 0.5)
        }

        let store = try ViewTestHost.makeSettingsStore()
        let symbol = Self.host(Image(systemName: "repeat").fixedSize(), store)
        let systemSize = symbol.view.fittingSize
        Self.pick(.installed(family: "Avenir Next"), in: store, symbol)
        XCTAssertEqual(symbol.view.fittingSize.height, systemSize.height, accuracy: 1)
    }

    /// Headers macOS styles itself keep the system's own font with System, and take the pick
    /// otherwise.
    func testSystemStyledHeadersFollowOnlyAPickedFont() throws {
        let store = try ViewTestHost.makeSettingsStore()
        let sample = "Library Playlists"
        let header = Self.host(Text(sample).waxFontWhenPicked(.body).fixedSize(), store)
        let untouched = NSHostingView(rootView: Text(sample).fixedSize()).fittingSize.width
        XCTAssertEqual(header.view.fittingSize.width, untouched, accuracy: 0.5)
        Self.pick(.mono, in: store, header)
        XCTAssertGreaterThan(header.view.fittingSize.width, untouched + 10)
    }

    /// Settings' segmented switches and push buttons are drawn by AppKit, which ignores the
    /// window's default font. They take the picked font from their own title; with System they
    /// are exactly what SwiftUI drew before.
    func testSwitchesAndButtonsFollowThePick() throws {
        let store = try ViewTestHost.makeSettingsStore()
        var selection: LyricsTextSize? = .medium
        let binding = Binding(get: { selection }, set: { selection = $0 })
        let switchHost = Self.host(
            WaxSegmentedPicker("Size", options: LyricsTextSize.allCases, selection: binding, label: \.displayName)
                .fixedSize(), store)
        let button = Self.host(Button(waxTitle: "Save preset now") {}.fixedSize(), store)
        // The glass every button in Wax has since #1202 is drawn by SwiftUI, so a plain title
        // takes the window's font without `waxTitle`.
        let glass = Self.host(Button("Save preset now") {}.buttonStyle(.spotiglassGlass).fixedSize(), store)
        let glassSystemWidth = glass.view.fittingSize.width
        let plainButton = NSHostingView(rootView: Button("Save preset now") {}.fixedSize())
        let swiftUIPicker = ViewTestHost.host(
            Picker("Size", selection: .constant(LyricsTextSize.medium)) {
                ForEach(LyricsTextSize.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
        ).view
        let control = try XCTUnwrap(Self.firstSegmentedControl(in: switchHost.view))
        let original = try XCTUnwrap(Self.firstSegmentedControl(in: swiftUIPicker))
        XCTAssertEqual(control.font, original.font)
        XCTAssertEqual(
            control.intrinsicContentSize, original.intrinsicContentSize, "with System it is the picker it replaces")
        XCTAssertEqual(control.selectedSegment, LyricsTextSize.allCases.firstIndex(of: .medium))
        XCTAssertEqual(button.view.fittingSize.width, plainButton.fittingSize.width, accuracy: 0.5)

        Self.pick(.mono, in: store, switchHost, button, glass)
        XCTAssertTrue(control.font?.isFixedPitch ?? false, "the switch's labels are in the monospaced face")
        XCTAssertGreaterThan(button.view.fittingSize.width, plainButton.fittingSize.width + 5)
        XCTAssertGreaterThan(
            glass.view.fittingSize.width, glassSystemWidth + 5, "a glass button's title follows the pick")
        XCTAssertEqual(WaxButtonTitle.pointSize(.regular), NSFont.systemFontSize)
        XCTAssertEqual(
            WaxButtonTitle.pointSize(.small), NSFont.smallSystemFontSize, "a small button keeps its small title")

        selection = nil
        Self.pick(.system, in: store, switchHost)
        XCTAssertEqual(control.selectedSegment, -1, "no segment is selected while none applies")
        XCTAssertEqual(control.font, original.font)
    }

    /// The Keyboard page's command search is an AppKit field, which ignores SwiftUI's font: its
    /// text and prompt take the pick on the field itself, and System gives back AppKit's font.
    func testKeyboardCommandSearchFollowsThePick() throws {
        let store = try ViewTestHost.makeSettingsStore()
        var text = ""
        let search = Self.host(
            CommandSearchField(text: Binding(get: { text }, set: { text = $0 }), prompt: "Search commands")
                .frame(width: 240), store)
        let field = try XCTUnwrap(Self.firstSearchField(in: search.view))
        let original = try XCTUnwrap(field.font)
        XCTAssertEqual(original, NSSearchField().font, "with System it is AppKit's own field")

        Self.pick(.mono, in: store, search)
        XCTAssertTrue(field.font?.isFixedPitch ?? false, "the field's text and prompt are in the monospaced face")
        XCTAssertEqual(field.font?.pointSize, original.pointSize)

        Self.pick(.system, in: store, search)
        XCTAssertEqual(field.font, original)
    }

    private static func firstSearchField(in view: NSView) -> NSSearchField? {
        if let field = view as? NSSearchField { return field }
        for subview in view.subviews {
            if let field = firstSearchField(in: subview) { return field }
        }
        return nil
    }

    // MARK: - Hosting

    /// Records the typeface a hosted view last drew from: the signal that a switch has reached
    /// it, so the tests wait for that and not for a fixed time.
    private final class SeenTypeface {
        var value: WaxTypeface?
    }

    private struct TypefaceSignal: View {
        let seen: SeenTypeface
        @Environment(\.waxTypeface) private var typeface

        var body: some View {
            seen.value = typeface
            return Color.clear.frame(width: 0, height: 0)
        }
    }

    private struct Hosted {
        let view: NSView
        let seen: SeenTypeface
    }

    /// `content` under `.waxTypography(store)` in an offscreen window, as a window's content is.
    private static func host<V: View>(_ content: V, _ store: SpotiglassSettingsStore) -> Hosted {
        let seen = SeenTypeface()
        let view = ViewTestHost.host(content.background(TypefaceSignal(seen: seen)).waxTypography(store)).view
        return Hosted(view: view, seen: seen)
    }

    /// Picks `choice` and turns the run loop until every one of `hosts` has drawn from it.
    private static func pick(
        _ choice: AppFontChoice, in store: SpotiglassSettingsStore, _ hosts: Hosted...,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        store.update { $0.appearance.font = choice }
        let expected = store.resolvedTypeface.typeface
        let reached = AppKitTestSupport.pumpRunLoop(until: {
            hosts.allSatisfy { host in
                host.view.layoutSubtreeIfNeeded()
                _ = host.view.fittingSize
                return host.seen.value == expected
            }
        })
        XCTAssertTrue(reached, "\(choice) reached every hosted view", file: file, line: line)
    }

    private static func firstSegmentedControl(in view: NSView) -> NSSegmentedControl? {
        if let control = view as? NSSegmentedControl { return control }
        for subview in view.subviews {
            if let control = firstSegmentedControl(in: subview) { return control }
        }
        return nil
    }

    /// The shortcut recorder draws with AppKit; it gets the same family.
    func testShortcutRecorderUsesThePickedFamily() {
        let text = "Record Shortcut"
        let system = RecorderKeyContainerView.contentWidth(for: .prompt(text))
        let mono = RecorderKeyContainerView.contentWidth(for: .prompt(text), typeface: .system(.monospaced))
        XCTAssertGreaterThan(mono, system + 5)
        XCTAssertEqual(WaxTypeface.standard.nsFont(size: 12), NSFont.systemFont(ofSize: 12))
        XCTAssertEqual(WaxTypeface.family("Times New Roman").nsFont(size: 12).familyName, "Times New Roman")
    }

    // MARK: - No place keeps its own font

    /// Every text goes through `.waxFont`. `.font(...)` is left only on SF Symbol images (a
    /// symbol has no family), `Label(_:systemImage:)`s marked `.labelStyle(.iconOnly)`, the font
    /// list that shows each font in itself, and the keymap file editor, which shows the file's own
    /// text in a code face.
    func testNoTextKeepsItsOwnFont() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Spotiglass")
        var offenders: [String] = []
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
        for case let url as URL in files
        where url.pathExtension == "swift" && url.lastPathComponent != "WaxTypography.swift" {
            let lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
            offenders += Self.ownFontLines(lines).map { "\(url.lastPathComponent):\($0)" }
        }
        XCTAssertEqual(offenders, [], "text with its own font won't follow Settings › Appearance › Font")
    }

    /// A Section titled with a plain string draws its header in the system's style, which ignores
    /// the picked font, so headers are written out with `.waxFontWhenPicked`. Sections inside a
    /// Picker are menu sections that AppKit draws and are left alone.
    func testNoSectionTitleSkipsThePick() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Spotiglass")
        var offenders: [String] = []
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
        for case let url as URL in files where url.pathExtension == "swift" {
            let lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
            offenders += Self.titledSectionLines(lines).map { "\(url.lastPathComponent):\($0)" }
        }
        XCTAssertEqual(offenders, [], "a Section header that won't follow Settings › Appearance › Font")
    }

    func testATitledSectionIsCaughtOutsideAPicker() {
        let form = """
            var body: some View {
                Form {
                    Section(SpotiglassL10n.string("settings.eq.preamp")) {
                        preampRow
                    }
                }
            }
            """
        let picker = """
            Picker("Preset", selection: $preset) {
                if hasSaved {
                    Section(SpotiglassL10n.string("settings.eq.preset.saved")) {
                        Text("Mine")
                    }
                }
            }
            """
        XCTAssertEqual(
            Self.titledSectionLines(form.components(separatedBy: "\n")),
            ["3: Section(SpotiglassL10n.string(\"settings.eq.preamp\")) {"]
        )
        XCTAssertEqual(Self.titledSectionLines(picker.components(separatedBy: "\n")), [])
    }

    /// A header or footer written out as its own Text still has to take the pick: a bare
    /// `Text(...)` there draws in the system's style.
    func testAWrittenOutHeaderWithoutThePickIsCaught() {
        let bare = """
            Section {
                rows
            } header: {
                Text(SpotiglassL10n.string("browser.albums"))
            }
            """
        let picked = """
            Section {
                rows
            } header: {
                Text(SpotiglassL10n.string("browser.albums"))
                    .waxFontWhenPicked(.subheadline.weight(.semibold))
            } footer: {
                Text(
                    SpotiglassL10n.string("settings.eq.hint")
                )
                .waxFont(.caption)
            }
            """
        let ownView = """
            Section {
                rows
            } header: {
                PlaylistsSidebarSectionHeader(playlistState: state)
            }
            """
        XCTAssertEqual(Self.titledSectionLines(bare.components(separatedBy: "\n")), ["3: } header: {"])
        XCTAssertEqual(Self.titledSectionLines(picked.components(separatedBy: "\n")), [])
        XCTAssertEqual(Self.titledSectionLines(ownView.components(separatedBy: "\n")), [])
    }

    /// "<line>: <code>" for each `Section("…")`/`Section(SpotiglassL10n…)` that isn't inside a Picker,
    /// and each `header:`/`footer:` block whose Text never takes the pick.
    private static func titledSectionLines(_ lines: [String]) -> [String] {
        var found: [String] = []
        for (index, line) in lines.enumerated() {
            let code = line.trimmingCharacters(in: .whitespaces)
            if code == "} header: {" || code == "} footer: {" {
                if headerBlockSkipsThePick(lines, from: index) { found.append("\(index + 1): \(code)") }
                continue
            }
            guard code.hasPrefix("Section(\"") || code.hasPrefix("Section(SpotiglassL10n") else { continue }
            if enclosingOpeners(lines, at: index).contains(where: { $0.contains("Picker(") }) { continue }
            found.append("\(index + 1): \(code)")
        }
        return found
    }

    /// Whether the header or footer block opened on line `index` shows a Text with no `.waxFont`.
    private static func headerBlockSkipsThePick(_ lines: [String], from index: Int) -> Bool {
        var depth = 1
        var body: [String] = []
        scan: for line in lines.dropFirst(index + 1) {
            let code = line.trimmingCharacters(in: .whitespaces)
            if code.hasPrefix("//") { continue }
            // A `} footer: {` closes this block before it opens the next one.
            for character in code where character == "{" || character == "}" {
                depth += character == "{" ? 1 : -1
                if depth == 0 { break scan }
            }
            body.append(code)
        }
        return body.contains { $0.hasPrefix("Text(") } && !body.contains { $0.contains(".waxFont") }
    }

    /// The lines that open the blocks `index` sits in, innermost first.
    private static func enclosingOpeners(_ lines: [String], at index: Int) -> [String] {
        var openers: [String] = []
        var depth = 0
        var cursor = index - 1
        while cursor >= 0 {
            let code = lines[cursor].trimmingCharacters(in: .whitespaces)
            cursor -= 1
            if code.hasPrefix("//") { continue }
            depth += code.filter { $0 == "}" }.count - code.filter { $0 == "{" }.count
            if depth < 0 {
                openers.append(code)
                depth = 0
            }
        }
        return openers
    }

    /// A Label that shows its title still has to take the picked font; only an icon-only one may
    /// keep its symbol's own size.
    func testOnlyAnIconOnlyLabelMayKeepItsOwnFont() {
        let titled = """
            Label("Shuffle", systemImage: "shuffle")
                .font(.headline)
            """
        let iconOnly = """
            Label("Shuffle", systemImage: "shuffle")
                .font(.headline)
                .labelStyle(.iconOnly)
            """
        XCTAssertEqual(Self.ownFontLines(titled.components(separatedBy: "\n")), ["2: .font(.headline)"])
        XCTAssertEqual(Self.ownFontLines(iconOnly.components(separatedBy: "\n")), [])
    }

    /// "<line>: <code>" for each `.font(...)` in `lines` that sets a text's font itself.
    private static func ownFontLines(_ lines: [String]) -> [String] {
        let allowed = [
            "image.font(", ".font(Self.previewFont(", ".font(AllFontsList.previewFont(", "design: .monospaced))",
            ".font(.caption.monospaced())",
        ]
        var found: [String] = []
        for (index, line) in lines.enumerated() where line.contains(".font(") {
            let code = line.trimmingCharacters(in: .whitespaces)
            if code.hasPrefix("//") || code.hasPrefix("///") || code.hasPrefix(".font: ") { continue }
            if allowed.contains(where: line.contains) { continue }
            let head = chainHead(lines, at: index)
            if head.contains("Image(") { continue }
            if head.contains("systemImage:"), chain(lines, at: index).contains(".labelStyle(.iconOnly)") { continue }
            found.append("\(index + 1): \(code)")
        }
        return found
    }

    /// The modifier lines around `index` that belong to the same chain: the `.`-lines right above
    /// and below it.
    private static func chain(_ lines: [String], at index: Int) -> String {
        let isModifier = { (i: Int) in lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(".") }
        var start = index
        while start > 0, isModifier(start - 1) { start -= 1 }
        var end = index
        while end + 1 < lines.count, isModifier(end + 1) { end += 1 }
        return lines[start...end].joined(separator: "\n")
    }

    /// The line that starts the modifier chain `index` is part of. Closures above it are skipped
    /// whole, so `Label { Text(…) } icon: { Image(…) }.font(…)` reads as the Label, not the Image.
    private static func chainHead(_ lines: [String], at index: Int) -> String {
        let line = lines[index]
        if !line.trimmingCharacters(in: .whitespaces).hasPrefix(".") { return line }
        var depth = 0
        var cursor = index - 1
        while cursor >= 0 {
            let code = lines[cursor].trimmingCharacters(in: .whitespaces)
            cursor -= 1
            if code.hasPrefix("//") { continue }
            depth += code.filter { $0 == "}" }.count - code.filter { $0 == "{" }.count
            if depth > 0 || code.hasPrefix(".") || code.hasPrefix(")") || code.hasPrefix("}") || code.isEmpty {
                continue
            }
            return code
        }
        return ""
    }
}
