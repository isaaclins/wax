import Combine
import Foundation

@MainActor
final class PlaylistBrowserViewModel: ObservableObject {
    struct ArtistFetchMetrics: Equatable {
        var requestStarts = 0
        var coalescedRequests = 0
        var staleResponsesServed = 0
        var forcedRefreshRuns = 0
        var albumFallbackAlbumAttempts = 0
        var albumFallbackUniqueAlbums = 0
        /// Number of supported single-album track pages requested by the artist fallback.
        var albumFallbackPagesFetched = 0
        /// Number of supported single-album track requests made by the artist fallback.
        var albumFallbackTrackRequests = 0
        /// Incremented when a supported album-track fallback request fails.
        var albumFallbackBudgetStops = 0
    }

    /// `internal(set)` so split extensions in other files can update state (`private(set)` is file-private).
    @Published internal(set) var playlistState: BrowsingLoadState<[PlaylistRowViewModel]> = .loading
    /// The signed-in account's user ID on the current service. It hides the owner label on the
    /// account's own playlists and decides which playlists it may edit.
    @Published internal(set) var currentUserID: String?
    /// What the page shows. Kept in ``page`` rather than published here: the window, the sidebar
    /// and the toolbar ran again with each new page, before it could show (#1325).
    internal(set) var detailState: BrowsingLoadState<BrowsingDetailContent> {
        get { page.detailState }
        set {
            // An empty playlist waiting to be renamed hands that to its sidebar row once its page
            // is up (``pendingSidebarPlaylistNameEditID``).
            if playlistNameEditRequestID != nil { objectWillChange.send() }
            page.detailState = newValue
            paletteSearchIndex.keep(only: loadedContextTracksForPalette)
        }
    }
    /// The page's state, observed only by the views that show it.
    let page = BrowserPageState()
    /// The page's songs and the library's playlists as the palette searches them.
    let paletteSearchIndex = PaletteSearchIndex()
    /// Track IDs selected in the currently visible playlist table. Bound to the
    /// `List` selection, so the table owns click, shift and command behavior and
    /// this stays the value the context-menu actions read. Empty means "no
    /// selection, context-menu acts on the row alone".
    ///
    /// Kept in ``detailTrackSelection`` rather than published here: everything that observes the
    /// browser ran again on each click, the window, the sidebar and the player bar with it,
    /// and a click on a song in a long playlist took 40 to 80 ms to show (#655).
    var selectedDetailTrackIDs: Set<String> {
        get { detailTrackSelection.ids }
        set { detailTrackSelection.ids = newValue }
    }
    /// The detail table's selection, observed only by the views that show it.
    let detailTrackSelection = DetailTrackSelection()
    /// Saved state keyed by the service's track ID. Context menus fill this lazily from
    /// `savedTrackStatuses` when a surface needs it. Not published: only a song menu reads it,
    /// when it opens, and an answer that arrives while nothing is open would otherwise draw the
    /// whole browser again, the sidebar included (#689).
    internal(set) var savedTrackStates: [String: Bool] = [:]
    /// Track IDs a `savedTrackStatuses` lookup is on its way for.
    var savedTrackLookupsInFlight: Set<String> = []
    /// Moves on whenever the saved states are thrown away (a sign-out, an album saved or removed),
    /// so a lookup that was on its way then doesn't write its answer into the emptied cache.
    var savedTrackStatesGeneration = 0
    /// How many times a like or unlike wrote each song's saved state. A lookup that was on its
    /// way before one of them answers for what was, so it leaves that song alone (#784).
    var savedTrackStateEdits: [String: Int] = [:]
    /// The app-wide Liked Songs state this browser shares its likes with, and hears the others'
    /// from: the hearts in the player bar and the pop-out, and the other windows (#982).
    var likedSongsHub: LikedSongsHub?
    /// Which service's changes in ``likedSongsHub`` are this browser's.
    var likedSongsService: MusicService?
    /// The account this browser was made for, as ``LikedSongsHub/account(_:)`` counts them.
    var likedSongsAccount: Int?
    var likedSongsSubscription: AnyCancellable?
    /// Library state keyed by album ID, for providers that can save albums.
    @Published internal(set) var savedAlbumStates: [String: Bool] = [:]
    /// Each album's saves and removals still going out, one after another (#1069).
    var albumLibraryEdits: [String: AlbumLibraryEditQueue] = [:]
    /// The albums in the library for the sidebar's Albums section (#1268): the service's list
    /// with the albums added or removed from here moments ago laid over it.
    @Published internal(set) var savedAlbums: [MusicAlbum] = []
    /// The service's last list of saved albums.
    var listedSavedAlbums: [MusicAlbum] = []
    /// Whether the service has answered with that list, which may be empty.
    var hasReadSavedAlbums = false
    /// Albums added or removed from here that the service's list may not show yet, by album ID.
    var savedAlbumEdits: [String: SavedAlbumEdit] = [:]
    var savedAlbumsTask: Task<Void, Never>?
    /// Why the Albums section has nothing from the service to list: its read failed (#1296).
    /// `nil` once a read went through, and while the list from an earlier read is still there.
    @Published internal(set) var savedAlbumsError: DisplayError?
    /// Whether Retry in the Albums section is reading the list again.
    @Published internal(set) var isRetryingSavedAlbums = false
    /// Albums whose saved state couldn't be found out, after the tries again too (#1115).
    @Published internal(set) var albumStateCheckFailures: Set<String> = []
    /// The playlist whose header should start editing its name when it shows
    /// (``openPlaylistForNameEditing(_:)``). The header clears it once it has.
    @Published var playlistNameEditRequestID: String?
    /// Whether the sidebar column shows (the window keeps it in step). A rename the sidebar row
    /// takes waits for it: a row editing inside a hidden sidebar loses its field (#478).
    /// Not `@Published`: nearly every view of the browser observes this model, so each ⌘S
    /// re-rendered the sidebar, the page and every visible row a second time before the
    /// sidebar moved (#672). Only a rename waiting for the sidebar's row needs to hear it.
    var isSidebarShown = true {
        willSet {
            if newValue != isSidebarShown, pendingSidebarPlaylistNameEditID != nil {
                objectWillChange.send()
            }
        }
    }
    /// The playlist whose "Delete Playlist" confirmation is showing.
    @Published var playlistPendingDeletion: MusicPlaylistSummary?
    /// The playlist whose new order is being saved (#543). No playlist takes another drop until
    /// the save is done: a second order sent meanwhile would count positions from one the
    /// service doesn't have yet, and one save runs at a time.
    @Published internal(set) var reorderingPlaylistID: String?
    /// Playlists whose removal of songs is being saved (#1121): their rows already left the list,
    /// so each takes no other removal, drop or Move until the service has answered and the
    /// playlist was read again. Other playlists still take edits meanwhile.
    @Published internal(set) var playlistsSavingRemoval: Set<String> = []
    /// Playlists an edit the service took only part of left with rows on screen that may not be
    /// what the service has, and that no read from the service has replaced yet (#1132): a failed
    /// read shows the songs read last or a cached copy. Each takes no removal, drop or Move until
    /// a read of it succeeds, so nothing counts positions from those rows.
    @Published internal(set) var playlistsAwaitingServiceRead: Set<String> = []
    /// How each playlist page lists its songs (#1052). Not published here: everything that
    /// observes the browser would run again with each pick, the window and the sidebar with it.
    let trackSorts = PlaylistTrackSorts()
    /// The descriptions and album notes the pages showed (#1178). Not published here, like
    /// ``trackSorts``: only the header line that shows one observes it.
    let collectionDescriptions = CollectionDescriptions()
    /// Counts the new orders the service took per playlist, as each save ends (#543): a read of the
    /// playlist that started before one of them ended lists the old order and isn't shown. A save
    /// that changed nothing doesn't count, so a read it crossed (maybe with changes made
    /// elsewhere) is shown as usual.
    var reorderGenerationByPlaylistID: [String: Int] = [:]
    /// Playlists whose read was left out because it ended while a new order was saving (#543): if
    /// that save fails, nothing was saved over what the read found, so the list is read again.
    var playlistsWithReadLeftOut: Set<String> = []
    /// Playlists the service refused to reorder as not editable (Apple Music's smart playlists):
    /// they stop offering dragging (#543).
    var playlistsRefusingReorder: Set<String> = []
    /// The library removal whose confirmation is showing (`MusicLibraryEdits.confirmLibraryRemoval`).
    @Published var pendingLibraryRemoval: PendingLibraryRemoval?
    /// An add whose songs the playlist already has, waiting for Add Anyway or Skip (#1137).
    @Published var pendingDuplicateAdd: PendingDuplicateAdd?
    /// The songs each playlist had at a snapshot, from the duplicate check's last read, and moved
    /// on to the snapshot this app's own add returned (#1175). A drop right after another one on
    /// the same Spotify playlist then costs one small snapshot request instead of a whole read;
    /// a playlist changed anywhere else has another snapshot and is read again.
    var playlistSongsForAddCheck: [String: (snapshotID: String, songs: Set<String>)] = [:]
    /// User-facing toast banner published after a successful track-ops mutation
    /// ("Added 4 tracks to My Workout"). Read+set by views; auto-clears. Looked up when shown,
    /// so a toast on screen follows a language switch (#571).
    @Published var trackMutationToast: ToastMessage?
    /// The songs a removal from Liked Songs is still waiting on the service for. The songs stay
    /// selected until it answers, so Delete or Remove again would send the same songs again:
    /// Apple Music then reports them missing (#1066). A Move out of a playlist marks its songs here
    /// too, as "<playlist>/<row>", until they have left it: the playlist takes no drop, no Remove
    /// and no other Move meanwhile (#1123, ``isMovingSongsOut(of:)``). A removal from a playlist waits on
    /// ``playlistsSavingRemoval`` instead.
    /// Nothing on screen reads it.
    var songRemovalsInFlight: Set<String> = []
    /// Where the browser is. Kept in ``navigation`` rather than published here: everything that
    /// observes the browser (the window, Home, the page, the queue column, the toolbar) ran again
    /// on each page change before the sidebar could show the new row, and a sidebar click or a
    /// palette pick took 50-60 ms to show (#675, #799).
    var sidebarSelection: SidebarSelection? {
        get { navigation.sidebarSelection }
        set { navigation.sidebarSelection = newValue }
    }
    /// The sidebar's selection, the title's trail and Back, observed only by the views that show them.
    let navigation = BrowserNavigationState()
    /// Backing model for the dedicated catalog Search surface. Owned here so the
    /// sidebar row, the `navigation.search.open` command and the palette's
    /// "Show all results" handoff all address the same instance.
    let catalogSearch = CatalogSearchViewModel()
    /// Home surface: "Recently played" carousel cards. Loaded lazily when Home is shown.
    @Published internal(set) var homeRecentlyPlayed: HomeSectionState<[HomeMediaCard]> = .loading
    /// Home surface: "Your top tracks" list rows. Loaded lazily when Home is shown.
    @Published internal(set) var homeTopTracks: HomeSectionState<[TrackRowViewModel]> = .loading
    /// Raw top tracks retained alongside the display rows so library continuation
    /// can use the already-loaded Home response without another request.
    var homeTopTrackData: [MusicTrack] = []
    /// Generation token so a stale home section load can't overwrite a newer one.
    var homeFeedGeneration = 0
    /// In ``navigation`` (see ``sidebarSelection``).
    internal(set) var canNavigateBack: Bool {
        get { navigation.canNavigateBack }
        set { navigation.canNavigateBack = newValue }
    }
    /// Logical drill-in path for the principal toolbar; empty at Home. In ``navigation`` (see
    /// ``sidebarSelection``).
    internal(set) var breadcrumbPath: [BrowserBreadcrumb] {
        get { navigation.breadcrumbPath }
        set { navigation.breadcrumbPath = newValue }
    }

