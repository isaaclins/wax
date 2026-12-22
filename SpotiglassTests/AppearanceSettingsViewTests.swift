import AppKit
import SwiftUI
import ViewInspector
import XCTest

@testable import Spotiglass

@MainActor
final class AppearanceSettingsViewTests: XCTestCase {
    override func tearDown() {
        ViewTestHost.tearDownAll()
        super.tearDown()
    }

    func testRendersAppearanceSectionsInAGroupedForm() throws {
        let store = try ViewTestHost.makeSettingsStore()
        let view = AppearanceSettingsView(settingsStore: store)
        ViewTestHost.host(view)
        // The pane carries neither a title nor a subtitle. The window header names
        // the pane (#26), and a subtitle restating that rendered between the first
        // two groups, where it read as a footnote to Language rather than as a
        // description of the pane. Each group now explains only itself.
        XCTAssertNoThrow(try view.inspect().find(ViewType.Form.self))
        ViewTestHost.assertFindLocalizedText("settings.appearance.language", in: view)
        ViewTestHost.assertFindLocalizedText("settings.appearance.colorScheme", in: view)
        ViewTestHost.assertFindLocalizedText("settings.appearance.commandPalette", in: view)
    }

    /// One heading owned two controls that never agreed, so the running build
    /// showed Small selected beside a slider reading 300% (#165). The preset
    /// reported is now the one nearest the size actually in use.
    func testLyricsPresetReflectsTheEffectiveSize() {
        // Small at 300% is 51 points, which is nowhere near Small.
        let stretched = AppearanceSettings(lyricsTextSize: .small, lyricsTextScale: 3.0)
        XCTAssertEqual(stretched.lyricsTextMetrics.activeFontSize, 17 * 3.0, accuracy: 0.001)
        XCTAssertEqual(
            LyricsTextSize.nearest(activeFontSize: stretched.lyricsTextMetrics.activeFontSize),
            .large,
            "Small at 300% must not report itself as Small"
        )

        // At scale 1 every preset reports itself.
        for size in LyricsTextSize.allCases {
            let plain = AppearanceSettings(lyricsTextSize: size, lyricsTextScale: 1.0)
            XCTAssertEqual(
                LyricsTextSize.nearest(activeFontSize: plain.lyricsTextMetrics.activeFontSize),
                size
            )
        }

        // Shrinking large reports the smaller preset it now resembles.
        let shrunk = AppearanceSettings(lyricsTextSize: .large, lyricsTextScale: 0.7)
        XCTAssertEqual(
            LyricsTextSize.nearest(activeFontSize: shrunk.lyricsTextMetrics.activeFontSize),
            .medium
        )
    }

    // MARK: - Font (#1206)

