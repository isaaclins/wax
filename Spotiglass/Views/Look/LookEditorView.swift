import AppKit
import Combine
import SwiftUI

// MARK: - Opening and closing

/// Whether Edit Look… is open in one main window (#1205). Kept apart from the scene host, so
/// opening it runs only the panel's own layer again, not the whole window.
@MainActor
final class LookEditorPresentation: ObservableObject {
    @Published private(set) var isOpen = false

    func open() { isOpen = true }
    func close() { isOpen = false }
    func toggle() { isOpen.toggle() }
}

/// Whether a main window can show Edit Look… now: false while signed out or with every main window
/// closed, so Settings' button is dimmed instead of doing nothing.
@MainActor
final class LookEditorAvailability: ObservableObject {
    @Published private(set) var isAvailable = false

    func set(_ available: Bool) {
        if isAvailable != available { isAvailable = available }
    }
}

/// Settings › Appearance's Edit Look…: brings the main window in front forward and opens the panel
/// there. `availability` says whether there is one that can show it.
struct OpenLookEditorAction {
    let availability: LookEditorAvailability
    let run: () -> Void

    func callAsFunction() { run() }
}

private struct OpenLookEditorKey: EnvironmentKey {
    static let defaultValue: OpenLookEditorAction? = nil
}

extension EnvironmentValues {
    var openLookEditor: OpenLookEditorAction? {
        get { self[OpenLookEditorKey.self] }
        set { self[OpenLookEditorKey.self] = newValue }
    }
}

/// Where the panel stands: over the page, at its top left, so it sits next to the sidebar and
/// the whole app shows around it while it changes.
struct LookEditorLayer: View {
    @ObservedObject var presentation: LookEditorPresentation
    /// The player bar's height: the layer covers the column down to the window's bottom, and the
    /// panel stays above the bar.
    var playerBarInset: CGFloat = 0
    @EnvironmentObject private var settingsStore: SpotiglassSettingsStore

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Built the first time it opens, then kept (#1289): building the panel, its field, the
    /// ready-made looks and the sliders, was about 30 ms of work before the first frame of every
    /// opening on a busy Mac. Closed, it only fades and shrinks away, as the lyrics do (#674), and
    /// takes no clicks, keys or VoiceOver.
    @State private var isBuilt = false
    /// Whether the panel's controls take the keyboard. Turning them on or off runs every control
    /// in the panel again, so it happens outside the frames that open and close it: right after
    /// the first one when it opens, once it has faded out when it closes (as the lyrics start
    /// following the song after their first frame, #870). Clicks follow `isOpen` at once.
    @State private var takesInput = false

    /// Longer than the panel's spring takes to fade it out.
    private static let fadeOutSeconds = 0.4

    var body: some View {
        let isOpen = presentation.isOpen
        ZStack(alignment: .topLeading) {
            Color.clear.allowsHitTesting(false)
            if isBuilt || isOpen {
                LookEditorPanel(
                    settingsStore: settingsStore, close: { presentation.close() },
                    isShown: { [presentation] in presentation.isOpen },
                    shownChanges: presentation.$isOpen.dropFirst().eraseToAnyPublisher()
                )
                // This layer runs on every write to the settings; the panel follows what it shows of
                // them itself, so a closed one isn't run again for another setting (#1289).
                .equatable()
                // In a short window the field gives up height, so the sliders under it stay in
                // view above the player bar instead of running under it.
                .frame(maxHeight: .infinity, alignment: .top)
                .fixedSize(horizontal: true, vertical: false)
                .scaleEffect(isOpen || reduceMotion ? 1 : 0.9, anchor: .topLeading)
                .opacity(isOpen ? 1 : 0)
                .allowsHitTesting(isOpen)
                .accessibilityHidden(!isOpen)
                // Out of the keyboard's way too: Tab never lands on a handle nobody sees.
                .disabled(!takesInput)
                .padding(.leading, SpotiglassDesign.spacingS)
                .padding(.vertical, SpotiglassDesign.spacingS)
                .padding(.bottom, playerBarInset)
                // The first opening, which builds it.
                .transition(
                    reduceMotion
                        ? .opacity
                        : .scale(scale: 0.9, anchor: .topLeading).combined(with: .opacity)
                )
                .onAppear { isBuilt = true }
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.12) : LookEditorMotion.panel, value: isOpen)
        .onChange(of: isOpen) { _, open in
            if open {
                MainRunLoop.afterThisFrame { if presentation.isOpen { takesInput = true } }
            } else {
                // A drag still under the hand when it closes (Esc, the menu, the palette) is kept,
                // as letting go would have, before the panel is reopened or its window goes.
                LookDrag.shared.end(in: settingsStore)
                Task { @MainActor in
                    // try?: it only throws when cancelled, because the layer left the window.
                    try? await Task.sleep(for: .seconds(Self.fadeOutSeconds))
                    if !presentation.isOpen { takesInput = false }
                }
            }
        }
    }
}

/// The panel's own sizes, on the 4 pt grid.
enum LookMetrics {
    static let fieldHeight: CGFloat = 228
    /// The field in a short window: the buttons over its top, one row of handles and ± under it,
    /// none over another.
    static let fieldMinHeight: CGFloat = LookColorField.topRow + LookColorField.mainDot + LookColorField.buttonRow
    static let button: CGFloat = SpotiglassDesign.Layout.compactGlassButtonHeight
    static let presetRowHeight: CGFloat = 28
    static let thumbWidth: CGFloat = 10
    static let thumbHeight: CGFloat = 24
    static let thumbLift: CGFloat = 4
    static let focusRingOutset: CGFloat = 3
    static let hairline: CGFloat = 0.5
}

enum LookEditorMotion {
    /// The panel growing out of its corner and back, quick with a touch of give.
    static let panel = Animation.spring(response: 0.3, dampingFraction: 0.86)
    /// A ready-made look's dots going to their places, a little past and back.
    static let settle = Animation.spring(response: 0.27, dampingFraction: 0.65)
    /// A handle growing under the pointer while it is held.
    static let grab = Animation.snappy(duration: 0.14)
    /// The row of ready-made looks sliding a page along.
    static let page = Animation.spring(response: 0.32, dampingFraction: 1)