    /// Immersive lyrics cover the window; unified refresh targets the underlying browser surface.
    var refreshRoutingLyricsPresented = false
    /// Playback queue panel visibility; synced from the browser view.
    var refreshRoutingQueuePanelVisible = false
    /// Whether the queue column owns refresh focus (⌘R / toolbar); synced from the browser view.
    var refreshRoutingQueuePanelFocused = false
    /// True only during a user-initiated queue refresh from the unified control (not background polling).
    @Published internal(set) var isUnifiedQueueRefreshActive = false

    /// True when the command palette can scope “Here” to the current main view: a loaded **artist** (sidebar is nil), or a **playlist / Liked Songs** row with loaded playlist detail.
    var isCommandPaletteContextSearchEligible: Bool {
        guard let content = detailState.currentValue else { return false }
        switch content {
        case .artist:
            return true
        case .playlist(let detail):
            guard let selection = sidebarSelection, !showsOnlyFirstPage(of: detail.playlist.id) else { return false }
            switch selection {
            case .playlist, .likedSongs: return true
            case .home, .search, .pinnedItem: return false
            }
        case .home, .search:
            return false
        }
    }

    /// Top/loaded tracks for the current **playlist** or **artist** detail, for palette “Here” / merged-in-page search.
    /// `nil` while only the first page of a list is read, as before anything is: "Here" would say a
    /// song further down isn't in the list.
    var loadedContextTracksForPalette: [TrackRowViewModel]? {
        if let shown = shownPlaylistDetail, showsOnlyFirstPage(of: shown.playlist.id) { return nil }
        return loadedContextTracks
    }

