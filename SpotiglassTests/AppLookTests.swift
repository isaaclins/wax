import AppKit
import Combine
import SwiftUI
import XCTest

@testable import Spotiglass

/// Edit Look… (#1205): a look of your own that the whole app wears.
@MainActor
final class AppLookTests: XCTestCase {
    private func tempSettingsURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("AppLookTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("settings.json")
    }

    private let sunset = AppLook(
        colors: [LookColor(hue: 0.11, reach: 0.75), LookColor(hue: 0.92, reach: 0.6)],
        transparency: 0.6, grain: 0.45)

    // MARK: Done means 3: it survives a restart, and nothing changes for whoever never opens it

    func testALookIsStillThereAfterARestart() throws {
        let url = tempSettingsURL()
        let first = SpotiglassSettingsStore(fileURL: url)
        first.update { $0.appearance.look = self.sunset }

        let relaunched = SpotiglassSettingsStore(fileURL: url)
        XCTAssertEqual(relaunched.settings.appearance.look, sunset)
    }

    /// A drag moves only the windows' look, frame by frame; letting go puts it into the settings
    /// and the file, so a quit right after a drag keeps it.
    func testADragChangesNoSettingUntilItEndsAndIsWrittenThen() throws {
        let url = tempSettingsURL()
        let store = SpotiglassSettingsStore(fileURL: url)
        let drag = LookDrag()
        var settingsChanges = 0
        let watch = store.$settings.dropFirst().sink { _ in settingsChanges += 1 }
        defer { watch.cancel() }
        for step in 1...20 {
            drag.move(to: AppLook(colors: [LookColor(hue: Double(step) / 40, reach: 0.5)]))
            XCTAssertEqual(drag.effective(in: store)?.main.hue, Double(step) / 40)
        }
        XCTAssertEqual(settingsChanges, 0, "a drag wakes no view that watches the settings")
        XCTAssertNil(store.settings.appearance.look)

        drag.end(in: store)
        XCTAssertNil(drag.look)
        XCTAssertEqual(store.settings.appearance.look?.main.hue, 0.5)
        XCTAssertEqual(settingsChanges, 1)
        XCTAssertEqual(SpotiglassSettingsStore(fileURL: url).settings.appearance.look?.main.hue, 0.5)
    }

    func testACancelledDragLeavesTheSavedLook() {
        let store = SpotiglassSettingsStore(fileURL: tempSettingsURL())
        store.update { $0.appearance.look = self.sunset }
        let drag = LookDrag()
        drag.move(to: AppLook(colors: [LookColor(hue: 0.3, reach: 0.3)]))
        drag.cancel()
        XCTAssertEqual(drag.effective(in: store), sunset)
    }

    func testWhoeverNeverOpensTheEditorKeepsTheWaxLookAndAFileWithoutALook() throws {
        let url = tempSettingsURL()
        let store = SpotiglassSettingsStore(fileURL: url)
        store.update { $0.appearance.colorScheme = .dark }
        XCTAssertNil(store.settings.appearance.look)
        let json = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(json.contains("\"look\""), json)
    }

    func testResetToTheWaxLookTakesTheLookOutOfTheFile() throws {
        let url = tempSettingsURL()
        let store = SpotiglassSettingsStore(fileURL: url)
        store.update { $0.appearance.look = self.sunset }
        store.update { $0.appearance.look = nil }
        let json = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(json.contains("\"look\""), json)
        XCTAssertNil(SpotiglassSettingsStore(fileURL: url).settings.appearance.look)
    }

    /// A drag the system cut off never reaches its end (the window lost focus mid-drag), so its
    /// look stays staged. A click afterwards (Reset, a ready-made look) still shows and is saved:
    /// the leftover drag goes with it instead of hiding it until the next drag.
    func testAClickAfterADragThatNeverEndedStillShows() throws {
        let url = tempSettingsURL()
        let store = SpotiglassSettingsStore(fileURL: url)
        store.update { $0.appearance.look = self.sunset }
        let drag = LookDrag()
        drag.move(to: AppLook(colors: [LookColor(hue: 0.3, reach: 0.3)]))

        drag.commit(nil, in: store)
        XCTAssertNil(drag.effective(in: store), "Reset shows the Wax look at once")
        XCTAssertNil(SpotiglassSettingsStore(fileURL: url).settings.appearance.look)

        drag.move(to: AppLook(colors: [LookColor(hue: 0.6, reach: 0.4)]))
        let tide = LookPresets.all.first { $0.id == "tide" }!.look
        drag.commit(tide, in: store)
        XCTAssertEqual(drag.effective(in: store), tide, "a ready-made look shows at once")
        XCTAssertEqual(SpotiglassSettingsStore(fileURL: url).settings.appearance.look, tide)
    }

    /// A settings file from before #1205 has no look: it opens with the Wax look and loses nothing.
    func testASettingsFileFromBeforeTheEditorOpensWithTheWaxLook() throws {
        let url = tempSettingsURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let old = """
            {"version":1,"appearance":{"language":"de","colorScheme":"dark","lyricsTextSize":"large","lyricsTextScale":1.5}}
            """
        try Data(old.utf8).write(to: url)
        let store = SpotiglassSettingsStore(fileURL: url)
        XCTAssertNil(store.settings.appearance.look)
        XCTAssertEqual(store.settings.appearance.colorScheme, .dark)
        XCTAssertEqual(store.settings.appearance.lyricsTextScale, 1.5)
    }