    /// `animation`, or none with Reduce Motion on: the change then just happens, nothing slides,
    /// springs or grows.
    static func respecting(_ reduceMotion: Bool, _ animation: Animation) -> Animation? {
        reduceMotion ? nil : animation
    }
}

// MARK: - The panel

/// Edit Look…: the field of dots with Automatic, Light and Dark over its top, the ready-made looks
/// under it, then the transparency's wave and the grain. Everything changes the whole app at once:
/// a drag only stages the setting in memory and writes the file when it ends.
struct LookEditorPanel: View, Equatable {
    /// Not observed (#1289): the panel stays built while closed, and a write to any other setting
    /// (each step of an equalizer slider) ran it again. It follows only the appearance.
    let settingsStore: SpotiglassSettingsStore
    let close: () -> Void
    /// The windows' look while a drag moves it; the app's one, a test's own.
    @ObservedObject var drag = LookDrag.shared
    /// Whether the panel is open now, read when a control acts. Closed, it stays built and its
    /// controls keep the keyboard until it has faded out (``LookEditorLayer``); a key, a VoiceOver
    /// adjustment or a drag still held after Esc changes nothing then.
    var isShown: () -> Bool = { true }
    /// Each opening and closing, as it happens. The controls keep the keyboard until the closed
    /// panel has faded out, so they let go of its focus here, at once; and a panel reopened before
    /// that starts fresh too.
    var shownChanges: AnyPublisher<Bool, Never> = Empty().eraseToAnyPublisher()

    /// The same panel for the same settings: its closures act on the layer's presentation, which
    /// stays the same for the life of the window.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.settingsStore === rhs.settingsStore
    }

    static let width: CGFloat = 288
    static let inner: CGFloat = width - 2 * SpotiglassDesign.spacingS

    /// The color the − button takes away: the one last touched, or the last.
    @State private var chosen: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// What the controls show: the look under the hand, your look, or the Wax look's peach to
    /// start from.
    private var look: AppLook { drag.effective(in: settingsStore) ?? .waxStart }

    var body: some View {
        PlaybackValueReader(
            value: { [settingsStore] in settingsStore.settings.appearance },
            changes: settingsStore.$settings.map(\.appearance).eraseToAnyPublisher(),
            content: panel
        )
        .padding(SpotiglassDesign.spacingS)
        .frame(width: Self.width)
        .background { LookPanelBackground() }
        .onExitCommand(perform: close)
        // Closed (and kept built, ``LookEditorLayer``): opened again, it starts as a fresh panel
        // would.
        .onReceive(shownChanges) { open in
            if !open { chosen = nil }
        }
        // Closed in the middle of a drag (Esc, the menu, the palette): the look under the hand is
        // kept, as letting go would have.
        .onDisappear(perform: persist)
        #if DEBUG
            // Counted per settings store: windows other tests left open have their own.
            .onAppear { ViewBodyTally.record("LookEditorPanel.built:\(ObjectIdentifier(settingsStore).hashValue)") }
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityLabel(SpotiglassL10n.string("look.panel.label"))
    }