    /// The songs of the playlist or artist page as they are on screen.
    var loadedContextTracks: [TrackRowViewModel]? {
        guard let content = detailState.currentValue else { return nil }
        switch content {
        case .playlist(let vm): return vm.tracks
        case .artist(let vm): return vm.tracks
        case .home, .search: return nil
        }
    }

    let api: MusicBrowsingProvider
    let cache: MusicBrowsingCache
    /// Stops a library edit the account may not make before it reaches the service (Spotify maps
    /// its OAuth scopes into it). Mocks, previews and Apple Music, which asks for its access up
    /// front, omit it.
    let editPermissions: (any MusicLibraryEditPermissions)?
    let now: () -> Date
    let maxCacheAge: TimeInterval
    /// When the saved playlist list is younger than this, `load()` does not call `refreshPlaylists()` (tracks for the selection still revalidate in the background when a track cache hit exists).
    let playlistListAutoRefreshMinInterval: TimeInterval
    /// A saved playlist list this old is read from the service again at launch.
    nonisolated static let playlistListAutoRefreshAge: TimeInterval = 1800
    /// Skip background `/items` revalidation when disk cache is fresh and this playlist was revalidated recently with the same snapshot.
    let tracksRevalidateMinInterval: TimeInterval
    /// Cool-down for user-initiated Home refreshes to avoid bursty list reloads.
    let manualPlaylistRefreshCooldown: TimeInterval
    /// Short cool-down for automatic liked-songs revalidation when cache is already fresh.
    let likedSongsAutoRefreshMinInterval: TimeInterval
    /// TTL for artist detail soft cache to prevent bursty repeated full refetches.
    let artistDetailCacheTTL: TimeInterval
    /// Number of artist album pages to load initially before exposing "Load more".
    let initialArtistAlbumPageCount: Int
    internal(set) var playlistsByID: [String: MusicPlaylistSummary] = [:]
    /// Catalog and pinned summaries are kept separately from the signed-in
    /// library so external public playlists can still use the normal loader.
    internal(set) var knownPlaylistSummariesByID: [String: MusicPlaylistSummary] = [:]
    var hasLoaded = false
    var detailSession = 0
    var detailLoadTask: Task<Void, Never>?
    var detailLoadGeneration = 0
    var adjacentPlaylistSelectionTask: Task<Void, Never>?
    var pendingAdjacentPlaylistOffset: Int = 0
    /// The ⌘↑/⌘↓ debounce waits on this clock (a test steps it).
    let adjacentPlaylistClock: any PlaybackClock
    /// The reads while the library is still arriving wait on this clock (a test steps it).
    let libraryArrivalClock: any PlaybackClock
    /// Menu preparation waits on this clock for the rows on screen to settle (a test steps it).
    let menuPreparationClock: any PlaybackClock
    /// A failed check whether an album is saved is tried again on this clock (a test steps it).
    let albumStateRetryClock: any PlaybackClock
    /// The lookup for the rows on screen of each list, waiting for them to settle (#689). One per
    /// list: the queue beside a playlist scrolls on its own, and its rows mustn't call off the
    /// playlist's lookup (#728).
    var menuPreparationTasks: [TrackMenuSurface: Task<Void, Never>] = [:]
    /// Each song's own artists and album, read for the songs listed without them (#1049), by the
    /// song's URI. Not published, like ``savedTrackStates``: only a song menu reads it, when it
    /// opens. Bounded: a long scroll through a large library reads many songs.
    var songLinks = LRUDictionary<String, MusicSongLinks>(capacity: 2_000)
    /// Song URIs a ``MusicBrowsingProvider/songLinks(uris:)`` read is on its way for; one read
    /// answers for all the songs it was asked about.
    var songLinkReadsInFlight: [String: Task<[String: MusicSongLinks]?, Never>] = [:]
    /// Songs whose read failed or only partly answered, and when they are read again (#1084).
    /// Bounded like ``songLinks``.
    var songLinkRetries = LRUDictionary<String, SongLinkRetry>(capacity: 2_000)
    /// The artist page each artist named without an ID opens, by name, for the artist links in
    /// song rows (#1060). An artist with no page is remembered too, so it's looked up once.
    var artistPages = LRUDictionary<String, ArtistPageLookup>(capacity: 1_000)
    /// The artists a song row links, for each credit and read artists seen (#1167): a menu over a
    /// selection of thousands of read songs works each credit out once, not once a song. Forgotten
    /// whenever an artist page lookup finishes, which can change what they open.
    var creditArtistsByCredit = LRUDictionary<SongCreditKey, [SongCreditArtist]>(capacity: 2_000)
    /// Artist names a page lookup is on its way for.
    var artistPageLookupsInFlight: [String: Task<ArtistPageLookup?, Never>] = [:]
    /// The next read of a library that is still arriving (#654).
    var libraryArrivalTask: Task<Void, Never>?
    /// Reads made since the library was first seen still arriving; bounded by
    /// ``maxLibraryArrivalReads``.
    var libraryArrivalReads = 0
    /// The parts of the library that read empty while still arriving, read again by
    /// ``libraryArrivalTask``.
    var libraryPartsArriving: Set<MusicLibraryPart> = []
    /// While the covers settle after the library arrived: how many the last look found.
    var libraryCoversSeen: Int?
    /// Bumped when the account is forgotten, so a look that was already reading stops there and
    /// sets up no further looks for the account that left.
    var libraryArrivalGeneration = 0
    /// Bumped each time Sync Library may have changed (an account change, coming back to Wax), so
    /// an empty read that asked about it before the change asks again (#866).
    var syncLibraryChanges = 0
    /// Sync Library as last read on coming back to Wax, so turning it off is told apart from it
    /// staying off (#882). `nil` until it was read: the window notes it when it opens. Published
    /// for the pins of library playlists, which say they aren't on this Mac while it is off (#1030).
    @Published var syncLibraryLastSeenOn: Bool?
    /// The next look at a library that is still listed after Sync Library was turned off (#882).
    var libraryDepartureTask: Task<Void, Never>?
    /// The playlists that left this Mac with the library when Sync Library was turned off: their
    /// pins say so instead of opening an error page, until Sync Library is back on (#1016).
    @Published internal(set) var playlistsAwayFromThisMac: Set<String> = []
    var lastTracksRevalidationByID: [String: (snapshotID: String, at: Date)] = [:]
    var inFlightPlaylistListRefreshTask: Task<([MusicPlaylistSummary], MusicUserProfile?), Error>?
    /// The toast for a profile that didn't load was shown and the profile hasn't loaded since, so
    /// each automatic refresh doesn't repeat it (#595).
    var profileFailureNoted = false
    var playlistListRefreshGeneration = 0
    var lastManualPlaylistRefreshAt: Date?
    /// Fills in sidebar track counts the playlist listing came without (Apple Music).
    var playlistTrackCountTask: Task<Void, Never>?
    /// Rows whose count is still the one from before the latest listing; the count run replaces
    /// it.
    var playlistTrackCountStandIns: Set<String> = []
    /// How often each playlist was edited from Spotiglass: a count read before an edit is
    /// dropped and asked for again (`startPlaylistTrackCountRun`).
    var playlistTrackCountEdits: [String: Int] = [:]
    /// Collapses concurrent liked-songs refresh triggers into one network run.
    var likedSongsRevalidationTask: Task<MusicSavedTracksResult, Error>?
    var likedSongsRevalidationTaskGeneration: Int?
    /// The detail session in which Liked Songs showed the first page of a read still running
    /// (#442); playing from them then waits for the rest (`detailForPlayback`).
    var likedSongsFirstPageSession: Int?
    /// The playlist (or Liked Songs) whose page shows only the first page of a read: one still
    /// running, or one that failed after it. Nothing that needs the whole list counts from those
    /// rows (``showsOnlyFirstPage(of:)``).
    var firstPageOnScreen: String?
    /// The read of a playlist opened with nothing to show; playing from its first page waits for
    /// it (`detailForPlayback`).
    var playlistFirstPageRead: (session: Int, playlistID: String, read: Task<Void, Never>)?
    /// The complete rows of the list last put on screen, while the screen may still show only
    /// their start (a long list's first screen, #442); playing from those rows plays these.
    var completeRowsOnScreen: (session: Int, playlistID: String, tracks: [TrackRowViewModel])?
    /// Counts `detailForPlayback` calls, so one that waited knows a newer play came after it.
    var playbackRequestGeneration = 0
    /// Prevents a pre-mutation response from repopulating the virtual cache.
    var likedSongsMutationGeneration = 0
    var lastLikedSongsRevalidationAt: Date?
    /// In-flight bulk "Load all your songs into Spotiglass" prefetch run. Holding the
    /// task lets the same command toggle cancellation on re-invocation.
    var prefetchAllPlaylistsTask: Task<Void, Never>?
    var libraryContinuationGeneration = LibraryContinuationGeneration()
    /// Numbers every save and deletion of a playlist's songs in the cache, in the order they were
    /// asked for (``startSavingTracks(_:playlistID:snapshotID:)``).
    var savedTracksChangeCount = 0
    /// The last of those numbers that took effect, by playlist.
    var lastSavedTracksChange: [String: Int] = [:]
    /// The save asked for last, by playlist; it may have ended already.
    var trackSaves: [String: Task<Void, Never>] = [:]
    /// Songs Go to Current Song read from the cache just before it opens their page.
    var savedTracksReadAhead: SavedTracksReadAhead?
    /// Published progress for the bulk prefetch run. Mirrored onto the command
    /// palette view-model by the view-side binding so the palette header can
    /// render "Loading N of M playlists…".
    @Published internal(set) var prefetchAllPlaylistsProgress: PrefetchAllPlaylistsProgress?
    var artistDetailLoadTasks: [String: Task<ArtistDetailSnapshot, Error>] = [:]
    internal(set) var cachedArtistSnapshots: [String: CachedArtistSnapshot] = [:]
    var currentArtistAlbumsPaging: ArtistAlbumsPagingState?
    /// The banner a failed "Show more" of an artist's library section put up, so only a read of
    /// the section that works takes it down (#690).
    var artistLibraryBannerID: UUID?
    var lastArtistSelectionAt: [String: Date] = [:]
    let artistSelectionDebounceWindow: TimeInterval = 0.4
    internal(set) var artistFetchMetrics = ArtistFetchMetrics()
    /// Clears sidebar selection when opening an artist; SwiftUI then calls `selectSidebar(nil)`, which must not reset the detail pane or bump `detailSession`.
    var ignoreNextNilSidebarSelectionForDetail = false
    var backNavigationEntries: [BackNavigationEntry] = []
    var backNavigationStack: [BrowserNavigationTarget] { backNavigationEntries.map(\.target) }
    /// Names of the artists in the back history. The history keeps only an
    /// artist's ID, and the breadcrumb that knew the name is gone once you
    /// leave, so back would otherwise say "Artist" when a load never finished (#443).
    var backNavigationArtistNames: [String: String] = [:]
    var currentNavigationTarget: BrowserNavigationTarget?
    /// The sidebar row of the open album or artist, or the pin that opened the playlist, for Back
    /// to select again. The sidebar can't tell once the next page's row is selected, which is
    /// before that page opens (#1377).
    var currentPageRow: SidebarSelection?
    var isPerformingBackNavigation = false
    let maxBackNavigationDepth = 40