    /// A file edited by hand can't break the window: out of range values are brought in, extra
    /// colors dropped, no colors at all become the Wax look's peach.
    func testALookEditedByHandIsBroughtBackInRange() throws {
        let url = tempSettingsURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let edited = """
            {"appearance":{"look":{"colors":[{"hue":1.25,"reach":3},{"hue":-0.25,"reach":-1},\
            {"hue":0.5,"reach":0.5},{"hue":0.6,"reach":0.5}],"transparency":7,"grain":-2}}}
            """
        try Data(edited.utf8).write(to: url)
        let look = try XCTUnwrap(SpotiglassSettingsStore(fileURL: url).settings.appearance.look)
        XCTAssertEqual(look.colors.count, AppLook.maxColors)
        XCTAssertEqual(look.colors[0].hue, 0.25, accuracy: 1e-9)
        XCTAssertEqual(look.colors[0].reach, 1)
        XCTAssertEqual(look.colors[1].hue, 0.75, accuracy: 1e-9)
        XCTAssertEqual(look.colors[1].reach, 0)
        XCTAssertEqual(look.transparency, 1)
        XCTAssertEqual(look.grain, 0)

        XCTAssertEqual(AppLook(colors: []).clamped().colors, AppLook.waxStart.colors)
    }

    /// A look set in another copy of the settings file (another Wax, a sync) reaches this one,
    /// and a local change to something else doesn't overwrite it.
    func testALookChangedOnDiskIsMergedWithALocalChange() throws {
        let url = tempSettingsURL()
        let store = SpotiglassSettingsStore(fileURL: url)
        let other = SpotiglassSettingsStore(fileURL: url)
        other.update { $0.appearance.look = self.sunset }
        store.update { $0.appearance.lyricsTextScale = 2 }
        let reread = SpotiglassSettingsStore(fileURL: url)
        XCTAssertEqual(reread.settings.appearance.look, sunset)
        XCTAssertEqual(reread.settings.appearance.lyricsTextScale, 2)
    }

    // MARK: Done means 2: readable on any color, light and dark

    /// Every spot of the field, in light and dark, with and without Increase Contrast: text on the
    /// window, the accent on the window, and a label on the accent all stay readable.
    func testEveryColorOnTheFieldStaysReadable() {
        let appearances: [NSAppearance.Name] = [
            .aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
        ]
        for hueStep in 0..<36 {
            for reach in stride(from: 0.0, through: 1.0, by: 0.25) {
                let look = AppLook(colors: [LookColor(hue: Double(hueStep) / 36, reach: reach)])
                for name in appearances {
                    let dark = name == .darkAqua || name == .accessibilityHighContrastDarkAqua
                    let increased =
                        name == .accessibilityHighContrastAqua || name == .accessibilityHighContrastDarkAqua
                    let shade = LookPaint.windowShade(dark: dark, increasedContrast: increased)
                    let window = LookOKLCH.nsColor(lightness: shade.lightness, color: look.main, cap: shade.cap)
                    let text: NSColor = dark ? .white : .black
                    let place = "hue \(hueStep * 10)°, reach \(reach), \(name.rawValue)"
                    XCTAssertGreaterThanOrEqual(
                        try text.contrastRatio(with: window), 12, "text on the window, \(place)")

                    let accent = LookPaint.accent(look, dark: dark, increasedContrast: increased)
                    XCTAssertGreaterThanOrEqual(
                        try accent.contrastRatio(with: window), 3, "accent on the window, \(place)")

                    let appearance = NSAppearance(named: name)!
                    var label = NSColor.white
                    appearance.performAsCurrentDrawingAppearance {
                        label = SpotiglassDesign.contrastingLabel(on: accent, threshold: 0.179)
                    }
                    XCTAssertGreaterThanOrEqual(
                        try label.contrastRatio(with: accent), 4.5, "label on the accent, \(place)")
                }
            }
        }
    }

    /// A selected pill in a background window is tinted with the look's greyed accent, and its
    /// title is picked for that grey. This is where #469 happened with the system accent: a white
    /// title on an accent that turned white. The same colors of the field, the same appearances
    /// and the same bar as the label on the live accent, read the way the pill paints them.
    func testThePillTitleStaysReadableOnTheGreyedAccentOfABackgroundWindow() throws {
        let appearances: [NSAppearance.Name] = [
            .aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
        ]
        for hueStep in 0..<36 {
            for reach in stride(from: 0.0, through: 1.0, by: 0.25) {
                let look = AppLook(colors: [LookColor(hue: Double(hueStep) / 36, reach: reach)])
                for name in appearances {
                    let place = "hue \(hueStep * 10)°, reach \(reach), \(name.rawValue)"
                    let appearance = try XCTUnwrap(NSAppearance(named: name))
                    var tint: NSColor?
                    var title: NSColor?
                    var liveTint: NSColor?
                    appearance.performAsCurrentDrawingAppearance {
                        tint = NSColor(SpotiglassGlassButtonStyle.selectedTint(appearsActive: false, look: look))
                            .usingColorSpace(.sRGB)
                        title = NSColor(SpotiglassGlassButtonStyle.selectedTitle(appearsActive: false, look: look))
                            .usingColorSpace(.sRGB)
                        liveTint = NSColor(SpotiglassGlassButtonStyle.selectedTint(appearsActive: true, look: look))
                            .usingColorSpace(.sRGB)
                    }
                    let greyed = try XCTUnwrap(tint, place)
                    // The greyed accent is really the one painted here, not the live one again.
                    if reach > 0 {
                        XCTAssertNotEqual(greyed, try XCTUnwrap(liveTint, place), "greyed accent, \(place)")
                    }
                    XCTAssertGreaterThanOrEqual(
                        try XCTUnwrap(title, place).contrastRatio(with: greyed), 4.5,
                        "title on the greyed accent, \(place)")
                }
            }
        }
    }

