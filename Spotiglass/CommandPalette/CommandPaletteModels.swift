import AppKit
import Foundation

enum CommandPaletteCommandID {
    static let openPalette = "palette.open"
    static let refreshPlaylists = "playlists.refresh"
    static let refreshTracks = "playlists.refreshTracks"
    static let selectNextPlaylist = "navigation.playlists.next"
    static let selectPreviousPlaylist = "navigation.playlists.previous"
    static let openSettings = "app.openSettings"
    static let signOut = "app.signOut"
    static let connectPlayback = "playback.connect"
    static let togglePlayback = "playback.toggle"
    static let nextTrack = "playback.next"
    static let previousTrack = "playback.previous"
    static let disconnectPlayback = "playback.disconnect"
    /// Menu bar only: flips Spotify shuffle for the active device. Deliberately
    /// absent from ``CommandPaletteCommandCatalog/editable``, so it has no palette
    /// row and no rebindable keystroke, and the Playback menu owns its ⌥⌘S chord.
    /// Menu bar only. Acts on the track table's selection, unlike
    /// ``enqueueSelected`` and ``pinSelected``, which are scoped to the palette
    /// and act on its own highlighted row (#132).
    static let enqueueTrackSelection = "browser.selection.enqueue"
    static let pinTrackSelection = "browser.selection.pin"
    static let toggleShuffle = "playback.shuffle"
    /// Menu bar only, same reasoning as ``toggleShuffle``: cycles off, context, track.
    static let cycleRepeat = "playback.repeat"
    /// Menu bar only: pops the browser's navigation stack. Absent from
    /// ``CommandPaletteCommandCatalog/editable`` so no keymap entry can shadow
    /// the View menu's ⌘[ , which is the standard Mac key equivalent for Back.
    static let navigateBack = "navigation.back"
    /// Menu bar only, like shuffle and repeat: nudges playback position by a
    /// fixed step so seeking has a keyboard path at all.
    static let seekForward = "playback.seekForward"
    static let seekBackward = "playback.seekBackward"
    /// Moves Wax's own volume, the one the player bar's slider sets, a step up or down. Only a
    /// player with a volume of its own has them (Spotify); Apple Music follows the Mac's (#1063).
    static let volumeUp = "playback.volumeUp"
    static let volumeDown = "playback.volumeDown"
    static let filterByArtist = "search.filterByArtist"
    static let toggleQueue = "queue.toggle"
    static let toggleLyrics = "lyrics.toggle"
    /// Opens the small lyrics window that can stay above other apps (#439), or brings it forward.
    static let popOutLyrics = "lyrics.popOut"
    /// Opens Edit Look… beside the sidebar, or closes it (#1205).
    static let editLook = "view.look.edit"
    /// Shows or hides the playlist sidebar. Default ⌘S; the system's ⌃⌘S also
    /// works (see ``CommandPaletteSidebarShortcut``), because the View menu item
    /// it replaces carried that chord (#436).
    static let toggleSidebar = "view.sidebar.toggle"
    static let openArtist = "navigation.artist.open"
    /// Opens an album result through the browser's existing album-detail path.
    /// This is an internal palette-result action, not an editable keymap command.
    static let openAlbum = "navigation.album.open"
    /// Opens the list the song in the player bar plays from and selects its row, or the song's
    /// album (#1062). Default ⌘L, the Music app's chord.
    static let goToCurrentSong = "navigation.currentSong.reveal"
    /// Adds the song in the player bar to Liked Songs or removes it, as the bar's heart does
    /// (#1064). Default ⌥⇧B, Spotify's chord.
    static let toggleLikeCurrentSong = "playback.currentSong.like"
    /// Opens the dedicated full-window catalog Search view. Default ⌘F.
    static let openSearch = "navigation.search.open"
    /// Pin the currently-selected palette result. Default ⌘↩ in `.paletteOpen`.
    static let pinSelected = "palette.pin"
    /// Unpin the currently-selected palette result. No default keystroke.
    static let unpinSelected = "palette.unpin"
    /// Add the currently-selected palette result to the playback queue. Default ⇧↩ in `.paletteOpen`.
    static let enqueueSelected = "palette.enqueue"
    /// Bulk-warm the on-disk track cache for every library playlist + Liked Songs so subsequent opens are instant.
    static let prefetchAllPlaylists = "playlists.prefetchAll"
    /// Switch the whole app to an added service (#373). Default ⌃2 / ⌃1, in the order of the
    /// service menu at the top of the sidebar.
    static let switchToSpotify = "service.switch.spotify"
    static let switchToAppleMusic = "service.switch.appleMusic"
}