    struct ArtistDetailSnapshot {
        let artistDetail: MusicArtistDetail
        let albums: [MusicArtistAlbum]
        let tracks: [MusicTrack]
        let usedStaleCache: Bool
        let paging: ArtistAlbumsPagingState?
        /// Top songs and saved items, from a service that has them (#658).
        var extras: MusicArtistPageExtras?
        /// A part of the page that didn't load (its songs or extras): the page shows the rest
        /// under a banner instead of reading as an artist with nothing (#608).
        var partialFailure: Error?
    }

    struct CachedArtistSnapshot {
        let snapshot: ArtistDetailSnapshot
        let fetchedAt: Date
    }

    struct ArtistAlbumsPagingState {
        let artistID: String
        let includeGroups: [MusicArtistAlbumGroup]
        let limit: Int
        var nextURL: URL?
        var nextOffset: Int
        var albums: [MusicArtistAlbum]
        let tracks: [MusicTrack]
        var isLoading = false
        var seenNextURLs: Set<String> = []
    }

    var visiblePlaylists: [PlaylistRowViewModel] {
        playlistState.currentValue ?? []
    }

    init(
        api: MusicBrowsingProvider,
        cache: MusicBrowsingCache,
        editPermissions: (any MusicLibraryEditPermissions)? = nil,
        now: @escaping () -> Date = Date.init,
        maxCacheAge: TimeInterval = 1800,
        playlistListAutoRefreshMinInterval: TimeInterval = PlaylistBrowserViewModel.playlistListAutoRefreshAge,
        tracksRevalidateMinInterval: TimeInterval = 30,
        likedSongsAutoRefreshMinInterval: TimeInterval = 120,
        manualPlaylistRefreshCooldown: TimeInterval = 2,
        artistDetailCacheTTL: TimeInterval = 90,
        initialArtistAlbumPageCount: Int = 2,
        adjacentPlaylistClock: any PlaybackClock = ContinuousClock(),
        libraryArrivalClock: any PlaybackClock = ContinuousClock(),
        menuPreparationClock: any PlaybackClock = ContinuousClock(),
        albumStateRetryClock: any PlaybackClock = ContinuousClock()
    ) {
        self.api = api
        self.adjacentPlaylistClock = adjacentPlaylistClock
        self.libraryArrivalClock = libraryArrivalClock
        self.menuPreparationClock = menuPreparationClock
        self.albumStateRetryClock = albumStateRetryClock
        self.cache = cache
        self.editPermissions = editPermissions
        self.now = now
        self.maxCacheAge = maxCacheAge
        self.playlistListAutoRefreshMinInterval = playlistListAutoRefreshMinInterval
        self.tracksRevalidateMinInterval = tracksRevalidateMinInterval
        self.likedSongsAutoRefreshMinInterval = likedSongsAutoRefreshMinInterval
        self.manualPlaylistRefreshCooldown = manualPlaylistRefreshCooldown
        self.artistDetailCacheTTL = artistDetailCacheTTL
        self.initialArtistAlbumPageCount = max(1, initialArtistAlbumPageCount)
    }