    /// The icon tiles (sidebar, Settings, Liked Songs) take the accent, which is light in dark
    /// mode. Their glyph was always white, about 1.6:1 on a gray look's tile there; it is picked
    /// like a label on an accent fill, and reads at 3:1 (the bar for icons) on the tile's lighter
    /// top as well as its bottom, for every color of the field.
    func testEveryTileGlyphReadsOnItsTile() {
        for hueStep in 0..<36 {
            for reach in stride(from: 0.0, through: 1.0, by: 0.25) {
                let look = AppLook(colors: [LookColor(hue: Double(hueStep) / 36, reach: reach)])
                let glyph = NSColor(WaxLook.TileColor.glyph(look: look))
                for name in [NSAppearance.Name.aqua, .darkAqua] {
                    let dark = name == .darkAqua
                    let place = "hue \(hueStep * 10)°, reach \(reach), \(name.rawValue)"
                    var label = NSColor.white
                    NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
                        label = glyph.usingColorSpace(.sRGB) ?? .white
                    }
                    let bottom = LookPaint.accent(look, dark: dark, increasedContrast: false)
                    let top = LookPaint.accentTop(look, dark: dark)
                    XCTAssertGreaterThanOrEqual(
                        try label.contrastRatio(with: bottom), 3, "glyph on the tile's bottom, \(place)")
                    XCTAssertGreaterThanOrEqual(
                        try label.contrastRatio(with: top), 3, "glyph on the tile's top, \(place)")
                }
            }
        }
        XCTAssertEqual(WaxLook.TileColor.glyph(look: nil), .white, "the Wax look keeps white glyphs")
    }

    func testTheWindowShadeFollowsTheHueAndAGrayStaysGray() {
        let shade = LookPaint.windowShade(dark: false, increasedContrast: false)
        let gray = LookOKLCH.nsColor(lightness: shade.lightness, color: LookColor(hue: 0.3, reach: 0), cap: shade.cap)
            .usingColorSpace(.sRGB)!
        XCTAssertEqual(gray.redComponent, gray.greenComponent, accuracy: 0.01)
        XCTAssertEqual(gray.greenComponent, gray.blueComponent, accuracy: 0.01)

        let blue = LookOKLCH.nsColor(lightness: shade.lightness, color: LookColor(hue: 0.68, reach: 1), cap: shade.cap)
            .usingColorSpace(.sRGB)!
        XCTAssertGreaterThan(blue.blueComponent, blue.redComponent + 0.05)
    }

    // MARK: Transparency and grain

    func testTransparencyGoesFromSolidToGlassAndReduceTransparencyKeepsItSolid() {
        var look = sunset
        look.transparency = 0
        XCTAssertEqual(LookPaint.tintOpacity(look, reduceTransparency: false), 1)
        look.transparency = 1
        XCTAssertEqual(LookPaint.tintOpacity(look, reduceTransparency: false), 0.3, accuracy: 1e-9)
        XCTAssertEqual(LookPaint.tintOpacity(look, reduceTransparency: true), 1)
        // The standard is as much glass as the Wax look's tint lets through.
        look.transparency = AppLook.standardTransparency
        XCTAssertEqual(LookPaint.tintOpacity(look, reduceTransparency: false), 0.755, accuracy: 0.01)
    }

    func testGrainIsATileMadeOnceAndNothingAtNone() throws {
        let image = try XCTUnwrap(LookGrain.image)
        XCTAssertEqual(image.width, LookGrain.tileSize)
        XCTAssertTrue(LookGrain.image === image, "made once")
        XCTAssertEqual(LookGrain.opacity(0), 0)
        XCTAssertGreaterThan(LookGrain.opacity(1), 0.4, "clearly printed at the most")
    }

    // MARK: Done means 4: accents follow the look, the Wax look stays as it is

    func testTheWaxLookKeepsTheSystemAccentAndTheTilesTheirColors() {
        for tile in [WaxLook.TileColor.orange, .blue, .accent] {
            XCTAssertEqual(tile.gradient(look: nil).top, tile.gradient.top)
            XCTAssertEqual(tile.gradient(look: nil).bottom, tile.gradient.bottom)
        }
        XCTAssertEqual(SpotiglassDesign.accent(appearsActive: true, look: nil), SpotiglassDesign.controlAccent)
        XCTAssertEqual(SpotiglassDesign.accent(appearsActive: false, look: nil), SpotiglassDesign.inactiveAccent)
    }

    private func resolved(_ color: Color, in name: NSAppearance.Name = .aqua) -> NSColor {
        var out = NSColor.clear
        NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
            out = NSColor(color).usingColorSpace(.sRGB)!
        }
        return out
    }

    func testALookOfYourOwnColorsTheAccentAndEveryTile() throws {
        let ocean = AppLook(colors: [LookColor(hue: 0.68, reach: 0.65)])
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let accent = resolved(SpotiglassDesign.accent(appearsActive: true, look: ocean), in: name)
            XCTAssertGreaterThan(accent.blueComponent, accent.redComponent + 0.2, "\(name.rawValue)")
            let orangeTile = resolved(WaxLook.TileColor.orange.gradient(look: ocean).bottom, in: name)
            let blueTile = resolved(WaxLook.TileColor.blue.gradient(look: ocean).bottom, in: name)
            XCTAssertEqual(
                orangeTile.redComponent, blueTile.redComponent, accuracy: 0.001, "every tile takes the main color")
            XCTAssertEqual(orangeTile.blueComponent, accent.blueComponent, accuracy: 0.001)
        }
    }

    /// SwiftUI diffs colors by value, and two dynamic colors built from one look never compare
    /// equal: built fresh in every body, each redraw of a tile, the scrubber or a selected row
    /// read as a change. The same look gives the same colors.
    func testTheSameLookGivesColorsThatCompareEqual() {
        let ocean = AppLook(colors: [LookColor(hue: 0.68, reach: 0.65)])
        let again = AppLook(colors: [LookColor(hue: 0.68, reach: 0.65)])
        for active in [true, false] {
            XCTAssertEqual(
                SpotiglassDesign.accent(appearsActive: active, look: ocean),
                SpotiglassDesign.accent(appearsActive: active, look: again))
            XCTAssertEqual(
                SpotiglassDesign.onAccent(appearsActive: active, look: ocean),
                SpotiglassDesign.onAccent(appearsActive: active, look: again))
        }
        XCTAssertEqual(
            WaxLook.TileColor.orange.gradient(look: ocean).top, WaxLook.TileColor.blue.gradient(look: again).top)
        XCTAssertEqual(WaxLook.TileColor.glyph(look: ocean), WaxLook.TileColor.glyph(look: again))
        XCTAssertTrue(LookPaint.dynamicAccent(ocean) === LookPaint.dynamicAccent(again))
        XCTAssertNotEqual(
            SpotiglassDesign.accent(appearsActive: true, look: ocean),
            SpotiglassDesign.accent(appearsActive: true, look: AppLook(colors: [LookColor(hue: 0.1, reach: 0.65)])))
    }

    /// A drag passes through a new look every frame: the cache stays small.
    func testTheColorCacheStaysSmallThroughADrag() {
        for step in 0..<200 {
            _ = LookAccentCache.shared.accents(AppLook(colors: [LookColor(hue: Double(step) / 200, reach: 0.5)]))
        }
        XCTAssertLessThanOrEqual(LookAccentCache.shared.count, LookAccentCache.limit)
    }

    func testABackgroundWindowGreysTheLooksAccentLikeTheSystemOne() throws {
        let ocean = AppLook(colors: [LookColor(hue: 0.68, reach: 0.65)])
        let inactive = NSColor(SpotiglassDesign.accent(appearsActive: false, look: ocean))
        var resolved = NSColor.clear
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
            resolved = inactive.usingColorSpace(.sRGB)!
        }
        XCTAssertEqual(resolved.redComponent, resolved.blueComponent, accuracy: 0.01)
    }

    // MARK: The field

    func testAHandleDraggedAnywhereGivesTheColorUnderIt() {
        let size = CGSize(width: 264, height: 168)
        for color in [LookColor(hue: 0.1, reach: 0.9), LookColor(hue: 0.5, reach: 0.2), LookColor(hue: 0.9, reach: 0)] {
            let back = LookColorField.color(at: LookColorField.center(of: color, in: size), in: size)
            XCTAssertEqual(back.hue, color.hue, accuracy: 1e-6)
            XCTAssertEqual(back.reach, color.reach, accuracy: 1e-6)
        }
        // Past the edges: the edge, and the right edge stays right instead of wrapping to red.
        let right = LookColorField.color(at: CGPoint(x: 900, y: -40), in: size)
        XCTAssertGreaterThan(right.hue, 0.99)
        XCTAssertEqual(right.reach, 1)
    }

    /// Automatic, Light, Dark and ⋯ ✕ stand over the field's top. A handle at full color used to
    /// sit under them (its center 17 pt from the top, under a 28 pt plate): half hidden, and a press
    /// on it hit the button. Every handle at every color stays below them, and the travel is as
    /// long as before they moved down.
    func testNoHandleGoesUnderTheButtonsOverTheField() {
        let size = CGSize(width: LookEditorPanel.inner, height: LookMetrics.fieldHeight - LookColorField.buttonRow)
        for hueStep in 0...20 {
            let top = LookColorField.center(of: LookColor(hue: Double(hueStep) / 20, reach: 1), in: size)
            XCTAssertGreaterThanOrEqual(top.y - LookColorField.mainDot / 2, LookColorField.topRow)
        }
        XCTAssertGreaterThanOrEqual(LookColorField.travel(in: size).height, 134)
        // A press on the top strip itself takes full color, as the dots printed there show.
        XCTAssertEqual(LookColorField.color(at: CGPoint(x: 100, y: 4), in: size).reach, 1)
    }

    func testAPressTakesTheSmallHandleUnderItOrElseTheMainOne() {
        let centers = [CGPoint(x: 40, y: 40), CGPoint(x: 120, y: 60), CGPoint(x: 200, y: 90)]
        XCTAssertEqual(LookColorField.hit(CGPoint(x: 122, y: 62), centers: centers), 1)
        XCTAssertEqual(LookColorField.hit(CGPoint(x: 199, y: 88), centers: centers), 2)
        XCTAssertEqual(LookColorField.hit(CGPoint(x: 10, y: 150), centers: centers), 0)
    }

    /// A drag on color 3 that the system cut off, then a one-color preset: the next drag used to
    /// write color 3 of a one-color look and crash. It takes the handle under the press instead,
    /// and a move of a color that is gone changes nothing.
    func testADragAfterTheGrabbedColorIsGoneTakesTheHandleUnderThePress() {
        let three = [CGPoint(x: 40, y: 40), CGPoint(x: 120, y: 60), CGPoint(x: 200, y: 90)]
        XCTAssertEqual(LookColorField.handleToMove(grabbed: 2, start: CGPoint(x: 10, y: 150), centers: three), 2)

        let one = [CGPoint(x: 40, y: 40)]
        XCTAssertEqual(LookColorField.handleToMove(grabbed: 2, start: CGPoint(x: 199, y: 88), centers: one), 0)

        let look = AppLook(colors: [LookColor(hue: 0.1, reach: 0.5)])
        XCTAssertEqual(LookEditorPanel.moving(look, color: 2, to: LookColor(hue: 0.7, reach: 1)), look)
        XCTAssertEqual(
            LookEditorPanel.moving(look, color: 0, to: LookColor(hue: 0.7, reach: 1)).main,
            LookColor(hue: 0.7, reach: 1))
    }

    func testTheReadyMadeLooksFillWholePagesAndAllHaveNames() {
        XCTAssertEqual(LookPresets.all.count % LookPresets.pageSize, 0)
        XCTAssertEqual(Set(LookPresets.all.map(\.id)).count, LookPresets.all.count)
        for preset in LookPresets.all {
            XCTAssertNotEqual(preset.name, "look.preset.\(preset.id)", "\(preset.id) has no name")
            XCTAssertLessThanOrEqual(preset.look.colors.count, AppLook.maxColors)
        }
    }

    // MARK: Opening it

    func testEditLookIsInThePaletteOnlyWhereThePanelCanOpenAndOpensIt() {
        let settings = SpotiglassSettingsStore(fileURL: tempSettingsURL())
        let keymap = CommandPaletteKeymapStore(settingsStore: settings)
        let manager = CommandPaletteManager(keymapStore: keymap)
        manager.isSignedIn = true
        XCTAssertFalse(manager.viewModel.staticItemsProvider().contains { $0.id == CommandPaletteCommandID.editLook })

        manager.editLook = { [weak manager] in manager?.lookEditor.toggle() }
        XCTAssertTrue(manager.viewModel.staticItemsProvider().contains { $0.id == CommandPaletteCommandID.editLook })
        manager.execute(commandID: CommandPaletteCommandID.editLook)
        XCTAssertTrue(manager.lookEditor.isOpen)
        manager.execute(commandID: CommandPaletteCommandID.editLook)
        XCTAssertFalse(manager.lookEditor.isOpen)

        manager.execute(commandID: CommandPaletteCommandID.editLook)
        manager.detach()
        XCTAssertFalse(manager.lookEditor.isOpen, "a sign-out or a closed window closes it")
        XCTAssertNil(manager.editLook)
    }

    /// The shortest the main window gets is 412 pt (CommandPalettePanelTests), less the 52 pt toolbar;
    /// the player bar takes the bottom 100 pt (its card and margin, measured in screenshot mode at
    /// 900 × 450). The panel stands 12 pt in from both: in that window its sliders ran under the bar.
    /// The field gives up height now, and the panel stays its full size wherever there is room.
    func testThePanelFitsAboveThePlayerBarInTheShortestWindow() {
        let store = SpotiglassSettingsStore(fileURL: tempSettingsURL())
        let controller = NSHostingController(rootView: LookEditorPanel(settingsStore: store, close: {}))
        let room = 412 - 52 - 2 * SpotiglassDesign.spacingS - 100
        let short = controller.sizeThatFits(in: CGSize(width: 900, height: room))
        XCTAssertLessThanOrEqual(short.height, room, "the panel runs under the player bar")

        let tall = controller.sizeThatFits(in: CGSize(width: 900, height: 2_000))
        XCTAssertGreaterThanOrEqual(
            tall.height, short.height + LookMetrics.fieldHeight - LookMetrics.fieldMinHeight - 8,
            "the field keeps its full height where there is room")
        // At its smallest the field still holds the buttons over its top, a row of handles and
        // − + under it, without one covering another.
        XCTAssertGreaterThanOrEqual(
            LookMetrics.fieldMinHeight, LookColorField.topRow + LookColorField.mainDot + LookColorField.buttonRow)
    }

    /// Settings' Edit Look… is dimmed while no main window can show the panel: signed out (the
    /// browser hasn't wired it) or every main window closed. It used to stay enabled and do nothing.
    func testSettingsEditLookFollowsWhetherAMainWindowCanShowThePanel() {
        let registry = SpotiglassSceneRegistry()
        let manager = CommandPaletteManager()
        let scene = SpotiglassSceneHost(commandPaletteManager: manager)
        XCTAssertFalse(registry.lookEditorAvailability.isAvailable)

        registry.activate(scene)
        XCTAssertFalse(registry.lookEditorAvailability.isAvailable, "signed out: nothing wired")
        manager.editLook = {}
        XCTAssertTrue(registry.lookEditorAvailability.isAvailable)
        manager.editLook = nil
        XCTAssertFalse(registry.lookEditorAvailability.isAvailable, "a sign-out takes it away")

        manager.editLook = {}
        registry.deactivate(scene)
        XCTAssertFalse(registry.lookEditorAvailability.isAvailable, "the last main window closed")
    }
}