/// Progress reported by the bulk "Load all your songs into Spotiglass" run.
/// Mirrored from `PlaylistBrowserViewModel` onto `CommandPaletteViewModel` so the
/// palette can render an inline header without owning the work itself.
struct PrefetchAllPlaylistsProgress: Equatable {
    enum Phase: Equatable {
        case running
        /// Run reached the end of the work list (any per-item failures are
        /// captured in `failed`).
        case finished
        /// User toggled the command again or signed out; partial counts kept.
        case cancelled
    }

    var phase: Phase
    var total: Int
    var completed: Int
    var skipped: Int
    var failed: Int

    var isTerminal: Bool {
        phase != .running
    }
}

extension PrefetchAllPlaylistsProgress {
    var processedCount: Int {
        completed + skipped + failed
    }

    /// Shared copy for the command palette and the always-visible browser
    /// toolbar indicator. A zero-total running state is the preparing phase.
    var localizedStatusLabel: String {
        switch phase {
        case .running:
            if total == 0 { return SpotiglassL10n.string("palette.prefetch.preparing") }
            return SpotiglassL10n.format(
                "palette.prefetch.loading",
                Int64(processedCount),
                Int64(total)
            )
        case .finished:
            if failed == 0 {
                return SpotiglassL10n.format(
                    "palette.prefetch.loadedAll",
                    Int64(completed + skipped)
                )
            }
            return SpotiglassL10n.format(
                "palette.prefetch.loadedPartial",
                Int64(completed + skipped),
                Int64(total),
                Int64(failed)
            )
        case .cancelled:
            return SpotiglassL10n.format(
                "palette.prefetch.cancelled",
                Int64(processedCount),
                Int64(total)
            )
        }
    }
}

enum CommandPaletteSection: String {
    case commands = "Commands"
    case playlists = "Playlists"
    case thisPlaylist = "This playlist"
    case myPlaylists = "My Playlists"
    case tracks = "Tracks"
    case artists = "Artists"
    case albums = "Albums"
    /// Single-row footer section holding the "Show all results" handoff into the Search view.
    case showAll = "Show all"
    /// Shown before typing: the last searches that led somewhere (#472).
    case recentSearches = "Recent searches"
    /// Shown before typing: a few everyday commands (#472).
    case quickActions = "Quick actions"

    var displayLabel: String {
        switch self {
        case .tracks: SpotiglassL10n.string("palette.section.tracks")
        case .artists: SpotiglassL10n.string("palette.section.artists")
        case .commands: SpotiglassL10n.string("palette.section.commands")
        case .playlists: SpotiglassL10n.string("palette.section.playlists")
        case .thisPlaylist: SpotiglassL10n.string("palette.section.thisPlaylist")
        case .myPlaylists: SpotiglassL10n.string("palette.section.myPlaylists")
        case .albums: SpotiglassL10n.string("palette.section.albums")
        case .showAll: SpotiglassL10n.string("palette.section.showAll")
        case .recentSearches: SpotiglassL10n.string("palette.section.recentSearches")
        case .quickActions: SpotiglassL10n.string("palette.section.quickActions")
        }
    }
}