    static func live(tokenProvider: SpotifyAccessTokenProviding) -> PlaylistBrowserViewModel {
        let scopeProvider = tokenProvider as? any SpotifyScopeProviding
        let api = SpotifyAPIClient(
            tokenProvider: tokenProvider,
            getResponseCache: .shared,
            scopeProvider: scopeProvider
        )
        let cache: MusicBrowsingCache = (try? SpotifyLocalCache()) ?? DisabledBrowsingCache()
        return PlaylistBrowserViewModel(
            api: api,
            cache: cache,
            editPermissions: scopeProvider.map { SpotifyLibraryEditPermissions(scopes: $0) }
        )
    }

    /// Stops the reads of songs' own artists and album on their way, and those about to start
    /// for the rows on screen: a sign-out or a service switch, after which the songs still waiting
    /// their turn in a read aren't read (#1098). What they bring back isn't kept, so the songs are
    /// read again when their rows settle or their menus open. Answers already read stay.
    func stopSongReads() {
        for task in menuPreparationTasks.values { task.cancel() }
        menuPreparationTasks = [:]
        for read in Set(songLinkReadsInFlight.values) { read.cancel() }
        songLinkReadsInFlight = [:]
    }

    /// The Apple Account left (signed out of Music, or access taken away): what was read
    /// belongs to it, so the next account is read afresh once the browser is back (#654). Liked
    /// Songs is the one list kept under the same ID for every account, so its kept rows go too.
    func forgetAccount() {
        clearForSignOut()
        hasLoaded = false
        // try?: the memory cache never throws; a stale row would only show until the next read.
        deleteSavedTracks(playlistID: SpotiglassSidebarLibrary.likedSongsVirtualPlaylistID)
    }