    /// Clicking a segment of the Font switch saves that font, right after the frame that shows
    /// the switch's new pick. While an installed font is in use, no segment is selected and the
    /// All Fonts button names the font instead.
    func testFontSwitchSavesItsPickAndAnInstalledFontNamesItselfOnTheButton() throws {
        let store = try ViewTestHost.makeSettingsStore()
        let view = AppearanceSettingsView(settingsStore: store)
        let controller = ViewTestHost.host(view, size: CGSize(width: 640, height: 900))
        let names = AppFontChoice.presets.map(\.displayName)
        let fontSwitch = { Self.segmentedControl(in: controller.view, labelled: names) }
        XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { fontSwitch() != nil }), "the Font switch never showed")
        let control = try XCTUnwrap(fontSwitch())
        XCTAssertEqual(control.selectedSegment, AppFontChoice.presets.firstIndex(of: .system))

        let serif = try XCTUnwrap(AppFontChoice.presets.firstIndex(of: .serif))
        control.selectedSegment = serif
        XCTAssertTrue(control.sendAction(control.action, to: control.target))
        // Saved after the frame that shows the switch's new pick, not inside the click: saving
        // redraws every window, which held the switch back about 100 ms (#656).
        XCTAssertEqual(store.settings.appearance.font, .system, "saved inside the click")
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: { store.settings.appearance.font == .serif }),
            "the pick was never saved")
        XCTAssertEqual(control.selectedSegment, serif, "the switch went back while the pick was saved")

        store.update { $0.appearance.font = .installed(family: "Helvetica Neue") }
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: { control.selectedSegment == -1 }),
            "a segment stayed selected while an installed font is in use")
        XCTAssertNoThrow(try view.inspect().find(text: "Helvetica Neue"), "the button names the installed font")
        XCTAssertThrowsError(try view.inspect().find(text: SpotiglassL10n.string("settings.appearance.font.all")))
    }

    /// A picked font that was removed from the Mac is named under the switch, and the button
    /// goes back to All Fonts.
    func testARemovedFontIsNamedUnderTheSwitch() throws {
        let store = try ViewTestHost.makeSettingsStore()
        store.update { $0.appearance.font = .installed(family: "Wax Removed Font 1206") }
        let view = AppearanceSettingsView(settingsStore: store)
        ViewTestHost.host(view, size: CGSize(width: 640, height: 900))
        let note = String(
            format: SpotiglassL10n.string("settings.appearance.font.missing"), "Wax Removed Font 1206")
        XCTAssertNoThrow(try view.inspect().find(text: note))
        XCTAssertNoThrow(try view.inspect().find(text: SpotiglassL10n.string("settings.appearance.font.all")))
    }

    /// All Fonts lists every family, ticks only the one in use, and a click picks that family.
    func testAllFontsListsTheFamiliesTicksThePickAndAClickPicks() throws {
        var picked: [String] = []
        let view = AllFontsList(selectedFamily: "Helvetica") { picked.append($0) }
        ViewTestHost.host(view, size: CGSize(width: 280, height: 360))

        XCTAssertEqual(try view.inspect().findAll(ViewType.Image.self).count, 1, "only the font in use has a tick")
        try view.inspect().find(button: "Georgia").tap()
        XCTAssertEqual(picked, ["Georgia"])
    }

    /// Typing in the search field keeps the families whose name contains it, in any case.
    func testAllFontsSearchMatchesAnyPartOfTheName() {
        let all = ["Arial", "Helvetica", "Helvetica Neue", "Times New Roman"]
        XCTAssertEqual(AllFontsList.families(matching: "", in: all), all)
        XCTAssertEqual(AllFontsList.families(matching: "  ", in: all), all)
        XCTAssertEqual(AllFontsList.families(matching: " helv ", in: all), ["Helvetica", "Helvetica Neue"])
        XCTAssertEqual(AllFontsList.families(matching: "NEUE", in: all), ["Helvetica Neue"])
        XCTAssertEqual(AllFontsList.families(matching: "ne", in: all), ["Helvetica Neue", "Times New Roman"])
        XCTAssertEqual(AllFontsList.families(matching: "Futura", in: all), [])
    }

    /// Each name is written in its own font, except a symbol font, whose letters are pictures.
    func testAllFontsWritesNamesInTheirOwnFontButNotSymbolFonts() {
        let size = AllFontsList.previewSize
        XCTAssertEqual(AllFontsList.previewFont("Georgia"), .custom("Georgia", size: size))
        XCTAssertEqual(AllFontsList.previewFont("Zapf Dingbats"), .system(size: size))
        XCTAssertEqual(AllFontsList.previewFont("Wax Removed Font 1206"), .system(size: size))
    }

    /// A decorative family's name is drawn smaller in the list, as everywhere else, so no name
    /// reaches past its row into the next one: Zapfino's ran 64 pt tall in a 24 pt row.
    func testEveryFontsNameFitsItsRowInTheAllFontsList() throws {
        let size = AllFontsList.previewSize
        for family in InstalledFontFamilies.all {
            let font = AllFontsList.previewFont(family)
            let drawn: NSFont
            if font == .system(size: size) {
                drawn = .systemFont(ofSize: size)
            } else {
                let scaled = size * WaxTypeface.inkScale(family)
                XCTAssertEqual(font, .custom(family, size: scaled), family)
                drawn = try XCTUnwrap(
                    NSFont(descriptor: NSFontDescriptor(fontAttributes: [.family: family]), size: scaled))
            }
            let ink = NSAttributedString(string: family, attributes: [.font: drawn])
                .boundingRect(with: .zero, options: [.usesDeviceMetrics, .usesFontLeading]).height
            XCTAssertLessThanOrEqual(
                ink, SpotiglassDesign.Layout.fontListRowHeight, "\(family)'s name is \(ink) pt tall")
        }
        if InstalledFontFamilies.contains("Zapfino") {
            XCTAssertNotEqual(AllFontsList.previewFont("Zapfino"), .custom("Zapfino", size: size))
        }
    }

    private static func segmentedControl(in view: NSView, labelled labels: [String]) -> NSSegmentedControl? {
        if let control = view as? NSSegmentedControl, control.segmentCount == labels.count,
            (0..<control.segmentCount).map({ control.label(forSegment: $0) ?? "" }) == labels
        {
            return control
        }
        for subview in view.subviews {
            if let control = segmentedControl(in: subview, labelled: labels) { return control }
        }
        return nil
    }
}
