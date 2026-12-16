import AppKit
import Combine
import Sparkle
import SwiftUI

/// Settings routes are backed by editable local state. Playback is owned by
/// Spotify's transport and has no local preference model, so it is intentionally
/// not a Settings route until a real control belongs there (#167).
enum SpotiglassSettingsSection: String, CaseIterable, Identifiable {
    case equalizer
    case appearance
    case account
    case keyboard

    var id: String { rawValue }

    var title: String {
        SpotiglassL10n.string(localizationKey)
    }

    var localizationKey: String {
        switch self {
        case .equalizer: "settings.section.equalizer"
        case .appearance: "settings.section.appearance"
        case .account: "settings.section.account"
        case .keyboard: "settings.section.keyboard"
        }
    }

    var systemImage: String {
        switch self {
        case .equalizer: "slider.horizontal.3"
        case .appearance: "paintpalette.fill"
        case .account: "person.crop.circle.fill"
        case .keyboard: "keyboard.fill"
        }
    }

    /// Lowercased keywords for sidebar search so typing the name of a control
    /// that lives *inside* a pane (e.g. "language") surfaces the right section,
    /// not just matches against the localized section title. English-only;
    /// the localized title is matched separately.
    var searchTerms: [String] {
        switch self {
        case .equalizer: ["equalizer", "eq", "bands", "preamp", "gain", "preset", "output", "device"]
        case .appearance:
            [
                "appearance", "language", "theme", "color", "scheme", "dark", "light", "lyrics", "text size",
                "command palette", "blur", "offset",
            ]
        case .account:
            [
                "account", "spotify", "apple music", "service", "client id", "token", "sign in", "sign out",
                "disconnect", "log", "diagnostics", "updates", "install automatically",
            ]
        case .keyboard: ["keyboard", "shortcuts", "hotkey", "keymap", "bindings", "command palette"]
        }
    }

    func matches(searchQuery query: String) -> Bool {
        if title.lowercased().contains(query) { return true }
        return searchTerms.contains { $0.contains(query) }
    }

    /// Accent applied to the small rounded icon tile on the left rail —
    /// mirrors macOS Tahoe System Settings.
    var iconAccent: Color {
        switch self {
        case .equalizer: .orange
        case .appearance: .purple
        case .account: .blue
        case .keyboard: .pink
        }
    }
}

struct SpotiglassSettingsView: View {
    @EnvironmentObject private var authViewModel: AuthViewModel
    /// The keymap store is the only palette dependency Settings needs: palette
    /// presentation state is owned by each main-window scene.
    @ObservedObject var keymapStore: CommandPaletteKeymapStore
    @ObservedObject var settingsStore: SpotiglassSettingsStore
    @ObservedObject var equalizerEngine: AudioEqualizerEngine
    /// Clears main-window transient state before Settings signs the shared
    /// account out. This is injected by the app's scene registry.
    var onSignOut: () -> Void = {}
    /// Keeps every main-window key monitor suspended while the Settings scene
    /// captures a shortcut.
    var onHotkeyRecordingChange: (Bool) -> Void = { _ in }
    /// Settings › Account signs in and out of each service (#373).
    var serviceStore: MusicServiceStore? = nil
    var appleMusicSession: AppleMusicSession? = nil
    /// Settings › Account › Updates turns automatic installs on and off (#435).
    var updater: SPUUpdater? = nil
    /// Whose account the row at the top of the sidebar names (#1203).
    var accountModel: SettingsAccountModel? = nil

    @State private var section: SpotiglassSettingsSection? = .equalizer
    @State private var searchText: String = ""
    /// Opening the window always starts with the navigation list on screen.
    /// AppKit autosaves the split view's collapsed flag per window identifier,
    /// so without an explicit binding a single "Hide Sidebar" click keeps the
    /// navigation list hidden on every later launch.
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var isRecordingHotkey = false
    /// A look of your own (#1205): Settings wears it like the main window.
    @Environment(\.waxCustomLook) private var look
    /// Which sidebar row sits on the look's full accent (#1216).
    /// Kept, not observed: the list doesn't update with it, only each row's label modifier.
    @State private var lookHighlight = SidebarLookHighlight()