    func clearForSignOut() {
        // A page still reading its saved songs or the service was opened for the account that left.
        detailSession += 1
        libraryArrivalTask?.cancel()
        libraryArrivalTask = nil
        libraryArrivalReads = 0
        libraryPartsArriving = []
        libraryCoversSeen = nil
        libraryArrivalGeneration += 1
        syncLibraryLastSeenOn = nil
        libraryDepartureTask?.cancel()
        libraryDepartureTask = nil
        playlistsAwayFromThisMac = []
        playlistTrackCountTask?.cancel()
        playlistTrackCountTask = nil
        playlistTrackCountStandIns = []
        playlistTrackCountEdits = [:]
        adjacentPlaylistSelectionTask?.cancel()
        adjacentPlaylistSelectionTask = nil
        pendingAdjacentPlaylistOffset = 0
        detailLoadTask?.cancel()
        detailLoadTask = nil
        prefetchAllPlaylistsTask?.cancel()
        prefetchAllPlaylistsTask = nil
        libraryContinuationGeneration.account += 1
        prefetchAllPlaylistsProgress = nil
        likedSongsRevalidationTask?.cancel()
        likedSongsRevalidationTask = nil
        likedSongsRevalidationTaskGeneration = nil
        likedSongsFirstPageSession = nil
        firstPageOnScreen = nil
        playlistFirstPageRead = nil
        completeRowsOnScreen = nil
        likedSongsMutationGeneration += 1
        lastLikedSongsRevalidationAt = nil
        songLinks = LRUDictionary(capacity: songLinks.capacity)
        stopSongReads()
        songLinkRetries = LRUDictionary(capacity: songLinkRetries.capacity)
        artistPages = LRUDictionary(capacity: artistPages.capacity)
        creditArtistsByCredit = LRUDictionary(capacity: creditArtistsByCredit.capacity)
        artistPageLookupsInFlight = [:]
        forgetSavedTrackStates()
        savedAlbumStates = [:]
        // The Albums section belongs to the account too (#1268).
        savedAlbumsTask?.cancel()
        savedAlbumsTask = nil
        savedAlbums = []
        listedSavedAlbums = []
        hasReadSavedAlbums = false
        savedAlbumsError = nil
        isRetryingSavedAlbums = false
        savedAlbumEdits = [:]
        albumStateCheckFailures = []
        collectionDescriptions.removeAll()
        playlistPendingDeletion = nil
        pendingLibraryRemoval = nil
        pendingDuplicateAdd?.answer(.cancel)
        pendingDuplicateAdd = nil
        playlistSongsForAddCheck = [:]
        sidebarSelection = nil
        trackMutationToast = nil
        playlistsByID = [:]
        knownPlaylistSummariesByID = [:]
        lastTracksRevalidationByID = [:]
        cachedArtistSnapshots = [:]
        currentArtistAlbumsPaging = nil
        backNavigationEntries = []
        backNavigationArtistNames = [:]
        currentNavigationTarget = nil
        currentPageRow = nil
        canNavigateBack = false
        breadcrumbPath = []
        homeFeedGeneration += 1
        homeRecentlyPlayed = .loading
        homeTopTracks = .loading
        homeTopTrackData = []
        playlistState = .empty(LocalizedText(SpotiglassL10n.string("browser.empty.connectToBrowse")))
        detailState = .empty(LocalizedText(SpotiglassL10n.string("browser.empty.signInToBrowse")))
    }
}

/// Used when the on-disk cache cannot be created; every read misses.
struct DisabledBrowsingCache: MusicBrowsingCache {
    func loadPlaylistsBundle(now: Date) throws -> (playlists: [MusicPlaylistSummary], age: TimeInterval)? { nil }
    func savePlaylists(_ playlists: [MusicPlaylistSummary], cachedAt: Date) throws {}
    func loadTracksBundle(playlistID: String, snapshotID: String, now: Date) throws
        -> (tracks: [MusicPlaylistTrackItem], age: TimeInterval)?
    { nil }
    func saveTracks(_ tracks: [MusicPlaylistTrackItem], playlistID: String, snapshotID: String, cachedAt: Date) throws {
    }
    func invalidateTracks(playlistID: String) throws {}
}