    private func panel(_ appearance: AppearanceSettings) -> some View {
        #if DEBUG
            let _ = ViewBodyTally.record("LookEditorPanel.body:\(ObjectIdentifier(settingsStore).hashValue)")
        #endif
        return VStack(spacing: SpotiglassDesign.spacingS) {
            LookColorField(
                colors: look.colors,
                chosen: $chosen,
                move: { index, color in stage { $0 = Self.moving($0, color: index, to: color) } },
                ended: persist,
                add: addColor,
                remove: removeColor,
                shownChanges: shownChanges
            )
            .frame(minHeight: LookMetrics.fieldMinHeight, maxHeight: LookMetrics.fieldHeight)
            .layoutPriority(-1)
            .overlay(alignment: .top) {
                LookModeSwitch(colorScheme: appearance.colorScheme, choose: choose)
                    .padding(.top, SpotiglassDesign.spacingXXS)
            }
            .overlay(alignment: .topTrailing) {
                LookCornerButtons(canReset: appearance.look != nil, reset: reset, close: close)
                    .padding(SpotiglassDesign.spacingXXS)
            }

            LookPresetRow(pick: pick)

            VStack(spacing: SpotiglassDesign.spacingXXS) {
                LookSlider(
                    kind: .transparency,
                    value: look.transparency,
                    change: { value in stage { $0.transparency = value } },
                    ended: persist,
                    shownChanges: shownChanges)
                LookSlider(
                    kind: .grain,
                    value: look.grain,
                    change: { value in stage { $0.grain = value } },
                    ended: persist,
                    shownChanges: shownChanges)
            }
        }
    }

    // MARK: Changing the look

    /// `look` with its color at `index` moved to `color`; unchanged when that color is gone (a drag
    /// that began before a preset, Reset or − took it away).
    static func moving(_ look: AppLook, color index: Int, to color: LookColor) -> AppLook {
        guard look.colors.indices.contains(index) else { return look }
        var next = look
        next.colors[index] = color
        return next
    }

    /// A change made while dragging: only the windows' look follows it, so every frame can keep up
    /// with the hand (``LookDrag``).
    func stage(_ change: (inout AppLook) -> Void) {
        guard isShown() else { return }
        var next = look
        change(&next)
        drag.move(to: next)
    }

    /// A change made by a click: written at once.
    private func commit(animated: Bool = false, _ change: (inout AppLook) -> Void) {
        guard isShown() else { return }
        var next = look
        change(&next)
        if animated {
            withAnimation(LookEditorMotion.respecting(reduceMotion, LookEditorMotion.settle)) {
                drag.commit(next, in: settingsStore)
            }
        } else {
            drag.commit(next, in: settingsStore)
        }
    }

    func choose(_ scheme: AppearanceColorScheme) {
        guard isShown() else { return }
        settingsStore.update { $0.appearance.colorScheme = scheme }
    }

    /// The end of a drag: the look goes into the settings and the file.
    func persist() {
        drag.end(in: settingsStore)
    }

    func pick(_ preset: LookPresets.Preset) {
        chosen = nil
        commit(animated: true) { next in
            next.colors = preset.look.colors
        }
    }

    func reset() {
        guard isShown() else { return }
        chosen = nil
        withAnimation(LookEditorMotion.respecting(reduceMotion, LookEditorMotion.settle)) {
            drag.commit(nil, in: settingsStore)
        }
    }

    /// A color more: it comes out a third of the way round the wheel from the main one (the
    /// second opposite it while there are two), as color harmonies go.
    func addColor() {
        guard isShown(), look.colors.count < AppLook.maxColors else { return }
        commit(animated: true) { next in
            let main = next.main
            if next.colors.count == 1 {
                next.colors.append(LookColor(hue: main.hue + 1.0 / 3, reach: main.reach))
            } else {
                next.colors.append(LookColor(hue: main.hue + 2.0 / 3, reach: main.reach))
            }
        }
        chosen = look.colors.count - 1
    }

    /// A color fewer: the one last touched, or the last. The main color always stays.
    func removeColor() {
        guard isShown(), look.colors.count > 1 else { return }
        let index = chosen.flatMap { $0 > 0 && $0 < look.colors.count ? $0 : nil } ?? look.colors.count - 1
        chosen = nil
        commit(animated: true) { next in next.colors.remove(at: index) }
    }
}

/// The panel's own glass: the look's floating shade over a material, with a light rim, like the
/// player bar, so it reads over any page under it.
private struct LookPanelBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: WaxLook.floatingGlassCornerRadius, style: .continuous)
        ZStack {
            if reduceTransparency {
                shape.fill(Color(nsColor: .windowBackgroundColor))
            } else {
                shape.fill(.regularMaterial)
            }
        }
        .overlay {
            shape.strokeBorder(
                WaxLook.floatingGlassRim(colorScheme: colorScheme, contrast: contrast),
                lineWidth: contrast == .increased ? 1.5 : 0.5)
        }
        .shadow(
            color: reduceTransparency ? .clear : WaxLook.floatingGlassShadow(colorScheme: colorScheme),
            radius: WaxLook.floatingGlassShadowRadius, y: WaxLook.floatingGlassShadowY)
    }
}