    private var searchQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var isSearching: Bool { !searchQuery.isEmpty }

    /// Sections that match the current search (all of them when not searching).
    private var visibleSections: [SpotiglassSettingsSection] {
        guard isSearching else { return SpotiglassSettingsSection.allCases }
        return SpotiglassSettingsSection.allCases.filter { $0.matches(searchQuery: searchQuery) }
    }

    /// Sidebar rows that match the search, in sidebar order.
    private var navigationSections: [SpotiglassSettingsSection] {
        Self.sidebarRows.filter(visibleSections.contains)
    }

    /// The sidebar's rows, in order, while nothing is searched. Account comes first, as the
    /// account row heads macOS System Settings: a row of the list like the others, so it gets
    /// the list's selection, arrow keys and VoiceOver (#1203).
    static var sidebarRows: [SpotiglassSettingsSection] {
        [.account] + SpotiglassSettingsSection.allCases.filter { $0 != .account }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
                .navigationSplitViewColumnWidth(
                    min: SpotiglassDesign.settingsSidebarMinWidth,
                    ideal: SpotiglassDesign.settingsSidebarIdealWidth,
                    max: SpotiglassDesign.settingsSidebarMaxWidth
                )
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .navigationSplitViewStyle(.balanced)
        // With a look of your own, the panes and the sidebar drop their own backgrounds and the
        // window's glass shows through, as in the main window. The Wax look keeps Settings as is.
        .scrollContentBackground(look == nil ? .automatic : .hidden)
        .background {
            if look != nil { WaxWindowGlass().ignoresSafeArea() }
        }
        .background(SettingsWindowChrome().frame(width: 0, height: 0))
        .background(SidebarSystemChordMonitor(isRecordingHotkey: isRecordingHotkey).frame(width: 0, height: 0))
        // Keep the content proposal stable while switching panes (#23): a fixed
        // width stops an intrinsically wide pane from resizing the window, and
        // it also pulls a stale autosaved frame back to the same size. The
        // Settings scene's window is not user-resizable, so this width is what
        // every pane shows; only the height grows with the content.
        .frame(width: SpotiglassDesign.settingsWindowWidth)
        .frame(minHeight: SpotiglassDesign.settingsWindowMinHeight)
        // `SpotiglassSettingsView` observes the store, so this value is
        // refreshed for every descendant when the language picker changes.
        .environment(\.spotiglassLocale, settingsStore.appLocale)
    }