/// Edit Look's panel and the layers a look paints, drawn for real (#1205).
@MainActor
final class LookEditorRenderingTests: XCTestCase {
    private func tempStore() -> SpotiglassSettingsStore {
        SpotiglassSettingsStore(
            fileURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("LookEditorRenderingTests-\(UUID().uuidString)", isDirectory: true)
                .appendingPathComponent("settings.json"))
    }

    /// Draws a view at one point a pixel.
    private func render(_ view: some View, _ size: CGSize, dark: Bool = false) throws -> NSBitmapImageRep {
        let renderer = ImageRenderer(
            content: view.frame(width: size.width, height: size.height, alignment: .topLeading)
                .environment(\.colorScheme, dark ? .dark : .light))
        renderer.scale = 1
        let image = try XCTUnwrap(renderer.cgImage)
        return NSBitmapImageRep(cgImage: image)
    }

    private func pixel(_ rep: NSBitmapImageRep, _ point: CGPoint) throws -> NSColor {
        try XCTUnwrap(rep.colorAt(x: Int(point.x), y: Int(point.y))?.usingColorSpace(.sRGB))
    }

    /// A color as this renderer draws it, so color management can't tell two equal colors apart.
    private func drawn(_ color: NSColor, dark: Bool = false) throws -> NSColor {
        try pixel(render(Color(nsColor: color), CGSize(width: 4, height: 4), dark: dark), CGPoint(x: 2, y: 2))
    }