/// The last few searches run from the palette, newest first, shown before typing (#472).
/// The app keeps them in the user's defaults; previews and tests keep them in memory.
final class CommandPaletteRecentSearches {
    static let capacity = 5
    static let defaultsKey = "palette.recentSearches"

    private let load: () -> [String]
    private let save: ([String]) -> Void
    private let erase: () -> Void

    private init(
        load: @escaping () -> [String],
        save: @escaping ([String]) -> Void,
        erase: @escaping () -> Void
    ) {
        self.load = load
        self.save = save
        self.erase = erase
    }

    static func inMemory(_ initial: [String] = []) -> CommandPaletteRecentSearches {
        var stored = initial
        return CommandPaletteRecentSearches(load: { stored }, save: { stored = $0 }, erase: { stored = [] })
    }

    /// Read on every access, so every window shows the same list.
    static func userDefaults(_ defaults: UserDefaults) -> CommandPaletteRecentSearches {
        CommandPaletteRecentSearches(
            load: { defaults.stringArray(forKey: defaultsKey) ?? [] },
            save: { defaults.set($0, forKey: defaultsKey) },
            erase: { defaults.removeObject(forKey: defaultsKey) }
        )
    }

    var queries: [String] {
        Array(load().prefix(Self.capacity))
    }

    /// Forgets every recent search (the "Clear" button on the section).
    func clear() {
        erase()
    }

    /// Moves `query` to the front, once, ignoring case and surrounding spaces.
    func record(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var list = load().filter { $0.caseInsensitiveCompare(trimmed) != .orderedSame }
        list.insert(trimmed, at: 0)
        save(Array(list.prefix(Self.capacity)))
    }
}

enum CommandPaletteScope: Equatable {
    case songs
    case commands

    /// Parses raw query input into a scope and stripped query string.
    /// `>` prefix → commands; otherwise Spotify search (category comes from `CommandPaletteSearchCategory`).
    /// A leading `@` is legacy artist-only shorthand; the view model strips it and sets category to artists.
    static func parse(_ raw: String) -> (scope: CommandPaletteScope, query: String) {
        if raw.hasPrefix(">") {
            return (.commands, String(raw.dropFirst()))
        }
        return (.songs, raw)
    }
}

/// Spotify search result category shown in the palette footer; filters which sections appear after a query.
enum CommandPaletteSearchCategory: String, Identifiable, Hashable {
    case all
    case tracks
    case artists
    case thisPlaylist
    case myPlaylists

    var id: String { rawValue }

    var segmentLabel: String {
        switch self {
        case .all: SpotiglassL10n.string("palette.searchCategory.all")
        case .tracks: SpotiglassL10n.string("palette.searchCategory.tracks")
        case .artists: SpotiglassL10n.string("palette.searchCategory.artists")
        case .thisPlaylist: SpotiglassL10n.string("palette.searchCategory.here")
        case .myPlaylists: SpotiglassL10n.string("palette.searchCategory.myPlaylists")
        }
    }

    /// Footer segment order. `.all` leads as the smart default (typing immediately searches
    /// everything — loaded songs and the catalog — ranked by relevance); `thisPlaylist` ("Here")
    /// is appended only when a playlist is open in the browser.
    static func footerOrder(includeThisPlaylist: Bool) -> [CommandPaletteSearchCategory] {
        var order: [CommandPaletteSearchCategory] = [.all, .tracks, .artists]
        if includeThisPlaylist {
            order.append(.thisPlaylist)
        }
        order.append(.myPlaylists)
        return order
    }

    /// Next category when cycling forward (Tab) within `ordered`.
    func next(in ordered: [CommandPaletteSearchCategory]) -> CommandPaletteSearchCategory {
        guard let idx = ordered.firstIndex(of: self), !ordered.isEmpty else { return ordered.first ?? .all }
        return ordered[(idx + 1) % ordered.count]
    }