    // MARK: - Sidebar (left pane)

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isSearching, visibleSections.isEmpty {
                noSearchResults
            } else {
                List(selection: $section) {
                    ForEach(navigationSections) { sec in
                        Group {
                            if sec == .account {
                                settingsAccountSidebarRow(accountModel)
                            } else {
                                SettingsSidebarRow(section: sec, settingsStore: settingsStore)
                            }
                        }
                        .sidebarRowLabelOnLook(tag: sec)
                        .tag(sec)
                        .listRowSeparator(.hidden)
                    }
                }
                .listStyle(.sidebar)
                // With a look of your own the selected row takes its accent; with the Wax look
                // the list draws its highlight itself (#1216).
                .environment(\.sidebarLookHighlight, lookHighlight)
                .background(SidebarLookSelection(look: look, selection: section, highlight: lookHighlight))
            }
        }
        // The search field and, with the Wax look, the row highlight and the window
        // background come from the system here. A settings window is opaque on this
        // platform (#174, #175, #176).
        .searchable(
            text: $searchText,
            placement: .sidebar,
            prompt: Text(SpotiglassL10n.string("settings.search.placeholder"))
        )
        // Keep a valid pane selected as the search narrows results (#52): if the
        // active section is filtered out, jump to the first remaining match. When
        // nothing matches, keep the current selection so clearing the search lands
        // back on a populated pane instead of an empty detail view.
        .onChange(of: searchText) { _, _ in
            if isSearching, let current = section, !visibleSections.contains(current),
                let firstMatch = visibleSections.first
            {
                section = firstMatch
            }
        }
    }

    private var noSearchResults: some View {
        VStack(spacing: SpotiglassDesign.spacingXS) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            Text(SpotiglassL10n.string("settings.search.noResults"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, SpotiglassDesign.spacingM)
    }

    // MARK: - Detail (right pane)

    @ViewBuilder
    private var detail: some View {
        VStack(alignment: .leading, spacing: 0) {
            detailHeader

            Divider()
                .padding(.horizontal, SpotiglassDesign.spacingL)

            settingsFileNotices

            // No ScrollView here on purpose. Every pane is a grouped Form, which
            // scrolls itself, and wrapping one in a ScrollView is exactly the
            // nested-scrolling bug that clipped the top control and desynced pane
            // padding (#21, #22). The shell owns the header and the divider; the
            // pane owns its scrolling and its group insets.
            Group {
                SettingsPaneContainer {
                    switch section ?? .equalizer {
                    case .equalizer:
                        EqualizerSettingsView(
                            settingsStore: settingsStore,
                            engine: equalizerEngine
                        )
                    case .appearance:
                        AppearanceSettingsView(settingsStore: settingsStore)
                    case .account:
                        AccountSettingsView(
                            viewModel: authViewModel,
                            onSignOut: onSignOut,
                            serviceStore: serviceStore,
                            appleMusicSession: appleMusicSession,
                            updater: updater
                        )
                    case .keyboard:
                        CommandPaletteSettingsView(
                            keymapStore: keymapStore,
                            presentation: .settingsTabs,
                            onRecordingChange: { isRecording in
                                isRecordingHotkey = isRecording
                                onHotkeyRecordingChange(isRecording)
                            }
                        )
                    }
                }
                // No padding here. A grouped Form supplies its own group insets,
                // and adding the shell's padding on top would inset every pane
                // twice and reopen the inconsistent-offset problem from #22.
            }
        }
        // Every button in a pane has the main window's glass look (#1202). Set here, on the
        // panes and not the window, so the system's own sidebar button keeps its toolbar look.
        .buttonStyle(.spotiglassGlass)
    }

    /// Above every pane, so a settings file that was copied aside or a save that failed is
    /// seen wherever Settings is open (#597).
    @ViewBuilder
    private var settingsFileNotices: some View {
        if let failure = settingsStore.saveFailure {
            ErrorBanner(error: failure)
                .padding(.horizontal, SpotiglassDesign.spacingL)
                .padding(.top, SpotiglassDesign.spacingS)
        }
        // A hand edit that doesn't parse: the settings in use stay until the file reads again.
        if let fileError = settingsStore.lastError {
            ErrorBanner(error: fileError)
                .padding(.horizontal, SpotiglassDesign.spacingL)
                .padding(.top, SpotiglassDesign.spacingS)
        }
        if let notice = settingsStore.backupNotice {
            BannerLine(notice.message) {
                if let copy = settingsStore.backupURL {
                    Button(SpotiglassL10n.string("settings.file.reveal")) {
                        NSWorkspace.shared.activateFileViewerSelecting([copy])
                    }
                }
                Button(SpotiglassL10n.string("settings.file.dismiss")) {
                    settingsStore.dismissBackupNotice()
                }
            }
            .padding(.horizontal, SpotiglassDesign.spacingL)
            .padding(.top, SpotiglassDesign.spacingS)
        }
    }

    private var detailHeader: some View {
        let active = section ?? .equalizer
        let iconColor = look.map { LookAccentCache.shared.accents($0).accentColor } ?? active.iconAccent
        return HStack(spacing: SpotiglassDesign.spacingS) {
            Image(systemName: active.systemImage)
                .font(SpotiglassDesign.Typography.settingsHeaderIcon)
                .foregroundStyle(WaxLook.TileColor.glyph(look: look))
                .frame(
                    width: SpotiglassDesign.settingsHeaderIconSize,
                    height: SpotiglassDesign.settingsHeaderIconSize
                )
                .spotiglassSurface(
                    corner: .s,
                    fill: iconColor.gradient,
                    stroke: .clear,
                    strokeWidth: 0
                )
                .shadow(color: iconColor.opacity(0.35), radius: SpotiglassDesign.spacingXS, x: 0, y: 2)

            L10nText(active.localizationKey, locale: settingsStore.appLocale)
                .font(.title2.weight(.semibold))
            Spacer()
        }
        .padding(.horizontal, SpotiglassDesign.spacingL)
        .padding(.top, SpotiglassDesign.spacingM)
        .padding(.bottom, SpotiglassDesign.spacingS)
    }
}