// MARK: - Automatic, Light, Dark

/// Over the top of the field: the app's own Appearance setting, the same one Settings shows.
private struct LookModeSwitch: View {
    let colorScheme: AppearanceColorScheme
    let choose: (AppearanceColorScheme) -> Void

    var body: some View {
        HStack(spacing: SpotiglassDesign.spacingHalf) {
            ForEach(AppearanceColorScheme.allCases, id: \.self) { scheme in
                let isOn = colorScheme == scheme
                Button {
                    choose(scheme)
                } label: {
                    Label(scheme.displayName, systemImage: Self.symbol(scheme))
                        .font(.system(size: 12, weight: .semibold))
                        .labelStyle(.iconOnly)
                }
                // The app's glass button at the panel's size, the chosen one tinted like a chosen
                // pill (#1202).
                .buttonStyle(.spotiglassGlassCompactIcon(selected: isOn))
                .help(scheme.displayName)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
    }

    static func symbol(_ scheme: AppearanceColorScheme) -> String {
        switch scheme {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max.fill"
        case .dark: "moon.fill"
        }
    }
}

/// ⋯ with Reset to the Wax look, and ✕, in the field's top corner.
private struct LookCornerButtons: View {
    let canReset: Bool
    let reset: () -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: SpotiglassDesign.spacingHalf) {
            Menu {
                Button(SpotiglassL10n.string("look.reset"), action: reset)
                    .disabled(!canReset)
            } label: {
                Label(SpotiglassL10n.string("look.more"), systemImage: "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
                    .labelStyle(.iconOnly)
            }
            .menuStyle(.button)
            .buttonStyle(.spotiglassGlassCompactIcon())
            .menuIndicator(.hidden)
            .fixedSize()
            .help(SpotiglassL10n.string("look.more"))
            Button(action: close) {
                Label(SpotiglassL10n.string("look.close"), systemImage: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.spotiglassGlassCompactIcon())
            .help(SpotiglassL10n.string("look.close"))
        }
    }
}

// MARK: - The field

/// The field: a fine grid of dots, each the color a handle would give there (the hue across, more
/// color up), and a handle for each color of the look, the main one big. A handle is dragged by
/// the pointer, moved with the arrow keys once the field has focus, and adjusted by VoiceOver.
struct LookColorField: View {
    let colors: [LookColor]
    @Binding var chosen: Int?
    let move: (Int, LookColor) -> Void
    let ended: () -> Void
    let add: () -> Void
    let remove: () -> Void
    /// The panel's openings and closings (``LookEditorPanel/shownChanges``).
    var shownChanges: AnyPublisher<Bool, Never> = Empty().eraseToAnyPublisher()

    @State private var grabbed: Int?
    /// True only while a drag on the field is live: it goes back by itself when the system cuts a
    /// drag off without ending it (the window lost focus mid-drag), which `onEnded` never hears.
    @GestureState private var isDragging = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The handle the keyboard moves: Tab goes from one handle to the next, the main one first.
    @FocusState private var focused: Int?
    /// False while the panel is closed and kept built (``LookEditorLayer``).
    @Environment(\.isEnabled) private var isEnabled

    static let mainDot: CGFloat = 34
    static let otherDot: CGFloat = 22
    static let buttonRow: CGFloat = 28
    /// The strip under Automatic, Light, Dark and ⋯ ✕ at the field's top: the handles stay below
    /// it, so a handle at full color is never covered by those buttons or caught by their clicks.
    static let topRow: CGFloat = SpotiglassDesign.spacingXXS + LookMetrics.button + 4
    /// The lightness the grid is printed at: the field shows each hue at its truest.
    static let printLightness = 0.72

    var body: some View {
        GeometryReader { geo in
            let area = CGSize(
                width: geo.size.width, height: max(Self.topRow + Self.mainDot, geo.size.height - Self.buttonRow))
            let centers = colors.map { Self.center(of: $0, in: area) }
            ZStack(alignment: .topLeading) {
                LookFieldDots(lens: centers.first ?? .zero, dot: Self.mainDot)
                    .equatable()
                    .frame(width: area.width, height: area.height)
                // In order, so Tab goes main color first; the smaller handles still sit on top.
                ForEach(Array(colors.enumerated()), id: \.offset) { index, color in
                    handle(index: index, color: color)
                        .position(centers[index])
                        .zIndex(Double(index))
                }
            }
            .frame(width: area.width, height: area.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isDragging) { _, live, _ in live = true }
                    .onChanged { drag in
                        // A handle grabbed before the colors changed (a preset, Reset, −) may be
                        // gone: the press then takes the handle under it again.
                        let index = Self.handleToMove(
                            grabbed: grabbed, start: drag.startLocation, centers: centers)
                        if grabbed == nil {
                            grabbed = index
                            chosen = index
                            focused = index
                        }
                        move(index, Self.color(at: drag.location, in: area))
                    }
                    .onEnded { _ in
                        grabbed = nil
                        ended()
                    }
            )
            .accessibilityElement(children: .contain)
            .accessibilityLabel(SpotiglassL10n.string("look.field.label"))
        }
        .overlay(alignment: .bottom) { plusMinus }
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            if focused != nil {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: focused) { _, index in
            if let index { chosen = index }
        }
        // A drag cut off without an end lets go of its handle, so it shrinks back and the next
        // press takes the handle under it.
        .onChange(of: isDragging) { _, live in
            if !live { grabbed = nil }
        }
        .onChange(of: colors.count) { _, _ in
            if let grabbed, !colors.indices.contains(grabbed) { self.grabbed = nil }
        }
        .onAppear {
            // Opened from the keyboard with Full Keyboard Access on: the main handle takes focus,
            // so the arrow keys work at once without tabbing through the window first.
            if isEnabled, NSApp.isFullKeyboardAccessEnabled { focused = 0 }
        }
        // The panel stays built while closed (#1289): each opening does what the first one does,
        // and a closing lets go of the keyboard at once, though the handles take keys until the
        // panel has faded out.
        .onReceive(shownChanges) { open in
            if !open {
                focused = nil
                grabbed = nil
            } else if isEnabled, NSApp.isFullKeyboardAccessEnabled {
                focused = 0
            }
        }
        .onChange(of: isEnabled) { _, open in
            if !open {
                focused = nil
                grabbed = nil
            } else if NSApp.isFullKeyboardAccessEnabled {
                focused = 0
            }
        }
    }

    private func moveByKey(_ index: Int, _ direction: MoveCommandDirection) {
        guard colors.indices.contains(index), let next = Self.moved(colors[index], direction) else { return }
        move(index, next)
        ended()
    }

    /// ← → move a handle's hue by 5°, round the wheel; ↑ ↓ its amount of color by a twentieth.
    static func moved(_ color: LookColor, _ direction: MoveCommandDirection) -> LookColor? {
        var next = color
        switch direction {
        case .left: next.hue -= 1.0 / 72
        case .right: next.hue += 1.0 / 72
        case .up: next.reach += 0.05
        case .down: next.reach -= 0.05
        @unknown default: return nil
        }
        return next.clamped()
    }

    private func handle(index: Int, color: LookColor) -> some View {
        let size = index == 0 ? Self.mainDot : Self.otherDot
        let isChosen = focused == index
        return Circle()
            .fill(Color(nsColor: Self.handleColor(color)))
            .overlay(Circle().strokeBorder(.white, lineWidth: index == 0 ? 3 : 2.5))
            .overlay(Circle().strokeBorder(.black.opacity(0.14), lineWidth: 0.5).padding(-LookMetrics.hairline))
            .overlay {
                if isChosen {
                    Circle().strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 2)
                        .padding(-LookMetrics.focusRingOutset)
                }
            }
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.22), radius: 2, y: 1)
            .scaleEffect(grabbed == index && !reduceMotion ? 1.12 : 1)
            .animation(LookEditorMotion.respecting(reduceMotion, LookEditorMotion.grab), value: grabbed == index)
            .allowsHitTesting(false)
            .focusable()
            .focused($focused, equals: index)
            .focusEffectDisabled()
            .onMoveCommand { moveByKey(index, $0) }
            .accessibilityElement()
            .accessibilityLabel(
                index == 0
                    ? SpotiglassL10n.string("look.color.main")
                    : SpotiglassL10n.format("look.color.other", Int64(index + 1))
            )
            .accessibilityValue(Self.spokenValue(color))
            .accessibilityAdjustableAction { direction in
                var next = color
                next.hue += direction == .increment ? 1.0 / 24 : -1.0 / 24
                chosen = index
                move(index, next.clamped())
                ended()
            }
            .accessibilityAction(named: SpotiglassL10n.string("look.color.more")) {
                var next = color
                next.reach += 0.1
                move(index, next.clamped())
                ended()
            }
            .accessibilityAction(named: SpotiglassL10n.string("look.color.less")) {
                var next = color
                next.reach -= 0.1
                move(index, next.clamped())
                ended()
            }
    }

    private var plusMinus: some View {
        HStack(spacing: SpotiglassDesign.spacingHalf) {
            Button(action: remove) {
                Label(SpotiglassL10n.string("look.color.remove"), systemImage: "minus")
                    .font(.system(size: 12, weight: .semibold))
                    .labelStyle(.iconOnly)
            }
            .disabled(colors.count <= 1)
            .help(SpotiglassL10n.string("look.color.remove"))
            Button(action: add) {
                Label(SpotiglassL10n.string("look.color.add"), systemImage: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .labelStyle(.iconOnly)
            }
            .disabled(colors.count >= AppLook.maxColors)
            .help(SpotiglassL10n.string("look.color.add"))
        }
        .buttonStyle(.spotiglassGlassCompactIcon())
        .padding(.bottom, SpotiglassDesign.spacingXXS)
    }

    // MARK: Geometry

    /// How far a handle's center can go across and down a field of `size`: a main handle's half in
    /// from every edge, and below the top strip (``topRow``).
    static func travel(in size: CGSize) -> CGSize {
        CGSize(width: max(1, size.width - mainDot), height: max(1, size.height - topRow - mainDot))
    }

    /// Where a color's handle sits in a field of `size`: the hue across, more color higher up,
    /// kept a main handle's half in from every edge and under the buttons at the top.
    static func center(of color: LookColor, in size: CGSize) -> CGPoint {
        let travel = Self.travel(in: size)
        return CGPoint(
            x: mainDot / 2 + color.hue * travel.width, y: topRow + mainDot / 2 + (1 - color.reach) * travel.height)
    }

    /// The color under a point of a field of `size`.
    static func color(at point: CGPoint, in size: CGSize) -> LookColor {
        let travel = Self.travel(in: size)
        let across = min(1, max(0, (point.x - mainDot / 2) / travel.width))
        let down = min(1, max(0, (point.y - topRow - mainDot / 2) / travel.height))
        // The right edge is the same red as the left: keep it just short of a full turn, so a
        // handle dragged there stays there instead of jumping to the left.
        return LookColor(hue: min(across, 0.9999), reach: 1 - down)
    }

    /// The handle a drag moves: the one it grabbed, while that color still exists, else the one
    /// under the press (``hit(_:centers:)``).
    static func handleToMove(grabbed: Int?, start: CGPoint, centers: [CGPoint]) -> Int {
        if let grabbed, centers.indices.contains(grabbed) { return grabbed }
        return hit(start, centers: centers)
    }

    /// The handle a press takes: the one under it (the smaller ones first, they sit on top), or
    /// the main one, which then jumps to the press.
    static func hit(_ point: CGPoint, centers: [CGPoint]) -> Int {
        for index in centers.indices.reversed() where index > 0 {
            if hypot(point.x - centers[index].x, point.y - centers[index].y) <= otherDot / 2 + 4 { return index }
        }
        return 0
    }

    /// A handle shows its color at the field's own print, so it matches the dots under it.
    static func handleColor(_ color: LookColor) -> NSColor {
        LookOKLCH.nsColor(lightness: printLightness, color: color, cap: 0.37)
    }

    static func spokenValue(_ color: LookColor) -> String {
        SpotiglassL10n.format(
            "look.color.value", Int64((color.hue * 360).rounded()) % 360, Int64((color.reach * 100).rounded()))
    }
}