    private func distance(_ a: NSColor, _ b: NSColor) -> CGFloat {
        guard let a = a.usingColorSpace(.sRGB), let b = b.usingColorSpace(.sRGB) else { return 1 }
        return max(
            abs(a.redComponent - b.redComponent), abs(a.greenComponent - b.greenComponent),
            abs(a.blueComponent - b.blueComponent))
    }

    // MARK: The panel

    /// The first version let a handle at full color go under Automatic, Light, Dark: the panel
    /// drawn with a cyan look at full color shows the handle's own color at its center, not the
    /// buttons over the field.
    func testAHandleAtFullColorIsDrawnAboveNothing() throws {
        let store = tempStore()
        let full = AppLook(colors: [LookColor(hue: 0.5, reach: 1)])
        store.update { $0.appearance.look = full }
        let drag = LookDrag()
        let panel = LookEditorPanel(settingsStore: store, close: {}, drag: drag)
        let inset = SpotiglassDesign.spacingS
        let field = CGSize(width: LookEditorPanel.inner, height: LookMetrics.fieldHeight)
        let rep = try render(panel, CGSize(width: LookEditorPanel.width, height: 420))
        let center = LookColorField.center(
            of: full.main, in: CGSize(width: field.width, height: field.height - LookColorField.buttonRow))
        let atHandle = try pixel(rep, CGPoint(x: inset + center.x, y: inset + center.y))
        let handle = try drawn(LookColorField.handleColor(full.main))
        XCTAssertLessThan(distance(atHandle, handle), 0.02, "drawn: \(atHandle), handle: \(handle)")
    }