    /// Previous category when cycling backward (Shift+Tab) within `ordered`.
    func previous(in ordered: [CommandPaletteSearchCategory]) -> CommandPaletteSearchCategory {
        guard let idx = ordered.firstIndex(of: self), !ordered.isEmpty else { return ordered.first ?? .all }
        return ordered[(idx + ordered.count - 1) % ordered.count]
    }
}

enum CommandPaletteContext: String, Codable {
    case always
    case signedIn = "signed_in"
    case signedOut = "signed_out"
    case paletteOpen = "palette_open"
}

struct CommandPaletteItem: Identifiable {
    let id: String
    let title: String
    /// Looked up each time it is read, so a row built before a language switch reads in the new
    /// language when shown again, also when its search can't be asked for again (#576).
    var subtitle: String? { resolveSubtitle() }
    private let resolveSubtitle: () -> String?
    let iconSystemName: String
    /// Spotify artist image URL for palette rows in `.artists`; `nil` uses `iconSystemName` only.
    let artistAvatarURL: URL?
    /// Spotify album cover URL for `.tracks` / `.thisPlaylist` rows; `nil` falls back to `iconSystemName`.
    let trackArtworkURL: URL?
    let section: CommandPaletteSection
    let keywords: [String]
    /// When true, executing this item keeps the palette open instead of dismissing it.
    /// Used for actions like "filter by artist" that re-query the palette in place.
    let keepsPaletteOpen: Bool
    let action: @MainActor () async -> Void
    /// When non-`nil`, ⌘↩ on this item pins it to the sidebar instead of
    /// running ``action``. Set by the palette search builder for any pinnable
    /// kind (track, artist, album, catalog playlist, library playlist).
    let pinAction: (@MainActor () -> Void)?
    /// When non-`nil`, marks the row as already pinned and provides the unpin
    /// closure (used by the future "Unpin from Sidebar" command).
    let unpinAction: (@MainActor () -> Void)?
    /// When non-`nil`, ⇧↩ on this item enqueues it (typically a track URI add)
    /// without dismissing the palette. `nil` for non-track rows so ⇧↩ silently
    /// no-ops on commands, artists, albums, and playlists.
    let queueAction: (@MainActor () async -> Void)?
    /// When `true`, the palette renders an "Explicit" capsule next to the title,
    /// mirroring the badge shown in `TrackListRow`. Only meaningful for track rows.
    let isExplicit: Bool
    /// Dynamic guard for actions whose readiness can change while the palette is open.
    /// A failed guard leaves the palette visible instead of claiming the action ran.
    let canExecute: (@MainActor () -> Bool)?
    /// IDs of other rows that are the same item: a saved Apple Music playlist's catalog copy,
    /// paired by the catalog ID it carries, as pins and Search pair it (#523).
    var sameItemIDs: Set<String> = []

    init(
        id: String,
        title: String,
        subtitle: @autoclosure @escaping () -> String?,
        iconSystemName: String,
        artistAvatarURL: URL? = nil,
        trackArtworkURL: URL? = nil,
        section: CommandPaletteSection,
        keywords: [String],
        keepsPaletteOpen: Bool = false,
        pinAction: (@MainActor () -> Void)? = nil,
        unpinAction: (@MainActor () -> Void)? = nil,
        queueAction: (@MainActor () async -> Void)? = nil,
        isExplicit: Bool = false,
        canExecute: (@MainActor () -> Bool)? = nil,
        action: @escaping @MainActor () async -> Void
    ) {
        self.id = id
        self.title = title
        self.resolveSubtitle = subtitle
        self.iconSystemName = iconSystemName
        self.artistAvatarURL = artistAvatarURL
        self.trackArtworkURL = trackArtworkURL
        self.section = section
        self.keywords = keywords
        self.keepsPaletteOpen = keepsPaletteOpen
        self.pinAction = pinAction
        self.unpinAction = unpinAction
        self.queueAction = queueAction
        self.isExplicit = isExplicit
        self.canExecute = canExecute
        self.action = action
    }