/// The field's print: a dot every 10 points in the color a handle would give there. Dots near the
/// main handle swell a little, as under a lens. Redrawn only when the main handle moves.
private struct LookFieldDots: View, Equatable {
    let lens: CGPoint
    let dot: CGFloat

    static let pitch: CGFloat = 10

    var body: some View {
        Canvas { context, size in
            // The same mapping as the handles (above their reach the top rows print full color), so
            // the dot under a handle is its color.
            let travel = LookColorField.travel(in: size)
            var x = Self.pitch / 2
            while x < size.width {
                let hue = min(0.9999, max(0, (x - dot / 2) / travel.width))
                let most = LookOKLCH.maxChroma(lightness: LookColorField.printLightness, hue: hue)
                var y = Self.pitch / 2
                while y < size.height {
                    let reach = 1 - min(1, max(0, (y - LookColorField.topRow - dot / 2) / travel.height))
                    let rgb =
                        LookOKLCH.srgb(lightness: LookColorField.printLightness, chroma: most * reach, hue: hue)
                        ?? (0.6, 0.6, 0.6)
                    let near = hypot(x - lens.x, y - lens.y)
                    let radius = 1.5 + 1.8 * exp(-(near * near) / (2 * 26 * 26))
                    context.fill(
                        Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)),
                        with: .color(Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue)))
                    y += Self.pitch
                }
                x += Self.pitch
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Ready-made looks

/// ‹ nine dots ›: the ready-made looks a page at a time, sliding along.
private struct LookPresetRow: View {
    let pick: (LookPresets.Preset) -> Void