    /// The panel draws with no look of your own (the Wax look's peach to start from), with three
    /// colors and with grain, in light and dark, and with the layer that opens it.
    func testThePanelDrawsInEveryState() throws {
        let store = tempStore()
        for look in [nil, LookPresets.all.first { $0.id == "tide" }!.look] as [AppLook?] {
            store.update {
                $0.appearance.look = look.map {
                    var l = $0
                    l.grain = 0.5
                    return l
                }
            }
            for dark in [false, true] {
                let panel = LookEditorPanel(settingsStore: store, close: {}, drag: LookDrag())
                _ = try render(panel, CGSize(width: LookEditorPanel.width, height: 420), dark: dark)
            }
        }
        let presentation = LookEditorPresentation()
        presentation.open()
        _ = try render(
            LookEditorLayer(presentation: presentation).environmentObject(store), CGSize(width: 400, height: 460))
        presentation.toggle()
        XCTAssertFalse(presentation.isOpen)
        _ = try render(
            LookEditorLayer(presentation: presentation).environmentObject(store), CGSize(width: 400, height: 460))
    }

    /// #1289: every View › Edit Look… built the whole panel again, its field, ready-made looks and
    /// sliders, about 30 ms of work before the first frame on a busy Mac. Opened, closed and opened
    /// again in a window, the panel is built once, and a drag still under the hand when it closes is
    /// kept, as before.
    func testReopeningEditLookKeepsThePanelAndClosingKeepsTheLookUnderTheHand() throws {
        let store = tempStore()
        let presentation = LookEditorPresentation()
        let builtKey = "LookEditorPanel.built:\(ObjectIdentifier(store).hashValue)"
        ViewBodyTally.counts = [:]
        defer {
            ViewBodyTally.counts = nil
            LookDrag.shared.end(in: store)
            ViewTestHost.tearDownAll()
        }
        _ = ViewTestHost.host(
            LookEditorLayer(presentation: presentation).environmentObject(store), size: CGSize(width: 400, height: 520))
        AppKitTestSupport.settle()
        XCTAssertNil(ViewBodyTally.counts?[builtKey], "nothing is built before Edit Look… opens")

        presentation.open()
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: { ViewBodyTally.counts?[builtKey] != nil }), "the panel never opened")

        // A drag on the field, still under the hand, when Esc closes the panel.
        LookDrag.shared.move(to: AppLook(colors: [LookColor(hue: 0.3, reach: 0.6)]))
        presentation.close()
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: { LookDrag.shared.look == nil }),
            "closing didn't keep the look under the hand")
        XCTAssertEqual(store.settings.appearance.look?.colors, [LookColor(hue: 0.3, reach: 0.6)])

        presentation.open()
        AppKitTestSupport.settle()
        presentation.close()
        AppKitTestSupport.settle()
        presentation.open()
        AppKitTestSupport.settle()
        XCTAssertEqual(ViewBodyTally.counts?[builtKey], 1, "opening again built the panel again")
    }

    /// #1289: the closed panel stays built, and its controls keep the keyboard until it has faded
    /// out. A key, a VoiceOver adjustment or a drag still held after Esc changes nothing then.
    func testAClosedPanelChangesNothing() {
        let store = tempStore()
        let drag = LookDrag()
        var shown = false
        let panel = LookEditorPanel(settingsStore: store, close: {}, drag: drag, isShown: { shown })

        panel.stage { $0.grain = 0.9 }
        XCTAssertNil(drag.look, "a move on the closed panel changed the windows' look")
        panel.addColor()
        panel.pick(LookPresets.all[0])
        panel.reset()
        panel.choose(.dark)
        XCTAssertNil(store.settings.appearance.look, "the closed panel saved a look")
        XCTAssertNotEqual(store.settings.appearance.colorScheme, .dark, "the closed panel changed the appearance")

        shown = true
        panel.stage { $0.grain = 0.9 }
        XCTAssertEqual(drag.look?.grain, 0.9, "the open panel's controls still work")
    }

    /// #1289: kept built while closed, the panel follows only the appearance. A write to any other
    /// setting, such as each step of an equalizer slider, leaves it alone.
    func testASettingOutsideTheAppearanceLeavesTheClosedPanelAlone() {
        let store = tempStore()
        let presentation = LookEditorPresentation()
        let bodyKey = "LookEditorPanel.body:\(ObjectIdentifier(store).hashValue)"
        ViewBodyTally.counts = [:]
        defer {
            ViewBodyTally.counts = nil
            ViewTestHost.tearDownAll()
        }
        _ = ViewTestHost.host(
            LookEditorLayer(presentation: presentation).environmentObject(store), size: CGSize(width: 400, height: 520))
        presentation.open()
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: { ViewBodyTally.counts?[bodyKey] != nil }), "the panel never opened")
        presentation.close()
        AppKitTestSupport.settle()

        ViewBodyTally.counts = [:]
        store.update { $0.commandPalette.backdropBlur.toggle() }
        AppKitTestSupport.settle()
        XCTAssertNil(ViewBodyTally.counts?[bodyKey], "another setting ran the closed panel again")

        store.update { $0.appearance.colorScheme = .dark }
        XCTAssertTrue(
            AppKitTestSupport.pumpRunLoop(until: { ViewBodyTally.counts?[bodyKey] != nil }),
            "the panel no longer follows the appearance")
    }

    // MARK: What the panel does

    func testAReadyMadeLookChangesTheColorsAndKeepsTransparencyAndGrain() {
        let store = tempStore()
        store.update {
            $0.appearance.look = AppLook(colors: [LookColor(hue: 0.1, reach: 0.5)], transparency: 0.8, grain: 0.3)
        }
        let panel = LookEditorPanel(settingsStore: store, close: {}, drag: LookDrag())
        let tide = LookPresets.all.first { $0.id == "tide" }!
        panel.pick(tide)
        XCTAssertEqual(store.settings.appearance.look?.colors, tide.look.colors)
        XCTAssertEqual(store.settings.appearance.look?.transparency, 0.8)
        XCTAssertEqual(store.settings.appearance.look?.grain, 0.3)
    }

    /// Plus adds a color a third of the way round from the main one, then opposite it; three is the
    /// most. Minus takes the last away and never the main one. Reset goes back to the Wax look.
    func testPlusMinusAndReset() throws {
        let store = tempStore()
        let panel = LookEditorPanel(settingsStore: store, close: {}, drag: LookDrag())
        panel.addColor()
        var colors = try XCTUnwrap(store.settings.appearance.look?.colors)
        XCTAssertEqual(colors.count, 2, "from the Wax look, the peach plus one")
        XCTAssertEqual(
            colors[1].hue, (AppLook.waxStart.main.hue + 1.0 / 3).truncatingRemainder(dividingBy: 1), accuracy: 1e-9)
        panel.addColor()
        panel.addColor()
        colors = try XCTUnwrap(store.settings.appearance.look?.colors)
        XCTAssertEqual(colors.count, AppLook.maxColors)
        XCTAssertEqual(
            colors[2].hue, (AppLook.waxStart.main.hue + 2.0 / 3).truncatingRemainder(dividingBy: 1), accuracy: 1e-9)
        panel.removeColor()
        panel.removeColor()
        panel.removeColor()
        XCTAssertEqual(store.settings.appearance.look?.colors, [AppLook.waxStart.main])
        panel.reset()
        XCTAssertNil(store.settings.appearance.look)
    }

    /// A move on the field or a slider stages the look for the windows only; letting go saves it.
    func testAMoveIsStagedAndSavedWhenItEnds() {
        let store = tempStore()
        let drag = LookDrag()
        let panel = LookEditorPanel(settingsStore: store, close: {}, drag: drag)
        panel.stage { $0.grain = 0.7 }
        XCTAssertEqual(drag.look?.grain, 0.7)
        XCTAssertNil(store.settings.appearance.look)
        panel.persist()
        XCTAssertNil(drag.look)
        XCTAssertEqual(store.settings.appearance.look?.grain, 0.7)
    }

    func testTheArrowKeysMoveAHandleRoundTheWheelAndUpToFullColor() throws {
        let left = try XCTUnwrap(LookColorField.moved(LookColor(hue: 0, reach: 0.5), .left))
        XCTAssertEqual(left.hue, 1 - 1.0 / 72, accuracy: 1e-9, "left of red is red again, round the wheel")
        let right = try XCTUnwrap(LookColorField.moved(LookColor(hue: 0.5, reach: 0.5), .right))
        XCTAssertEqual(right.hue, 0.5 + 1.0 / 72, accuracy: 1e-9)
        XCTAssertEqual(LookColorField.moved(LookColor(hue: 0.5, reach: 0.98), .up)?.reach, 1)
        XCTAssertEqual(LookColorField.moved(LookColor(hue: 0.5, reach: 0.02), .down)?.reach, 0)
    }

    func testTheSliderLabels() {
        XCTAssertEqual(LookSlider.label(.grain, 0), SpotiglassL10n.string("look.grain.none"))
        XCTAssertTrue(LookSlider.label(.grain, 0.45).contains("45"))
        XCTAssertTrue(LookSlider.label(.transparency, 0.6).contains("60"))
        XCTAssertEqual(LookSlider.value(at: LookSlider.thumb.width / 2 + 50, travel: 200), 0.25)
    }

    // MARK: The layers a look paints

    /// Grain prints specks; none prints nothing at all.
    func testGrainPrintsSpecksAndNoneNothing() throws {
        let size = CGSize(width: 64, height: 64)
        func spread(_ amount: Double) throws -> Int {
            let rep = try render(
                ZStack {
                    Color.gray
                    LookGrainLayer(amount: amount)
                }, size)
            var seen = Set<Int>()
            for x in stride(from: 0, to: 64, by: 3) {
                for y in stride(from: 0, to: 64, by: 3) {
                    seen.insert(Int(try pixel(rep, CGPoint(x: x, y: y)).brightnessComponent * 255))
                }
            }
            return seen.count
        }
        XCTAssertEqual(try spread(0), 1, "a flat gray without grain")
        XCTAssertGreaterThan(try spread(1), 8, "specks with grain")
    }

    /// The window's tint is the look's color at the window shade, over the desktop's glass.
    func testTheTintPaintsTheWindowShade() throws {
        let look = AppLook(colors: [LookColor(hue: 0.6, reach: 0.8)], transparency: 0, grain: 0)
        for dark in [false, true] {
            let rep = try render(LookTintLayer(look: look), CGSize(width: 40, height: 40), dark: dark)
            let shade = LookPaint.windowShade(dark: dark, increasedContrast: false)
            let expected = LookOKLCH.nsColor(lightness: shade.lightness, color: look.main, cap: shade.cap)
            let atCenter = try pixel(rep, CGPoint(x: 20, y: 20))
            XCTAssertLessThan(distance(atCenter, try drawn(expected, dark: dark)), 0.02, "dark: \(dark)")
            _ = try render(LookTintLayer(look: look, floating: true), CGSize(width: 40, height: 40), dark: dark)
        }
    }

    /// At 0 % transparency the pop-out's glass is solid like the main window: nothing of the
    /// desktop shows through the look's tint.
    func testThePopOutIsSolidAtNoTransparency() throws {
        let look = AppLook(colors: [LookColor(hue: 0.6, reach: 0.8)], transparency: 0, grain: 0)
        let size = CGSize(width: 40, height: 40)
        let rep = try render(
            LyricsPopOutGlass(isDark: true, reduceTransparency: false, height: size.height)
                .environment(\.waxCustomLook, look),
            size, dark: true)
        let center = try pixel(rep, CGPoint(x: 20, y: 4))
        XCTAssertEqual(center.alphaComponent, 1, accuracy: 0.01)
        let shade = LookPaint.windowShade(dark: true, increasedContrast: false)
        let expected = LookOKLCH.nsColor(lightness: shade.lightness, color: look.main, cap: shade.cap)
        XCTAssertLessThan(distance(center, try drawn(expected, dark: true)), 0.03)
    }

    /// Wax's own popovers take the look behind their content; with the Wax look they stay as macOS
    /// draws them (nothing behind).
    func testPopoversTakeTheLookOnlyWithALookOfYourOwn() throws {
        let look = AppLook(colors: [LookColor(hue: 0.3, reach: 0.8)], transparency: 0, grain: 0)
        let size = CGSize(width: 40, height: 40)
        let plain = try render(Color.clear.lookPopoverBackground(), size)
        XCTAssertEqual(try pixel(plain, CGPoint(x: 20, y: 20)).alphaComponent, 0)
        let tinted = try render(Color.clear.lookPopoverBackground().environment(\.waxCustomLook, look), size)
        XCTAssertGreaterThan(try pixel(tinted, CGPoint(x: 20, y: 20)).alphaComponent, 0.3)
    }

    /// Every window's root wears the saved look, or the one under the hand while a drag moves it,
    /// and native controls take its accent; with the Wax look they take the system accent.
    func testTheWindowsWearTheSavedLookOrTheOneBeingDragged() throws {
        final class Seen { var look: AppLook?? }
        struct Probe: View {
            let seen: Seen
            @Environment(\.waxCustomLook) private var look
            var body: some View {
                seen.look = .some(look)
                return Rectangle().fill(SpotiglassTintStyle())
            }
        }
        let store = tempStore()
        let size = CGSize(width: 20, height: 20)
        let seen = Seen()
        _ = try render(Probe(seen: seen).modifier(WaxLookEnvironment(settingsStore: store)), size)
        XCTAssertEqual(seen.look, .some(nil), "the Wax look")

        let sunset = LookPresets.all.first { $0.id == "sunset" }!.look
        store.update { $0.appearance.look = sunset }
        let rep = try render(Probe(seen: seen).modifier(WaxLookEnvironment(settingsStore: store)), size)
        XCTAssertEqual(seen.look, .some(sunset))
        let accent = LookPaint.accent(sunset, dark: false, increasedContrast: false)
        XCTAssertLessThan(
            distance(try pixel(rep, CGPoint(x: 10, y: 10)), try drawn(accent)), 0.02, "the tint is the look's accent")

        LookDrag.shared.move(to: AppLook(colors: [LookColor(hue: 0.5, reach: 0.4)]))
        defer { LookDrag.shared.cancel() }
        _ = try render(Probe(seen: seen).modifier(WaxLookEnvironment(settingsStore: store)), size)
        XCTAssertEqual(seen.look??.main.hue, 0.5, "a drag shows before it is saved")
    }
}
