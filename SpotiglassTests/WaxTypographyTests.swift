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
        let styled = NSHostingView(
            rootView: Text(sample).waxFont(.headline).fixedSize().waxTypography(store))
        let plain = NSHostingView(rootView: Text(sample).fixedSize().waxTypography(store))

        let systemStyled = styled.fittingSize.width
        let systemPlain = plain.fittingSize.width
        XCTAssertEqual(
            systemStyled, NSHostingView(rootView: Text(sample).font(.headline).fixedSize()).fittingSize.width,
            accuracy: 0.5)

        store.update { $0.appearance.font = .mono }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let monoStyled = styled.fittingSize.width
        XCTAssertGreaterThan(monoStyled, systemStyled + 10, "the headline is drawn in the monospaced face")
        XCTAssertGreaterThan(plain.fittingSize.width, systemPlain + 10, "text without its own font follows too")

        store.update { $0.appearance.font = .installed(family: "Times New Roman") }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let times = NSFont(name: "Times New Roman Bold", size: WaxTypeface.pointSize(.headline))
        if let times {
            let expected = (sample as NSString).size(withAttributes: [.font: times]).width
            XCTAssertEqual(styled.fittingSize.width, expected, accuracy: 3, "the headline is bold Times New Roman")
        }

        store.update { $0.appearance.font = .system }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(styled.fittingSize.width, systemStyled, accuracy: 0.5)
        XCTAssertEqual(plain.fittingSize.width, systemPlain, accuracy: 0.5)
    }

    /// A row keeps the height it has with System: with a one-line limit a long name in any
    /// font shortens instead of wrapping.
    func testALongNameShortensInEveryFont() throws {
        let store = try ViewTestHost.makeSettingsStore()
        let long = String(repeating: "A very long playlist name ", count: 8)
        let row = NSHostingView(
            rootView: Text(long).waxFont(.body).lineLimit(1).frame(width: 200).waxTypography(store))
        let systemHeight = row.fittingSize.height
        for choice in AppFontChoice.presets + [.installed(family: "Times New Roman")] {
            store.update { $0.appearance.font = choice }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            XCTAssertEqual(row.fittingSize.width, 200, accuracy: 0.5, "\(choice)")
            XCTAssertLessThan(row.fittingSize.height, systemHeight * 1.5, "\(choice) stays one line")
        }
    }

    /// A sidebar row (a name over a detail line) keeps the exact height it has with System in
    /// fonts whose line box is taller than the system font's (Avenir Next, Noteworthy) or whose
    /// letters reach far above and below (Zapfino). Before, a Zapfino row grew by half and the
    /// toolbar's Refresh was cut off; Avenir Next rows grew a few points each.
    func testARowKeepsItsHeightInATallFont() throws {
        let store = try ViewTestHost.makeSettingsStore()
        let row = NSHostingView(
            rootView: VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "Liked Songs").waxFont(.body.weight(.medium)).lineLimit(1)
                Text(verbatim: "You • Saved tracks").waxFont(.caption).lineLimit(1)
            }
            .frame(width: 240, alignment: .leading)
            .waxTypography(store))
        let systemHeight = row.fittingSize.height
        for family in ["Avenir Next", "Noteworthy", "Zapfino", "Chalkduster"]
        where InstalledFontFamilies.contains(family) {
            store.update { $0.appearance.font = .installed(family: family) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            XCTAssertEqual(row.fittingSize.height, systemHeight, accuracy: 0.5, family)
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
        let symbol = NSHostingView(rootView: Image(systemName: "repeat").fixedSize().waxTypography(store))
        let systemSize = symbol.fittingSize
        store.update { $0.appearance.font = .installed(family: "Avenir Next") }
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        XCTAssertEqual(symbol.fittingSize.height, systemSize.height, accuracy: 1)
    }

    /// Headers macOS styles itself keep the system's own font with System, and take the pick
    /// otherwise.
    func testSystemStyledHeadersFollowOnlyAPickedFont() throws {
        let store = try ViewTestHost.makeSettingsStore()
        let sample = "Library Playlists"
        let header = NSHostingView(
            rootView: Text(sample).waxFontWhenPicked(.body).fixedSize()
                .waxTypography(store))
        let untouched = NSHostingView(rootView: Text(sample).fixedSize()).fittingSize.width
        XCTAssertEqual(header.fittingSize.width, untouched, accuracy: 0.5)
        store.update { $0.appearance.font = .mono }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertGreaterThan(header.fittingSize.width, untouched + 10)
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
    /// symbol has no family), the font list that shows each font in itself, and the keymap file
    /// editor, which shows the file's own text in a code face.
    func testNoTextKeepsItsOwnFont() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Spotiglass")
        let allowed = [
            "image.font(", ".font(Self.previewFont(", ".font(.custom(", "design: .monospaced))",
            ".font(.caption.monospaced())",
        ]
        var offenders: [String] = []
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
        for case let url as URL in files
        where url.pathExtension == "swift" && url.lastPathComponent != "WaxTypography.swift" {
            let lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
            for (index, line) in lines.enumerated() where line.contains(".font(") {
                let code = line.trimmingCharacters(in: .whitespaces)
                if code.hasPrefix("//") || code.hasPrefix("///") || code.hasPrefix(".font: ") { continue }
                if allowed.contains(where: line.contains) { continue }
                if Self.chainHead(lines, at: index).contains("Image(") { continue }
                offenders.append("\(url.lastPathComponent):\(index + 1): \(code)")
            }
        }
        XCTAssertEqual(offenders, [], "text with its own font won't follow Settings › Appearance › Font")
    }

    /// The line that starts the modifier chain `index` is part of.
    private static func chainHead(_ lines: [String], at index: Int) -> String {
        let line = lines[index]
        if !line.trimmingCharacters(in: .whitespaces).hasPrefix(".") { return line }
        var cursor = index - 1
        while cursor >= 0 {
            let code = lines[cursor].trimmingCharacters(in: .whitespaces)
            if code.hasPrefix(".") || code.hasPrefix(")") || code.hasPrefix("}") || code.isEmpty
                || code.hasPrefix("//")
            {
                cursor -= 1
                continue
            }
            return lines[cursor]
        }
        return ""
    }
}