    @State private var page = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let dot: CGFloat = 20
    static let arrow: CGFloat = LookMetrics.button

    var body: some View {
        let track = LookEditorPanel.inner - 2 * Self.arrow
        HStack(spacing: 0) {
            arrow(-1)
            HStack(spacing: 0) {
                ForEach(0..<LookPresets.pageCount, id: \.self) { index in
                    HStack(spacing: 0) {
                        ForEach(LookPresets.page(index)) { preset in
                            dot(preset)
                                .frame(maxWidth: .infinity)
                                .allowsHitTesting(index == page)
                                .accessibilityHidden(index != page)
                        }
                    }
                    .frame(width: track)
                }
            }
            .offset(x: -CGFloat(page) * track)
            .frame(width: track, alignment: .leading)
            .clipped()
            arrow(1)
        }
        .frame(height: LookMetrics.presetRowHeight)
    }

    private func arrow(_ way: Int) -> some View {
        let target = page + way
        let possible = target >= 0 && target < LookPresets.pageCount
        return Button {
            withAnimation(LookEditorMotion.respecting(reduceMotion, LookEditorMotion.page)) { page = target }
        } label: {
            Label(
                SpotiglassL10n.string(way < 0 ? "look.presets.previous" : "look.presets.next"),
                systemImage: way < 0 ? "chevron.left" : "chevron.right"
            )
            .font(.system(size: 11, weight: .semibold))
            .labelStyle(.iconOnly)
        }
        .buttonStyle(.spotiglassGlassCompactIcon())
        .disabled(!possible)
    }