/// Where the browser is: the sidebar's selection, the trail the title names and whether Back has
/// somewhere to go (``PlaylistBrowserViewModel/navigation``). Observed on its own, by the sidebar,
/// the toolbar and the window title, so a page change shows there first without running every
/// view of the browser; the page itself follows once its content is set (#675, #799).
@MainActor
final class BrowserNavigationState: ObservableObject {
    let objectWillChange = ObservableObjectPublisher()
    /// The sidebar's part. The sidebar observes only this: an album that opens moves the title and
    /// Back but not the sidebar's row, and the whole list ran for it (#1325).
    let sidebar = BrowserSidebarState()
    /// The sidebar's page: what a pinned playlist's row opened, not the pin (``BrowserSidebarState/page``).
    var sidebarSelection: SidebarSelection? {
        get { sidebar.page }
        set { sidebar.select(newValue) }
    }
    // Writing the value already there announces nothing: Back and the trail are set again on most
    // page changes.
    @PublishedWhenChanged var canNavigateBack = false
    @PublishedWhenChanged var breadcrumbPath: [BrowserBreadcrumb] = []
    private var sidebarChanges: AnyCancellable?

    init() {
        sidebarChanges = sidebar.objectWillChange.sink { [objectWillChange] in objectWillChange.send() }
    }
}

/// The sidebar's selected row (``BrowserNavigationState/sidebar``).
@MainActor
final class BrowserSidebarState: ObservableObject {
    let objectWillChange = ObservableObjectPublisher()
    // Writing the value already there announces nothing: the sidebar's list writes its selection back.
    @PublishedWhenChanged var selection: SidebarSelection? {
        didSet {
            pageRow = selection
            isBackOnPageRow = false
            leaveRestingRow()
        }
    }

    /// The row the page on screen was opened from. A row the list picks is selected before its page
    /// opens, and a pinned song opens none.
    private(set) var pageRow: SidebarSelection?
    /// Whether ``selection`` went back to its page's row, which must not open that page again:
    /// an album can be open over it (#1367).
    private(set) var isBackOnPageRow = false

    /// The playlist a pin opened, and the pin's row, which stays selected: the arrow
    /// keys go on from there, not from the page's own row under Playlists (#1391).
    @PublishedWhenChanged private var pinnedPage: PinnedPage?

    private struct PinnedPage: Equatable {
        let row: SidebarSelection
        let page: SidebarSelection
    }

    /// ``selection``, or the page it opened when it is a pinned playlist's row.
    var page: SidebarSelection? {
        guard let pinnedPage, pinnedPage.row == selection, pinnedPage.row == pageRow else { return selection }
        return pinnedPage.page
    }

    /// Selects `page`'s own row, or `pinRow` when a pin opens the page.
    func select(_ page: SidebarSelection?, openedFrom pinRow: SidebarSelection? = nil) {
        if let page, let pinRow {
            pinnedPage = PinnedPage(row: pinRow, page: page)
            selection = pinRow
        } else {
            pinnedPage = nil
            selection = page
        }
    }

    /// For a pin that was removed while its page is on screen: the page stays, and its own row is
    /// selected, or none for an album or artist.
    func leavePinnedPageRow(unless isPinned: (String) -> Bool) {
        guard let row = pageRow, case .pinnedItem(let id) = row, !isPinned(id), row.rowWithoutPin != row
        else { return }
        pinnedPage = nil
        if selection == row {
            selection = row.rowWithoutPin
            isBackOnPageRow = true
        } else {
            pageRow = row.rowWithoutPin
        }
    }

    /// For a picked row that opened no page: the page on screen stays, and its row is selected again.
    func goBackToPageRow() {
        guard selection != pageRow else { return }
        select(rowOfOpenPage: pageRow)
    }

    /// Selects the row a page belongs to without opening the row's own page over it.
    func select(rowOfOpenPage row: SidebarSelection?) {
        if case .pinnedItem = row, let playlistID = row?.playlistID {
            select(.playlist(playlistID), openedFrom: row)
        } else {
            select(row)
        }
        isBackOnPageRow = true
    }

    /// ``selection`` for the sidebar's list. The list writes a clicked row, or one reached
    /// with the arrow keys, inside SwiftUI's update, where nothing observed may change (#1341).
    /// ``selection`` follows just after, still before the frame is drawn; the list reads
    /// the new row at once, so it never goes back to the old one in between.
    var listSelection: SidebarSelection? {
        get {
            guard let listPick, listPick.replaced == selection else { return selection }
            return listPick.row
        }
        set { pick(newValue, rests: false) }
    }

    /// Takes the row the list writes. With `rests` the list only stops on it, as an arrow key does
    /// on a pinned song: the row opens no page, so ``selection`` stays the page's, and nothing plays
    /// until Return or a click (#1389).
    func pick(_ row: SidebarSelection?, rests: Bool) {
        let wasResting = listPick?.isResting == true
        // The list's echo of the row it rests on.
        if wasResting, row == listPick?.row { return }
        // The row it rests on went away, a song unpinned: the list goes back to the page's.
        if wasResting, row == nil {
            DispatchQueue.main.async { [self] in leaveRestingRow() }
            return
        }
        // Its own echo of a selection made elsewhere, or a return to the row it just left:
        // there is nothing to change, and a pick still on its way is off.
        let hasLeftRestingRow = wasResting || listPick?.hasLeftRestingRow == true
        guard row != selection else {
            listPick = nil
            guard hasLeftRestingRow else { return }
            DispatchQueue.main.async { [self] in
                guard listPick == nil else { return }
                returnsToPageRow += 1
            }
            return
        }
        let isOnItsWay = listPick != nil && !wasResting
        listPick = ListPick(row: row, replaced: selection, rests: rests, hasLeftRestingRow: hasLeftRestingRow)
        guard !isOnItsWay else { return }
        DispatchQueue.main.async { [self] in applyListPick() }
    }