    /// Lower is better; 100 means no match. The title and keywords name the item, so any match
    /// on them ranks above a match that only hits the subtitle: ">spot" lists "Switch to Spotify"
    /// before "Open Settings", whose subtitle merely mentions Spotiglass (#397).
    func score(for query: String) -> Int {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return 0 }
        var best = Int.max
        for text in [title] + keywords {
            if let rank = PaletteSearchText.rank(of: needle, inLowercased: text.lowercased()) { best = min(best, rank) }
        }
        if let subtitle, let rank = PaletteSearchText.rank(of: needle, inLowercased: subtitle.lowercased()) {
            best = min(best, rank + PaletteSearchText.subtitleMatchPenalty)
        }
        return best == Int.max ? 100 : best
    }
}

/// The open page's songs that match, best first. A row is built only when the list shows it: two letters
/// can match thousands of songs, and the All view shows six of them.
struct CommandPaletteTrackMatches: ExpressibleByArrayLiteral {
    let count: Int
    private let row: @MainActor (Int) -> CommandPaletteItem

    init(count: Int, row: @escaping @MainActor (Int) -> CommandPaletteItem) {
        self.count = count
        self.row = row
    }

    init(arrayLiteral rows: CommandPaletteItem...) {
        self.init(count: rows.count) { rows[$0] }
    }

    var isEmpty: Bool { count == 0 }

    /// Builds the first `limit` rows, or all of them.
    @MainActor func items(limit: Int = .max) -> [CommandPaletteItem] {
        (0..<min(limit, count)).map(row)
    }
}

/// A palette search that answered only in part: `results` are the rows built from what loaded,
/// `missing` what didn't (#595).
struct CommandPalettePartialSearchFailure: Error, @unchecked Sendable {
    let results: CommandPaletteSearchResults
    let missing: MusicSearchPartialFailure
}

struct CommandPaletteSearchResults {
    var tracks: [CommandPaletteItem] = []
    var artists: [CommandPaletteItem] = []
    var albums: [CommandPaletteItem] = []
    /// Spotify catalog playlist hits from `/v1/search`.
    var catalogPlaylists: [CommandPaletteItem] = []
    /// Tracks in the currently open playlist (or Liked Songs) matching the query; built locally.
    var inPlaylistMatches: CommandPaletteTrackMatches = []
    /// Current user's library playlists that match the query (filtered in-app).
    var myPlaylists: [CommandPaletteItem] = []

    /// Catalog hits first, then library playlists not already in the catalog list. A library
    /// playlist takes its catalog copy's place, so a saved Apple Music playlist shows once, as
    /// my copy, also when only the palette's own filter found it (#523).
    func mergedPlaylistsForAllCategory() -> [CommandPaletteItem] {
        var libraryCopies: [String: CommandPaletteItem] = [:]
        for item in myPlaylists {
            for id in item.sameItemIDs where libraryCopies[id] == nil {
                libraryCopies[id] = item
            }
        }
        var shownIDs = Set<String>()
        var merged: [CommandPaletteItem] = []
        for item in catalogPlaylists {
            let shown = libraryCopies[item.id] ?? item
            if shownIDs.insert(shown.id).inserted { merged.append(shown) }
        }
        return merged + myPlaylists.filter { !shownIDs.contains($0.id) }
    }
}

/// Whether the current track selection offers Pin, Unpin, or neither.
///
/// `unavailable` covers both an empty selection and rows that cannot be pinned
/// at all, such as episodes and local files, so the menu item dims instead of
/// pretending it will work (#132).
enum TrackSelectionPinState {
    case unavailable
    case pin
    case unpin
}

/// Whether the current track selection offers adding to or removing from Liked Songs.
enum TrackSelectionLikedState: Equatable {
    case unavailable
    case add
    case remove
}