    private func dot(_ preset: LookPresets.Preset) -> some View {
        let fills = preset.look.colors.map { Color(nsColor: LookColorField.handleColor($0)) }
        return Button {
            pick(preset)
        } label: {
            Circle()
                .fill(
                    LinearGradient(
                        colors: fills.count == 1 ? [fills[0], fills[0]] : fills, startPoint: .topLeading,
                        endPoint: .bottomTrailing)
                )
                .overlay(Circle().strokeBorder(.black.opacity(0.12), lineWidth: 1))
                .frame(width: Self.dot, height: Self.dot)
                .contentShape(Circle())
        }
        // A swatch, pressed like a card: a small dip, none with Reduce Motion on.
        .buttonStyle(PressableCardButtonStyle(pressScale: reduceMotion ? 1 : 0.9))
        .help(preset.name)
        .accessibilityLabel(preset.name)
    }
}

// MARK: - Sliders

/// The transparency's and the grain's slider. The track shows what it does: the transparency a
/// line that gets wavier as far as the pill, the grain specks that thicken toward the right, dark
/// as far as the pill. A press on the track takes the pill there, a drag moves it, the value shows
/// over the pill while it is held or under the pointer. The arrow keys move it once it has focus,
/// and VoiceOver adjusts it.
struct LookSlider: View {
    enum Kind {
        case transparency, grain
    }

    let kind: Kind
    let value: Double
    let change: (Double) -> Void
    let ended: () -> Void
    /// The panel's openings and closings (``LookEditorPanel/shownChanges``).
    var shownChanges: AnyPublisher<Bool, Never> = Empty().eraseToAnyPublisher()

    /// True only while the pill is held: it goes back by itself when the system cuts the drag off
    /// without ending it, so the value label doesn't stay up.
    @GestureState private var isHeld = false
    @State private var isHovered = false
    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let thumb = CGSize(width: LookMetrics.thumbWidth, height: LookMetrics.thumbHeight)
    /// The pill and its lift while held or under the pointer, so a short window keeps both sliders.
    static let height: CGFloat = LookMetrics.thumbHeight + LookMetrics.thumbLift