    /// The row the list rests on, see ``pick(_:rests:)``.
    var restingRow: SidebarSelection? {
        listPick?.isResting == true ? listSelection : nil
    }

    /// Goes up when the list comes back from a resting row to the page's own. ``selection`` never
    /// left that row, so only this tells that it was picked.
    @PublishedWhenChanged private(set) var returnsToPageRow = 0

    /// A click on the resting row selects it, as a click on any other row does. False without one.
    func selectRestingRow() -> Bool {
        guard let row = restingRow else { return false }
        listPick = nil
        let pageRow = pageRow
        selection = row
        self.pageRow = pageRow
        return true
    }

    /// For a page opened from elsewhere, or a song unpinned: the list goes back to the page's row.
    func leaveRestingRow() {
        guard listPick?.isResting == true else { return }
        dropListPick()
    }

    private func applyListPick() {
        guard var pick = listPick, !pick.isResting else { return }
        listPick = nil
        // A page opened from elsewhere meanwhile is the later choice.
        guard pick.replaced == selection else { return }
        if pick.rests {
            // The row left can be one that opened no page, such as a clicked song still starting.
            goBackToPageRow()
            guard pick.row != selection else { return }
            pick.replaced = selection
            pick.isResting = true
            objectWillChange.send()
            listPick = pick
            return
        }
        let pageRow = pageRow
        selection = pick.row
        self.pageRow = pageRow
    }

    /// Whether `row`'s page should still open: it opens a moment after its row is selected, and a
    /// row the list picked since is the later choice. Not for use inside SwiftUI's update.
    func isStillSelected(_ row: SidebarSelection?) -> Bool {
        applyListPick()
        return selection == row
    }

    /// For an album or artist opened meanwhile, the later choice too: ``selection`` can stay
    /// as it is then, since an album keeps the sidebar on the row it was opened from.
    func dropListPick() {
        guard listPick != nil else { return }
        // The list goes back to the row that stays selected.
        objectWillChange.send()
        listPick = nil
    }

    /// The row the list picked and the selection it replaces, until ``selection`` has it or, for a
    /// row it rests on, until the list leaves it.
    private var listPick: ListPick?

    private struct ListPick {
        let row: SidebarSelection?
        var replaced: SidebarSelection?
        /// Whether the list only stops on the row, and whether it has.
        let rests: Bool
        /// Whether the list came from a row it rested on, maybe over others picked too fast to count.
        let hasLeftRestingRow: Bool
        var isResting = false
    }
}

/// What the page shows (``PlaylistBrowserViewModel/detailState``), observed on its own like
/// ``BrowserNavigationState``: a new page runs the page's column and the few views that follow it,
/// not every view of the browser (#1325).
@MainActor
final class BrowserPageState: ObservableObject {
    @Published var detailState: BrowsingLoadState<BrowsingDetailContent> = .empty(
        LocalizedText(SpotiglassL10n.string("browser.empty.pickSomething")))
    {
        didSet { draw() }
    }
    /// What the page's column has built.
    let drawn = BrowserDrawnPage()
    /// The page left for a load is still built, hidden under the loading sign.
    private var isLeaving = false

    /// The column builds each state at once, but for one: the page left for a load comes down in
    /// the frame after the one that shows the loading sign. Taking Home down took half of that
    /// frame (#1325). Until then ``PageLoadingCover`` hides it.
    private func draw() {
        guard case .loading = detailState, drawn.page.state.currentValue != nil else {
            // The new page came before the old one was down: it is still a page of its own.
            drawn.show(detailState, asNewPage: isLeaving)
            isLeaving = false
            return
        }
        guard !isLeaving else { return }
        isLeaving = true
        MainRunLoop.afterThisFrame { [weak self] in
            guard let self, isLeaving else { return }
            isLeaving = false
            drawn.show(detailState, asNewPage: true)
        }
    }
}

/// The state the page's column has built (``BrowserPageState/drawn``), observed only by it.
@MainActor
final class BrowserDrawnPage: ObservableObject {
    struct Page {
        var state: BrowsingLoadState<BrowsingDetailContent> = .empty(
            LocalizedText(SpotiglassL10n.string("browser.empty.pickSomething")))
        /// Goes up for each page opened through a load, so a page never takes over the scroll
        /// position or an edit under way from the one before.
        var visit = 0
    }

    @Published private(set) var page = Page()

    fileprivate func show(_ state: BrowsingLoadState<BrowsingDetailContent>, asNewPage: Bool) {
        page = Page(state: state, visit: asNewPage ? page.visit + 1 : page.visit)
    }
}

/// The rows selected in the detail table (``PlaylistBrowserViewModel/selectedDetailTrackIDs``),
/// observed on its own so a click re-runs only the table and the menu bar items that follow it
/// (#655).
@MainActor
final class DetailTrackSelection: ObservableObject {
    /// Writing the songs already selected changes nothing and announces nothing: the table's
    /// binding writes here directly on every selection pass, and each announcement worked out the
    /// menu bar's selection items again over the whole list (#698).
    var ids: Set<String> {
        get { storedIDs }
        set {
            guard newValue != storedIDs else { return }
            objectWillChange.send()
            storedIDs = newValue
            changed.send()
        }
    }
    private var storedIDs: Set<String> = []

    /// Fires after each change, once the new selection is stored (`objectWillChange` fires before).
    let changed = PassthroughSubject<Void, Never>()
    /// Scrolls the table to a row, for Go to Current Song (#1062).
    let reveal = TrackListReveal()
}

/// A song whose own artists and album couldn't be read in full (#1084): what the read had, how
/// many reads in a row failed, and when it is read again.
struct SongLinkRetry {
    let links: MusicSongLinks
    let failures: Int
    let at: ContinuousClock.Instant
}