/// Gives every settings pane the same finite width proposal and leading
/// alignment, so switching panes cannot change the window's content width.
private struct SettingsPaneContainer<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
    }
}

extension View {
    /// Rebuilds a segmented picker whose option titles are translated when the language
    /// changes. SwiftUI updates its own text views by itself, but the AppKit segmented
    /// control behind such a picker keeps the option titles it was created with, so
    /// Appearance went on showing "Hell / Dunkel" after a switch to English (#460).
    /// Only the picker is rebuilt, not the pane: rebuilding the pane would also take
    /// keyboard focus off the language picker the user just changed and drop any sheet
    /// open in it.
    func rebuildsOnLanguageChange(_ language: AppLanguage) -> some View {
        id(language)
    }
}

/// Sidebar row matching macOS Tahoe System Settings style: a tinted square
/// icon tile and the section title.
struct SettingsSidebarRow: View {
    let section: SpotiglassSettingsSection
    @ObservedObject var settingsStore: SpotiglassSettingsStore
    /// A look of your own colors the icon tiles with its main color (#1205).
    @Environment(\.waxCustomLook) private var look

    var body: some View {
        rowContent
            .environment(\.spotiglassLocale, settingsStore.appLocale)
    }

    private var rowContent: some View {
        HStack(spacing: SpotiglassDesign.spacingS) {
            Image(systemName: section.systemImage)
                .font(SpotiglassDesign.Typography.settingsSidebarIcon)
                .foregroundStyle(WaxLook.TileColor.glyph(look: look))
                .frame(
                    width: SpotiglassDesign.settingsSidebarIconSize,
                    height: SpotiglassDesign.settingsSidebarIconSize
                )
                .spotiglassSurface(
                    corner: .s,
                    fill: (look.map { LookAccentCache.shared.accents($0).accentColor } ?? section.iconAccent).gradient,
                    stroke: .clear,
                    strokeWidth: 0
                )

            L10nText(section.localizationKey, locale: settingsStore.appLocale)
                .font(.body)
                .foregroundStyle(.primary)

            Spacer(minLength: 0)
        }
    }
}

/// Which service the account row speaks for and whether anyone is signed in to it.
struct SettingsAccount: Equatable {
    var service: MusicService?
    var isSignedIn: Bool
    /// Counts reconnects to a different Spotify account while Spotify is on screen. Such a
    /// reconnect keeps the row signed in throughout, so without it the old name would stay.
    var spotifyAccount = 0

    @MainActor
    init(service: MusicService?, isSignedIn: Bool, spotifyAccount: Int = 0) {
        self.service = service
        self.isSignedIn = isSignedIn
        self.spotifyAccount = service == .spotify ? spotifyAccount : 0
    }

    /// The account the sign-in states describe for `service`.
    @MainActor
    init(
        spotifyState: AppConnectionState, service: MusicService?,
        appleMusicState: AppleMusicSession.State, spotifyAccountSwitches: Int
    ) {
        self.init(
            service: service,
            isSignedIn: SpotiglassApp.menuIsSignedIn(
                service: service, spotifyState: spotifyState, appleMusicState: appleMusicState),
            spotifyAccount: spotifyAccountSwitches
        )
    }