    var body: some View {
        GeometryReader { geo in
            let travel = max(1, geo.size.width - Self.thumb.width)
            let x = Self.thumb.width / 2 + CGFloat(value) * travel
            let lifted = isHeld || isHovered || isFocused
            ZStack {
                Group {
                    switch kind {
                    case .transparency: LookWaveTrack(value: value)
                    case .grain: LookGrainTrack(value: value)
                    }
                }
                .padding(.horizontal, Self.thumb.width / 2)
                Capsule()
                    .fill(.white)
                    .overlay(Capsule().strokeBorder(.black.opacity(0.22), lineWidth: 0.5))
                    .overlay {
                        if isFocused {
                            Capsule().strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 2)
                                .padding(-LookMetrics.focusRingOutset)
                        }
                    }
                    .frame(
                        width: Self.thumb.width,
                        height: Self.thumb.height + (lifted && !reduceMotion ? LookMetrics.thumbLift : 0)
                    )
                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                    .animation(LookEditorMotion.respecting(reduceMotion, LookEditorMotion.grab), value: lifted)
                    .position(x: x, y: geo.size.height / 2)
                if isHeld || isHovered {
                    Text(verbatim: label)
                        .waxFont(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                        .padding(.horizontal, SpotiglassDesign.spacingXS)
                        .padding(.vertical, SpotiglassDesign.spacingHalf)
                        .background(.primary, in: Capsule())
                        .fixedSize()
                        .position(x: min(max(x, 44), geo.size.width - 44), y: -6)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isHeld) { _, held, _ in held = true }
                    .onChanged { drag in
                        isFocused = true
                        change(Self.value(at: drag.location.x, travel: travel))
                    }
                    .onEnded { _ in ended() }
            )
        }
        .frame(height: Self.height)
        .onHover { isHovered = $0 }
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        // Closed: the keyboard leaves it at once (#1289).
        .onReceive(shownChanges) { open in
            if !open { isFocused = false }
        }
        .onMoveCommand { direction in
            switch direction {
            case .left, .down: change(max(0, value - 0.05))
            case .right, .up: change(min(1, value + 0.05))
            @unknown default: return
            }
            ended()
        }
        .accessibilityElement()
        .accessibilityLabel(SpotiglassL10n.string(kind == .transparency ? "look.transparency" : "look.grain"))
        .accessibilityValue(percent)
        .accessibilityAdjustableAction { direction in
            change(min(1, max(0, value + (direction == .increment ? 0.1 : -0.1))))
            ended()
        }
    }

    /// Where the pill goes for a pointer at `x`, in whole percent, the steps its label shows.
    static func value(at x: CGFloat, travel: CGFloat) -> Double {
        let raw = Double(min(1, max(0, (x - thumb.width / 2) / travel)))
        return (raw * 100).rounded() / 100
    }

    private var percent: String {
        "\(Int((value * 100).rounded()))%"
    }

    private var label: String { Self.label(kind, value) }

    /// What shows over the pill while it is held or under the pointer.
    static func label(_ kind: Kind, _ value: Double) -> String {
        switch kind {
        case .transparency:
            SpotiglassL10n.format("look.transparency.label", Int64((value * 100).rounded()))
        case .grain:
            value == 0
                ? SpotiglassL10n.string("look.grain.none")
                : SpotiglassL10n.format("look.grain.label", Int64((value * 100).rounded()))
        }
    }
}

/// The transparency's track: a line that waves as far as the pill, higher the further it goes,
/// and lies flat past it.
private struct LookWaveTrack: View {
    let value: Double

    var body: some View {
        Canvas { context, size in
            let cut = CGFloat(value) * size.width
            let mid = size.height / 2
            let height = 1.5 + 4 * CGFloat(value)
            var path = Path()
            var t: CGFloat = 0
            while t <= size.width {
                let amplitude = t < cut ? height : height * CGFloat(exp(-Double(t - cut) / 6))
                let point = CGPoint(x: t, y: mid - amplitude * sin(t / size.width * 5 * 2 * .pi))
                if t == 0 { path.move(to: point) } else { path.addLine(to: point) }
                t += 1
            }
            context.stroke(
                path, with: .style(.primary.opacity(0.55)),
                style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}

/// The grain's track: a scatter of specks, sparse at none and thick at the roughest, dark as far
/// as the pill and faint past it.
private struct LookGrainTrack: View {
    let value: Double

    private static let dots: [(x: CGFloat, y: CGFloat, r: CGFloat)] = {
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next() -> CGFloat {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return CGFloat(seed >> 33) / CGFloat(1 << 31)
        }
        var out: [(x: CGFloat, y: CGFloat, r: CGFloat)] = []
        while out.count < 160 {
            let x = next()
            if next() < 0.12 + x * 0.88 { out.append((x, next() * 2 - 1, 0.8 + next() * 0.6)) }
        }
        return out
    }()

    var body: some View {
        Canvas { context, size in
            let mid = size.height / 2
            for dot in Self.dots {
                let at = CGPoint(x: dot.x * size.width, y: mid + dot.y * 7)
                context.fill(
                    Path(ellipseIn: CGRect(x: at.x - dot.r, y: at.y - dot.r, width: dot.r * 2, height: dot.r * 2)),
                    with: .style(.primary.opacity(Double(dot.x) <= value ? 0.72 : 0.16)))
            }
        }
        .accessibilityHidden(true)
    }
}