    /// Follows the active service and its sign-in, so the row changes with a switch or a
    /// sign-out while Settings stays open.
    @MainActor
    static func publisher(
        auth: AuthViewModel,
        services: MusicServiceStore?,
        appleMusic: AppleMusicSession?
    ) -> AnyPublisher<SettingsAccount, Never> {
        let active: AnyPublisher<MusicService?, Never> =
            services?.$active.eraseToAnyPublisher() ?? Just(nil).eraseToAnyPublisher()
        let appleMusicState: AnyPublisher<AppleMusicSession.State, Never> =
            appleMusic?.$state.eraseToAnyPublisher() ?? Just(.needsPermission).eraseToAnyPublisher()
        return auth.$state.combineLatest(active, appleMusicState, auth.$spotifyAccountSwitches)
            .map { spotifyState, service, appleMusicState, switches in
                SettingsAccount(
                    spotifyState: spotifyState, service: service,
                    appleMusicState: appleMusicState, spotifyAccountSwitches: switches)
            }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    /// The name above "Account": the signed-in account's own, never one written into the app.
    /// Nobody signed in, or no name to show, leaves "Account" alone (#1203).
    static func shownName(_ name: String?, isSignedIn: Bool) -> String? {
        guard isSignedIn, let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty
        else { return nil }
        return name
    }
}

/// The account row's text: whose account is signed in, with that account's own name once it has
/// loaded. One for the app; the name is first asked for when Settings shows the row (#1203).
@MainActor
final class SettingsAccountModel: ObservableObject {
    @Published private(set) var account: SettingsAccount
    @Published private(set) var loadedName: String?
    private let loadName: @MainActor (MusicService) async -> String?
    private var changes: AnyCancellable?
    private var loading: Task<Void, Never>?
    private let source: AnyPublisher<SettingsAccount, Never>

    init(
        auth: AuthViewModel,
        services: MusicServiceStore?,
        appleMusic: AppleMusicSession?,
        loadName: @escaping @MainActor (MusicService) async -> String?
    ) {
        self.loadName = loadName
        source = SettingsAccount.publisher(auth: auth, services: services, appleMusic: appleMusic)
        account = SettingsAccount(
            spotifyState: auth.state, service: services?.active,
            appleMusicState: appleMusic?.state ?? .needsPermission,
            spotifyAccountSwitches: auth.spotifyAccountSwitches)
    }

    /// The name shown above "Account", or nil for "Account" alone.
    var name: String? {
        SettingsAccount.shownName(loadedName, isSignedIn: account.isSignedIn)
    }

    /// Starts following the account; Settings calls it when the row shows. Nothing is asked of a
    /// service before that.
    func start() {
        guard changes == nil else { return }
        changes = source.sink { [weak self] account in
            guard let self else { return }
            let changed = account != self.account
            self.account = account
            if changed || self.loading == nil { self.load() }
        }
    }

    private func load() {
        loading?.cancel()
        loadedName = nil
        guard account.isSignedIn, let service = account.service else {
            loading = Task {}
            return
        }
        let load = loadName
        loading = Task { [weak self] in
            let name = await load(service)
            guard !Task.isCancelled, let self, self.account.service == service else { return }
            self.loadedName = name
        }
    }
}

/// Keeps the row current with the app's account model; with none (previews, tests) it reads
/// "Account" alone.
private struct SettingsAccountSidebarRow: View {
    @ObservedObject var model: SettingsAccountModel

    var body: some View {
        SettingsAccountRow(name: model.name)
            .onAppear { model.start() }
    }
}

/// The account row at the top of Settings' sidebar, like the one at the top of macOS System
/// Settings: a round neutral picture, the signed-in account's name and "Account" under it. No
/// box of its own; the list draws the same selection on it as on every other row (#1203).
struct SettingsAccountRow: View {
    let name: String?

    var body: some View {
        HStack(spacing: SpotiglassDesign.spacingS) {
            Image(systemName: "person.crop.circle.fill")
                .resizable()
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, Color(nsColor: .systemGray))
                .frame(
                    width: SpotiglassDesign.settingsProfileAvatarSize,
                    height: SpotiglassDesign.settingsProfileAvatarSize
                )
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                if let name {
                    Text(name)
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                    L10nText("settings.account.section")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    L10nText("settings.account.section")
                        .font(.body.weight(.semibold))
                }
            }
            Spacer(minLength: 0)
        }
        // Its texts stay the row's own, as on every other row: VoiceOver reads the name and
        // "Account", and the click log names the row by them (#1191).
        .padding(.vertical, SpotiglassDesign.spacingXXS)
    }
}

/// The sidebar's account row for `model`, or "Account" alone without one.
@MainActor @ViewBuilder
func settingsAccountSidebarRow(_ model: SettingsAccountModel?) -> some View {
    if let model {
        SettingsAccountSidebarRow(model: model)
    } else {
        SettingsAccountRow(name: nil)
    }
}
